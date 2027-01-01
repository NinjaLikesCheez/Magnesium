import json
import unittest

from select_tests import ROOT, WIRING, select
from xcode_ci import focused_plan, simulator, timings


class BuildTests(unittest.TestCase):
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
