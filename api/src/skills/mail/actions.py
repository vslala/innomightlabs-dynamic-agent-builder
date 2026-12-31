"""A connected mailbox: read it, organise it, draft and send. One IMAP session per action (see
connectors/mail/session.py); sending goes over SMTP (connectors/mail/sender.py)."""

from __future__ import annotations

import asyncio
import imaplib
import logging
from collections.abc import Callable
from email.message import EmailMessage
from typing import Any, TypeVar

from pydantic import BaseModel, ConfigDict, ValidationError

from src.connectors.mail import refs
from src.connectors.mail.compose import ComposeRequest, build_message, mailboxes
from src.connectors.mail.models import MailAccount, MailAccountStatus
from src.connectors.mail.providers import provider_for
from src.connectors.mail.repository import MailAccountRepository
from src.connectors.mail.sender import send_message
from src.connectors.mail.session import MailAuthError, MailError, MailMessage, MailSession, MessageSummary, SearchPage
from src.consent.preview import EmailBlock
from src.skills.mail.models import (
    BatchRequest,
    DraftRequest,
    MessageRequest,
    SearchRequest,
    UpdateDraftRequest,
)
from src.skills.runtime_context import run_owner

log = logging.getLogger(__name__)

MAX_READ_CHARACTERS = 20000

class _NoArguments(BaseModel):
    model_config = ConfigDict(extra="forbid")


Result = TypeVar("Result")
Request = TypeVar("Request", bound=BaseModel)


def _validate(model: type[Request], arguments: dict[str, Any]) -> Request:
    try:
        return model.model_validate(arguments)
    except ValidationError as error:
        # Pydantic's text quotes the offending values; the first message is enough for the model to correct itself
        first = error.errors()[0]
        raise ValueError(f"Invalid mail arguments: {first['loc'][-1] if first['loc'] else ''} {first['msg']}".strip()) from None


def _account(config: dict[str, Any], context: dict[str, Any]) -> MailAccount:
    owner = run_owner(context)
    mail_account_id = str(config.get("mail_account_id") or "").strip()
    account = MailAccountRepository().get_usable(owner.account_id, mail_account_id, owner.user_id) if mail_account_id else None
    if account is None:
        raise ValueError("Mailbox not found. Pick a mailbox you can use in this skill's settings.")
    if account.status is MailAccountStatus.NEEDS_RECONNECT:
        raise RuntimeError(account.last_error or "The mailbox needs to be reconnected on the Connectors page.")
    return account


async def _on_thread(account: MailAccount, work: Callable[[], Result]) -> Result:
    """Run `work` on a worker thread (imaplib and smtplib block), turning every failure into fixed text."""
    try:
        return await asyncio.to_thread(work)
    except MailAuthError as error:
        MailAccountRepository().mark_needs_reconnect(account, str(error))
        raise RuntimeError(str(error)) from None
    except MailError as error:
        raise RuntimeError(str(error)) from None
    except (imaplib.IMAP4.error, OSError, EOFError) as error:  # a server's text could carry addresses: don't pass it on
        log.warning("Mail server error for %s: %s", account.provider, type(error).__name__)
        raise RuntimeError("The mail server didn't answer properly. Try again in a moment.") from None


async def _in_session(account: MailAccount, work: Callable[[MailSession], Result]) -> Result:
    """Run `work` inside a signed-in IMAP session."""

    def run() -> Result:
        with MailSession.open(account) as session:
            return work(session)

    return await _on_thread(account, run)


def _line(index: int, summary: MessageSummary) -> str:
    return (
        f"{index}. id={refs.encode(summary.ref)} | {'unread' if summary.unread else 'read'} | "
        f"subject={summary.subject} | from={summary.from_} | to={summary.to} | date={summary.date} | size={summary.size}"
    )


async def list_folders(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    _validate(_NoArguments, arguments)
    account = _account(config, context)
    folders = await _in_session(account, lambda session: session.list_folders())
    lines = [f"Folders in {account.address}:"]
    lines += [f"- {folder.name} | role={folder.role or '-'}{'' if folder.selectable else ' | not selectable'}" for folder in folders]
    return "\n".join(lines)


async def search(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    request = _validate(SearchRequest, arguments)
    mail_search, before = request.to_search(), request.page_ref()
    account = _account(config, context)

    def work(session: MailSession) -> SearchPage:
        folder = session.resolve_folder(request.folder)
        return session.search(folder, mail_search, page_size=request.page_size, before=before)

    page = await _in_session(account, work)
    if not page.messages:
        return f"No messages found in {page.folder.name}."
    lines = [
        f"Mail search results for {account.address}:",
        f"folder={page.folder.name}",
        f"result_count={len(page.messages)}",
        f"matches_in_folder={page.total_matches}",
        f"next_page_token={refs.encode(page.next_before) if page.next_before else ''}",
        "",
    ]
    lines += [_line(index, summary) for index, summary in enumerate(page.messages, start=1)]
    return "\n".join(lines)


async def read(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    ref = _validate(MessageRequest, arguments).ref()
    account = _account(config, context)
    message = await _in_session(account, lambda session: session.read(ref))
    return _format_message(message)


def _format_message(message: MailMessage) -> str:
    summary = message.summary
    body = message.body[:MAX_READ_CHARACTERS]
    lines = [
        "Mail message:",
        f"id={refs.encode(summary.ref)}",
        f"folder={summary.ref.folder}",
        f"unread={str(summary.unread).lower()}",
        f"subject={summary.subject}",
        f"from={summary.from_}",
        f"to={summary.to}",
        f"cc={summary.cc}",
        f"date={summary.date}",
    ]
    if message.attachments:
        lines.append("attachments:")
        lines += [f"- {item.filename} ({item.content_type}, {item.size} bytes)" for item in message.attachments]
    lines += ["", "<body>", body, "</body>"]
    if len(message.body) > MAX_READ_CHARACTERS:
        lines.append(f"[truncated to {MAX_READ_CHARACTERS} characters]")
    if message.truncated:
        lines.append("[the message is very large: only its start was read]")
    return "\n".join(lines)


async def _change(
    arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any],
    change: Callable[[MailSession, refs.MessageRef], None], done: str,
) -> str:
    ref = _validate(MessageRequest, arguments).ref()
    account = _account(config, context)
    await _in_session(account, lambda session: change(session, ref))
    return done


async def mark_read(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    return await _change(arguments, config, context, lambda session, ref: session.set_read(ref, True), "Marked as read.")


async def mark_unread(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    return await _change(arguments, config, context, lambda session, ref: session.set_read(ref, False), "Marked as unread.")


async def archive(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    return await _change(arguments, config, context, MailSession.archive, "Archived.")


async def delete(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    return await _change(arguments, config, context, MailSession.trash, "Moved to the trash.")


async def batch_delete(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    targets = _validate(BatchRequest, arguments).refs()
    account = _account(config, context)

    def work(session: MailSession) -> list[str]:
        failures: list[str] = []
        for ref in targets:
            try:
                session.trash(ref)
            except MailError as error:
                failures.append(f"- {refs.encode(ref)}: {error}")
        return failures

    failures = await _in_session(account, work)
    summary = f"Moved {len(targets) - len(failures)} of {len(targets)} messages to the trash."
    return "\n".join([summary, *failures])


def _draft_saved(ref: refs.MessageRef | None) -> str:
    if ref is None:
        return "Saved the draft. The server didn't give its id: search the drafts folder to find it."
    return f"Saved the draft. draft_id={refs.encode(ref)}"


async def create_draft(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    request = _validate(ComposeRequest, arguments)
    account = _account(config, context)
    message = build_message(request, sender=account.address)
    return _draft_saved(await _in_session(account, lambda session: session.save_draft(message)))


async def update_draft(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    """IMAP can't edit a message, so save the new draft and then trash the old one."""
    request = _validate(UpdateDraftRequest, arguments)
    ref = request.ref()
    account = _account(config, context)
    message = build_message(request, sender=account.address)

    def work(session: MailSession) -> refs.MessageRef | None:
        session.draft(ref)
        saved = session.save_draft(message)
        session.trash(ref)
        return saved

    return _draft_saved(await _in_session(account, work))


def _sent(refused: int) -> str:
    return f"Sent. The server refused {refused} of the recipients." if refused else "Sent."


def _after_sending(account: MailAccount, step: Callable[[MailSession], None], problem: str) -> str:
    """Tidying up once the email has gone: a failure here must never read as if it hadn't."""
    try:
        with MailSession.open(account) as session:
            step(session)
    except (MailError, imaplib.IMAP4.error, OSError, EOFError) as error:
        log.warning("After sending with %s: %s", account.provider, type(error).__name__)
        return f" {problem}"
    return ""


def _deliver(account: MailAccount, message: EmailMessage) -> str:
    result = _sent(send_message(account, message))
    if not provider_for(account.provider).smtp_saves_sent_copy:
        result += _after_sending(account, lambda session: session.save_sent(message), "No copy was saved to Sent.")
    return result


async def send(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    request = _validate(ComposeRequest, arguments)
    account = _account(config, context)
    message = build_message(request, sender=account.address)
    return await _on_thread(account, lambda: _deliver(account, message))


async def send_draft(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> str:
    ref = _validate(DraftRequest, arguments).ref()
    account = _account(config, context)
    message = await _in_session(account, lambda session: session.draft(ref))

    def work() -> str:
        result = _deliver(account, message)
        return result + _after_sending(account, lambda session: session.trash(ref), "The draft is still in Drafts.")

    return await _on_thread(account, work)


async def send_preview(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    """The email as it will be sent. Its body can't be edited beside an HTML version, which would still say the old."""
    del config, context
    request = _validate(ComposeRequest, arguments)
    block = EmailBlock(
        to=request.to, cc=request.cc, bcc=request.bcc, subject=request.subject, body=request.body,
        html_body=request.html_body, arguments={"subject": "subject", "body": "body"},
    )
    return {
        "blocks": [block.model_dump()],
        "editable": ["subject"] if request.html_body is not None else ["subject", "body"],
    }


async def send_draft_preview(arguments: dict[str, Any], config: dict[str, Any], context: dict[str, Any]) -> dict[str, Any]:
    """The draft as the mailbox holds it now. An edited draft gets a new id, so this is what sending this id sends."""
    ref = _validate(DraftRequest, arguments).ref()
    account = _account(config, context)
    message = await _in_session(account, lambda session: session.draft(ref))
    body = message.get_body(preferencelist=("plain", "html"))
    block = EmailBlock(
        to=mailboxes(message, "To"), cc=mailboxes(message, "Cc"), bcc=mailboxes(message, "Bcc"),
        subject=str(message["Subject"] or ""), body=str(body.get_content()) if body is not None else "",
    )
    return {"blocks": [block.model_dump()]}
