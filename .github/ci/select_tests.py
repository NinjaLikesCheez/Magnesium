"""Select Xcode test targets for a PR, or the full CI suite without a base SHA."""

import json
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath

try:
    from impact import narrow, tagged
except ModuleNotFoundError as error:
    if error.name not in {"tree_sitter", "tree_sitter_swift"}:
        raise
    print("Swift parser not installed; using target coverage", file=sys.stderr)
    tagged = None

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
    "CommonUI": {"RadarrUI", "SonarrUI", "TorrentUI"},
    "CommonArrUI": {"RadarrUI", "SonarrUI"},
    "MagnesiumModule": {"RadarrUI", "SonarrUI", "TorrentUI", "Magnesium"},
    "RadarrAPI": {"RadarrUI"},
    "SonarrAPI": {"SonarrUI"},
    "TorrentCore": {"TorrentMapping", "TorrentPreferences", "TorrentSession"},
    "TorrentMapping": {"TorrentSession"},
    "TorrentPreferences": {"TorrentSession"},
    "TorrentSession": {"TorrentManager", "TorrentUI"},
    "TorrentManager": {"TorrentUI"},
}


ROOT = Path(__file__).resolve().parents[2]
PLAN = {
    entry["target"]["name"]
    for entry in json.loads((ROOT / "Magnesium.xctestplan").read_text())["testTargets"]
    if entry.get("enabled", True) and "selectedTests" not in entry and "skippedTests" not in entry
}

LOGO = "bundledIntegrationLogosRenderInBothAppearances()"
DIAGNOSTICS = "diagnosticsOnlyUseKnownTags()"
WIRING = {"IntegrationLifecycleTests", LOGO}
JOURNEYS = {"RadarrJourneyTests", "RadarrCalendarJourneyTests", "RadarrAdministrationJourneyTests"}
HOST_DEPENDENTS = {
    "RadarrUI": JOURNEYS,
    "SonarrUI": {"RadarrJourneyTests"},  # The journey switches from Radarr to Sonarr.
}
APP_PROJECT = (ROOT / "project.yml").read_text().splitlines()


def downstream(sources):
    edges = DEPENDENTS.copy()
    # API changes also affect the matching UI integration.
    for package, modules in PACKAGES.items():
        ui = package + "UI"
        if ui in modules and package + "API" in modules:
            edges[package + "API"] = {ui}
            for shared in ("MagnesiumModule", "CommonUI"):
                edges[shared] = edges[shared] | {ui}
    affected = set()
    pending = sources.copy()
    while pending:
        module = pending.pop()
        affected.add(module)
        pending.update(edges.get(module, set()) - affected)
    return affected


def flags(targets):
    return " ".join(f"-only-testing:{target}" for target in sorted(targets)
                    if not any(target.startswith(parent + "/") for parent in targets))


def registration_only(paths, base, head="HEAD"):
    # A new integration can add a local product and its tests without altering
    # any existing build settings or plan entries. Paths alone cannot prove it.
    if not base or not {"project.yml", "Magnesium.xctestplan"}.issubset(paths):
        return False
    candidates = [p for p in PACKAGES if f"Packages/{p}/Package.swift" in paths]
    if len(candidates) != 1:
        return False
    package = candidates[0]

    def contents(ref, path):
        return subprocess.check_output(["git", "show", f"{ref}:{path}"], text=True)

    try:
        project = contents(head, "project.yml")
        for addition in (f"  {package}UI:\n    path: Packages/{package}\n", f"      - package: {package}UI\n"):
            if project.count(addition) != 1:
                return False
            project = project.replace(addition, "")
        if project != contents(base, "project.yml"):
            return False
        plan = json.loads(contents(head, "Magnesium.xctestplan"))
        for module in PACKAGES[package]:
            name = module + "Tests"
            plan["testTargets"].remove({"target": {
                "containerPath": f"container:Packages/{package}", "identifier": name, "name": name,
            }})
        return plan == json.loads(contents(base, "Magnesium.xctestplan"))
    except (subprocess.CalledProcessError, KeyError, ValueError):
        return False


def workflow_checks(path, base):
    # Compare executable job definitions, not the selector gates themselves.
    # A missing section conservatively enables its check.
    jobs = {"lint", "sonarr-platforms", "package-tests"}
    if not base:
        return jobs
    try:
        before = subprocess.check_output(["git", "show", f"{base}:{path}"], text=True)
    except subprocess.CalledProcessError:
        return jobs
    after = (ROOT / path).read_text()

    def definition(text, section):
        indent = "  " if section == "env" else "    "
        lines = iter(text.splitlines())
        if section + ":" not in lines:
            return []
        result = []
        for line in lines:
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if not line.startswith(indent):
                break
            if not line.startswith(("    if:", "    needs:")):
                result.append(line)
        return result

    def changed(section):
        previous = definition(before, section)
        return not previous or previous != definition(after, section)

    if changed("env"):
        return jobs
    return {job for job in jobs if changed("  " + job)}


SYNTAX_LOCKS = {"config/Package.resolved", "Packages/Torrent/Package.resolved", "Packages/Sonarr/Package.resolved"}


def syntax_upgrade(paths, base):
    # Compiler-only dependency: exercise each workspace, not every runtime feature.
    if not base or not SYNTAX_LOCKS.issubset(paths or ()):
        return False
    try:
        transitions = set()
        for path in SYNTAX_LOCKS:
            old = json.loads(subprocess.check_output(["git", "show", f"{base}:{path}"], text=True))
            new = json.loads((ROOT / path).read_text())
            states = []
            for lock in (old, new):
                pin, = [p for p in lock["pins"] if p["identity"] == "swift-syntax"]
                state = pin.pop("state")
                if (pin["location"] != "https://github.com/swiftlang/swift-syntax" or
                        set(state) != {"version", "revision"} or not re.fullmatch(r"[0-9a-f]{40}", state["revision"]) or
                        not re.fullmatch(r"\d+\.\d+\.\d+", state["version"])):
                    return False
                states.append((tuple(map(int, state["version"].split("."))), state["revision"]))
            if old != new or states[0][0] >= states[1][0] or states[0][1] == states[1][1]:
                return False
            transitions.add(tuple(states))
        return len(transitions) == 1
    except (OSError, ValueError, TypeError, KeyError, subprocess.CalledProcessError):
        return False


def moved_tests(paths, base):
    # A pure relocation into a package still runs the destination test target.
    if not base:
        return set()
    moved = set()
    for path in paths or ():
        if not path.startswith("Tests/") or not path.endswith(".swift") or (ROOT / path).exists():
            continue
        for new in paths:
            parts = PurePosixPath(new).parts
            if (len(parts) != 5 or parts[0] != "Packages" or parts[2] != "Tests" or
                    parts[3] not in PLAN or parts[4] != PurePosixPath(path).name or not (ROOT / new).is_file()):
                continue
            try:
                old = subprocess.check_output(["git", "show", f"{base}:{path}"], text=True)
            except subprocess.CalledProcessError:
                continue
            if old.replace("@testable import Magnesium\n\n", "") == (ROOT / new).read_text():
                moved.add(path)
    return moved


def select(paths, base=None, head="HEAD"):
    full = paths is None
    if paths and {"project.yml", "Magnesium.xctestplan"}.intersection(paths):
        full = not registration_only(paths, base, head)
    lint = False
    checks = set()
    sources, tests, host, standalone = set(), set(), set(), set()
    precise = set()
    needs_wiring = False
    syntax_only = head == "HEAD" and syntax_upgrade(paths, base)
    moved = moved_tests(paths, base) if head == "HEAD" else set()
    if moved:
        # A relocated declaration may still be referenced by another host file.
        # Compile the original bundle as well as running the destination tests.
        host.update(WIRING)
    index = None
    if syntax_only:
        host.update(WIRING)
        standalone.update({"Torrent", "Sonarr"})
        checks.add("sonarr-platforms")
        tests.add("TorrentPreferences")
        try:
            index = tagged(ROOT) if tagged else {}
        except (OSError, ValueError):
            index = {}
        consumers = {item for item in index.get("sonarrSchedule", ()) if item.startswith("SonarrUITests/")}
        if consumers:
            precise.update(consumers)
        else:
            tests.add("SonarrUI")
    refine = (tagged is not None and base and head == "HEAD" and not full and not any(
        p.endswith(("Package.swift", ".xctestplan", "project.yml")) for p in paths or ()))
    for path in paths or ():
        if path in moved or (syntax_only and path in SYNTAX_LOCKS):
            continue
        file = PurePosixPath(path)
        if file.suffix == ".md" or file.name == ".gitignore" or path.startswith("documentation/"):
            continue
        if path in {".github/workflows/ci.yml", ".github/ci/xcode_ci.py"}:
            if path.endswith(".py"):
                checks.add("package-tests")
            else:
                checks.update(workflow_checks(path, base))
            host.update(WIRING | {DIAGNOSTICS})
            continue
        if path in {".github/ci/select_tests.py", ".github/ci/test_select_tests.py", ".github/ci/impact.py",
                    ".github/ci/test_impact.py", ".github/ci/test_xcode_ci.py", ".github/ci/requirements.txt"}:
            continue
        lint |= file.suffix == ".swift" or path in {".swift-format", ".swiftlint.yml"}
        if refine and file.suffix == ".swift":
            try:
                if index is None:
                    index = tagged(ROOT)
                selected = narrow(ROOT, path, base, index)
            except (ValueError, OSError, subprocess.CalledProcessError) as error:
                print(f"Using target coverage: {type(error).__name__}", file=sys.stderr)
                selected = None
            if selected and all(name.split("/")[0] in PLAN for name in selected):
                precise.update(selected)
                if path.startswith("Packages/Sonarr/Sources/"):
                    checks.add("sonarr-platforms")
                continue
        if path in {".swift-format", ".swiftlint.yml"}:
            continue
        if path in {"Sources/Magnesium/IntegrationCatalog.swift", "Sources/Magnesium/MagnesiumApp.swift",
                    "project.yml", "Magnesium.xctestplan"}:
            host.update(WIRING)
            if path.endswith("MagnesiumApp.swift"):
                host.add(DIAGNOSTICS)
        elif path.startswith(("Sources/", "Tests/")):
            host.add("*")
        elif path.startswith("Packages/") and len(file.parts) >= 3:
            _, package, folder, *rest = file.parts
            modules = PACKAGES.get(package, set())
            target = rest[0] if rest else ""
            if folder == "Tests" and target.endswith("Tests") and target[:-5] in modules:
                tests.add(target[:-5])
            elif modules and (folder == ".swiftpm" or file.suffix == ".xctestplan" or
                              (package == "Torrent" and target == "TorrentTestSupport")):
                tests.update(modules)
                standalone.add(package)
                if "SonarrUI" in modules and file.suffix == ".xcscheme":
                    checks.add("sonarr-platforms")
            elif folder == "Sources" and target in modules:
                sources.add(target)
                # Torrent internals have no hosted journey. Keep the UI consumer,
                # but only require the app for wiring, migration and resources.
                internal = (package == "Torrent" and file.suffix == ".swift" and file.name != "module.swift"
                            and (target in {"TorrentCore", "TorrentMapping", "TorrentManager", "TorrentSession"}
                                 or (target == "TorrentUI" and rest[1:2] == ["TorrentList"])))
                needs_wiring |= not internal
            elif modules and folder in {"Package.swift", "Package.resolved"}:
                sources.update(modules)
                needs_wiring = True
                # Exercise a package's own lockfile outside the app workspace.
                if folder == "Package.resolved":
                    standalone.add(package)
            elif (not modules and folder == "Sources" and target and
                  f"    path: Packages/{package}" in APP_PROJECT and
                  (ROOT / "Packages" / package / "Sources" / target).is_dir()):
                host.update(WIRING)  # App-linked sources without test bundles.
            else:
                full = True
        else:
            full = True

    affected = downstream(sources)
    tests.update(affected)
    if needs_wiring:
        host.update(WIRING)
    for module in affected:
        host.update(HOST_DEPENDENTS.get(module, ()))
    if full or "Magnesium" in affected or "CommonUI" in sources or "CommonArrUI" in sources:
        host.add("*")

    app = {"MagnesiumTests"} if "*" in host else {f"MagnesiumTests/{name}" for name in host}
    if "*" not in host:
        app.update(name for name in precise if name.startswith("MagnesiumTests/"))
    focused_modules = {name.split("/")[0][:-5] for name in precise}
    smoke = None
    if "package-tests" in checks and not standalone:
        # Exercise the isolated Common test path if already selected, rather than
        # provisioning a second copy of shared code in the host for this smoke.
        smoke = ("Common" if "Common" in tests and not full and not sources else
                 min(PACKAGES, key=lambda name: (len(PACKAGES[name]), name)))
        if not PACKAGES[smoke] & (focused_modules | tests):
            tests.add(min(PACKAGES[smoke]))
    packages = []
    for package, modules in PACKAGES.items():
        selected = modules if full else modules & tests
        bundles = {module + "Tests" for module in (selected | (modules & focused_modules))}
        if not bundles:
            continue
        targets = {module + "Tests" for module in selected}
        targets.update(name for name in precise if name.split("/")[0] in bundles - targets)
        # Batch registered targets into an already necessary host invocation.
        # Standalone test edits don't need to compile the entire app.
        if app and package != smoke and package not in standalone and bundles <= PLAN:
            app.update(targets)
        else:
            scheme = package if modules == {package} else f"{package}-Package"
            # Library schemes can lack a test action. Filter the package scheme instead.
            packages.append({"package": package, "scheme": scheme, "flags": flags(targets)})
    return {
        "packages": packages,
        "app": flags(app),
        "lint": full or lint or "lint" in checks,
        "platforms": full or "sonarr-platforms" in checks or "SonarrUI" in affected,
    }


def github_outputs(base):
    paths = None
    if base:
        # Compare the tested merge tree to its base. Include both sides of moves.
        diff = subprocess.check_output(["git", "diff", "--name-only", "--no-renames", "-z", base, "HEAD"])
        paths = diff.decode(errors="surrogateescape").split("\0")[:-1]
    for key, value in select(paths, base).items():
        yield f"{key}={value if isinstance(value, str) else json.dumps(value)}"


if __name__ == "__main__":
    print(*github_outputs(sys.argv[1]), sep="\n")
