"""Verify the two screen payloads against the shared project source."""
import argparse
import hashlib
from pathlib import Path
import re

android = Path(__file__).resolve().parents[1]
source = android.parent / "Sources" / "ScreenArtwork.inc"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--extract", action="store_true", help="regenerate the Android resources")
args = parser.parse_args()
if not source.is_file():
    parser.error("missing Sources/ScreenArtwork.inc in the repository root")
text = source.read_text(encoding="utf-8")
for name in ("Left", "Right"):
    output = android / "res" / "raw" / (name.lower() + "_art.bin")
    array = re.search(name + r"Artwork\[\]\s*=\s*\{([^}]+)\}", text)
    if array is None:
        parser.error("missing " + name + "Artwork")
    payload = bytes(int(v, 16) for v in re.findall(r"0x[0-9a-fA-F]{2}", array[1]))
    if not payload:
        parser.error("empty " + name + "Artwork")
    if args.extract:
        output.write_bytes(payload)
    if not output.is_file() or output.read_bytes() != payload:
        parser.error("mismatched " + name + " artwork, check Sources/ScreenArtwork.inc")
    print(name, len(payload), hashlib.sha256(payload).hexdigest())
