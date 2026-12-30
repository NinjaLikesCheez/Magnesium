"""Offline checks for the Radarr v3 pin and client entry points."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

TOOLS = Path(__file__).resolve().parent
SPEC = TOOLS / "Contract/openapi.json"


def check(*args):
    return subprocess.run(
        [sys.executable, TOOLS / "check_contract.py", *args], capture_output=True, text=True
    )


class ContractTests(unittest.TestCase):
    def test_release_grab_contract(self):
        spec = json.loads(SPEC.read_bytes())
        endpoint = spec["paths"]["/api/v3/release"]["post"]
        self.assertIn("404", endpoint["responses"])
        for resource in (endpoint["requestBody"], endpoint["responses"]["200"]):
            schema = resource["content"]["application/json"]["schema"]
            self.assertEqual(schema["$ref"], "#/components/schemas/ReleaseResource")
        fields = spec["components"]["schemas"]["ReleaseResource"]["properties"]
        fixtures = (TOOLS / "ReleaseCapture.md").read_text().split("```json")
        self.assertEqual(len(fixtures), 3, "Provide reports and reviewed requests")
        reports, requests = (json.loads(block.split("```")[0]) for block in fixtures[1:])
        self.assertEqual(len(requests), len(reports))
        for report, body in zip(reports, requests):
            self.assertTrue(body.keys() <= fields.keys())
            expected = {key: report[key] for key in ("guid", "indexerId")}
            expected["movieId"] = body["movieId"]
            if report.get("mappedMovieId", body["movieId"]) != body["movieId"]:
                expected.update(shouldOverride=True, quality=report["quality"], languages=report["languages"])
            self.assertEqual(body, expected)

    def test_release_read_contract(self):
        spec = json.loads(SPEC.read_bytes())
        endpoint = spec["paths"]["/api/v3/release"]["get"]
        movie, = endpoint["parameters"]
        self.assertEqual((movie["name"], movie["in"], movie["schema"]["format"]), ("movieId", "query", "int32"))
        self.assertFalse(movie.get("required", False))  # Omit for RSS.
        rows = endpoint["responses"]["200"]["content"]["application/json"]["schema"]
        self.assertEqual(rows["type"], "array")
        self.assertEqual(rows["items"]["$ref"], "#/components/schemas/ReleaseResource")
        fields = spec["components"]["schemas"]["ReleaseResource"]["properties"]
        self.assertEqual(fields["size"]["format"], "int64")
        for field in ("seeders", "leechers", "mappedMovieId"):
            self.assertTrue(fields[field]["nullable"])
        fixture = (TOOLS / "ReleaseCapture.md").read_text().split("```json")[1].split("```")[0]
        reports = json.loads(fixture)
        self.assertEqual(len({(r["indexerId"], r["guid"]) for r in reports}), len(reports))
        for report in reports:
            self.assertTrue(report.keys() <= fields.keys())
            self.assertTrue(report.keys().isdisjoint({"downloadUrl", "infoUrl", "commentUrl", "magnetUrl", "infoHash"}))

    def test_queue_read_contract(self):
        spec = json.loads(SPEC.read_bytes())
        queue = spec["paths"]["/api/v3/queue"]["get"]
        params = {p["name"]: p["schema"] for p in queue["parameters"] if p["in"] == "query"}
        for name in ("page", "pageSize"):
            self.assertEqual(params[name]["type"], "integer")
        for name in ("includeUnknownMovieItems", "includeMovie"):
            self.assertEqual(params[name]["type"], "boolean")
        response = queue["responses"]["200"]["content"]["application/json"]["schema"]
        schemas = spec["components"]["schemas"]
        page = schemas[response["$ref"].split("/")[-1]]["properties"]
        self.assertEqual(page["records"]["items"]["$ref"], "#/components/schemas/QueueResource")
        fields = schemas["QueueResource"]["properties"]
        self.assertTrue(fields["movieId"]["nullable"])
        self.assertEqual(fields["sizeleft"]["type"], "number")
        self.assertEqual(fields["timeleft"]["format"], "date-span")
        self.assertIn("delay", schemas["QueueStatus"]["enum"])
        self.assertIn("importBlocked", schemas["TrackedDownloadState"]["enum"])

    def test_vendored_schema_matches_pin(self):
        result = check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_changed_schema_is_rejected_without_disclosing_input(self):
        with tempfile.TemporaryDirectory() as directory:
            candidate = Path(directory) / "private-candidate.json"
            data = SPEC.read_bytes().replace(b'"MovieResource"', b'"PrivateMarker"')
            candidate.write_bytes(data)
            result = check("--spec", candidate)
            self.assertEqual(result.returncode, 1)
            self.assertIn("schema drift", result.stderr)
            self.assertNotIn("PrivateMarker", result.stdout + result.stderr)
            self.assertNotIn(candidate.name, result.stdout + result.stderr)
            self.assertEqual(candidate.read_bytes(), data)

    def test_missing_input_does_not_disclose_path(self):
        with tempfile.TemporaryDirectory() as directory:
            result = check("--spec", Path(directory) / "private-candidate.json")
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn(directory, result.stdout + result.stderr)

    def test_v3_read_contract(self):
        spec = json.loads(SPEC.read_bytes())
        self.assertEqual(spec["info"]["title"], "Radarr")
        self.assertEqual(spec["info"]["version"], "3.0.0")
        auth = spec["components"]["securitySchemes"]["X-Api-Key"]
        self.assertEqual((auth["type"], auth["in"], auth["name"]), ("apiKey", "header", "X-Api-Key"))

        def response(route):
            reply = spec["paths"]["/api/v3/" + route]["get"]["responses"]["200"]
            return reply["content"]["application/json"]["schema"]

        self.assertEqual(response("system/status")["$ref"], "#/components/schemas/SystemResource")
        movies = response("movie")
        self.assertEqual(movies["type"], "array")
        self.assertEqual(movies["items"]["$ref"], "#/components/schemas/MovieResource")
        self.assertEqual(response("movie/{id}")["$ref"], movies["items"]["$ref"])
        for route, resource in (
            ("moviefile", "MovieFileResource"),
            ("credit", "CreditResource"),
            ("extrafile", "ExtraFileResource"),
        ):
            with self.subTest(route=route):
                rows = response(route)
                self.assertEqual(rows["type"], "array")
                self.assertEqual(rows["items"]["$ref"], f"#/components/schemas/{resource}")
                params = spec["paths"]["/api/v3/" + route]["get"]["parameters"]
                movie = next(param for param in params if param["name"] == "movieId")
                self.assertEqual(movie["in"], "query")
                schema = movie["schema"]
                if route == "moviefile":
                    self.assertEqual(schema["type"], "array")
                    schema = schema["items"]
                self.assertEqual(schema["format"], "int32")


if __name__ == "__main__":
    unittest.main()
