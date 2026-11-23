"""Fetches the reference shaping tests into tool/hb_tests/data.

Downloads the pinned release archive, checks its SHA-256, and extracts only
test/shape/data (the test files and their fonts). Nothing fetched is
committed.
"""

import hashlib
import io
import shutil
import tarfile
import urllib.request
from pathlib import Path

VERSION = "14.6.0"
URL = f"https://github.com/harfbuzz/harfbuzz/releases/download/{VERSION}/harfbuzz-{VERSION}.tar.xz"
SHA256 = "d07a007327277708a2a73ae437887cdbaf282937f6d03ca5467723e9099af586"
DEST = Path(__file__).resolve().parent / "hb_tests" / "data"
PREFIX = f"harfbuzz-{VERSION}/test/shape/data/"


def main():
    stamp = DEST / "VERSION"
    if stamp.exists() and stamp.read_text().strip() == VERSION:
        print(f"{DEST} already holds {VERSION}")
        return
    with urllib.request.urlopen(URL) as response:
        archive = response.read()
    if hashlib.sha256(archive).hexdigest() != SHA256:
        raise SystemExit("archive does not match the pinned SHA-256")
    if DEST.exists():
        shutil.rmtree(DEST)
    count = 0
    with tarfile.open(fileobj=io.BytesIO(archive), mode="r:xz") as tar:
        for member in tar.getmembers():
            if not member.name.startswith(PREFIX) or not member.isfile():
                continue
            relative = Path(member.name[len(PREFIX):])
            if relative.is_absolute() or ".." in relative.parts:
                raise SystemExit(f"unexpected path {member.name}")
            target = DEST / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(tar.extractfile(member).read())
            count += 1
    stamp.write_text(VERSION + "\n")
    print(f"extracted {count} files into {DEST}")


if __name__ == "__main__":
    main()
