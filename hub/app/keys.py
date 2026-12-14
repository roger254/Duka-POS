"""Keys, hashes and encryption.

- API keys and callback secrets are long random tokens. We store only their SHA-256
  hash: enough to recognise them, useless to a thief who copies the database.
  (bcrypt is for short human PINs/passwords; a 256-bit random token can't be guessed,
  so a fast hash is the standard choice here.)
- M-Pesa credentials must be *readable* by the Hub (it sends them to Safaricom), so
  they are encrypted with Fernet (AES-128-CBC + HMAC-SHA256) using HUB_ENCRYPTION_KEY,
  which lives only in the server's environment, never in the database or git.
"""

import hashlib
import hmac
import secrets

from cryptography.fernet import Fernet, InvalidToken


def new_token(prefix: str) -> str:
    """e.g. 'dk_live_3J8...' (43 random URL-safe characters = 256 bits)."""
    return f"{prefix}_{secrets.token_urlsafe(32)}"


def token_hash(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def same(a: str, b: str) -> bool:
    """Constant-time comparison (doesn't leak how many characters matched)."""
    return hmac.compare_digest(a, b)


def new_encryption_key() -> str:
    return Fernet.generate_key().decode("ascii")


class Vault:
    """Encrypts/decrypts small secrets with the Hub's key."""

    def __init__(self, key: str):
        if not key:
            raise RuntimeError("HUB_ENCRYPTION_KEY is not set")
        self._fernet = Fernet(key.encode("ascii"))

    def seal(self, plain: str) -> str:
        return self._fernet.encrypt(plain.encode("utf-8")).decode("ascii")

    def open(self, sealed: str) -> str:
        try:
            return self._fernet.decrypt(sealed.encode("ascii")).decode("utf-8")
        except InvalidToken as e:
            raise RuntimeError("Could not decrypt: wrong HUB_ENCRYPTION_KEY?") from e
