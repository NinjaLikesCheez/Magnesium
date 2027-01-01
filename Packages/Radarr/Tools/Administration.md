# Radarr: native coverage and verification boundaries

Open a **saved** Radarr connection → **Administration**. Unsaved connection edits disable this entry. Settings affect that Radarr server, not other installations or the appearance of Magnesium. The hub itself makes no requests. Use generated fixtures and isolated Keychain stores only for development.

## Route and capability matrix

The first column groups the [tagged web destinations](https://github.com/Radarr/Radarr/blob/v7.1.2.11103/frontend/src/App/AppRoutes.tsx) by purpose, not by navigation hierarchy. The right column names representative v3 resources, not arbitrary paths accepted from the web app. Both [pinned releases](README.md) use `/api/v3`. A route in the contract is **not** proof that a configured provider, platform or service supports every option.

| Web destination | Native entry | API families / scope |
| --- | --- | --- |
| `/`, `/movie/:titleSlug`, `/calendar` | Movies, detail and Calendar | movie, moviefile, mediacover, calendar; native identifiers instead of slugs |
| `/add/new`, `/add/import`, `/add/discover`, `/collections` | Movies actions | movie/lookup, movie, movie/import, rootfolder, importlist/movie, collection |
| `/activity/{history,queue,blocklist}` | History, Queue, Blocklist | history, queue, blocklist, manualimport; commands are tracked separately |
| `/wanted/{missing,cutoffunmet}` | Wanted | wanted, release, command |
| `/settings`, `/settings/mediamanagement`, `/settings/ui` | Connection → Administration → Media & Quality | config/naming and examples, config/mediamanagement, config/ui; server presentation only |
| `/settings/profiles` | Release Policies | qualityprofile, delayprofile and reorder, releaseprofile |
| `/settings/{quality,customformats,tags}` | Quality Sizes, Custom Formats, Tags | qualitydefinition, customformat, tag and auto-tag rules |
| `/settings/{indexers,downloadclients,connect}` | Providers and Remote Path Mappings | indexer, downloadclient, notification, config/indexer, config/downloadclient, remotepathmapping; browse only the Radarr filesystem |
| `/settings/{importlists,metadata}` | Import Lists & Metadata | importlist, exclusions, metadata, config/importlist, config/metadata |
| `/settings/general` | Host Settings | config/host; changing access can require reconnection |
| `/system/status` | Diagnostics | system/status, health, diskspace |
| `/system/{tasks,events,logs/files,updates}` | Server Operations | system/task, command, log, log/file, update, system/restart, system/shutdown |
| `/system/backup` | Backups & Restore | system/backup, command and config/host; the archive download uses an installation-relative `/backup/` path **outside** v3 |

Use `python3 -B Packages/Radarr/Tools/test_contract.py -k administration` for the offline 6/7 route check. The route test checks verbs and paths, not controller semantics, CSS, browser authentication, arbitrary plugin actions or all schema values. The native UI is not a web client. Do not copy web URLs into authenticated requests. Archive upload **starts restoration**; it is not a staging or preview step. No live restore, host shutdown, key rotation or upload belongs in the journey harness.

## Evidence and remaining acceptance (#281)

- `RadarrAdministrationJourneyTests` mounts the saved form, hub and mappings as separate native destinations. Its transport accepts only synthetic status, mapping and client reads. These are component captures, not tap automation.
- `AdministrationTests` covers authenticated path boundaries, multipart framing, ambiguous restore replies, CRUD routing and cross-platform mapping collisions. `MappingTests` covers stale row identity and lost writes. Treat a missing reply as unknown, not as permission to resend.
- For full acceptance retain separate evidence for the discovery-to-file journey (including rejected release and import repair), profile changes, failed restore recovery, cross-installation relaunch and Sonarr comparisons. Check VoiceOver, larger text and reduced motion on the affected destinations. A targeted administration run is not that acceptance gate. Keep #221 and #281 open until these checks are complete.
