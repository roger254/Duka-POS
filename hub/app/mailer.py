"""Sends email (sign-up codes). Python's own smtplib, so no extra package.

Pick the backend with HUB_EMAIL_BACKEND:
- "smtp": a real mail provider (HUB_SMTP_HOST, HUB_SMTP_PORT, HUB_SMTP_USER,
  HUB_SMTP_PASSWORD, HUB_SMTP_FROM). Port 465 uses TLS from the start, other ports STARTTLS.
- "log": writes the email to the Hub log instead of sending it. For a test Hub only:
  anyone who can read the log can read the codes.
- empty: no email, so email sign-up is unavailable.
"""

import logging
import re
import smtplib
import ssl
from email.message import EmailMessage
from email.utils import formataddr, parseaddr
from typing import Protocol

from app.config import Settings

log = logging.getLogger("duka_hub")


_ADDRESS = re.compile(r"[^\s<>\"]+@[^\s<>\"]+")


def parse_sender(raw: str) -> tuple[str, str]:
    """HUB_SMTP_FROM -> (header, address). Accepts 'a@x.co', 'Name <a@x.co>' and the easy
    mistake 'Name a@x.co' (no angle brackets), which providers reject as an invalid From."""
    name, address = parseaddr(raw)
    if not _ADDRESS.fullmatch(address or ""):
        found = _ADDRESS.findall(raw)
        if not found:
            raise ValueError("HUB_SMTP_FROM has no email address")
        address = found[-1]
        name = raw.replace(address, "").strip(" <>\"'")
    return (formataddr((name, address)) if name else address), address


class Mailer(Protocol):
    def send(self, to: str, subject: str, body: str) -> None: ...


class LogMailer:
    def send(self, to: str, subject: str, body: str) -> None:
        log.warning("EMAIL (log backend, not sent) to %s | %s | %s", to, subject, body)


class SmtpMailer:
    def __init__(self, host: str, port: int, user: str, password: str, sender: str):
        self.host, self.port, self.user, self.password, self.sender = (
            host,
            port,
            user,
            password,
            sender,
        )

    def send(self, to: str, subject: str, body: str) -> None:
        header, address = parse_sender(self.sender)
        msg = EmailMessage()
        msg["From"] = header
        msg["To"] = to
        msg["Subject"] = subject
        msg.set_content(body)
        context = ssl.create_default_context()
        if self.port == 465:
            server: smtplib.SMTP = smtplib.SMTP_SSL(
                self.host, self.port, timeout=15, context=context
            )
        else:
            server = smtplib.SMTP(self.host, self.port, timeout=15)
        with server:
            if self.port != 465:
                server.starttls(context=context)
            if self.user:
                server.login(self.user, self.password)
            server.send_message(msg, from_addr=address)


def mailer_from_settings(settings: Settings) -> Mailer | None:
    if settings.email_backend == "log":
        log.warning("HUB_EMAIL_BACKEND=log: emails are written to the log, not sent (test only)")
        return LogMailer()
    if settings.email_backend == "smtp":
        if not (settings.smtp_host and settings.smtp_from):
            log.error("HUB_EMAIL_BACKEND=smtp needs HUB_SMTP_HOST and HUB_SMTP_FROM; email is off")
            return None
        return SmtpMailer(
            settings.smtp_host,
            settings.smtp_port,
            settings.smtp_user,
            settings.smtp_password,
            settings.smtp_from,
        )
    return None
