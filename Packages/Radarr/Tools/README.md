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

## Saved movie filters (#237) — synthetic capture checklist

The pinned `CustomFilterController` serves several screens. Only `movieIndex`
belongs here (`MovieIndexFilterModal.tsx`). Follow `movieIndexActions.js`,
`FilterBuilderRow.js`, `FilterBuilderRowValue.js` and `createClientSideCollectionSelector.js`
at the same tag: AND between rules, typed arrays under `value`. This editor
supports one value per rule. Unknown fields, operators, extra properties and
multi-value rules are not editable or partially applied.

For the build owner, after the iPhone slot is available:

1. Compare the base and working revision in the same disposable host. Mount the
   actual `Movies(session:name:defaults:)` in `NavigationStack` using the setup
   pattern in `MoviesTests.library`, isolated defaults and an in-memory keychain.
   Use `Amber` as the display name. Inject a fixture-only `RadarrTransport`:
   handle status as `Probe` does, serve the library below for GET `movie`,
   use identical generated poster swatches, reject all unexpected requests.
   Never point the fixture at a daemon or change the hosted read-only audit.

   ```json
   [{"id":1,"title":"Harbor","year":2024,"monitored":false},
    {"id":2,"title":"Harbor Lights","year":2020,"monitored":true},
    {"id":3,"title":"Hill","year":2022,"monitored":false}]
   ```

2. With the same appearance, empty search and list layout, capture **All Movies**
   with its filter menu open on both revisions. Check the head distinguishes
   local choices from **Saved Filters**. Repeat at accessibility text size;
   check VoiceOver labels, reduced motion and that long names wrap.
3. Head only: serve `[FilterTransport.item]` from `SavedMovieFiltersTests`
   for GET `customfilter`. Open **Saved Filters → Harbor nights**. Capture the
   two rules, the one-match library preview and the applied list. Repeat with
   `futureOperator` replacing `contains`: no preview, apply or save. Return
   an empty list after applying the valid filter and pull to refresh Movies;
   expect local choices restored. Simulate timeout first to check stale/retry.
4. For write interactions only, use a separate mutable in-memory fixture.
   Echo POST with a new positive ID (201), PUT by matching ID (202), and
   remove that ID on DELETE (200). Check duplicate names, rename, cancellation
   and that confirmed deletion names Amber and leaves all movies intact.
   Inspect only synthetic frames; keep request bodies and credentials out of evidence.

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
