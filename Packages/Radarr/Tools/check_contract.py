"""Verify local Radarr OpenAPI documents against reviewed release bytes."""
import argparse
from dataclasses import dataclass
import hashlib
from pathlib import Path

CONTRACT = Path(__file__).resolve().parent / "Contract"


@dataclass(frozen=True)
class Pin:
    tag: str
    revision: str
    digest: str
    spec: Path


PINS = {
    "6": Pin(
        "v6.4.4.10685",
        "a96bf7c3ecb23cb76993770727285dc17a613fbc",
        "95ea9062485118d6a8abed8250b9bfbf94e4de0f55e9c5611da6805864f9a26e",
        CONTRACT / "openapi-v6.json",
    ),
    "7": Pin(
        "v7.1.2.11103",
        "20851c9cdf742c91a2d2d44a025ff0bf5d86273b",
        "7ca88794b1080e71ca0891b9ce109a2c829a699cc9596fa987493a473dd58196",
        CONTRACT / "openapi.json",
    ),
}


def verify(pin, candidate):
    try:
        data = (candidate or pin.spec).read_bytes()
    except OSError:
        raise SystemExit(f"Cannot read local Radarr {pin.tag} schema.") from None
    if hashlib.sha256(data).hexdigest() != pin.digest:
        raise SystemExit(f"Radarr {pin.tag} schema drift: review changes before updating the pin.")
    print(f"Radarr {pin.tag} ({pin.revision}) OpenAPI SHA-256 verified.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--major", choices=PINS, help="Check only this Radarr major version")
    parser.add_argument("--spec", type=Path, help="Check a local candidate instead (defaults to Radarr 7)")
    args = parser.parse_args()
    if args.spec or args.major:
        verify(PINS[args.major or "7"], args.spec)
    else:
        for pin in PINS.values():
            verify(pin, None)


if __name__ == "__main__":
    main()
