"""Reading a connected mailbox. One session per action: open, work, log out (see connectors/mail/session.py)."""

from __future__ import annotations

import asyncio
import imaplib
import logging
from collections.abc import Callable
from typing import Any, TypeVar

from pydantic import BaseModel, ConfigDict, ValidationError

from src.connectors.mail import refs
from src.connectors.mail.models import MailAccount, MailAccountStatus
from src.connectors.mail.repository import MailAccountRepository
from src.connectors.mail.session import MailAuthError, MailError, MailMessage, MailSession, MessageSummary, SearchPage
from src.skills.mail.models import ReadRequest, SearchRequest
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


async def _in_session(
    account: MailAccount, work: Callable[[MailSession], Result]
) -> Result:
    """Run `work` inside a signed-in session on a worker thread (imaplib blocks), turning every failure into fixed text."""

    def run() -> Result:
        with MailSession.open(account) as session:
            return work(session)

    try:
        return await asyncio.to_thread(run)
    except MailAuthError as error:
        MailAccountRepository().mark_needs_reconnect(account, str(error))
        raise RuntimeError(str(error)) from None
    except MailError as error:
        raise RuntimeError(str(error)) from None
    except (imaplib.IMAP4.error, OSError, EOFError) as error:  # a server's text could carry addresses: don't pass it on
        log.warning("Mail server error for %s: %s", account.provider, type(error).__name__)
        raise RuntimeError("The mail server didn't answer properly. Try again in a moment.") from None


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
    request = _validate(ReadRequest, arguments)
    ref = request.ref()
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
