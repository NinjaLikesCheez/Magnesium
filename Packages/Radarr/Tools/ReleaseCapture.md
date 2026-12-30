# Read-only release comparison · iPhone capture

For the build owner, after simulator approval. Use the same iPhone, locale, text size, appearance and navigation depth on both revisions. Use a disposable capture host with `@testable import RadarrUI`, in-memory Keychain, isolated defaults and an injected `RadarrTransport`. Never fall back to a real connection. Leave the hosted journey's route allowlist unchanged.

1. Mount the actual `RadarrModule` root using the synthetic **blue** library from `Tests/RadarrJourneyTransport.swift` (movie 7, Lunar Harbour). In the scratch transport only, additionally accept bodyless `GET /api/v3/release` with the matching synthetic credential. Require exactly `movieId=7` for Interactive Search and no query for RSS. Reject every other release request. Return the array below; for RSS include the third row, for movie search return only the first two.
2. Before and after: capture the open Movies → Movie options menu and the same pushed movie with Library visible, at matching scroll offsets. The base has neither release destination. Label the following captures **head only**, not before/after.
3. Movies → Lunar Harbour → Interactive Search. Capture both reports, then filter to Rejected and open South. Check both rejection reasons, language, flags, score and unknown versus zero peers. Clear filters, sort by smallest, go back and reopen. Check that inspecting a row doesn't trigger a fresh search on return.
4. Movies → Movie options → Recent RSS Releases. Verify the extra unmatched row. Fail the next refresh offline; dismiss the panel and inspect the retained stale list and detail. Retry with `[]` to check empty state. Repeat with all rejected, Approved filter, and a 405. For loading, hold the injected response until cancellation. Switch movies before releasing an older response.
5. Repeat with accessibility text, VoiceOver, Reduce Motion and dark appearance. Check compact and regular width, Back clearance and complete decision text. Inspect frames before sharing; exclude setup, request/response dumps, private URLs and credentials. No download action should exist.

```json
[
  {"guid":"sample","indexerId":1,"indexer":"North","title":"Lunar Harbour · Festival","quality":{"quality":{"name":"HD 1080p"}},"protocol":"torrent","ageMinutes":22,"size":5100000000,"seeders":12,"leechers":2,"customFormatScore":40,"approved":true,"mappedMovieId":7},
  {"guid":"sample","indexerId":2,"indexer":"South","title":"Lunar Harbour · Festival","quality":{"quality":{"name":"HD 720p"}},"protocol":"torrent","ageHours":5,"size":2900000000,"seeders":0,"leechers":null,"languages":[{"name":"English"}],"indexerFlags":["Freeleech"],"customFormats":[{"name":"Stereo"}],"customFormatScore":-5,"rejected":true,"rejections":["Below cutoff","Not enough seeders"],"mappedMovieId":7},
  {"guid":"other","indexerId":3,"indexer":"East","title":"Morning Over Reed Bay","protocol":"usenet","age":2,"size":3100000000,"rejected":true,"rejections":["No movie match"]}
]
```
