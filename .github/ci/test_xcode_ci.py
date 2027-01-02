import json
import unittest
from unittest.mock import patch

import xcode_ci

from select_tests import ROOT, WIRING, select
from xcode_ci import focused_plan, simulator, timings, verify_selection


class BuildTests(unittest.TestCase):
    def test_isolated_formatter_suite(self):
        path = "Packages/Common/Tests/CommonTests/FormattersTests.swift"
        source = (ROOT / path).read_text()
        self.assertNotIn("import Magnesium", source)
        result = select([path])
        self.assertFalse(result["app"])
        self.assertEqual(result["packages"][0]["scheme"], "Common")

    def test_pure_relocation_keeps_package_coverage_but_modified_deletion_keeps_host(self):
        paths = ["Tests/FormattersTests.swift", "Packages/Common/Tests/CommonTests/FormattersTests.swift"]
        source = (ROOT / paths[1]).read_text()
        with patch("select_tests.tagged", None), patch("subprocess.check_output", return_value=source):
            self.assertEqual(select(paths, "base"), select([paths[1]]))
        with patch("select_tests.tagged", None), patch("subprocess.check_output", return_value="removed test"):
            self.assertIn("-only-testing:MagnesiumTests", select(paths, "base")["app"].split())

    def test_build_timings_exclude_nested_compiler_tasks(self):
        log = {"subsections": [
            {"title": "Build target Example of project App", "duration": 3,
             "subsections": [{"title": "Compile private.swift", "duration": 2}]},
            {"title": "Build target Other", "duration": 5},
        ]}
        self.assertEqual(dict(xcode_ci.target_times(log)), {"Example": 3, "Other": 5})

    def test_only_exact_syntax_transition_is_focused(self):
        paths = ["config/Package.resolved", "Packages/Torrent/Package.resolved", "Packages/Sonarr/Package.resolved"]
        old = {"version": "601.0.1", "revision": "f99ae8aa18f0cf0d53481901f88a0991dc3bd4a2"}
        new = {"version": "602.0.0", "revision": "4799286537280063c85a32f09884cfbca301b1a1"}

        def fixture(state):
            return json.dumps({"pins": [{"identity": "swift-syntax", "state": state}]})

        with patch("subprocess.check_output", return_value=fixture(old)), \
                patch("pathlib.Path.read_text", return_value=fixture(new)):
            result = select(paths, "base")
            self.assertIn("TorrentPreferencesTests/", result["app"])
            self.assertFalse(result["platforms"] or result["packages"])
            self.assertEqual(select(paths[:1], "base"), select(None))
        with patch("subprocess.check_output", return_value='{"pins": []}'):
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

    def test_single_product_scheme(self):
        result = select(["Packages/Radarr/Tests/RadarrAPITests/Example.swift"])
        self.assertEqual(result["packages"][0]["scheme"], "RadarrAPI")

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

    def test_only_aggregate_action_timings(self):
        log = {"title": "Install app private", "duration": 2.5, "subsections": [
            {"title": "Launch app private", "duration": 5}, {"title": "unrelated", "duration": 8}]}
        self.assertEqual(list(timings(log)), [("install", 2.5), ("launch", 5)])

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
