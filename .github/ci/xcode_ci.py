"""Run on disposable iPhone CI runners only. Never publish raw simulator or result logs."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import unquote, urlsplit


def focused_plan(plan, flags):
    wanted = set()
    for flag in flags:
        match = re.fullmatch(r"-only-testing:(\w+)(?:/[^\s]+)?", flag)
        if not match:
            raise ValueError("Invalid test selector")
        wanted.add(match[1])
    targets = [row for row in plan["testTargets"] if row["target"]["name"] in wanted and row.get("enabled", True)]
    if not wanted or {row["target"]["name"] for row in targets} != wanted:
        raise ValueError("Selected bundles missing from test plan")
    return {**plan, "testTargets": targets}


def simulator(devices):
    candidates = []
    for runtime, rows in devices.items():
        if ".iOS-" in runtime:
            version = tuple(map(int, runtime.split(".iOS-")[1].split("-")))
            for device in rows:
                if device["name"] == "iPhone 17" and device["isAvailable"]:
                    candidates.append((version, device["udid"]))
    if not candidates:
        raise RuntimeError("No available iPhone 17")
    return max(candidates)[1]


def timings(node):
    if isinstance(node, dict):
        title = str(node.get("title", "")).lower()
        duration = node.get("duration")
        if isinstance(duration, (int, float)):
            for phase in ("boot", "install", "launch", "attach", "test runner"):
                if phase in title:
                    yield phase, duration
                    break
        for child in node.values():
            yield from timings(child)
    elif isinstance(node, list):
        for child in node:
            yield from timings(child)


def verify_selection(tree, flags):
    requested = {flag.removeprefix("-only-testing:") for flag in flags}
    bundles = {item.split("/")[0] for item in requested}
    seen = set()

    def visit(node, bundle=None):
        if "bundle" in node.get("nodeType", "").lower():
            bundle = node.get("name", "").removesuffix(".xctest")
        if node.get("result") == "Passed" and node.get("nodeType", "").lower() == "test case":
            # Swift Testing display names need not match source identifiers.
            parts = unquote(urlsplit(node.get("nodeIdentifierURL", "")).path).strip("/").split("/")
            if bundle in bundles:
                identifier = node.get("nodeIdentifier", "").removeprefix(bundle + "/")
                if identifier:
                    seen.add(bundle + "/" + identifier)
            for i, part in enumerate(parts):
                if part in bundles and (not bundle or bundle == part):
                    seen.add("/".join(parts[i:]))
                    break
        for child in node.get("children", []):
            visit(child, bundle)

    for node in tree["testNodes"]:
        visit(node)
    missing = {item for item in requested if not any(case == item or case.startswith(item + "/") for case in seen)}
    if missing:
        raise RuntimeError(f"Selectors without passing cases: {sorted(missing)}")
    print(f"Verified {len(requested)} selectors against passing cases")


def target_times(node):
    # Xcode activity sections overlap; report inclusive elapsed times, never their sum.
    if isinstance(node, dict):
        match = re.match(r"Build target ['\"]?([\w.-]+)", str(node.get("title", "")), re.I)
        duration = node.get("duration")
        if match and isinstance(duration, (int, float)):
            yield match[1], round(duration, 2)
            return
        for child in node.values():
            yield from target_times(child)
    elif isinstance(node, list):
        for child in node:
            yield from target_times(child)


def build_profile(command, result):
    log = subprocess.run(command + ["log", "--type", "build", "--path", result], capture_output=True)
    try:
        targets = sorted(target_times(json.loads(log.stdout)), key=lambda row: -row[1])
    except ValueError:
        targets = []
    if not targets:
        print("::warning::No build target sections available from xcresult")
        return
    print("Target elapsed seconds (overlapping):", targets)
    if os.getenv("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
            print("### Slowest targets (overlapping)\n\nTarget | Seconds\n---|---:", file=out)
            for name, duration in targets[:20]:
                print(f"{name} | {duration}", file=out)


def diagnose(result, flags, status):
    command = ["xcrun", "xcresulttool", "get"]
    build_profile(command, result)
    log = subprocess.run(command + ["log", "--type", "action", "--path", result], capture_output=True)
    if log.returncode:
        print(f"::warning::Action log extraction failed (exit {log.returncode})")
    else:
        try:
            phases = list(timings(json.loads(log.stdout)))
            print("Longest recorded action phases (seconds):", sorted(phases, key=lambda x: -x[1])[:12])
        except ValueError:
            print("::warning::Action log was not JSON")
    if status:
        raise SystemExit(status)
    summary = json.loads(subprocess.check_output(command + ["test-results", "summary", "--path", result]))
    if not summary.get("passedTests"):
        raise RuntimeError("No passing tests in selected build")
    print("Passed tests:", summary["passedTests"])
    verify_selection(json.loads(subprocess.check_output(command + ["test-results", "tests", "--path", result])), flags)


def run(device, flags, result, pool):
    start = time.monotonic()
    command = ["xcodebuild", "test", *sys.argv[1:], *flags,
               "-destination", f"platform=iOS Simulator,id={device}", "-parallel-testing-enabled", "NO",
               "-resultBundlePath", result, "-showBuildTimingSummary", "-enableCodeCoverage", "NO",
               "COMPILER_INDEX_STORE_ENABLE=NO", "COMPILATION_CACHE_ENABLE_CACHING=YES",
               "COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES", "CODE_SIGNING_ALLOWED=NO",
               "CODE_SIGNING_REQUIRED=NO"]
    compiles = syntax = 0
    boot = None
    summary = None
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace") as proc:
        for line in proc.stdout:
            print(line, end="")
            # Let Xcode initialize first. Do not contend for CPU during its cold start.
            if boot is None and line.startswith(("Resolve Package Graph", "ComputeTargetDependencyGraph")):
                print(f"Starting simulator after {time.monotonic() - start:.1f}s", flush=True)
                boot = pool.submit(wait_for_boot, device)
            if "cacheable tasks" in line:
                summary = re.search(r"(\d+) hits / (\d+) cacheable tasks", line)
            if line.startswith("SwiftCompile normal "):
                compiles += 1
                syntax += "from project 'swift-syntax'" in line
            if any(marker in line for marker in ("Test run started.", "Test run with ", "Target dependency graph",
                                                  "IDETestOperationsObserverDebug", "Build Timing Summary")):
                print(f"CI elapsed: {time.monotonic() - start:.1f}s", flush=True)
        status = proc.wait()
    print(f"SwiftCompile lines={compiles}; SwiftSyntax source compile lines={syntax}")
    if summary:
        print(f"Xcode cacheable tasks: {summary[1]} hits out of {summary[2]}")
    if boot is not None:
        boot.result()
    diagnose(result, flags, status)


def wait_for_boot(device):
    start = time.monotonic()
    try:
        subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], stdout=subprocess.DEVNULL,
                       timeout=240, check=True)
    except (subprocess.SubprocessError, OSError):
        print("::warning::Simulator preboot unavailable; Xcode controls destination readiness")
        return
    print(f"Simulator ready after {time.monotonic() - start:.1f}s", flush=True)


def main():
    flags = os.environ["TEST_FLAGS"].split()
    if not flags:
        raise ValueError("Refusing unfiltered test run")
    plan = Path("Magnesium.xctestplan" if "-project" in sys.argv else "Torrent.xctestplan")
    original = plan.read_bytes() if plan.exists() else None
    simctl = ["xcrun", "simctl"]
    device = simulator(json.loads(subprocess.check_output(simctl + ["list", "devices", "available", "-j"]))["devices"])
    result = str(Path(os.environ["RUNNER_TEMP"]) / "Focused.xcresult")
    try:
        if original is not None:
            data = json.loads(original)
            small = focused_plan(data, flags)
            print(f'Build plan: {len(small["testTargets"])}/{len(data["testTargets"])} bundles')
            if small != data:
                plan.write_text(json.dumps(small))
        with ThreadPoolExecutor(max_workers=1) as pool:
            run(device, flags, result, pool)
    finally:
        if original is not None and plan.read_bytes() != original:
            plan.write_bytes(original)
        subprocess.run(simctl + ["shutdown", device], check=False)


if __name__ == "__main__":
    main()
