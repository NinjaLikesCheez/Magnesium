"""Offline checks for Radarr 6 and 7 API v3 contracts."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

TOOLS = Path(__file__).resolve().parent
SPEC = TOOLS / "Contract/openapi.json"
INT32 = {"type": "integer", "format": "int32"}


def check(*args):
    return subprocess.run(
        [sys.executable, TOOLS / "check_contract.py", *args], capture_output=True, text=True
    )


def ref(name):
    return {"$ref": f"#/components/schemas/{name}"}


def rows(name):
    return {"type": "array", "items": ref(name)}


class ContractShapes:
    def test_administration(self):
        paths = json.loads(self.spec.read_bytes())["paths"]

        def require(route, *methods):
            with self.subTest(route=route):
                self.assertTrue(set(methods).issubset(paths["/api/v3/" + route]))

        providers = ("downloadclient", "indexer", "importlist", "metadata", "notification")
        for kind in providers:
            require(kind + "/schema", "get")
            require(kind + "/test", "post")
        for kind in (*providers, "qualityprofile", "delayprofile", "releaseprofile", "remotepathmapping"):
            require(kind, "get", "post")
            require(kind + "/{id}", "put", "delete")
        for kind in ("host", "naming", "mediamanagement", "ui", "indexer", "downloadclient", "metadata", "importlist"):
            require("config/" + kind, "get")
            require("config/" + kind + "/{id}", "put")
        for path in ("config/naming/examples", "system/backup", "system/task", "log", "log/file", "log/file/update", "update"):
            require(path, "get")
        for path in ("system/backup/restore/{id}", "system/backup/restore/upload", "system/restart", "system/shutdown"):
            require(path, "post")
        for kind in ("indexer", "downloadclient"):
            require(kind + "/bulk", "delete", "put")
        require("system/backup/{id}", "delete")
        require("delayprofile/reorder/{id}", "put")

    def test_custom_formats(self):
        spec = json.loads(self.spec.read_bytes())
        root = '/api/v3/customformat'
        self.assert_operation(spec, 'get', 'customformat', {'200': rows('CustomFormatResource')})
        for path, verb in [('', 'post'), ('/{id}', 'put'), ('/bulk', 'put'), ('/bulk', 'delete')]:
            operation = spec['paths'][root + path][verb]
            resource = 'CustomFormatBulkResource' if path == '/bulk' else 'CustomFormatResource'
            self.assertEqual(operation['requestBody']['content']['application/json']['schema'], ref(resource))
        schema = spec['paths'][root + '/schema']['get']['responses']['200']
        if self.spec == SPEC:
            self.assertEqual(schema['content']['application/json']['schema'], rows('CustomFormatSpecificationSchema'))
        fixture = TOOLS.parent / 'Sources/RadarrUI/CustomFormatsCapture.swift'
        self.assertTrue(fixture.exists(), 'Missing custom format preview')
        profile = fixture.read_text().split('case "/api/v3/qualityprofile":')[1].split('default:')[0]
        keys = {'minFormatScore', 'cutoffFormatScore', 'minUpgradeFormatScore'}
        self.assertTrue(keys <= spec['components']['schemas']['QualityProfileResource']['properties'].keys())
        self.assertTrue(all(f'"{key}"' in profile for key in keys), 'Missing score thresholds')
        formats = json.loads(fixture.read_text().split('let formats = #"""')[1].split('"""#')[0])
        self.assertGreaterEqual(len({row['id'] for row in formats}), 2)
        for row in formats:
            self.assertEqual(row.keys(), spec['components']['schemas']['CustomFormatResource']['properties'].keys())
            for condition in row['specifications']:
                self.assertTrue({'required', 'negate', 'implementation', 'fields'} <= condition.keys())

    def test_quality_sizes(self):
        spec = json.loads(self.spec.read_bytes())
        shape = rows("QualityDefinitionResource")
        self.assert_operation(spec, "get", "qualitydefinition", {"200": shape})
        self.assert_operation(spec, "get", "qualitydefinition/limits", {"200": ref("QualityDefinitionLimitsResource")})
        op = spec["paths"]["/api/v3/qualitydefinition/update"]["put"]
        self.assertEqual(op["requestBody"]["content"]["application/json"]["schema"], shape)
        # v6 documents an opaque 200; its tagged controller actually returns Accepted(list).
        reply = op["responses"]["200"].get("content", {}).get("application/json", {}).get("schema")
        self.assertEqual(reply, shape if self.spec == SPEC else None)
        fields = spec["components"]["schemas"]["QualityDefinitionResource"]["properties"]
        for field in ("minSize", "preferredSize", "maxSize"):
            self.assertEqual(fields[field], {"type": "number", "format": "double", "nullable": True})
        fixture = TOOLS.parent / "Sources/RadarrUI/QualitySizesCapture.swift"
        self.assertTrue(fixture.exists(), "Missing synthetic quality sizes fixture")
        definitions = json.loads(fixture.read_text().split('let definitions = #"""')[1].split('"""#')[0])
        self.assertTrue(any(row["maxSize"] is None for row in definitions))
        for row in definitions:
            self.assertEqual(row.keys(), fields.keys())

    def test_provider_fields(self):
        spec = json.loads(self.spec.read_bytes())
        for route, resource in (("indexer", "IndexerResource"), ("downloadclient", "DownloadClientResource"),
                                ("notification", "NotificationResource")):
            base = "/api/v3/" + route
            for suffix in ("", "/schema"):
                self.assertIn("get", spec["paths"][base + suffix])
            for suffix in ("/test", "/action/{name}"):
                post = spec["paths"][base + suffix]["post"]
                self.assertEqual(post["requestBody"]["content"]["application/json"]["schema"], ref(resource))
            self.assertIn("204" if self.spec == SPEC else "200", spec["paths"][base + "/test"]["post"]["responses"])
            self.assertNotIn("requestBody", spec["paths"][base + "/testall"]["post"])
        fixture = TOOLS.parent / "Sources/RadarrUI/ProviderCapture.swift"
        self.assertTrue(fixture.exists(), "missing synthetic provider capture")
        fields = json.loads(fixture.read_text().split('let providers = #"""')[1].split('"""#')[0])[0]["fields"]
        for field in fields:
            self.assertLessEqual(field.keys(), spec["components"]["schemas"]["Field"]["properties"].keys())
        self.assertEqual([f["value"] for f in fields if f.get("privacy") == "apiKey"], ["********"])
        self.assertTrue(any(f.get("selectOptionsProviderAction") == "newznabCategories" for f in fields))

    def test_tag_management(self):
        spec = json.loads(self.spec.read_bytes())
        for route, name in (("tag", "TagResource"), ("autotagging", "AutoTaggingResource")):
            self.assert_operation(spec, "get", route, {"200": rows(name)})
            self.assert_operation(spec, "post", route, {self.create_status: ref(name), **self.not_found}, name)
            self.assert_operation(spec, "put", route + "/{id}", {self.filter_update_status: ref(name), **self.not_found}, name)
            self.assert_operation(spec, "delete", route + "/{id}", {"200": None})
        self.assert_operation(spec, "get", "tag/detail", {"200": rows("TagDetailsResource")})
        schema = rows("AutoTaggingSpecificationSchema") if self.spec == SPEC else None
        self.assert_operation(spec, "get", "autotagging/schema", {"200": schema})
        fields = spec["components"]["schemas"]["TagDetailsResource"]["properties"]
        fixture = (TOOLS.parent / "Sources/RadarrUI/TagCapture.swift").read_text()
        details = json.loads(fixture.split('let details = #"""')[1].split('"""#')[0])
        self.assertTrue(details)
        for detail in details:
            self.assertEqual(detail.keys(), fields.keys())
        self.assertTrue(any(row["indexerIds"] for row in details))

    def test_diagnostics(self):
        spec = json.loads(self.spec.read_bytes())
        schemas = spec["components"]["schemas"]
        for path, shape in (("system/status", ref("SystemResource")), ("health", rows("HealthResource")),
                            ("diskspace", rows("DiskSpaceResource"))):
            self.assert_operation(spec, "get", path, {"200": shape})
        for field in ("isLinux", "isOsx", "isWindows", "isDocker"):
            self.assertEqual(schemas["SystemResource"]["properties"][field]["type"], "boolean")
        self.assertEqual(schemas["HealthCheckResult"]["enum"], ["ok", "notice", "warning", "error"])
        for field in ("freeSpace", "totalSpace"):
            self.assertEqual(schemas["DiskSpaceResource"]["properties"][field]["format"], "int64")
        capture = TOOLS.parent / "Sources/RadarrUI/DiagnosticsCapture.swift"
        self.assertTrue(capture.exists(), "Missing synthetic diagnostics fixture")
        source = capture.read_text()
        for path, resource in (("system/status", "SystemResource"), ("health", "HealthResource"),
                               ("diskspace", "DiskSpaceResource")):
            case = source.split(f'case "/api/v3/{path}":')[1].split('case "')[0]
            payload = json.loads(case.split('body = #"')[1].split('"#')[0])
            records = [payload] if path == "system/status" else payload
            self.assertTrue(records)
            for record in records:
                self.assertTrue(record.keys() <= schemas[resource]["properties"].keys())

    def test_release_grab_contract(self):
        spec = json.loads(self.spec.read_bytes())
        self.assert_operation(spec, "post", "release", self.release_responses, "ReleaseResource")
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
        spec = json.loads(self.spec.read_bytes())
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

    def test_queue_action_contract(self):
        spec = json.loads(self.spec.read_bytes())
        schemas = spec["components"]["schemas"]
        fields = schemas["QueueResource"]["properties"]
        self.assertEqual(fields["downloadClientHasPostImportCategory"]["type"], "boolean")
        self.assertEqual(fields["downloadId"]["type"], "string")
        self.assertEqual(schemas["QueueBulkResource"]["properties"]["ids"]["items"]["format"], "int32")
        for suffix in ("{id}", "bulk"):
            delete = spec["paths"]["/api/v3/queue/" + suffix]["delete"]
            grab = spec["paths"]["/api/v3/queue/grab/" + suffix]["post"]
            defaults = {p["name"]: p["schema"]["default"] for p in delete["parameters"] if p["in"] == "query"}
            self.assertEqual(defaults, dict(removeFromClient=True, blocklist=False,
                                            skipRedownload=False, changeCategory=False))
            for operation in (delete, grab):
                self.assertIn("200", operation["responses"])
                if suffix == "bulk":
                    body = operation["requestBody"]["content"]["application/json"]["schema"]
                    self.assertEqual(body["$ref"], "#/components/schemas/QueueBulkResource")
                else:
                    self.assertNotIn("requestBody", operation)

    def test_collection_contract(self):
        spec = json.loads(self.spec.read_bytes())
        paths = spec["paths"]
        schemas = spec["components"]["schemas"]
        collection = ref("CollectionResource")
        self.assert_operation(spec, "put", "collection", self.bulk_collection_responses, "CollectionUpdateResource")
        self.assert_operation(spec, "put", "collection/{id}", self.collection_responses, "CollectionResource")
        for suffix, expected in (("", rows("CollectionResource")), ("/{id}", collection)):
            reply = paths["/api/v3/collection" + suffix]["get"]["responses"]["200"]
            self.assertEqual(reply["content"]["application/json"]["schema"], expected)
        shared = {"monitored", "qualityProfileId", "searchOnAdd", "rootFolderPath", "minimumAvailability"}
        self.assertEqual(set(schemas["CollectionUpdateResource"]["properties"]), shared | {"monitorMovies", "collectionIds"})
        self.assertTrue(shared | {"tags", "movies", "tmdbId", "id"} <= schemas["CollectionResource"]["properties"].keys())

    def assert_operation(self, spec, method, route, responses, body=None, query=None):
        op = spec["paths"]["/api/v3/" + route][method]
        params = op.get("parameters", [])
        self.assertEqual({p["name"]: p["schema"]["type"] for p in params if p["in"] == "query"}, query or {})
        if "{id}" in route:
            # These PUT identifiers are strings in both pins, despite integer resource IDs.
            identifier = next(p for p in params if p["in"] == "path" and p["name"] == "id")
            self.assertTrue(identifier["required"])
            string_id = method == "put" and route in (
                "customfilter/{id}", "collection/{id}", "tag/{id}", "autotagging/{id}")
            self.assertEqual(identifier["schema"], {"type": "string"} if string_id else INT32)
        if body is None:
            self.assertNotIn("requestBody", op)
        else:
            self.assertEqual(op["requestBody"]["content"]["application/json"]["schema"], ref(body))
        self.assertEqual(set(op["responses"]), set(responses), (method, route))
        for status, schema in responses.items():
            reply = op["responses"][status]
            if schema is None:  # Undocumented body, not a guarantee of an empty reply.
                self.assertNotIn("content", reply)
            else:
                self.assertEqual(reply["content"]["application/json"]["schema"], schema)

    def test_command_contract(self):
        spec = json.loads(self.spec.read_bytes())
        command = ref("CommandResource")
        self.assert_operation(spec, "post", "command", {self.create_status: command, **self.not_found}, "CommandResource")
        self.assert_operation(spec, "get", "command/{id}", {"200": command, **self.not_found})
        self.assert_operation(spec, "delete", "command/{id}", {"200": None})
        schemas = spec["components"]["schemas"]
        fields = schemas["CommandResource"]["properties"]
        self.assertEqual(fields["id"], INT32)
        self.assertEqual(fields["name"]["type"], "string")
        self.assertEqual(fields["body"], ref("Command"))
        # The generic schema doesn't describe MoviesSearch's command-specific payload.
        self.assertNotIn("movieIds", schemas["Command"]["properties"])
        self.assertEqual(fields["status"], ref("CommandStatus"))
        self.assertEqual(fields["result"], ref("CommandResult"))
        self.assertCountEqual(schemas["CommandStatus"]["enum"],
                              ["queued", "started", "completed", "failed", "aborted", "cancelled", "orphaned"])
        self.assertCountEqual(schemas["CommandResult"]["enum"], ["unknown", "successful", "unsuccessful"])

    def test_root_folder_contract(self):
        spec = json.loads(self.spec.read_bytes())
        self.assert_operation(spec, "post", "rootfolder", {self.create_status: ref("RootFolderResource"), **self.not_found},
                              "RootFolderResource")
        self.assert_operation(spec, "delete", "rootfolder/{id}", {"200": None})
        fields = spec["components"]["schemas"]["RootFolderResource"]["properties"]
        self.assertEqual(fields["id"], INT32)
        self.assertEqual(fields["path"]["type"], "string")
        self.assertEqual(fields["accessible"]["type"], "boolean")
        self.assertEqual(fields["freeSpace"]["format"], "int64")
        self.assertEqual(fields["unmappedFolders"]["items"], ref("UnmappedFolder"))

    def test_folder_browsing_contract(self):
        spec = json.loads(self.spec.read_bytes())
        browse = {"path": "string", "includeFiles": "boolean", "allowFoldersWithoutTrailingSlashes": "boolean"}
        for route, query, resource in (("filesystem", browse, "FileSystemResult"),
                                       ("filesystem/type", {"path": "string"}, "FileSystemTypeResource")):
            with self.subTest(route=route):
                schema = ref(resource) if self.filesystem_documented else None
                self.assert_operation(spec, "get", route, {"200": schema}, query=query)
        if self.filesystem_documented:
            schemas = spec["components"]["schemas"]
            self.assertEqual(schemas["FileSystemResult"]["properties"]["directories"]["items"], ref("FileSystemModel"))
            for name in ("FileSystemModel", "FileSystemTypeResource"):
                self.assertEqual(schemas[name]["properties"]["type"], ref("FileSystemEntityType"))
            self.assertTrue({"drive", "folder"}.issubset(schemas["FileSystemEntityType"]["enum"]))

    def test_movie_monitoring_contract(self):
        spec = json.loads(self.spec.read_bytes())
        # The client decodes a movie array; v6 omits that controller response shape.
        self.assert_operation(spec, "put", "movie/editor", self.editor_responses, "MovieEditorResource")
        schemas = spec["components"]["schemas"]
        fields = schemas["MovieEditorResource"]["properties"]
        self.assertEqual(fields["movieIds"]["type"], "array")
        self.assertEqual(fields["movieIds"]["items"], INT32)
        self.assertEqual(fields["monitored"], {"type": "boolean", "nullable": True})
        self.assertEqual(fields["minimumAvailability"], ref("MovieStatusType"))
        self.assertTrue({"announced", "inCinemas", "released"}.issubset(schemas["MovieStatusType"]["enum"]))

    def test_saved_filter_contract(self):
        spec = json.loads(self.spec.read_bytes())
        resource = ref("CustomFilterResource")
        self.assert_operation(spec, "get", "customfilter", {"200": rows("CustomFilterResource")})
        self.assert_operation(spec, "post", "customfilter", {self.create_status: resource, **self.not_found},
                              "CustomFilterResource")
        self.assert_operation(spec, "put", "customfilter/{id}", {self.filter_update_status: resource, **self.not_found},
                              "CustomFilterResource")
        self.assert_operation(spec, "delete", "customfilter/{id}", {"200": None})
        fields = spec["components"]["schemas"]["CustomFilterResource"]["properties"]
        self.assertEqual(fields["id"], INT32)
        for name in ("type", "label"):
            self.assertEqual(fields[name]["type"], "string")
        self.assertEqual(fields["filters"]["type"], "array")
        self.assertEqual(fields["filters"]["items"], {"type": "object", "additionalProperties": {}})

    def test_queue_read_contract(self):
        spec = json.loads(self.spec.read_bytes())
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

    def test_movie_add_contract(self):
        spec = json.loads(self.spec.read_bytes())
        schemas = spec["components"]["schemas"]
        for route, resource in (("qualityprofile", "QualityProfile"), ("tag", "Tag"), ("rootfolder", "RootFolder")):
            reply = spec["paths"]["/api/v3/" + route]["get"]["responses"]["200"]
            items = reply["content"]["application/json"]["schema"]["items"]
            self.assertEqual(items["$ref"], f"#/components/schemas/{resource}Resource")
        self.assert_operation(spec, "post", "movie", {self.create_status: ref("MovieResource"), **self.not_found},
                              "MovieResource")
        self.assertEqual(schemas["MonitorTypes"]["enum"], ["movieOnly", "movieAndCollection", "none"])
        options = schemas["AddMovieOptions"]["properties"]
        self.assertEqual(options["monitor"]["$ref"], "#/components/schemas/MonitorTypes")
        self.assertEqual(options["searchForMovie"]["type"], "boolean")

    def test_v3_read_contract(self):
        spec = json.loads(self.spec.read_bytes())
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
        self.assertEqual(response("calendar"), movies)
        self.assertEqual(response("tag")["items"]["$ref"], "#/components/schemas/TagResource")
        params = spec["paths"]["/api/v3/calendar"]["get"]["parameters"]
        self.assertEqual([p["name"] for p in params], ["start", "end", "unmonitored", "tags"])
        fields = spec["components"]["schemas"]["MovieResource"]["properties"]
        for field in ("inCinemas", "digitalRelease", "physicalRelease"):
            self.assertEqual(fields[field]["format"], "date-time")
        for route, resource in (
            ("moviefile", "MovieFileResource"),
            ("credit", "CreditResource"),
            ("extrafile", "ExtraFileResource"),
        ):
            with self.subTest(route=route):
                if route == "credit" and not self.credit_body_documented:
                    # Radarr 6 declares the component but not the list response body.
                    reply = spec["paths"]["/api/v3/credit"]["get"]["responses"]["200"]
                    self.assertNotIn("content", reply)
                    credit = spec["components"]["schemas"][resource]
                    self.assertEqual(credit["type"], "object")
                    self.assertEqual(credit["properties"]["personName"]["type"], "string")
                else:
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


class Radarr6Tests(ContractShapes, unittest.TestCase):
    # OpenAPI expectations only: 200 here doesn't override Created (201) or Accepted (202)
    # in controller code, or establish which responses a running server will send.
    create_status = "200"
    filter_update_status = "200"
    release_responses = {"200": None}
    bulk_collection_responses = {"200": None}
    collection_responses = {"200": ref("CollectionResource")}
    not_found = {}
    editor_responses = {"200": None}
    filesystem_documented = False
    credit_body_documented = False
    spec = TOOLS / "Contract/openapi-v6.json"


class Radarr7Tests(ContractShapes, unittest.TestCase):
    create_status = "201"
    filter_update_status = "202"
    release_responses = {"200": ref("ReleaseResource"), "404": None}
    bulk_collection_responses = {"200": rows("CollectionResource")}
    collection_responses = {"202": ref("CollectionResource"), "404": None}
    not_found = {"404": None}
    editor_responses = {"200": rows("MovieResource"), "400": None}
    filesystem_documented = True
    credit_body_documented = True
    spec = SPEC


class PinTests(unittest.TestCase):
    def test_vendored_schema_matches_pin(self):
        result = check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("v6.4.4.10685", result.stdout)
        self.assertIn("v7.1.2.11103", result.stdout)

    def test_candidates_are_checked_against_only_the_selected_major(self):
        for major, candidate, other in (("6", Radarr6Tests.spec, SPEC), ("7", SPEC, Radarr6Tests.spec)):
            with self.subTest(major=major):
                result = check("--major", major, "--spec", candidate)
                self.assertEqual(result.returncode, 0, result.stderr)
                result = check("--major", major, "--spec", other)
                self.assertEqual(result.returncode, 1)
                self.assertIn(f"Radarr v{major}.", result.stderr)
                self.assertIn("schema drift", result.stderr)
        self.assertIn("Radarr v7.", check("--spec", Radarr6Tests.spec).stderr)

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


if __name__ == "__main__":
    unittest.main()