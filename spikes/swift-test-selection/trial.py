"""Compare selector reports to deliberately failing, individually filtered Swift tests."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

PACKAGE = Path(__file__).resolve().parents[2] / 'Packages/MagnesiumModule'
TESTS = 'Tests/MagnesiumModuleTests/MagnesiumModuleTests.swift'
STORE = 'Sources/MagnesiumModule/IntegrationStore.swift'
CASES = [
    ('assertion', TESTS, 'store.add("unsupported") == nil', 'store.add("unsupported") != nil',
     'installationAndRemovalSurviveRelaunch'),
    ('transitive', STORE, 'return !trimmed.isEmpty && installed.contains',
     'return trimmed.isEmpty && installed.contains', 'duplicateLabelsAndInvalidEditsCannotMakeInstancesAmbiguous'),
]


def measure(tool, case):
    label, path, old, new, expected = case
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp) / 'MagnesiumModule'
        shutil.copytree(PACKAGE, root, ignore=shutil.ignore_patterns('.build', '.swiftpm', '.git'))
        for args in (['init', '-q'], ['add', '.'], ['-c', 'user.name=Trial', '-c', 'user.email=trial@example.invalid',
                                               'commit', '-qm', 'Unmodified package']):
            subprocess.run(['git', *args], cwd=root, check=True)
        file = root / path
        source = file.read_text()
        if source.count(old) != 1:
            raise ValueError(f'{label}: mutation no longer unique')
        focused = ['swift', 'test', '--build-system', 'native', '--filter', expected]
        if tool != '--prepare-only':
            start = time.monotonic()
            baseline = subprocess.run(focused, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                      text=True, timeout=180)
            print(f'{label}: direct focused baseline {time.monotonic() - start:.2f}s', baseline.stdout[-900:])
            if baseline.returncode or 'Test run with 1 test ' not in baseline.stdout:
                raise RuntimeError('Expected exactly one passing control test')
        file.write_text(source.replace(old, new))
        print(label, subprocess.check_output(['git', 'diff', '--stat'], cwd=root, text=True).strip())
        if tool == '--prepare-only':
            print('fixture prepared; no analysis or test execution')
            return True
        report = Path(temp) / 'report.json'
        start = time.monotonic()
        subprocess.run([tool, 'select', '--package-path', str(root), '--base', 'HEAD', '--format', 'json',
                        '--output', str(report)], cwd=root, check=True, timeout=360)
        elapsed = time.monotonic() - start
        data = json.loads(report.read_text())
        selected = data['selectedTests']
        hit = any(expected in name for name in selected)
        print(json.dumps(dict(case=label, seconds=round(elapsed, 2), inventory=data['totalTests'],
                              selected=selected, hit=hit, fallback=data['fullRunReasons'][:3])))
        # Never pass the tool's output to a shell or execute a broad fallback.
        test = subprocess.run(focused, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=180)
        print(test.stdout[-1300:])
        confirmed = (test.returncode == 1 and f'Test {expected}() recorded an issue' in test.stdout
                     and 'Test run with 1 test ' in test.stdout)
        print(f'{label}: expected failure reproduced={confirmed}')
        return confirmed and hit and data['totalTests'] == 7


if __name__ == '__main__':
    outcomes = [measure(sys.argv[1], case) for case in CASES]
    sys.exit(0 if all(outcomes) else 1)
