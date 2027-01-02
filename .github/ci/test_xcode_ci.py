import json
import unittest
from unittest.mock import patch

import xcode_ci

from select_tests import ROOT, WIRING, select
from xcode_ci import focused_plan, simulator, verify_selection


class BuildTests(unittest.TestCase):
    def test_isolated_formatter_suite(self):
        path = "Packages/Common/Tests/CommonTests/FormattersTests.swift"
        source = (ROOT / path).read_text()
        self.assertNotIn("import Magnesium", source)
        result = select([path])
        self.assertFalse(result["app"])
        self.assertEqual(result["packages"][0]["scheme"], "Common-Package")

    def test_pure_relocation_keeps_package_coverage_but_modified_deletion_keeps_host(self):
        paths = ["Tests/FormattersTests.swift", "Packages/Common/Tests/CommonTests/FormattersTests.swift"]
        source = (ROOT / paths[1]).read_text()
        original = source.replace('@Suite("Formatters Tests")', '@testable import Magnesium\n\n@Suite("Formatters Tests")')
        self.assertIn("@testable import Magnesium", original)
        with patch("select_tests.tagged", None), patch("subprocess.check_output", return_value=original):
            result = select(paths, "base")
            self.assertIn("-only-testing:CommonTests", result["app"].split())
            self.assertIn("-only-testing:MagnesiumTests/IntegrationLifecycleTests", result["app"].split())
            self.assertNotIn("-only-testing:MagnesiumTests", result["app"].split())
        with patch("select_tests.tagged", None), patch("subprocess.check_output", return_value="removed test"):
            self.assertIn("-only-testing:MagnesiumTests", select(paths, "base")["app"].split())

    def test_build_timings_exclude_nested_compiler_tasks(self):
        log = {"subsections": [
            {"title": "Build target Example of project App", "duration": 3,
             "subsections": [{"title": "Compile private.swift", "duration": 2}]},
            {"title": "Build target Other", "duration": 5},
        ]}
        self.assertEqual(dict(xcode_ci.target_times(log)), {"Example": 3, "Other": 5})

    def test_coordinated_syntax_only_upgrade(self):
        paths = ["config/Package.resolved", "Packages/Torrent/Package.resolved", "Packages/Sonarr/Package.resolved"]
        old = {"version": "601.0.1", "revision": "a" * 40}
        new = {"version": "602.0.0", "revision": "b" * 40}

        def fixture(state):
            return json.dumps({"pins": [{"identity": "swift-syntax", "state": state,
                                         "location": "https://github.com/swiftlang/swift-syntax"}]})

        with patch("subprocess.check_output", return_value=fixture(old)), \
                patch("pathlib.Path.read_text", return_value=fixture(new)):
            result = select(paths, "base")
            packages = {row["package"]: row["flags"] for row in result["packages"]}
            self.assertEqual(set(packages), {"Sonarr", "Torrent"})
            self.assertIn("-only-testing:TorrentPreferencesTests", packages["Torrent"].split())
            self.assertIn("SonarrUITests/", packages["Sonarr"])
            self.assertTrue(result["platforms"])
            self.assertIn("MagnesiumTests/IntegrationLifecycleTests", result["app"])
            self.assertEqual(select(paths[:1], "base"), select(None))
        for invalid in [fixture(old), '{"pins": []}', fixture(new).replace('swiftlang', 'unexpected'),
                        json.dumps({**json.loads(fixture(new)), "other": 1})]:
            with patch("subprocess.check_output", return_value=fixture(old)), \
                    patch("pathlib.Path.read_text", return_value=invalid):
                self.assertEqual(select(paths, "base"), select(paths))

    def test_internal_edits_keep_transitive_tests_without_host(self):
        for path, modules in [
            ("TorrentMapping/TorrentMapper.swift", {"TorrentMapping", "TorrentSession", "TorrentManager", "TorrentUI"}),
            ("TorrentUI/TorrentList/TorrentListView.swift", {"TorrentUI"}),
        ]:
            with self.subTest(path=path):
                change = "Packages/Torrent/Sources/" + path
                result = select([change])
                self.assertFalse(result["app"])
                package, = result["packages"]
                self.assertCountEqual(package["flags"].split(), [f"-only-testing:{m}Tests" for m in modules])
                mixed = select([change, "Packages/Torrent/Sources/TorrentUI/module.swift"])
                self.assertFalse(mixed["packages"])
                for name in WIRING:
                    self.assertIn("MagnesiumTests/" + name, mixed["app"])

    def test_library_schemes_do_not_guarantee_a_test_action(self):
        for package in ("Radarr", "Sonarr"):
            result = select([f"Packages/{package}/Tests/{package}APITests/Example.swift"])
            self.assertEqual(result["packages"][0]["scheme"], package + "-Package")

    def test_plans_preserve_metadata_and_reject_missing_bundles(self):
        for path, target in [("Magnesium.xctestplan", "MagnesiumTests"),
                             ("Packages/Torrent/Torrent.xctestplan", "TorrentManagerTests")]:
            plan = json.loads((ROOT / path).read_text())
            result = focused_plan(plan, [f"-only-testing:{target}/Example/test()"])
            self.assertEqual(result["defaultOptions"], plan["defaultOptions"])
            self.assertEqual([e["target"]["name"] for e in result["testTargets"]], [target])
            for flags in ([], ["-only-testing:Missing"], ["-skip-testing:" + target]):
                with self.assertRaises(ValueError):
                    focused_plan(plan, flags)

    def test_one_latest_iphone(self):
        def device(name, udid):
            return {"name": name, "udid": udid, "isAvailable": True}
        devices = {"runtime.iOS-26-2": [device("iPhone 17", "older")],
                   "runtime.iOS-26-10": [device("iPhone 17 Pro", "other"), device("iPhone 17", "latest")]}
        self.assertEqual(simulator(devices), "latest")

    def test_activity_windows_exclude_filenames_and_single_events(self):
        spans = {}
        for name, elapsed in [("App", 1), ("Other", 3), ("App", 6)]:
            xcode_ci.record_activity(spans, f"SwiftCompile normal arm64 private.swift (in target '{name}' from project 'Demo')", elapsed)
        self.assertEqual(list(xcode_ci.activity_windows(spans)), [("App", 5)])

    def test_passing_sibling_cannot_mask_missing_or_skipped_selector(self):
        tree = {"testNodes": [{"nodeType": "Unit test bundle", "name": "ExampleTests", "children": [
            {"nodeType": "Test Case", "nodeIdentifier": "Suite/works()", "result": "Passed"},
            {"nodeType": "Test Case", "nodeIdentifier": "Suite/skipped()", "result": "Skipped"},
            {"nodeType": "Test Case", "nodeIdentifier": "free()", "result": "Passed"},
        ]}]}
        flags = ["-only-testing:ExampleTests/" + name for name in ("Suite", "Suite/works()", "free()")]
        verify_selection(tree, flags)
        for missing in ("ExampleTests/Suite/skipped()", "ExampleTests/Other", "OtherTests/Suite/works()"):
            with self.assertRaises(RuntimeError):
                verify_selection(tree, flags + ["-only-testing:" + missing])
