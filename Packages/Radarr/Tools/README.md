# Radarr v3 contract

`Contract/openapi.json` is the unmodified [Radarr v7.1.2.11103 release schema](https://github.com/Radarr/Radarr/blob/v7.1.2.11103/src/Radarr.Api.V3/openapi.json),
from [commit 20851c9cdf742c91a2d2d44a025ff0bf5d86273b](https://github.com/Radarr/Radarr/commit/20851c9cdf742c91a2d2d44a025ff0bf5d86273b).
The document declares OpenAPI 3.0.4, API version 3.0.0 and GPL-3.0; see the
[upstream license](Contract/LICENSE) copied from the same commit.

## Offline verification

Run from the repository root with Python 3 (standard library only):

```sh
python3 Packages/Radarr/Tools/check_contract.py
python3 Packages/Radarr/Tools/test_contract.py -v
```

Like Sonarr's generator, the checker verifies the SHA-256 of the original bytes
before trusting a schema. Unlike that generator, it defaults to a local file,
never fetches anything and emits no Swift. Keep `Tools` outside SwiftPM targets.
Pass `--spec FILE` to check a local candidate instead. Any byte change, including
reformatting, exits nonzero. The tests alter a temporary copy and check that
failures disclose neither the input nor its path.

This detects changes to the pinned document, not new upstream releases or drift
in handwritten Swift. The tests also check the API key header, system status
and movie list/detail response shapes, including the movie-scoped file, credit
and extra queries. Pair new client mappings with synthetic Swift
request and decoding tests. Use `X-Api-Key` only, not the query alternative
advertised by the schema. Never use daemon exports or captured traffic here.

## Command tracking (#230)

This slice provides the client, installation-local tracker and foreground
observation. Visible search, cancellation and acknowledgement controls belong
to #240. Stopping observation pauses GETs and retains the job for resume;
it never asks Radarr to stop. Only an explicit queued-job cancellation sends DELETE.

On the pinned release, `CommandController.CancelCommand` returns HTTP 200 after
`CommandQueueManager.Cancel` removes the in-memory entry. A GET by ID can then
fall back to a persisted `queued` row. After a lost reply or HTTP 202, keep the
outcome uncertain on such reads. Offer explicit local dismissal with a warning
that the command may still run. Dismissal neither confirms cancellation nor
replays a write; a new submission requires a separate action.

## Reviewing a release update (manual, online)

Resolve the chosen release tag to a commit and download the public files into
a disposable directory. These commands reproduce the current pin:

```sh
tag=v7.1.2.11103
revision=$(gh api "repos/Radarr/Radarr/commits/$tag" --jq .sha)
base="https://raw.githubusercontent.com/Radarr/Radarr/$revision"
candidate=$(mktemp -d)
curl -fsS "$base/src/Radarr.Api.V3/openapi.json" -o "$candidate/openapi.json"
curl -fsS "$base/LICENSE" -o "$candidate/LICENSE"
shasum -a 256 "$candidate/openapi.json"
python3 Packages/Radarr/Tools/check_contract.py --spec "$candidate/openapi.json"
```

For a different digest, review the schema and license diffs, including auth,
parameters, response types and any embedded examples. Check affected controllers
at the same revision. Only after review, replace the two files byte for byte,
update `TAG`, `REVISION` and `DIGEST` in `check_contract.py` and the provenance
above, adjust affected mappings and tests, then rerun both offline commands.
