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

## Queue actions (#244) — offline iPhone capture handoff

Use the same isolated `NavigationStack` host, iPhone, text size, appearance and
seed on the #238 + #230 base and the candidate. Mount `MovieQueue(session:)` on
base and `MovieQueue(session:name:)` with the synthetic name `Screening Room`
on the candidate. Use `QueueTests.model` as the setup recipe: `VaultDouble`,
`Probe` for status, a disposable installation ID and an injected transport only.
Return 404 for artwork. Never fall through to a real session or use saved data.

1. Return page 1, pageSize 50, totalRecords 3 with these `records` for both
   initial load and preflight. Capture Queue and the pushed Harbor inspection
   on both revisions. Only compare matching destinations across revisions.

   ```json
   [
     {"id":1,"movieId":7,"title":"Harbor","status":"delay"},
     {"id":2,"movieId":9,"title":"North","status":"downloadClientUnavailable"},
     {"id":3,"movieId":8,"title":"Beacon","status":"paused","downloadId":"sample","downloadClientHasPostImportCategory":true}
   ]
   ```

2. Candidate only: open Queue actions on Harbor; cancel the grab confirmation
   and verify zero writes. From the toolbar select all three for removal, switch
   to Grab now and verify Beacon is skipped. Capture the count and installation.
   Simulate bulk POST 404 followed by a page containing only North and Beacon
   (totalRecords 2). Capture the uncertain reply and per-entry results. Check
   queue again must send only GET. Do not equate absence with a successful grab.
3. Reset the fixture. Inspect Beacon. Verify default removal keeps client data,
   no blocklist and no replacement; review category and deletion separately.
   Capture the data deletion warning and cancel. Check VoiceOver selection and
   outcome labels, accessibility text wrapping, Reduce Motion and both widths.
   Inspect every capture for private data before sharing.

`QueueActionClientTests` and `QueueTests` exercise the synthetic requests. The
pinned `QueueActionController.Grab` processes bulk IDs sequentially and can
fail after partial success. `QueueController.RemoveMany` can skip stale entries;
`PendingReleaseService.RemovePendingQueueItems` can clear related pending releases.
The app reads all visible queue rows before and after submission because GET by ID
is not implemented. Radarr shows only the best pending release per movie. The
preview warns about hidden releases, but only entries visible before the write
can have individual outcomes. A newly visible release appears in the refreshed
queue, not in the action results. Inconsistent or ambiguous snapshots fail closed; an expanded
read is limited to 10,000 rows. Retry checks state and never resends a mutation.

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
