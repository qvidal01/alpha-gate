"""Shared credential encryption for the MEXC trading bot.

WHY THIS MODULE EXISTS
----------------------
The PBKDF2 key derivation was copy-pasted into 12 scripts, every copy using

    salt = b'\\x00' * 16

A fixed, publicly-known salt defeats the point of a salt: it makes the
password -> key mapping identical for everyone, so an attacker can precompute
one rainbow table against this exact KDF (SHA256, 100k iterations) and reuse it
against any credentials.bin produced by this repo. The original author knew —
the comment read "Use a fixed salt for simplicity; in practice, use a random
salt and store it securely".

This module is the single implementation. A per-file random salt is generated at
write time and stored in the file header, which is the normal, correct pattern:
the salt is not a secret, it only needs to be unique.

FILE FORMAT (v2)
    line 1: "AIQSOCRED2 <base64-encoded 16-byte salt>"
    line 2: Fernet ciphertext of the API key
    line 3: Fernet ciphertext of the API secret

Fernet tokens are urlsafe-base64 and therefore never contain a newline, so
line-splitting is unambiguous.

MIGRATION
    v1 files (no header, zero salt) are NOT readable by this module. That is
    deliberate: silently supporting the weak path would leave it in service
    forever. load_credentials() detects a v1 file and tells the operator exactly
    what to run. Re-run:  python3 src/setup_credentials.py
"""

import base64
import os
import secrets
import tempfile

from cryptography.fernet import Fernet, InvalidToken
from cryptography.hazmat.backends import default_backend
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC

MAGIC = b"AIQSOCRED2"
SALT_BYTES = 16
ITERATIONS = 100_000

# Kept relative, exactly as every caller already used it, so this refactor does
# not silently change which file the running bot reads. Override for tests or a
# non-standard deployment with MEXC_CREDENTIALS.
DEFAULT_PATH = os.environ.get("MEXC_CREDENTIALS", "credentials.bin")


class CredentialFormatError(RuntimeError):
    """Raised when credentials.bin is absent, legacy (v1), or malformed."""


def derive_key(password: str, salt: bytes) -> bytes:
    """PBKDF2-HMAC-SHA256 -> a urlsafe-base64 key suitable for Fernet."""
    if not isinstance(salt, (bytes, bytearray)) or len(salt) != SALT_BYTES:
        raise ValueError(f"salt must be exactly {SALT_BYTES} bytes")
    kdf = PBKDF2HMAC(
        algorithm=hashes.SHA256(),
        length=32,
        salt=bytes(salt),
        iterations=ITERATIONS,
        backend=default_backend(),
    )
    return base64.urlsafe_b64encode(kdf.derive(password.encode()))


def store_credentials(api_key: str, api_secret: str, password: str, path: str = None) -> str:
    """Encrypt and write credentials with a fresh random salt. Returns the path."""
    path = path or DEFAULT_PATH
    salt = secrets.token_bytes(SALT_BYTES)
    cipher = Fernet(derive_key(password, salt))
    payload = b"\n".join(
        [
            MAGIC + b" " + base64.b64encode(salt),
            cipher.encrypt(api_key.encode()),
            cipher.encrypt(api_secret.encode()),
        ]
    )
    # Write to a fresh temp file in the SAME directory, then rename it into place.
    #
    # 🔴 An earlier version wrote in place with os.open(path, O_CREAT, 0o600). The
    # mode argument of os.open is IGNORED when the file already EXISTS — and an
    # existing file is precisely what the migration overwrites, one left at 0644
    # by the old writer's plain open(path, "wb"). So every migrated host would
    # have kept 0644 on a file holding exchange credentials, while the success
    # message and the unit test both said 0600. The test only ever exercised the
    # create path, which is why it passed.
    #
    # The rename also makes the write atomic: a crash mid-write would otherwise
    # leave a truncated credentials.bin and a bot that cannot start. mkstemp
    # creates at 0600 already; fchmod is explicit so the intent survives edits.
    directory = os.path.dirname(os.path.abspath(path)) or "."
    fd, tmp_path = tempfile.mkstemp(dir=directory, prefix=".credentials-", suffix=".tmp")
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "wb") as fh:
            fh.write(payload + b"\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, path)
    except BaseException:
        # Never leave a readable fragment of a credential file behind.
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise
    return path


def load_credentials(password: str, path: str = None):
    """Read and decrypt credentials. Returns (api_key, api_secret)."""
    path = path or DEFAULT_PATH
    if not os.path.exists(path):
        raise CredentialFormatError(
            f"{path} not found — run: python3 src/setup_credentials.py"
        )

    with open(path, "rb") as fh:
        lines = [ln.strip() for ln in fh.read().split(b"\n") if ln.strip()]

    if not lines or not lines[0].startswith(MAGIC):
        raise CredentialFormatError(
            f"{path} is in the legacy zero-salt format, which is no longer "
            "supported (it used a fixed all-zero PBKDF2 salt). Re-create it "
            "with: python3 src/setup_credentials.py"
        )
    if len(lines) < 3:
        raise CredentialFormatError(f"{path} is truncated — expected 3 lines, got {len(lines)}")

    try:
        salt = base64.b64decode(lines[0][len(MAGIC):].strip())
    except Exception as exc:
        raise CredentialFormatError(f"{path} has an unreadable salt header: {exc}") from exc

    cipher = Fernet(derive_key(password, salt))
    try:
        return (
            cipher.decrypt(lines[1]).decode(),
            cipher.decrypt(lines[2]).decode(),
        )
    except InvalidToken as exc:
        # Wrong password and a corrupt file are indistinguishable to Fernet;
        # say so rather than implying the file is broken.
        raise CredentialFormatError(
            f"could not decrypt {path} — wrong password, or the file is corrupt"
        ) from exc
