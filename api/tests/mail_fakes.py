"""A mailbox that answers the way an IMAP server does, for the mail connector's tests. Never touches the network."""

from __future__ import annotations

import imaplib
import re
from dataclasses import dataclass, field
from email.message import EmailMessage

from src.connectors.mail import mutf7
from tests.mock_data import TEST_USER_EMAIL, TEST_USER_EMAIL_2
from tests.oauth_handoff import owner_headers

#: The plain member of the `team_account` fixture
MEMBER_EMAIL = TEST_USER_EMAIL_2

GMAIL_FOLDER_LINES = [
    b'(\\HasNoChildren) "/" "INBOX"',
    b'(\\HasNoChildren \\Sent) "/" "[Gmail]/Sent Mail"',
    b'(\\HasNoChildren \\Drafts) "/" "[Gmail]/Drafts"',
    b'(\\HasNoChildren \\Trash) "/" "[Gmail]/Trash"',
    b'(\\HasNoChildren \\All) "/" "[Gmail]/All Mail"',
    b'(\\HasNoChildren \\Junk) "/" "[Gmail]/Spam"',
    b'(\\HasChildren \\Noselect) "/" "[Gmail]"',
]


def make_message(
    subject: str = "Hello", sender: str = "Ada <ada@example.com>", to: str = "me@gmail.com", body: str | None = "Hi there",
    html: str | None = None, attachments: tuple[tuple[str, str, bytes], ...] = (),
) -> bytes:
    """`body=None` with `html` makes an HTML-only message."""
    message = EmailMessage()
    message["Subject"], message["From"], message["To"] = subject, sender, to
    message["Date"] = "Mon, 01 Dec 2026 10:00:00 +0000"
    message["Message-ID"] = "<abc@example.com>"
    if body is None:
        assert html is not None
        message.set_content(html, subtype="html")
    else:
        message.set_content(body)
        if html is not None:
            message.add_alternative(html, subtype="html")
    for filename, content_type, data in attachments:
        maintype, subtype = content_type.split("/")
        message.add_attachment(data, maintype=maintype, subtype=subtype, filename=filename)
    return message.as_bytes()


@dataclass
class FakeFolder:
    uidvalidity: int = 1000
    #: uid -> raw message
    messages: dict[int, bytes] = field(default_factory=dict)
    #: uid -> flags, as the server writes them
    flags: dict[int, str] = field(default_factory=dict)


class FakeImap:
    """Stands in for `imaplib.IMAP4_SSL`. It answers SEARCH with every UID in the folder (the query is recorded, not
    run), and FETCH from `folders`."""

    def __init__(
        self,
        folders: dict[str, FakeFolder] | None = None,
        *,
        password: str = "good-app-password",
        list_lines: list[bytes] | None = None,
        attributes_after_literal: bool = True,
    ):
        self.folders = folders if folders is not None else {"INBOX": FakeFolder()}
        self.password = password
        self.list_lines = list_lines if list_lines is not None else GMAIL_FOLDER_LINES
        self.attributes_after_literal = attributes_after_literal
        self.literal: bytes | None = None
        self.calls: list[tuple] = []
        self.selected: str | None = None
        self.logged_out = False

    # -- the imaplib surface the session uses --------------------------------------------------------------------

    def login(self, user: str, password: str):
        self.calls.append(("login", user))
        if password != self.password:
            raise imaplib.IMAP4.error(b"[AUTHENTICATIONFAILED] Invalid credentials (Failure)")
        return "OK", [b"logged in"]

    def logout(self):
        self.logged_out = True
        return "BYE", [b"bye"]

    def list(self):
        self.calls.append(("list",))
        return "OK", list(self.list_lines)

    def select(self, mailbox: str, readonly: bool = False):
        name = mutf7.decode(re.sub(r"\\(.)", r"\1", mailbox[1:-1]))
        self.calls.append(("select", name, readonly))
        if name not in self.folders:
            return "NO", [b"no such mailbox"]
        self.selected = name
        return "OK", [b"[READ-ONLY] selected"]

    def response(self, code: str):
        assert code == "UIDVALIDITY" and self.selected
        return code, [str(self.folders[self.selected].uidvalidity).encode()]

    def uid(self, command: str, *args: str):
        folder = self.folders[self.selected or ""]
        literal, self.literal = self.literal, None
        self.calls.append(("uid", command, args, literal))
        if command == "SEARCH":
            return "OK", [" ".join(str(uid) for uid in sorted(folder.messages)).encode()]
        assert command == "FETCH"
        uids = [int(uid) for uid in args[0].split(",")]
        items = args[1]
        responses: list = []
        for uid in uids:
            if uid not in folder.messages:
                continue
            raw = folder.messages[uid]
            flags = folder.flags.get(uid, "")
            if "HEADER.FIELDS" in items:
                header = raw.split(b"\r\n\r\n", 1)[0] + b"\r\n\r\n"
                if self.attributes_after_literal:
                    responses.append((f"1 (UID {uid} BODY[HEADER.FIELDS (SUBJECT)] {{{len(header)}}}".encode(), header))
                    responses.append(f" FLAGS ({flags}) RFC822.SIZE {len(raw)} INTERNALDATE \"01-Dec-2026 10:00:00 +0000\")".encode())
                else:
                    responses.append((f"1 (UID {uid} FLAGS ({flags}) RFC822.SIZE {len(raw)} BODY[HEADER.FIELDS (SUBJECT)] {{{len(header)}}}".encode(), header))
                    responses.append(b")")
            elif "BODY.PEEK[]" in items:
                limit = re.search(r"<0\.(\d+)>", items)
                body = raw[: int(limit.group(1))] if limit else raw
                responses.append((f"1 (UID {uid} BODY[] {{{len(body)}}}".encode(), body))
                responses.append(b")")
            else:  # (UID FLAGS INTERNALDATE RFC822.SIZE)
                responses.append(f"1 (UID {uid} FLAGS ({flags}) RFC822.SIZE {len(raw)})".encode())
        return "OK", responses or [None]


def gmail_inbox(*messages: bytes, seen: set[int] | None = None) -> FakeImap:
    """A Gmail-shaped mailbox whose inbox holds `messages`, UIDs 1..n; those in `seen` are read."""
    inbox = FakeFolder(
        messages={uid: raw for uid, raw in enumerate(messages, start=1)},
        flags={uid: "\\Seen" for uid in (seen or set())},
    )
    return FakeImap({"INBOX": inbox, "[Gmail]/Sent Mail": FakeFolder(), "[Gmail]/All Mail": FakeFolder()})


def as_(email: str = TEST_USER_EMAIL, account: str | None = None) -> dict[str, str]:
    """Request headers for `email`, acting in `account` (their personal one when omitted)."""
    return {**owner_headers(email), **({"X-Account-Id": account} if account else {})}
