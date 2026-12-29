# Sonarr compatibility

Pinned sources: [4.0.20.3014](https://github.com/Sonarr/Sonarr/tree/cab419ade8ac7fcab5bf80394ee492abd35d5f5a/src/Sonarr.Api.V3) and [5.0.0.3190](https://github.com/Sonarr/Sonarr/tree/f8e9c8e6c363f4d8a225332f772afcff858f1109/src). Routes below omit the version prefix.

| Contract | Stable v3 | Preview v3 | Preview v5 |
|---|---|---|---|
| Notifications | notification | notification | connection |
| Configuration | config/host and config/* | same | settings/general, settings/update and settings/* |
| Metadata | metadata consumers | same | metadata plus settings/metadata |
| Seasons | series with includeSeasonImages | same | series/{id}/season and includeSubresources |
| History | history and history/series with includeSeries and includeEpisode | same | series, season and episode scopes under history, includeSubresources |
| Rename preview | GET rename | also GET rename/bulk | both GET routes |
| Release push | ReleaseResource in, decisions array out | same | ReleasePushResource in, single resource out, ID route also present |
| Statistics | unavailable | unavailable | GET statistics |
| Paging | page, pageSize, sortKey, sortDirection, totalRecords, records | same | same envelope, inclusion flags differ |

Only send X-Api-Key as a header. A stable connection never requests v5. A preview needs a working v3 status and series lookup. Probe v5 status independently and require matching application, version and instance name. A blocked or mismatched preview route disables the optional reads. There is no v5 mutation path or retry on another version.

CompatibilityTests pins the two versions and exercises HTML, missing routes, a mismatched identity and an ambiguous write. This is contract evidence, not live verification. Native v5 writes, preview-only installations and automatic migration are not supported. Recheck both schemas, controllers, authorization and response fixtures against the next stable release before enabling new capabilities by default.

## Typed Swift client

`Client.send` takes a `SonarrEndpoint<Body, Response>`. The endpoint selects the verb, URL, argument names, request body and result. For example, Swift infers a paged queue response and a list of episodes from these requests.

```swift
let page = try await client.send(
    .getQueue(page: 1, pageSize: 30, includeSeries: true,
              seriesIds: [4, 8], protocol: .torrent, status: [.queued, .paused]))
let episodes = try await client.send(.getEpisode(episodeIds: [7, 9], includeEpisodeFile: true))
```

A write requires its matching body, such as `client.send(.putEpisodeMonitor(), body: .init(episodeIds: [7], monitored: true))` with `try await`. Use the feature methods for app workflows. They also check for stale edits, preserve unrecognized server fields, and apply the user's confirmation choices.

- [The pinned OpenAPI contract](https://github.com/Sonarr/Sonarr/blob/cab419ade8ac7fcab5bf80394ee492abd35d5f5a/src/Sonarr.Api.V3/openapi.json) defines 225 operations under `/api/v3`. The generator covers 224 of them, plus API information, GET and HEAD ping, and the calendar feed. `restoreUpload` streams the multipart backup separately because the schema omits its body. The browser login, logout and static file handlers are outside this client.
- Query arguments default to omission. Explicit false, zero, and empty strings survive. Lists use repeated keys. Model integers use the specified width. Path and query integers accept Swift `Int` and check the Int32 range before transport. Resource IDs stay numeric even for inherited PUT routes that describe the path parameter as a string.
- The spec marks no model properties required. Generated resources use optional properties, omit nil and read-only fields when encoding, and use `Wire` for untyped JSON. Keep the original payload for replacement edits that need explicit nulls or unknown fields. Commands with extra top-level arguments use feature-specific encoders. Replies without a documented JSON schema and HEAD replies return `Data`. The feature layer decodes its own required fields.
- Requests use the existing transport, key provider, cancellation and redirect protections. Ping is anonymous. Preview reads remain separately gated.

### Updating the contract

From `Packages/Sonarr`, run `python3 Tools/generate.py --check` to compare the checked-in Swift files with the pinned schema using Xcode's swift-format. Pass `--spec /path/to/openapi.json` for local verification. Package builds and tests use the checked-in files directly.

For a new stable release, review the upstream schema and controllers, update the revision, SHA-256 digest and version in the generator, then run `python3 Tools/generate.py` and `swift test`. Review the generated diff, especially new required fields, path types, enum values, non-JSON bodies and any endpoints without response schemas. Run the Sonarr-Package simulator tests before shipping. The migration changes no stored settings or credentials and can be reverted together with its callers.
