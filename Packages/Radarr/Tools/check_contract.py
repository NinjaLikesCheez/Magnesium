"""Verify a local Radarr OpenAPI document against the reviewed release bytes."""
import argparse
import hashlib
from pathlib import Path

TAG = "v7.1.2.11103"
REVISION = "20851c9cdf742c91a2d2d44a025ff0bf5d86273b"
DIGEST = "7ca88794b1080e71ca0891b9ce109a2c829a699cc9596fa987493a473dd58196"
SPEC = Path(__file__).resolve().parent / "Contract/openapi.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--spec", type=Path, default=SPEC, help="Check a local candidate instead")
    args = parser.parse_args()
    try:
        data = args.spec.read_bytes()
    except OSError:
        raise SystemExit("Cannot read local Radarr schema.") from None
    if hashlib.sha256(data).hexdigest() != DIGEST:
        raise SystemExit(f"Radarr {TAG} schema drift: review changes before updating the pin.")
    print(f"Radarr {TAG} ({REVISION}) OpenAPI SHA-256 verified.")


if __name__ == "__main__":
    main()
