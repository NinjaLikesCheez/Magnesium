"""Select Xcode test targets for a PR, or the full CI suite without a base SHA."""

import json
import subprocess
import sys
from pathlib import Path, PurePosixPath

# Discover packages that follow the repository's Tests/<Module>Tests layout.
def test_modules():
    packages = {}
    root = Path(__file__).resolve().parents[2] / "Packages"
    for path in sorted(root.glob("*/Tests/*Tests")):
        if path.is_dir():
            package = path.parent.parent.name
            module = path.name.removesuffix("Tests")
            if not package.isidentifier() or not module.isidentifier():
                raise ValueError(f"Unexpected package or test target name at {path}")
            packages.setdefault(package, set()).add(module)
    return packages


PACKAGES = test_modules()

# Downstream modules whose tests exercise the changed source. Test-only
# dependencies (e.g. TorrentTestSupport importing TorrentSession) don't
# propagate production changes back to lower layers.
DEPENDENTS = {
    "Common": {"CommonUI", "TorrentCore", "Magnesium"},
    "CommonUI": {"SonarrUI", "TorrentUI"},
    "MagnesiumModule": {"SonarrUI", "TorrentUI", "Magnesium"},
    "SonarrAPI": {"SonarrUI"},
    "TorrentCore": {"TorrentMapping", "TorrentPreferences", "TorrentSession"},
    "TorrentMapping": {"TorrentSession"},
    "TorrentPreferences": {"TorrentSession"},
    "TorrentSession": {"TorrentManager", "TorrentUI"},
    "TorrentManager": {"TorrentUI"},
}


def select(paths):
    full = paths is None
    build = False
    sources = set()
    tests = set()
    for path in paths or ():
        file = PurePosixPath(path)
        if path == ".github/workflows/ci.yml" or path.startswith(".github/ci/"):
            full = True
        elif file.suffix == ".md" or file.name == ".gitignore":
            continue
        elif path.startswith("Tests/") or path == "Magnesium.xctestplan":
            tests.add("Magnesium")
        elif path.startswith(("Sources/", "config/")) or path == "project.yml":
            build = True
            tests.add("Magnesium")
        elif path.startswith("Packages/"):
            if len(file.parts) < 3:
                full = True
                continue
            _, package, folder, *rest = file.parts
            modules = PACKAGES.get(package, set())
            target = rest[0] if rest else ""
            if folder == "Tests":
                # Changing a test doesn't change its subject or any consumers.
                module = target.removesuffix("Tests")
                tests.update({module} if module in modules else modules)
                continue
            if folder == ".swiftpm" or file.suffix == ".xctestplan" or target == "TorrentTestSupport":
                tests.update(modules)
                continue

            build = True
            if folder == "Sources" and (target in modules or target == "CommonUI"):
                sources.add(target)
            else:
                # Manifests, locks, generators and unmapped sources.
                sources.update(modules)
            # The hosted logo test renders each integration's packaged artwork.
            if not modules or folder == "Package.swift" or (
                target.endswith("UI") and (file.name.lower() == "module.swift" or "Resources" in rest)
            ):
                tests.add("Magnesium")

    affected = set()
    while sources:
        module = sources.pop()
        affected.add(module)
        sources.update(DEPENDENTS.get(module, set()) - affected)
    tests.update(affected)

    packages = []
    for package, modules in PACKAGES.items():
        selected = modules & tests
        if full or selected:
            # Common has two products, though only one has its own tests.
            umbrella = package == "Common" or modules != {package}
            scheme = f"{package}-Package" if umbrella else package
            flags = "" if full else " ".join(f"-only-testing:{m}Tests" for m in sorted(selected))
            packages.append({"package": package, "scheme": scheme, "flags": flags})
    return {
        "packages": packages,
        "app": full or "Magnesium" in tests,
        "build": full or build,
    }


if __name__ == "__main__":
    base = sys.argv[1]
    paths = None
    if base:
        # Compare the tested merge tree to its base. Include both sides of moves.
        diff = subprocess.check_output(["git", "diff", "--name-only", "--no-renames", "-z", base, "HEAD"])
        paths = diff.decode(errors="surrogateescape").split("\0")[:-1]
    for key, value in select(paths).items():
        print(f"{key}={json.dumps(value)}")
