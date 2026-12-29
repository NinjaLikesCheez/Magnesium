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
