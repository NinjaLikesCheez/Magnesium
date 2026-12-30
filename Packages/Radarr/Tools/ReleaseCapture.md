# Release comparison and download review · iPhone capture

For the build owner, after simulator approval. Use the same iPhone, locale, text size, appearance and navigation depth on both revisions. Use a disposable capture host with `@testable import RadarrUI`, in-memory Keychain, isolated defaults and an injected `RadarrTransport`. Never fall back to a real connection. Leave the hosted journey's route allowlist unchanged.

1. Mount the actual `RadarrModule` root using the synthetic **blue** library from `Tests/RadarrJourneyTransport.swift` (movie 7, Lunar Harbour). In the scratch transport only, additionally accept bodyless `GET /api/v3/release` with the matching synthetic credential. Require exactly `movieId=7` for Interactive Search and no query for RSS. Reject every other release request. Return the array below; for RSS include the third row, for movie search return only the first two.
2. Before and after: capture the open Movies → Movie options menu and the same pushed movie with Library visible, at matching scroll offsets. The base has neither release destination. Label the following captures **head only**, not before/after.
3. Movies → Lunar Harbour → Interactive Search. Capture both reports, then filter to Rejected and open South. Check both rejection reasons, language, flags, score and unknown versus zero peers. Clear filters, sort by smallest, go back and reopen. Check that inspecting a row doesn't trigger a fresh search on return.
4. Movies → Movie options → Recent RSS Releases. Verify the extra unmatched row. Fail the next refresh offline; dismiss the panel and inspect the retained stale list and detail. Retry with `[]` to check empty state. Repeat with all rejected, Approved filter, and a 405. For loading, hold the injected response until cancellation. Switch movies before releasing an older response.
5. Repeat with accessibility text, VoiceOver, Reduce Motion and dark appearance. Check compact and regular width, Back clearance and complete decision text. Inspect frames before sharing; exclude setup, request/response dumps, private URLs and credentials. No download action should exist on the #241 base.

```json
[
  {"guid":"sample","indexerId":1,"indexer":"North","title":"Lunar Harbour · Festival","quality":{"quality":{"name":"HD 1080p"}},"protocol":"torrent","ageMinutes":22,"size":5100000000,"seeders":12,"leechers":2,"customFormatScore":40,"approved":true,"mappedMovieId":7},
  {"guid":"sample","indexerId":2,"indexer":"South","title":"Lunar Harbour · Festival","quality":{"quality":{"id":4,"name":"HD 720p"}},"protocol":"torrent","ageHours":5,"size":2900000000,"seeders":0,"leechers":null,"languages":[{"id":1,"name":"English"}],"indexerFlags":["Freeleech"],"customFormats":[{"name":"Stereo"}],"customFormatScore":-5,"rejected":true,"rejections":["Below cutoff","Not enough seeders"],"mappedMovieId":7},
  {"guid":"other","indexerId":3,"indexer":"East","title":"Morning Over Reed Bay","protocol":"usenet","age":2,"size":3100000000,"rejected":true,"rejections":["No movie match"]}
]
```

## #242 · paired inspection and head-only actions

Compare the #241 + #245 base to this head, not the pre-#241 revision described above. In both scratch hosts name the installation **Blue Cinema**, add `{"id":8,"title":"Lunar Harbour","year":2026}` and `{"id":9,"title":"Morning Over Reed Bay","year":2024}` to the movie list, and push South from movie 7. Capture Release Details at the same offset showing the decision and reasons. Repeat the accessibility checks above. Only in this disposable fixture, allow a query-free `POST /api/v3/release` with one of these exact decoded bodies, once per scenario, plus the paged activity reads below:

```json
[
  {"guid":"sample","indexerId":1,"movieId":7},
  {"guid":"sample","indexerId":2,"movieId":8,"shouldOverride":true,"quality":{"quality":{"id":4,"name":"HD 720p"}},"languages":[{"id":1,"name":"English"}]},
  {"guid":"other","indexerId":3,"movieId":9}
]
```

1. North → Review download → Cancel: zero writes. Confirm once; echo the request with HTTP 200. Capture acceptance, not completion.
2. South → choose the 2026 film → Override rejection → Review download. Capture the installation, film, release, indexer and override. Simulate a timeout after receipt. Reply to GET queue and history (`movieIds=8` for history) with page 1, pageSize 50, totalRecords 1 and one record each: `{"id":20,"movieId":8,"title":"Lunar Harbour · Festival","indexer":"South","status":"downloading"}` and `{"id":21,"movieId":8,"eventType":"grabbed","data":{"guid":"sample","indexerId":"2"}}`. Capture unconfirmed status with both hints. Repeat the reads, then reopen South through RSS. Verify no second POST. For other scenarios return empty pages.
3. RSS → East: no automatic match. Choose #9 and override. Return 404 on confirmation. Capture Search again; verify a new GET, no selection and no inherited approval. Reselect East and stop before sending. Never attach transport logs.
4. Retain a North confirmation while another browser searches for #8 with the same indexer/GUID. The old confirmation must send nothing. A POST response echoes the input, not the movie actually resolved from Radarr’s shared cache.
5. In a fresh session, match East to #9 and return 409. Radarr can populate an unmatched cache entry before the failure. Reopening East must require another search and explicit reselection, never a second POST on its own.

Run `ReleaseGrabClientTests`, `ReleaseReviewTests`, `ReleaseBrowserTests`, `QueueTests`, `HistoryTests` and the integrated iPhone plan when authorized. [Tagged controller](https://github.com/Radarr/Radarr/blob/v7.1.2.11103/src/Radarr.Api.V3/Indexers/ReleaseController.cs): `shouldOverride` replaces an existing mapping with movie, quality and languages together; rejection consent is local, not a wire flag. An unmatched report needs only `movieId` alongside its cache key.
