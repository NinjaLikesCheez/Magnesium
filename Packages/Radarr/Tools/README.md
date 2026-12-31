# Radarr 6 and 7: API v3 contracts

Both unmodified schemas declare OpenAPI 3.0.4 and API version 3.0.0. The API
version does not identify the application major. All three releases share
byte-identical [GPL-3.0 license text](Contract/LICENSE).

| Release | Upstream schema at commit | Local copy |
| --- | --- | --- |
| v6.4.4.10685 | [a96bf7c3ecb23cb76993770727285dc17a613fbc](https://github.com/Radarr/Radarr/blob/a96bf7c3ecb23cb76993770727285dc17a613fbc/src/Radarr.Api.V3/openapi.json) | `Contract/openapi-v6.json` |
| v6.0.4.10291 | [90cd8df1ae4985387ad1965d95a8bebad5c2bb10](https://github.com/Radarr/Radarr/blob/90cd8df1ae4985387ad1965d95a8bebad5c2bb10/src/Radarr.Api.V3/openapi.json) | Byte-identical to the v6.4.4.10685 pin |
| v7.1.2.11103 | [20851c9cdf742c91a2d2d44a025ff0bf5d86273b](https://github.com/Radarr/Radarr/blob/20851c9cdf742c91a2d2d44a025ff0bf5d86273b/src/Radarr.Api.V3/openapi.json) | `Contract/openapi.json` |

## Offline verification

Run from the repository root with Python 3 (standard library only):

```sh
python3 Packages/Radarr/Tools/check_contract.py
python3 Packages/Radarr/Tools/test_contract.py -v
```

Like Sonarr's generator, the checker verifies the SHA-256 of the original bytes
before trusting a schema. Unlike that generator, it defaults to a local file,
never fetches anything and emits no Swift. Keep `Tools` outside SwiftPM targets.
The default checks both pins. Use `--major 6` or `--major 7` for one pin.
`--spec FILE` still checks a local candidate against **7** only; use
`--major 6 --spec FILE` for either reviewed 6 release. Any byte change, including
reformatting, exits nonzero. The tests alter a temporary copy and check that
failures disclose neither the input nor its path.

This detects changes to the pinned document, not new upstream releases or drift
in handwritten Swift. The tests also check the API key header, system status
and movie list/detail response shapes, including the movie-scoped file, credit
and extra queries. Pair new client mappings with synthetic Swift
request and decoding tests. Use `X-Api-Key` only, not the query alternative
advertised by the schema. Never use daemon exports or captured traffic here.

## Where the documents differ from controller behavior

The same tests cover both schemas, including lookup, calendar, queue and add.
Two differences need explicit expectations:

- `POST /api/v3/movie`: both describe `MovieResource` in and out, but 6 lists
  200 and 7 lists 201. In both reviewed 6 releases, [AddMovie](https://github.com/Radarr/Radarr/blob/a96bf7c3ecb23cb76993770727285dc17a613fbc/src/Radarr.Api.V3/Movies/MovieController.cs#L239-L243)
  calls [Created](https://github.com/Radarr/Radarr/blob/a96bf7c3ecb23cb76993770727285dc17a613fbc/src/Radarr.Http/REST/RestController.cs#L149-L152)
  (201). Keep the client's 201 check. Do not retry a write on an unexpected status.
- `GET /api/v3/credit`: 7 declares a `CreditResource` array. The 6 schema
  lists 200 without a body schema. Tests verify that omission, the component
  and the `movieId` query. The [6 controller](https://github.com/Radarr/Radarr/blob/a96bf7c3ecb23cb76993770727285dc17a613fbc/src/Radarr.Api.V3/Credits/CreditController.cs#L30-L56)
  maps to `IEnumerable<CreditResource>`; only a decoding test can exercise
  the client's handling of that array.

These checks do not run a daemon or establish compatibility with every build.

## Command tracking (#230)

This slice provides the client, installation-local tracker and foreground
observation. Visible search, cancellation and acknowledgement controls belong
to #240. Stopping observation pauses GETs and retains the job for resume;
it never asks Radarr to stop. Only an explicit queued-job cancellation sends DELETE.

On the pinned Radarr 7 release, `CommandController.CancelCommand` returns HTTP 200 after
`CommandQueueManager.Cancel` removes the in-memory entry. A GET by ID can then
fall back to a persisted `queued` row. After a lost reply or HTTP 202, keep the
outcome uncertain on such reads. Offer explicit local dismissal with a warning
that the command may still run. Dismissal neither confirms cancellation nor
replays a write; a new submission requires a separate action.

## Saved movie filters (#237) — synthetic capture checklist

The pinned Radarr 7 `CustomFilterController` serves several screens. Only `movieIndex`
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

## History (#245) · synthetic iPhone capture

Use the DEBUG `HistoryCapture` preview in RadarrUI. Its in-memory Keychain
and closed transport never contact Radarr. For the comparison, copy just
`HistoryCapture.swift` into a disposable queue-only base checkout and use
the same preview host, iPhone, locale, time zone, appearance and text size.
Capture Movies and the pushed **Solar Orchard** Library section at the same
scroll positions on both revisions. Label the base/head revisions and preview
host. The following head-only states illustrate the journey, not a comparison:

1. Open Queue once, then History. Capture the orphan Harbor and upgrade
   alongside the grab. Compare Movies → Solar Orchard → Movie history: no
   Harbor. Check the labels in VoiceOver and at accessibility text sizes.
2. Inspect Grabbed → Mark download failed. Capture the Blue Cinema warning,
   cancel and check nothing changed. Confirm once in the fixture, inspect
   the linked failure, then return to the tab and refresh Queue and History.
3. Repeat with **History · lost reply**. The report remains unconfirmed even
   though the failure appears. Refresh and switch timelines: no second POST.
   Check regular width, Reduce Motion and dark appearance separately.

Run `HistoryClientTests`, `HistoryTests`, `QueueTests` and `ModuleTests` in
the Radarr test bundles and the integrated iPhone plan. Do not relax the
read-only hosted journey's request allowlist. Inspect captures for private
content; never attach setup, request logs, or a real installation.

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

## Blocklist (#246) · synthetic iPhone capture

Use the DEBUG `HistoryCapture` preview above on both revisions. Match the
History toolbar and Solar Orchard’s Library section before opening Blocklist.
On head, capture History → Blocklist and Movies → Solar Orchard → Movie
blocklist. Only the global list includes Harbor and offers a full clear.
Follow the Solar Orchard link, then return and filter for “Solar”. Review
one entry, both selected entries and the entire list separately. Cancel each
review and check the installation name, count and future-grab warning.
In **Blocklist · partial removal**, confirm the two selected Solar releases:
SD remains after a lost reply. Refresh without submitting another DELETE.
Check VoiceOver, accessibility text, regular width, dark mode and Reduce Motion.

Run `BlocklistClientTests` and `BlocklistTests` alongside the history suites.
The pinned controller exposes `DELETE blocklist/{id}` and `DELETE blocklist/bulk`
with `ids`. Clear uses all reviewed IDs after a complete global recheck rather
than scheduling `ClearBlocklist`, which would purge later additions too.

## Edit movie (#251) · synthetic iPhone capture

Use the DEBUG `MovieSettingsCapture` in RadarrUI. Copy only that fixture to a
disposable base host for matching Solar Orchard → Library frames. Compare the
same width, appearance, scroll position and text size. On head open Edit Movie,
select Ultra HD, family, Announced and the Archive root. Review the path-only
warning, go back, select Move folder and files, and compare the two summaries.
Check Blue Cinema and both complete paths at accessibility size and with VoiceOver.
Confirm the move in the fixture: the next read simulates rollback. Check Settings
must keep the previous file visible and never retry the PUT. Repeat from a fresh
fixture for Save Without Moving. Check regular width and Reduce Motion separately.

Run `MovieSettingsTests`, `MovieEditsTests`, `MovieDetailTests` and the integrated
iPhone plan. The tagged MovieController queues a move before updating the movie;
MoveMovieService can skip it or roll back after an I/O failure. Neither HTTP 202
nor the database-derived movie file path proves transfer. The editor supports a
single server-generated folder component and verifies direct-child movie files
by identity, destination listing and size, with the original folder absent.
Checking an unresolved change only performs reads. Never use live roots or media.

## Reviewing a release update (manual, online)

Resolve the chosen release tag to a commit and download the public files into
a disposable directory. Set `tag` to a release above:

```sh
tag=v7.1.2.11103
revision=$(gh api "repos/Radarr/Radarr/commits/$tag" --jq .sha)
base="https://raw.githubusercontent.com/Radarr/Radarr/$revision"
candidate=$(mktemp -d)
curl -fsS "$base/src/Radarr.Api.V3/openapi.json" -o "$candidate/openapi.json"
curl -fsS "$base/LICENSE" -o "$candidate/LICENSE"
shasum -a 256 "$candidate/openapi.json"
python3 Packages/Radarr/Tools/check_contract.py --major "${tag:1:1}" --spec "$candidate/openapi.json"
```

For a different digest, review the schema and license diffs, including auth,
parameters, response types and any embedded examples. Check affected controllers
at the same revision. Only after review, replace the affected files byte for byte,
update the matching `PINS` entry in `check_contract.py` and the provenance
above, adjust affected mappings and tests, then rerun both offline commands.

## Cross-feature safety checks

Use synthetic transports, not a live installation. The contract checks above do
not exercise concurrent UI actions. Run the iPhone test plan and inspect these
RadarrUITests suites before changing mutation coordination:

- `QueueTests` and `SharedQueueActivityTests`: hold a queue action at credential
  lookup, invalidate activity from another screen, then check for zero stale
  writes. A competing action must not submit the same pending release twice.
- `ImportInspectionTests` and `MovieRemovalTests`: check both operation orders for
  a shared movie or overlapping source. A lost reply is not permission to retry.
- `MovieMaintenanceTests`: discard a rename preview if disk evidence changes
  before the response returns, even if no live update arrived.
