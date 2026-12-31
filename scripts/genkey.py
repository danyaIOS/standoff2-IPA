#!/usr/bin/env python3
"""Generate dclient device keys.

Usage:
    python3 scripts/genkey.py <DEVICE_ID> [DAYS]

DEVICE_ID is shown in the menu on the DEVICE tab ("Device ID").
The key is offline: HMAC-SHA256 over "<DEVICE_ID>|<EXPIRY_HEX>" with the
product secret, first 8 bytes, printed as  DCL-<EXPIRY>-<SIG>.
"""
import hashlib
import hmac
import sys
import time
from typing import Optional

SECRET = bytes.fromhex(
    "3f7c1a9b5e2d4806c3a1f0e9d8b7a6c5f4e3d2c1b0a9f8e7d6c5b4a3f2e1d0c9"
)


def make_key(device: str, days: int, now: Optional[float] = None) -> str:
    device = device.strip().upper()
    expiry = int((now if now is not None else time.time()) + days * 86400)
    exp_hex = f"{expiry:08X}"
    msg = f"{device}|{exp_hex}".encode()
    mac = hmac.new(SECRET, msg, hashlib.sha256).digest()
    sig = mac[:8].hex().upper()
    return f"DCL-{exp_hex}-{sig}"


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    device = sys.argv[1]
    days = int(sys.argv[2]) if len(sys.argv) > 2 else 30
    if days < 1:
        days = 1
    print(make_key(device, days))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
