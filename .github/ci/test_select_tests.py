import unittest

from select_tests import PACKAGES, select


class SelectionTests(unittest.TestCase):
    def assert_targets(self, paths, *targets, app=False, build=True):
        result = select(paths)
        flags = [flag for row in result["packages"] for flag in row["flags"].split()]
        self.assertCountEqual(flags, [f"-only-testing:{target}Tests" for target in targets])
        expected = [name for name, modules in PACKAGES.items() if modules.intersection(targets)]
        self.assertCountEqual([row["package"] for row in result["packages"]], expected)
        self.assertEqual((result["app"], result["build"]), (app, build))

    def test_main_manual_and_ci_changes(self):
        for paths in (None, [".github/workflows/ci.yml"], [".github/ci/select_tests.py"]):
            result = select(paths)
            schemes = {row["package"]: row["scheme"] for row in result["packages"]}
            self.assertEqual(schemes["Common"], "Common-Package")
            self.assertEqual(schemes["MagnesiumModule"], "MagnesiumModule")
            self.assertEqual(schemes["Radarr"], "Radarr-Package")
            self.assertEqual(schemes["Sonarr"], "Sonarr-Package")
            self.assertEqual(schemes["Torrent"], "Torrent-Package")
            self.assertTrue(all(row["flags"] == "" for row in result["packages"]))
            self.assertTrue(result["app"] and result["build"])

    def test_app_only(self):
        for path in ("Sources/Magnesium/AppView.swift", "project.yml", "config/Package.resolved"):
            self.assert_targets([path], app=True)
        for path in ("Tests/FormattersTests.swift", "Magnesium.xctestplan"):
            self.assert_targets([path], app=True, build=False)

    def test_no_tests(self):
        self.assert_targets(["Tests/README.md", ".swiftlint.yml"], build=False)
        self.assert_targets([], build=False)

    def test_ui_only(self):
        self.assert_targets(["Packages/Torrent/Sources/TorrentUI/Settings.swift"], "TorrentUI")

    def test_radarr_sources(self):
        self.assert_targets(["Packages/Radarr/Sources/RadarrAPI/RadarrClient.swift"], "RadarrAPI", "RadarrUI")
        self.assert_targets(["Packages/Radarr/Sources/RadarrUI/Module.swift"], "RadarrUI", app=True)
        self.assert_targets(["Packages/Radarr/Sources/RadarrUI/RadarrTabs.swift"], "RadarrUI")

    def test_sonarr_sources(self):
        self.assert_targets(["Packages/Sonarr/Sources/SonarrAPI/Client.swift"], "SonarrAPI", "SonarrUI")
        self.assert_targets(["Packages/Sonarr/Sources/SonarrUI/Schedule.swift"], "SonarrUI")

    def test_test_edits_do_not_propagate(self):
        self.assert_targets([
            "Packages/Torrent/Tests/TorrentMappingTests/Example.swift",
            "Packages/Common/Tests/CommonTests/Example.swift",
        ], "TorrentMapping", "Common", build=False)

    def test_test_support_and_package_plan(self):
        for path in ("Sources/TorrentTestSupport/Mock.swift", "Torrent.xctestplan"):
            self.assert_targets(["Packages/Torrent/" + path], *PACKAGES["Torrent"], build=False)

    def test_shared_sources(self):
        self.assert_targets(["Packages/Common/Sources/CommonUI/Panel.swift"],
                            "CommonUI", "RadarrUI", "SonarrUI", "TorrentUI")
        self.assert_targets(["Packages/MagnesiumModule/Package.swift"],
                            "MagnesiumModule", "RadarrUI", "SonarrUI", "TorrentUI", app=True)
        self.assert_targets(["Packages/Common/Sources/Common/Formatters.swift"],
                            "Common", "CommonUI", "RadarrUI", "SonarrUI", *PACKAGES["Torrent"], app=True)

    def test_multiple_changes_and_overlapping_consumers(self):
        self.assert_targets([
            "Packages/Torrent/Sources/TorrentSession/Client.swift",
            "Packages/Torrent/Sources/TorrentManager/Manager.swift",
            "Tests/MagnesiumTests.swift",
        ], "TorrentSession", "TorrentManager", "TorrentUI", app=True)

    def test_package_graph_changes(self):
        self.assert_targets(["Packages/Torrent/Package.swift"], *PACKAGES["Torrent"], app=True)
        self.assert_targets(["Packages/Torrent/Package.resolved"], *PACKAGES["Torrent"])

    def test_integration_logos(self):
        self.assert_targets(["Packages/Sonarr/Sources/SonarrUI/Module.swift"], "SonarrUI", app=True)
        self.assert_targets(["Packages/Torrent/Sources/TorrentUI/Resources/Assets.xcassets/Contents.json"],
                            "TorrentUI", app=True)
