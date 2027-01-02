import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import impact
import select_tests as ci

STORE = "Packages/MagnesiumModule/Sources/MagnesiumModule/IntegrationStore.swift"
TEST = "Packages/MagnesiumModule/Tests/MagnesiumModuleTests/MagnesiumModuleTests.swift"
PREFIX = "MagnesiumModuleTests/MagnesiumModuleTests/"
ASSERTION = 'store.add("unsupported") == nil'
VALIDATION = "return !trimmed.isEmpty && installed.contains"

# Keep both sides of each mutation independent of the PR's implementation.
FIXTURES = {
    TEST: '''@Suite struct MagnesiumModuleTests {
        @Test func installationAndRemovalSurviveRelaunch() throws { #expect(store.add("unsupported") == nil) }
        @Test func unrelated() {}
    }''',
    STORE: '''class IntegrationStore {
        private func save() {}
        public func canRename() -> Bool { return !trimmed.isEmpty && installed.contains(id) }
    }''',
    impact.MANAGER: '''class TorrentManager {
        func verify() async throws { try await client.verify(torrents) }
        func updateTrackers() async throws { try await client.updateTrackers(torrents) }
    }''',
}


class ImpactTests(unittest.TestCase):
    def replay(self, path, old, new):
        source = FIXTURES[path]
        self.assertEqual(source.count(old), 1)
        changed = source.replace(old, new)
        with patch("subprocess.check_output", return_value=source.encode()), patch.object(
            type(ci.ROOT), "read_bytes", autospec=True, side_effect=self.reader(path, changed)
        ):
            return ci.select([path], "HEAD")

    def reader(self, path, changed):
        original = type(ci.ROOT).read_bytes
        return lambda file: changed.encode() if file == ci.ROOT / path else original(file)

    def test_multiple_tags_and_parameterized_sibling(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            tests = root / "Tests"
            tests.mkdir()
            file = tests / "Actions.swift"
            source = '''@Test(.tags(.torrentVerify)) func first() {}
            @Test(.tags(.torrentVerify, .torrentTrackers)) func second() {}'''
            file.write_text(source)
            index = impact.tagged(root)
            self.assertEqual(index["torrentVerify"], {"MagnesiumTests/first()", "MagnesiumTests/second()"})
            self.assertEqual(index["torrentTrackers"], {"MagnesiumTests/second()"})
            file.write_text(source + '\n@Test(.tags(.torrentVerify), arguments: [1]) func third(_ x: Int) {}')
            index = impact.tagged(root)
            self.assertFalse(index["torrentVerify"])
            self.assertTrue(index["torrentTrackers"])

    def test_trial_assertion(self):
        result = self.replay(TEST, ASSERTION, ASSERTION.replace("==", "!="))
        self.assertEqual(result["app"], "")
        self.assertEqual(result["packages"][0]["flags"],
                         "-only-testing:" + PREFIX + "installationAndRemovalSurviveRelaunch()")

    def test_trial_rename(self):
        result = self.replay(STORE, VALIDATION, VALIDATION.replace("!", ""))
        self.assertFalse(result["platforms"] or result["packages"])
        cases = impact.tagged(ci.ROOT)["integrationRename"]
        self.assertTrue(impact.REQUIRED["integrationRename"] <= {case.split("/")[0] for case in cases})
        self.assertGreaterEqual(sum(case.startswith("MagnesiumTests/") for case in cases), 2)
        self.assertCountEqual(result["app"].split(), ["-only-testing:" + name for name in cases])

    def test_backup_download_validation_includes_administration(self):
        result = ci.select(["Packages/Radarr/Sources/RadarrAPI/ServerBackup.swift"], "HEAD")
        self.assertIn("-only-testing:RadarrAPITests/AdministrationTests", result["packages"][0]["flags"].split())

    def test_feature_boundaries(self):
        index = impact.tagged(ci.ROOT)
        for stem, category in impact.FILES.items():
            module = stem.split("/")[0]
            package = module.removesuffix("UI").removesuffix("API")
            path = f"Packages/{package}/Sources/{stem}.swift"
            with self.subTest(path=path):
                with patch.object(Path, "is_file", return_value=True), patch.object(ci, "tagged", return_value=index), \
                        patch.object(Path, "read_bytes", return_value=b"struct Example {}"), \
                        patch("subprocess.check_output", return_value=b"struct Example { }"):
                    result = ci.select([path], "HEAD")
                expected = {entry for entry in index[category] if not (
                    module.endswith("UI") and entry.startswith(package + "APITests/"))}
                actual = [result["app"]] + [row["flags"] for row in result["packages"]]
                self.assertCountEqual(" ".join(actual).split(), ["-only-testing:" + e for e in expected])
                self.assertEqual(result["platforms"], package == "Sonarr")

    def test_torrent_actions_are_independent(self):
        for action in ("verify", "updateTrackers"):
            with self.subTest(action=action):
                result = self.replay(impact.MANAGER, f"client.{action}(torrents)", f"client.{action}([])")
                flags = result["packages"][0]["flags"].split()
                self.assertEqual(len(flags), 2)
                self.assertTrue(all(f"/TorrentManagerTests/{action}" in flag for flag in flags))

    def test_missing_category_falls_back(self):
        with patch.object(ci, "tagged", return_value=impact.defaultdict(set)):
            self.assertEqual(self.replay(STORE, VALIDATION, "return installed.contains"), ci.select([STORE]))

    def test_shared_method_and_signature_use_original_plan(self):
        for path, old in [(STORE, "private func save()"), (STORE, "public func canRename"),
                          (TEST, "func installationAndRemovalSurviveRelaunch")]:
            with self.subTest(old=old):
                self.assertEqual(self.replay(path, old, old + "Changed"), ci.select([path]))

    def test_broad_selection_wins(self):
        paths = ["Packages/Radarr/Sources/RadarrAPI/ReleaseCalendar.swift", "config/Package.resolved"]
        self.assertEqual(ci.select(paths, "HEAD"), ci.select(None))
