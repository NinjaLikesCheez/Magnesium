"""Offline checks for the Radarr v3 pin and the client's read-only entry points."""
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

    def test_collection_contract(self):
        spec = json.loads(SPEC.read_bytes())
        paths = spec["paths"]
        schemas = spec["components"]["schemas"]
        collection = {"$ref": "#/components/schemas/CollectionResource"}
        for suffix, code, resource in (("", "200", "CollectionUpdateResource"), ("/{id}", "202", "CollectionResource")):
            path = paths["/api/v3/collection" + suffix]
            request = path["put"]["requestBody"]["content"]["application/json"]["schema"]
            self.assertEqual(request["$ref"], "#/components/schemas/" + resource)
            for verb, status in (("get", "200"), ("put", code)):
                reply = path[verb]["responses"][status]["content"]["application/json"]["schema"]
                self.assertEqual(reply if suffix else reply["items"], collection)
        shared = {"monitored", "qualityProfileId", "searchOnAdd", "rootFolderPath", "minimumAvailability"}
        self.assertEqual(set(schemas["CollectionUpdateResource"]["properties"]), shared | {"monitorMovies", "collectionIds"})
        self.assertTrue(shared | {"tags", "movies", "tmdbId", "id"} <= schemas["CollectionResource"]["properties"].keys())

    def test_movie_add_contract(self):
        spec = json.loads(SPEC.read_bytes())
        schemas = spec["components"]["schemas"]
        for route, resource in (("qualityprofile", "QualityProfile"), ("tag", "Tag"), ("rootfolder", "RootFolder")):
            reply = spec["paths"]["/api/v3/" + route]["get"]["responses"]["200"]
            items = reply["content"]["application/json"]["schema"]["items"]
            self.assertEqual(items["$ref"], f"#/components/schemas/{resource}Resource")
        post = spec["paths"]["/api/v3/movie"]["post"]
        for message in (post["requestBody"], post["responses"]["201"]):
            self.assertEqual(message["content"]["application/json"]["schema"]["$ref"], "#/components/schemas/MovieResource")
        self.assertEqual(schemas["MonitorTypes"]["enum"], ["movieOnly", "movieAndCollection", "none"])
        options = schemas["AddMovieOptions"]["properties"]
        self.assertEqual(options["monitor"]["$ref"], "#/components/schemas/MonitorTypes")
        self.assertEqual(options["searchForMovie"]["type"], "boolean")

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
        for route, key, kind, shape in (
            ("movie", "tmdbId", "integer", movies),
            ("movie/lookup", "term", "string", movies),
            ("movie/lookup/tmdb", "tmdbId", "integer", movies["items"]),
            ("movie/lookup/imdb", "imdbId", "string", movies["items"]),
        ):
            with self.subTest(route=route):
                self.assertEqual(response(route), shape)
                params = spec["paths"]["/api/v3/" + route]["get"]["parameters"]
                param = next(item for item in params if item["name"] == key)
                self.assertEqual((param["in"], param["schema"]["type"]), ("query", kind))
                if kind == "integer":
                    self.assertEqual(param["schema"]["format"], "int32")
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
