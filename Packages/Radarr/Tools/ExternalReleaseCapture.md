# External release · #243

Use the isolated Blue Cinema iPhone host described in [ReleaseCapture](ReleaseCapture.md), not a live installation. Compare the #242 base and #243 head with the same appearance, locale, time zone (UTC), device, text size and scroll offset. Capture Movies → Lunar Harbour (2025, #7) with Interactive Search and Release dates in view. Only the head includes External Release. Label the remaining frames head-only.

In the disposable transport only, require the matching synthetic credential and blue origin. Reject all unmatched requests, including any request to the source link. Do not change the hosted read-only allowlist. Start a fresh session per scenario.

1. Open External Release. Enter `Lunar.Harbour.2025.1080p` and preview. Accept only bodyless `GET /api/v3/parse?title=Lunar.Harbour.2025.1080p`. Return HTTP 200:

   ```json
   {"title":"Lunar.Harbour.2025.1080p","movie":{"id":7,"title":"Lunar Harbour","year":2025},"parsedMovieInfo":{"quality":{"quality":{"id":3,"name":"WEBDL-1080p"}}}}
   ```

2. Capture the match and quality. Repeat with only `title`, then with movie ID 8, then no quality. No submission control in those cases. Also check offline → retry, 405, and a title edit while the GET is suspended.
3. With the valid match, select Torrent and a past publication time. Check invalid `file:///sample`, then paste `https://source.invalid/item` into the masked field. Review, cancel (zero writes), review again. Capture Blue Cinema, movie, title, quality and server logging warning. Confirm once. Accept only query-free `POST /api/v3/release/push` containing exactly `title`, `protocol` (`torrent`), `downloadUrl` (the synthetic link) and `publishDate` (the selected instant in ISO 8601 UTC). Return HTTP 200:

   ```json
   [{"title":"Lunar.Harbour.2025.1080p","protocol":"torrent","downloadUrl":"https://source.invalid/item","mappedMovieId":7,"approved":true,"temporarilyRejected":false,"rejected":false}]
   ```

4. Return `{"page":1,"pageSize":50,"totalRecords":0,"records":[]}` for first-page GET queue and history (`movieIds=7`). Capture approval without a transfer. Repeat with a lost POST reply, then with a similar transfer and grabbed event for the same title and movie. Recheck and reopen with the same link: still unconfirmed, only one POST. Separately set `approved` false and `rejected` true, or return 409. Verify no raw server message, no automatic retry.
5. Check accessibility text, VoiceOver labels, dark appearance, Reduce Motion and regular width separately. Inspect all frames before sharing; exclude setup, source links, credentials, real media and transport logs.

When authorized, run `ExternalReleaseClientTests`, `ReleasePushTests`, `ReleaseReviewTests`, queue/history suites and the integrated iPhone plan. The tagged [parse](https://github.com/Radarr/Radarr/blob/v7.1.2.11103/src/Radarr.Api.V3/Parse/ParseController.cs) and [push](https://github.com/Radarr/Radarr/blob/v7.1.2.11103/src/Radarr.Api.V3/Indexers/ReleasePushController.cs) controllers are independent: push re-evaluates the release, logs its link and cannot force a movie match. A decision is not evidence that a download started.
