"""One signed-in IMAP connection, and what an action does with it.

`imaplib` blocks, so callers run a whole session inside `asyncio.to_thread`. A session lives for one action: open,
work, log out. Nothing here knows which provider it talks to; the provider says where, how to search and what its
special folders are called.

Errors are fixed text. A server's own reply can echo the username or a message's contents, so it is never put in an
error, a log line or a tool result.
"""

from __future__ import annotations

import imaplib
import logging
import re
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from email import message_from_bytes, policy
from email.message import EmailMessage
from email.parser import BytesHeaderParser
from typing import Any, cast

from src.config import settings
from src.connectors.mail import mutf7, refs
from src.connectors.mail.auth import auth_for
from src.connectors.mail.models import MailAccount
from src.connectors.mail.providers import provider_for
from src.connectors.mail.providers.base import MailProvider, MailSearch, ServerEndpoint
from src.connectors.mail.refs import MessageRef
from src.connectors.mail.transport import MailTransportError, open_imap
from src.web_pages.content import fragment_to_markdown

log = logging.getLogger(__name__)

INBOX = "INBOX"
HEADER_FIELDS = "SUBJECT FROM TO CC DATE MESSAGE-ID"
METADATA = "(UID FLAGS INTERNALDATE RFC822.SIZE)"
GONE = "That message no longer exists. Search again."

#: What each RFC 6154 SPECIAL-USE flag means, as the role an agent can name
SPECIAL_USE_ROLES = {
    "\\sent": "sent",
    "\\drafts": "drafts",
    "\\trash": "trash",
    "\\junk": "spam",
    "\\all": "all",
    "\\archive": "archive",
}
_NEW_RESPONSE = re.compile(r"^\s*\d+ \(")
_LIST_LINE = re.compile(rb'^\((?P<flags>[^)]*)\) (?P<delimiter>"(?:[^"\\]|\\.)*"|NIL) (?P<name>.*)$', re.DOTALL)


class MailError(Exception):
    """Something an action can tell the person; the text is fixed and safe to show."""


class MailAuthError(MailError):
    """The server refused the address or password."""


@dataclass(frozen=True)
class Folder:
    #: Decoded, as shown to the agent and kept in message ids
    name: str
    role: str | None
    selectable: bool = True


@dataclass(frozen=True)
class MessageSummary:
    ref: MessageRef
    subject: str
    from_: str
    to: str
    cc: str
    date: str
    unread: bool
    size: int


@dataclass(frozen=True)
class SearchPage:
    folder: Folder
    messages: list[MessageSummary]
    #: Pass as `before` to get the next, older page; None when this was the last
    next_before: MessageRef | None
    total_matches: int


@dataclass(frozen=True)
class Attachment:
    filename: str
    content_type: str
    size: int


@dataclass(frozen=True)
class MailMessage:
    summary: MessageSummary
    body: str
    attachments: list[Attachment] = field(default_factory=list)
    #: The server held more than `MAIL_MAX_FETCH_BYTES`, so only the start was read
    truncated: bool = False


def _quote(name: str) -> str:
    if any(char in name for char in "\r\n\0"):
        raise MailError("That folder name isn't valid.")
    return '"' + mutf7.encode(name).replace("\\", "\\\\").replace('"', '\\"') + '"'


def _text(value: Any) -> str:
    return " ".join(str(value or "").split())


class MailSession:
    def __init__(self, imap: imaplib.IMAP4, provider: MailProvider):
        self._imap = imap
        self.provider = provider
        self._folders: list[Folder] | None = None

    @classmethod
    def open(
        cls, account: MailAccount, connect: Callable[[ServerEndpoint], imaplib.IMAP4] | None = None
    ) -> "MailSession":
        provider = provider_for(account.provider)
        try:
            imap = (connect or open_imap)(provider.imap)
        except MailTransportError as error:
            raise MailError(str(error)) from None
        try:
            auth_for(account.auth_method).imap_login(imap, account.credentials())
        except imaplib.IMAP4.error:
            cls._close(imap)
            raise MailAuthError("The mailbox password was rejected. Reconnect it on the Connectors page.") from None
        except Exception:
            cls._close(imap)
            raise
        return cls(imap, provider)

    def close(self) -> None:
        self._close(self._imap)

    @staticmethod
    def _close(imap: imaplib.IMAP4) -> None:
        try:
            imap.logout()
        except Exception:  # best effort: the connection may already be gone
            log.debug("IMAP logout failed")

    def __enter__(self) -> "MailSession":
        return self

    def __exit__(self, *_exc: object) -> None:
        self.close()

    # -- folders -------------------------------------------------------------------------------------------------

    def list_folders(self) -> list[Folder]:
        if self._folders is None:
            status, data = self._imap.list()
            if status != "OK":
                raise MailError("Couldn't list the mailbox's folders.")
            parsed = [folder for item in data or [] if (folder := self._parse_list_line(item)) is not None]
            self._folders = self._with_fallback_roles(parsed)
        return self._folders

    @staticmethod
    def _parse_list_line(item: Any) -> Folder | None:
        line, literal = (item[0], item[1]) if isinstance(item, tuple) else (item, None)
        if not isinstance(line, bytes):
            return None
        if literal is not None:  # the name came as a literal after `{n}`
            line = line.rsplit(b" ", 1)[0] + b" " + literal
        match = _LIST_LINE.match(line.strip())
        if not match:
            return None
        flags = {flag.lower() for flag in match["flags"].decode("ascii", "replace").split()}
        raw_name = match["name"].decode("utf-8", "replace").strip()
        if raw_name.startswith('"') and raw_name.endswith('"') and len(raw_name) >= 2:
            raw_name = re.sub(r"\\(.)", r"\1", raw_name[1:-1])
        name = mutf7.decode(raw_name)
        role = "inbox" if name.upper() == INBOX else next(
            (SPECIAL_USE_ROLES[flag] for flag in flags if flag in SPECIAL_USE_ROLES), None
        )
        return Folder(name=name, role=role, selectable="\\noselect" not in flags and "\\nonexistent" not in flags)

    def _with_fallback_roles(self, folders: list[Folder]) -> list[Folder]:
        """Servers that don't flag a special folder still have one by the provider's usual name."""
        fallbacks = {
            "drafts": self.provider.folders.drafts, "sent": self.provider.folders.sent,
            "trash": self.provider.folders.trash, "archive": self.provider.folders.archive,
        }
        have = {folder.role for folder in folders}
        result = list(folders)
        for role, name in fallbacks.items():
            if role in have or not name:
                continue
            for index, folder in enumerate(result):
                if folder.role is None and folder.name.lower() == name.lower():
                    result[index] = Folder(folder.name, role, folder.selectable)
                    break
        return result

    def resolve_folder(self, spec: str) -> Folder:
        """A folder by role (inbox, sent, drafts, trash, archive, all, spam) or by name."""
        wanted = spec.strip() or "inbox"
        folders = self.list_folders()
        for folder in folders:
            if folder.role == wanted.lower() and folder.selectable:
                return folder
        for folder in folders:
            if folder.name.lower() == wanted.lower() and folder.selectable:
                return folder
        raise MailError(f"There is no folder called '{wanted}'. Use list_folders to see them.")

    # -- selecting -----------------------------------------------------------------------------------------------

    def _select(self, folder: Folder, *, readonly: bool = True) -> int:
        """Open a folder and return its UIDVALIDITY. Read-only unless the caller is about to change a message, so
        nothing else can mark mail read."""
        status, _ = self._imap.select(_quote(folder.name), readonly=readonly)
        if status != "OK":
            raise MailError(f"Couldn't open the folder '{folder.name}'.")
        _, values = self._imap.response("UIDVALIDITY")
        try:
            return int(values[0])
        except (TypeError, ValueError, IndexError):
            raise MailError("The server didn't say whether message ids are stable, so it can't be used.") from None

    def _open(self, ref: MessageRef, *, readonly: bool = True) -> tuple[Folder, str]:
        """Open the folder an id names, checking the message is still the one it named. Returns its attributes."""
        folder = next((candidate for candidate in self.list_folders() if candidate.name == ref.folder), None)
        if folder is None or self._select(folder, readonly=readonly) != ref.uidvalidity:
            raise MailError(refs.OUT_OF_DATE)
        status, data = self._imap.uid("FETCH", str(ref.uid), METADATA)
        entries = _fetch_entries(data) if status == "OK" else []
        if not entries:
            raise MailError(GONE)
        return folder, entries[0].attributes

    def _body(self, ref: MessageRef, part: str = "") -> bytes:
        status, data = self._imap.uid("FETCH", str(ref.uid), f"(BODY.PEEK[]{part})")
        entries = _fetch_entries(data) if status == "OK" else []
        if not entries or entries[0].literal is None:
            raise MailError(GONE)
        return entries[0].literal

    # -- search --------------------------------------------------------------------------------------------------

    def search(self, folder: Folder, search: MailSearch, *, page_size: int, before: MessageRef | None) -> SearchPage:
        uidvalidity = self._select(folder)
        if before is not None and (before.folder != folder.name or before.uidvalidity != uidvalidity):
            raise MailError(refs.OUT_OF_DATE)
        query = self.provider.search.query(search)
        self._imap.literal = query.literal
        status, data = self._imap.uid("SEARCH", *query.args)
        if status != "OK":
            raise MailError("The server couldn't run that search.")
        uids = sorted((int(token) for token in (data[0] or b"").split()), reverse=True)
        if before is not None:
            uids = [uid for uid in uids if uid < before.uid]
        total = len(uids)
        page = uids[:page_size]
        messages = self._summaries(folder, uidvalidity, page)
        next_before = MessageRef(folder.name, uidvalidity, page[-1]) if total > len(page) and page else None
        return SearchPage(folder, messages, next_before, total)

    def _summaries(self, folder: Folder, uidvalidity: int, uids: list[int]) -> list[MessageSummary]:
        if not uids:
            return []
        status, data = self._imap.uid(
            "FETCH", ",".join(map(str, uids)),
            f"(UID FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[HEADER.FIELDS ({HEADER_FIELDS})])",
        )
        if status != "OK":
            raise MailError("The server couldn't return the messages.")
        by_uid = {
            summary.ref.uid: summary
            for entry in _fetch_entries(data)
            if (summary := _summary(entry, folder, uidvalidity)) is not None
        }
        return [by_uid[uid] for uid in uids if uid in by_uid]

    # -- read ----------------------------------------------------------------------------------------------------

    def read(self, ref: MessageRef) -> MailMessage:
        _, attributes = self._open(ref)
        limit = settings.mail_max_fetch_bytes
        size = _size(attributes)
        truncated = size > limit
        message = _parse_message(self._body(ref, f"<0.{limit}>" if truncated else ""))
        # The metadata fetch had no headers, so build the summary from the message itself
        summary = _summary_from_message(message, ref, attributes, size)
        return MailMessage(summary, _body_text(message), _attachments(message), truncated)

    # -- organise ------------------------------------------------------------------------------------------------

    def set_read(self, ref: MessageRef, read: bool) -> None:
        self._open(ref, readonly=False)
        status, _ = self._imap.uid("STORE", str(ref.uid), "+FLAGS" if read else "-FLAGS", "(\\Seen)")
        if status != "OK":
            raise MailError("The server couldn't update that message.")

    def archive(self, ref: MessageRef) -> None:
        folder, _ = self._open(ref, readonly=False)
        # Gmail has no archive folder: archiving is leaving the inbox, and the message stays in All Mail
        if self.provider.archive_by_leaving_inbox:
            if folder.role != "inbox":
                raise MailError("Only a message in the inbox can be archived.")
            destination = self.resolve_folder("all")
        else:
            destination = self.resolve_folder("archive")
        if folder.name == destination.name:
            raise MailError("That message is already archived.")
        self._move(ref.uid, destination)

    def trash(self, ref: MessageRef) -> None:
        """Move to the trash. Nothing here deletes a message for good."""
        folder, _ = self._open(ref, readonly=False)
        destination = self.resolve_folder("trash")
        if folder.name == destination.name:
            raise MailError("That message is already in the trash.")
        self._move(ref.uid, destination)

    def _move(self, uid: int, destination: Folder) -> None:
        """MOVE where the server has it. Otherwise copy, flag and expunge that one message: a plain EXPUNGE would also
        remove whatever else was already flagged deleted, so without UIDPLUS we refuse."""
        # Servers advertise more once signed in, and imaplib keeps what it saw before
        _, data = self._imap.capability()
        capabilities = set((data[0] or b"").decode("ascii", "replace").upper().split())
        target = _quote(destination.name)
        if "MOVE" in capabilities:
            status, _ = self._imap.uid("MOVE", str(uid), target)
        elif "UIDPLUS" in capabilities:
            status, _ = self._imap.uid("COPY", str(uid), target)
            if status == "OK":
                self._imap.uid("STORE", str(uid), "+FLAGS", "(\\Deleted)")
                status, _ = self._imap.uid("EXPUNGE", str(uid))
        else:
            raise MailError("This mail server can't move a single message safely.")
        if status != "OK":
            raise MailError("The server couldn't move that message.")

    # -- drafts and copies ---------------------------------------------------------------------------------------

    def draft(self, ref: MessageRef) -> EmailMessage:
        """The draft an id names. Only the drafts folder counts, so no other message can be sent or replaced."""
        folder, attributes = self._open(ref)
        if folder.role != "drafts":
            raise MailError("That id isn't a draft. Search the drafts folder.")
        if _size(attributes) > settings.mail_max_fetch_bytes:
            raise MailError("That draft is too large to use from here.")
        return _parse_message(self._body(ref))

    def save_draft(self, message: EmailMessage) -> MessageRef | None:
        """The new draft's id, or None when the server doesn't say which it became."""
        return self._append(self.resolve_folder("drafts"), "(\\Draft \\Seen)", message)

    def save_sent(self, message: EmailMessage) -> None:
        self._append(self.resolve_folder("sent"), "(\\Seen)", message)

    def _append(self, folder: Folder, flags: str, message: EmailMessage) -> MessageRef | None:
        # typeshed says `append` returns a string; it returns the usual (status, data) pair
        status, data = cast(
            tuple[str, list[Any]],
            self._imap.append(_quote(folder.name), flags, imaplib.Time2Internaldate(time.time()), message.as_bytes()),
        )
        if status != "OK":
            raise MailError(f"The server couldn't save the message to '{folder.name}'.")
        found = re.search(rb"APPENDUID (\d+) (\d+)", b" ".join(item for item in data or [] if isinstance(item, bytes)))
        return MessageRef(folder.name, int(found[1]), int(found[2])) if found else None


# -- parsing fetch responses --------------------------------------------------------------------------------------


@dataclass
class _FetchEntry:
    #: Everything the server said about the message except the literal: UID, FLAGS, RFC822.SIZE, ...
    attributes: str
    literal: bytes | None


def _fetch_entries(data: Any) -> list[_FetchEntry]:
    """The responses to a FETCH. imaplib gives a (prefix, literal) tuple where the server sent a literal, then any
    attributes that followed it as a plain bytes item, so attributes can sit on either side of the literal."""
    entries: list[_FetchEntry] = []
    for item in data or []:
        if isinstance(item, tuple):
            entries.append(_FetchEntry(item[0].decode("utf-8", "replace"), item[1]))
        elif isinstance(item, bytes):
            text = item.decode("utf-8", "replace")
            if _NEW_RESPONSE.match(text):  # a message of its own, with no literal
                entries.append(_FetchEntry(text, None))
            elif entries:  # what followed the previous message's literal
                entries[-1].attributes += " " + text
    return entries


def _match(text: str, pattern: str) -> str | None:
    found = re.search(pattern, text)
    return found.group(1) if found else None


def _summary(entry: _FetchEntry, folder: Folder, uidvalidity: int) -> MessageSummary | None:
    uid = _match(entry.attributes, r"UID (\d+)")
    if uid is None:
        return None
    headers = BytesHeaderParser(policy=policy.default).parsebytes(entry.literal or b"")
    flags = (_match(entry.attributes, r"FLAGS \(([^)]*)\)") or "").lower().split()
    return MessageSummary(
        ref=MessageRef(folder.name, uidvalidity, int(uid)),
        subject=_text(headers["Subject"]),
        from_=_text(headers["From"]),
        to=_text(headers["To"]),
        cc=_text(headers["Cc"]),
        date=_text(headers["Date"]),
        unread="\\seen" not in flags,
        size=_size(entry.attributes),
    )


def _size(attributes: str) -> int:
    return int(_match(attributes, r"RFC822\.SIZE (\d+)") or 0)


def _parse_message(raw: bytes) -> EmailMessage:
    message = message_from_bytes(raw, policy=policy.default)
    assert isinstance(message, EmailMessage)
    return message


def _summary_from_message(message: EmailMessage, ref: MessageRef, attributes: str, size: int) -> MessageSummary:
    flags = (_match(attributes, r"FLAGS \(([^)]*)\)") or "").lower().split()
    return MessageSummary(
        ref=ref, subject=_text(message["Subject"]), from_=_text(message["From"]), to=_text(message["To"]),
        cc=_text(message["Cc"]), date=_text(message["Date"]), unread="\\seen" not in flags, size=size,
    )


def _body_text(message: EmailMessage) -> str:
    """The plain-text part, else the HTML part as Markdown."""
    try:
        part = message.get_body(preferencelist=("plain", "html"))
        if part is None:
            return ""
        content = part.get_content()
    except Exception:  # a cut-short or malformed message: say nothing rather than fail the read
        return ""
    return fragment_to_markdown(content) if part.get_content_subtype() == "html" else str(content)


def _attachments(message: EmailMessage) -> list[Attachment]:
    found: list[Attachment] = []
    try:
        for part in message.iter_attachments():
            payload = part.get_payload(decode=True)
            found.append(Attachment(
                filename=part.get_filename() or "(unnamed)", content_type=part.get_content_type(),
                size=len(payload) if isinstance(payload, bytes) else 0,
            ))
    except Exception:
        log.debug("Could not list attachments")
    return found
