import json
import subprocess
import sys
import unittest
from unittest.mock import patch

from select_tests import JOURNEYS, PACKAGES, PLAN, ROOT, WIRING, downstream, github_outputs, select


# git diff --name-only --no-renames main...1d3c5ff8 (PR #352, run 53114161626).
PR_352 = """\
Magnesium.xctestplan
Packages/Tautulli/Package.swift
Packages/Tautulli/README.md
Packages/Tautulli/Sources/TautulliAPI/Activity.swift
Packages/Tautulli/Sources/TautulliAPI/Client.swift
Packages/Tautulli/Sources/TautulliAPI/History.swift
Packages/Tautulli/Sources/TautulliAPI/StreamData.swift
Packages/Tautulli/Sources/TautulliAPI/StreamFields.swift
Packages/Tautulli/Sources/TautulliUI/ActivityFeed.swift
Packages/Tautulli/Sources/TautulliUI/ActivityView.swift
Packages/Tautulli/Sources/TautulliUI/ConnectionForm.swift
Packages/Tautulli/Sources/TautulliUI/HistoryFilters.swift
Packages/Tautulli/Sources/TautulliUI/HistoryView.swift
Packages/Tautulli/Sources/TautulliUI/Module.swift
Packages/Tautulli/Sources/TautulliUI/PlayDetail.swift
Packages/Tautulli/Sources/TautulliUI/Problem.swift
Packages/Tautulli/Sources/TautulliUI/ServerSession.swift
Packages/Tautulli/Sources/TautulliUI/StreamDetail.swift
Packages/Tautulli/Tests/TautulliAPITests/ActivityTests.swift
Packages/Tautulli/Tests/TautulliAPITests/ClientTests.swift
Packages/Tautulli/Tests/TautulliAPITests/HistoryTests.swift
Packages/Tautulli/Tests/TautulliUITests/PlaybackTests.swift
Packages/Tautulli/Tests/TautulliUITests/SessionTests.swift
Sources/Magnesium/IntegrationCatalog.swift
Sources/Magnesium/MagnesiumApp.swift
project.yml
""".splitlines()


class SelectionTests(unittest.TestCase):
    def test_historical_registration_when_available(self):
        # Shallow CI clones use the offline replay below; never fetch PR refs.
        head = "1d3c5ff83d2a3fce7598938e6dd0aaccb5da2d2e"
        base = "272dcbecf6bb662d7311c41a4a41e85fcb479d68"
        merge = subprocess.run(["git", "merge-base", base, head], capture_output=True, text=True)
        if merge.returncode:
            self.skipTest("Historical PR objects unavailable")
        base = merge.stdout.strip()
        paths = subprocess.check_output(["git", "diff", "--name-only", "--no-renames", base, head], text=True)
        self.assertEqual(paths.splitlines(), PR_352)
        plan = json.loads(subprocess.check_output(["git", "show", f"{head}:Magnesium.xctestplan"]))
        targets = {entry["target"]["name"] for entry in plan["testTargets"]}
        modules = {name[:-5] for name in targets if name.startswith("Tautulli")}
        with patch.dict(PACKAGES, Tautulli=modules), patch("select_tests.PLAN", targets):
            result = select(PR_352, base, head)
        self.assertFalse(result["platforms"] or result["packages"])
        self.assertTrue(result["lint"])
        self.assertNotRegex(result["app"], "Radarr|Sonarr|MagnesiumTests( |$)")
        self.assertIn("-only-testing:TautulliUITests", result["app"])
        self.assertIn("-only-testing:TautulliAPITests", result["app"])

    def test_tautulli_registration(self):
        # The PR adds this package and registers both targets in the app plan.
        modules = {"TautulliAPI", "TautulliUI"}
        targets = {m + "Tests" for m in modules}
        project = "  TautulliUI:\n    path: Packages/Tautulli\n      - package: TautulliUI\n"
        plan = json.dumps({"testTargets": [{"target": {
            "containerPath": "container:Packages/Tautulli", "identifier": name, "name": name,
        }} for name in sorted(targets)]})
        base_plan = '{"testTargets": []}'
        with patch.dict(PACKAGES, Tautulli=modules), patch("select_tests.PLAN", PLAN | targets):
            with patch("subprocess.check_output", side_effect=[project, "", plan, base_plan]):
                result = select(PR_352, "base")
            with patch("subprocess.check_output", side_effect=[project + "settings: {}\n", ""]):
                self.assertEqual(select(PR_352, "base"), select(None))
            with patch("subprocess.check_output", side_effect=[project, "", plan, '{"testTargets": [], "version": 1}']):
                self.assertEqual(select(PR_352, "base"), select(None))
        self.assertFalse(result["platforms"])
        self.assertTrue(result["lint"])
        self.assertEqual(result["packages"], [])
        self.assertCountEqual(result["app"].split(), [
            "-only-testing:TautulliAPITests", "-only-testing:TautulliUITests",
            "-only-testing:MagnesiumTests/IntegrationLifecycleTests",
            "-only-testing:MagnesiumTests/bundledIntegrationLogosRenderInBothAppearances()",
            "-only-testing:MagnesiumTests/diagnosticsOnlyUseKnownTags()",
        ])

    def assert_targets(self, paths, *targets, host=(), platforms=False, standalone=()):
        result = select(paths)
        self.assertEqual(result["platforms"], platforms)
        expected = [f"-only-testing:{module}Tests" for module in targets]
        expected.extend("-only-testing:MagnesiumTests" + ("/" + name if name else "") for name in host)
        actual = result["app"].split()
        for row in result["packages"]:
            actual.extend(row["flags"].split())
        self.assertCountEqual(actual, expected)  # No duplicate targets across runners.
        self.assertCountEqual([row["package"] for row in result["packages"]], standalone)

    def test_manual_unknown_and_shared_graph_fallback(self):
        for paths in (None, ["Packages/New/Sources/New/X.swift"], ["unknown.bin"],
                      ["Packages/Common/Sources/New/X.swift"], ["Packages/Torrent/Tests/NewTests/X.swift"]):
            self.assert_targets(paths, *set.union(*PACKAGES.values()), host=[""], platforms=True)

    def test_selector_and_documentation_do_not_start_apple_jobs(self):
        for paths in ([], ["Tests/README.md"], [".github/ci/select_tests.py"]):
            self.assert_targets(paths)
            self.assertFalse(select(paths)["lint"])
        self.assert_targets([".swiftlint.yml"])
        self.assertTrue(select([".swiftlint.yml"])["lint"])

    def test_host_files(self):
        for path in ("Sources/Magnesium/AppView.swift", "Tests/Future.swift",
                     "Tests/MagnesiumTests.swift", "Tests/IntegrationLogoTests.swift"):
            self.assert_targets([path], host=[""])
        for suite in ("FormattersTests", "IntegrationLifecycleTests", "RadarrCalendarJourneyTests"):
            self.assert_targets([f"Tests/{suite}.swift"], host=[""])
        self.assert_targets(["Tests/RadarrJourneyTransport.swift"], host=[""])
        self.assert_targets(["Sources/Magnesium/IntegrationCatalog.swift"], host=WIRING)
        self.assert_targets(["Packages/Lidarr/Sources/LidarrUI/Module.swift"], host=WIRING)

    def test_shared_configuration(self):
        for path in ("project.yml", "Magnesium.xctestplan", "config/Package.resolved", "config/Debug.xcconfig"):
            with self.subTest(path=path):
                self.assertEqual(select([path]), select(None))

    def test_ui_only(self):
        self.assert_targets(["Packages/Torrent/Sources/TorrentUI/Settings.swift"], "TorrentUI", host=WIRING)
        self.assert_targets(["Packages/Torrent/Sources/TorrentUI/Resources/Assets.xcassets/Contents.json"],
                            "TorrentUI", host=WIRING)

    def test_radarr_sources(self):
        self.assert_targets(["Packages/Radarr/Sources/RadarrAPI/RadarrClient.swift"],
                            "RadarrAPI", "RadarrUI", host=WIRING | JOURNEYS)
        self.assert_targets(["Packages/Radarr/Sources/RadarrUI/Module.swift"], "RadarrUI", host=WIRING | JOURNEYS)

    def test_sonarr_sources(self):
        host = WIRING | {"RadarrJourneyTests"}
        self.assert_targets(["Packages/Sonarr/Sources/SonarrAPI/Client.swift"],
                            "SonarrAPI", "SonarrUI", host=host, platforms=True)
        self.assert_targets(["Packages/Sonarr/Sources/SonarrUI/Schedule.swift"], "SonarrUI", host=host, platforms=True)

    def test_test_edits_do_not_propagate(self):
        self.assert_targets([
            "Packages/Torrent/Tests/TorrentMappingTests/Example.swift",
            "Packages/Common/Tests/CommonTests/Example.swift",
            "Packages/Sonarr/Tests/SonarrUITests/Example.swift",
        ], "TorrentMapping", "Common", "SonarrUI", standalone=["Torrent", "Common", "Sonarr"])

    def test_test_support_and_package_plan(self):
        for path in ("Sources/TorrentTestSupport/Mock.swift", "Torrent.xctestplan"):
            self.assert_targets(["Packages/Torrent/" + path], *PACKAGES["Torrent"], standalone=["Torrent"])

    def test_shared_sources(self):
        additional_ui = {p + "UI" for p, modules in PACKAGES.items()
                         if {p + "API", p + "UI"} <= modules and p not in {"Sonarr", "Radarr"}}
        for module in ("CommonUI", "MagnesiumModule"):
            package = "Common" if module == "CommonUI" else module
            self.assert_targets([f"Packages/{package}/Sources/{module}/View.swift"],
                                module, "RadarrUI", "SonarrUI", "TorrentUI", *additional_ui, host=[""], platforms=True)
        self.assert_targets(["Packages/Common/Sources/CommonArrUI/Panel.swift"],
                            "CommonArrUI", "RadarrUI", "SonarrUI", host=[""], platforms=True)
        self.assert_targets(["Packages/Common/Sources/Common/Formatters.swift"],
                            "Common", "CommonUI", "RadarrUI", "SonarrUI", *PACKAGES["Torrent"], *additional_ui,
                            host=[""], platforms=True)

    def test_multiple_changes_and_overlapping_consumers(self):
        self.assert_targets([
            "Packages/Torrent/Sources/TorrentSession/Client.swift",
            "Packages/Torrent/Sources/TorrentManager/Manager.swift",
            "Tests/MagnesiumTests.swift",
        ], "TorrentSession", "TorrentManager", "TorrentUI", host=[""])

    def test_package_graph_changes(self):
        self.assert_targets(["Packages/Torrent/Package.swift"], *PACKAGES["Torrent"], host=WIRING)
        self.assert_targets(["Packages/Torrent/Package.resolved"], *PACKAGES["Torrent"],
                            host=WIRING, standalone=["Torrent"])

    def test_new_integration_not_yet_registered_in_plan(self):
        with patch.dict(PACKAGES, Tautulli={"TautulliAPI", "TautulliUI"}), patch("select_tests.PLAN", set()):
            self.assert_targets(["Packages/Tautulli/Sources/TautulliAPI/Client.swift"],
                                "TautulliAPI", "TautulliUI", host=WIRING, standalone=["Tautulli"])
            self.assertIn("TautulliUI", downstream({"Common"}))

    def test_standalone_schemes(self):
        with patch("select_tests.PLAN", set()):
            schemes = {row["package"]: row["scheme"] for row in select(None)["packages"]}
        for package in ("Common", "Radarr", "Sonarr", "Torrent"):
            self.assertEqual(schemes[package], package + "-Package")
        self.assertEqual(schemes["MagnesiumModule"], "MagnesiumModule")

    def test_empty_app_output_is_empty_not_json_quotes(self):
        output = subprocess.check_output([sys.executable, "-B", str(ROOT / ".github/ci/select_tests.py"), "HEAD"],
                                         cwd=ROOT, text=True)
        self.assertIn("app=", output.splitlines())

    def test_sonarr_scheme_exercises_platforms(self):
        self.assert_targets(["Packages/Sonarr/.swiftpm/xcode/xcshareddata/xcschemes/SonarrUI.xcscheme"],
                            "SonarrAPI", "SonarrUI", standalone=["Sonarr"], platforms=True)

    def test_workflow_gates(self):
        # Use Ruby's standard YAML parser so job-level conditions cannot be
        # satisfied by commented-out lines or a condition on an unrelated step.
        jobs = json.loads(subprocess.check_output([
            "ruby", "-ryaml", "-rjson", "-e", 'puts JSON.generate(YAML.safe_load(STDIN.read).fetch("jobs"))',
        ], input=(ROOT / ".github/workflows/ci.yml").read_bytes()))
        for job, output, condition in (
            ("lint", "lint", "== 'true'"), ("sonarr-platforms", "platforms", "== 'true'"),
            ("package-tests", "packages", "!= '[]'"), ("test", "app", "!= ''"),
        ):
            with self.subTest(job=job):
                self.assertEqual(jobs[job]["needs"], "changes")
                self.assertEqual(jobs[job]["if"], f"needs.changes.outputs.{output} {condition}")
                self.assertEqual(jobs["changes"]["outputs"][output], "${{ steps.select.outputs." + output + " }}")

    def test_package_smoke_survives_rename(self):
        with patch.dict(PACKAGES, {"Replacement": {"Replacement"}}, clear=True):
            result = select([".github/workflows/ci.yml"])
        self.assertEqual(result["packages"], [{"package": "Replacement", "scheme": "Replacement",
                                               "flags": "-only-testing:ReplacementTests"}])

    def test_workflow_smoke(self):
        path = ".github/workflows/ci.yml"
        workflow = (ROOT / path).read_text()
        for old, new, lint, platforms, package in (
            ("swiftlint lint", "swiftlint lint --quiet", True, False, False),
            ("-scheme SonarrUI", "-scheme Other", False, True, False),
            ("-scheme ${{ matrix.scheme }}", "-scheme Other", False, False, True),
            ("latest-stable", "26.1", True, True, True),
            ("-scheme Magnesium", "-scheme Other", False, False, False),
        ):
            with self.subTest(old=old), patch("subprocess.check_output", return_value=workflow.replace(old, new)):
                result = select([path], "base")
                self.assertEqual((result["lint"], result["platforms"]), (lint, platforms))
                self.assertEqual(len(result["packages"]), 1 if package else 0)
                if package:
                    smoke = result["packages"][0]
                    self.assertIn(smoke["flags"], {f"-only-testing:{m}Tests" for m in PACKAGES[smoke["package"]]})
                self.assertIn("-only-testing:MagnesiumTests/IntegrationLifecycleTests", result["app"])

    def test_cli_preserves_flags_as_individual_arguments(self):
        with patch("select_tests.subprocess.check_output", return_value=b"Sources/Magnesium/MagnesiumApp.swift\0"):
            outputs = dict(line.split("=", 1) for line in github_outputs("HEAD^1"))
        self.assertEqual(outputs["packages"], "[]")
        self.assertEqual(outputs["platforms"], "false")
        self.assertCountEqual(outputs["app"].split(), [
            "-only-testing:MagnesiumTests/IntegrationLifecycleTests",
            "-only-testing:MagnesiumTests/bundledIntegrationLogosRenderInBothAppearances()",
            "-only-testing:MagnesiumTests/diagnosticsOnlyUseKnownTags()",
        ])
