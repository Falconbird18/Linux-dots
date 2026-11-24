"""Store and check the per-user Tablet Home PIN without passing it in argv."""

import hashlib
import hmac
import os
from pathlib import Path
import re
import secrets
import sys
import tempfile


def pin_path():
    config = os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config"
    return Path(config) / "surface11" / "tablet-pin"


def derive(pin, salt):
    return hashlib.scrypt(pin, salt=salt, n=2**15, r=8, p=1, maxmem=64 * 1024**2, dklen=32)


def write_record(path, record):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
        temporary = Path(file.name)
        try:
            file.write(record)
            file.close()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def main(action):
    path = pin_path()
    if action == "status":
        return 0 if path.is_file() else 2
    if action == "clear":
        path.unlink(missing_ok=True)
        return 0

    if action in ("length", "verify"):
        try:
            stored = path.read_bytes()
        except FileNotFoundError:
            return 2
        if len(stored) == 48:
            length, record = 0, stored
        elif len(stored) == 49 and 6 <= stored[0] <= 12:
            length, record = stored[0], stored[1:]
        else:
            return 1
        if action == "length":
            print(length)
            return 0

    pin = sys.stdin.buffer.readline(16).rstrip(b"\n")
    if not re.fullmatch(rb"[0-9]{6,12}", pin):
        return 1
    if action == "verify":
        if length and len(pin) != length:
            return 1
        if not hmac.compare_digest(derive(pin, record[:16]), record[16:]):
            return 1
        if not length:
            try:
                write_record(path, bytes([len(pin)]) + record)
            except OSError:
                pass  # A successful unlock remains valid if metadata cannot be saved.
        return 0
    if action == "set":
        salt = secrets.token_bytes(16)
        write_record(path, bytes([len(pin)]) + salt + derive(pin, salt))
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1]))
