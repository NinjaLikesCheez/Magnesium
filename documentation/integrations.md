# Integrations

On a fresh install, choose an integration. The grid button on each root screen switches between installed integrations in the user's order. **Manage Integrations** opens settings. Tap a row for feature settings and the rename button, or use **Edit** to reorder and remove rows. Removing the active row opens the first remaining integration. Removing the last one returns to the catalog.

## Ownership and lifetime

- [IntegrationCatalog.swift](../Sources/Magnesium/IntegrationCatalog.swift) is the app's composition point. It imports the UI products. The host knows how to display a catalog, select an installation, and present settings.
- [MagnesiumModule](../Packages/MagnesiumModule/Sources/MagnesiumModule) holds the shared contract. A definition has a stable module key, display metadata, an installation policy, and a lazy factory. An installation has a UUID and a unique user-facing name. Changing names or order preserves the session.
- The store serializes changes on the main actor. It saves installation IDs, module keys, display names, order and selection together in UserDefaults. The first launch checks migration metadata. An explicitly empty list stays empty. Invalid entries are skipped and missing selections fall back to the first available entry.
- Each installation constructs its feature once, on first use of its root or settings. Only the selected root is mounted. Switching replaces the navigation stack and cancels its SwiftUI tasks while retaining the installed session. Feature settings push onto the settings stack. Keep errors and deeper navigation local to the feature.
- Torrents remains a single integration with its existing server switcher. Saved server metadata opts existing users in on upgrade without reading credentials. Removing the integration leaves servers and Keychain entries intact. **Remove Server** in Torrent Settings remains the explicit deletion path. [TorrentRoot](../Packages/Torrent/Sources/TorrentUI/TorrentRoot.swift) owns restoration, onboarding, recovery, activation changes and foreground polling.

## Adding a service

1. Give the service a local Swift package, as in [Sonarr](../Packages/Sonarr/Package.swift). Keep the API library independent of UI and app state. The UI target uses its API and `MagnesiumModule` for host integration. Import `CommonUI` directly for reusable views. See [Where code belongs](../AGENTS.md#where-code-belongs) for target boundaries and examples.
2. Export a ModuleDefinition. Give the factory the installation UUID as the namespace for preferences and Keychain lookups. Keep the module key stable when replacing a preview. Support multiple installations only when their data can stay independent.
3. Implement MagnesiumFeatureModule. Return a root that includes the supplied switcher, typically via ModuleStack. Attach cancellable work to the root and keep network activity out of constructors. Use a separate settings view. Inject clients for tests.
4. Register the UI product in project.yml and the definition in IntegrationCatalog.swift. Regenerate with `xcodegen generate --spec project.yml`. Add feature tests to the test plan. Run `swift test --package-path Packages/MagnesiumModule` for lifecycle tests and the Magnesium scheme on an iOS simulator for the integrated plan.

## Design inputs and future work

[LunaSea's module list](https://github.com/jagandeepbrar/lunasea/blob/master/lunasea/lib/modules.dart) and [profiles](https://github.com/jagandeepbrar/lunasea/blob/master/lunasea/lib/database/models/profile.dart) separate feature availability from individual server details. [Helmarr](https://apps.apple.com/us/app/helmarr/id1638624921) offers customizable navigation. [Ruddarr](https://apps.apple.com/us/app/ruddarr/id6476240130) supports switching instances. Magnesium uses one ordered switcher so every installation stays accessible even with several servers of the same kind.

Lidarr and Prowlarr are previews with empty API targets. [LunaSea's wider feature set](https://github.com/jagandeepbrar/lunasea/blob/master/lunasea/README.md) suggests separate work for Usenet clients, indexer search, Tautulli, Wake on LAN, profiles, configuration backup and notifications. A future dashboard or shared calendar can aggregate data by installation ID without embedding another feature's navigation stack.

## Radarr connections

Radarr 6 and 7 both use `/api/v3`. The [offline contract checks](../Packages/Radarr/Tools/README.md) cover selected endpoints in 6.0.4.10291, 6.4.4.10685 and 7.1.2.11103, not every server build or live behavior. The 6 schema omits the credits response shape and lists 200 for movie creation despite the controller returning Created (201). Keep the client’s 201 check.

Existing `radarr` previews retain their installation IDs and open setup. The root and the host's settings stack share one session per installation. Test the connection before saving it. **Forget Connection** removes the local address and API key but keeps the installation and tab preferences. Removing the integration also clears those preferences. If Keychain cleanup fails, the installation stays available for retry. Neither action modifies Radarr.

Movies is the first tab. Add a `RadarrTab` case only with a working destination. The tab editor appears when there is more than one choice.

### Read-only iPhone gate (#229)

Run the Debug `MagnesiumTests/RadarrJourneyTests` suite before enabling writes. It is part of the Magnesium plan, not a standalone package test. The [hosted test](../Tests/RadarrJourneyTests.swift) mounts `AppView` in its own iPhone window and drives the installed SwiftUI models, not simulated taps. A Debug-only environment callback observes the models created by the real Radarr factory. The [test transport](../Tests/RadarrJourneyTransport.swift) owns the synthetic responses and generates the artwork. Neither fixture ships in the app.

1. Use a disposable working copy with an unused simulator bundle ID and telemetry disabled as in [factory/check.sh](../factory/check.sh). Include uncommitted tests. Use an empty iPhone 17 simulator with iOS 26, no saved connections, English and standard text size. Never point the test host at a personal installation.
2. From that copy, generate the project and run the focused gate. Use a fresh result path for each run. To run the integrated plan including the package suites, repeat without `-only-testing` and with a different result path.

```sh
xcodegen generate --spec project.yml
xcodebuild test -project Magnesium.xcodeproj -scheme Magnesium -testPlan Magnesium \
  -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
  -jobs 2 -parallel-testing-enabled NO -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  -only-testing:MagnesiumTests/RadarrJourneyTests -resultBundlePath Journey.xcresult
xcrun xcresulttool export attachments --path Journey.xcresult --output-path JourneyAttachments
```

3. Inspect the numbered window captures in the test report. Both setups must be blank before credential entry. Amber shows **Solar Orchard** with an orange poster; Blue shows **Lunar Harbour** with a blue poster. Both use movie 7 and the same unversioned artwork routes. Amber retains its library offline, recovers on refresh and retries a single failed extras read. A suspended Amber detail request finishes only after switching to Blue and observing cancellation. Blue must still show its own detail. Sonarr opens its unconfigured root using its own vault account, then switching back restores Amber. Relaunch here means rebuilding the store, factories, sessions and window content against the same isolated defaults and in-memory Keychain, not restarting the OS process. Blue must reopen first, then Amber; check both details again.
4. Inspect `amber.txt` and `blue.txt`. Each records accepted requests in arrival order, including retries. The required set below is an allowlist, **not** evidence of a run. Concurrent section order may vary. The transport checks the installation's generated credential, exact endpoint, query, headers and empty body before recording only the method and canonical path. Any rejection fails the test even if the UI recovers. No network fallback. Review only synthetic PNGs and these two text attachments for sharing, never the whole result bundle.

```text
GET /api/v3/system/status
GET /api/v3/movie
GET /api/v3/movie/7
GET /api/v3/moviefile
GET /api/v3/credit
GET /api/v3/extrafile
GET /api/v3/mediacover/7/poster.jpg
GET /api/v3/mediacover/7/fanart.jpg
```

## Integration artwork

Each UI package bundles its own original PNGs. The images are unmodified copies from the upstream projects, linked here at the exact revisions used. Radarr supplies separate artwork for dark backgrounds. Torrents uses Deluge’s logo while Deluge is the supported client.

| Integration | Source image | Project license |
| --- | --- | --- |
| Sonarr | [Logo/256.png](https://github.com/Sonarr/Sonarr/blob/f8e9c8e6c363f4d8a225332f772afcff858f1109/Logo/256.png) | [License](https://github.com/Sonarr/Sonarr/blob/f8e9c8e6c363f4d8a225332f772afcff858f1109/LICENSE.md) |
| Radarr | [Logo/256.png](https://github.com/Radarr/Radarr/blob/165227518482f001ed3a18c86175e2a12072b9cb/Logo/256.png) | [License](https://github.com/Radarr/Radarr/blob/165227518482f001ed3a18c86175e2a12072b9cb/LICENSE) |
| Radarr (dark) | [frontend/src/Content/Images/logo.png](https://github.com/Radarr/Radarr/blob/165227518482f001ed3a18c86175e2a12072b9cb/frontend/src/Content/Images/logo.png) | [License](https://github.com/Radarr/Radarr/blob/165227518482f001ed3a18c86175e2a12072b9cb/LICENSE) |
| Lidarr | [Logo/256.png](https://github.com/Lidarr/Lidarr/blob/f6025269321d67784e22215ec97e108a37d8099c/Logo/256.png) | [License](https://github.com/Lidarr/Lidarr/blob/f6025269321d67784e22215ec97e108a37d8099c/LICENSE.md) |
| Prowlarr | [Logo/256.png](https://github.com/Prowlarr/Prowlarr/blob/0317c7b22fd784744c7663fdbaaa629a0cd316d3/Logo/256.png) | [License](https://github.com/Prowlarr/Prowlarr/blob/0317c7b22fd784744c7663fdbaaa629a0cd316d3/LICENSE) |
| Deluge | [deluge/ui/data/icons/hicolor/256x256/apps/deluge.png](https://github.com/deluge-torrent/deluge/blob/41a41fcd9fe19a10dbe1aaba47fd03c739212319/deluge/ui/data/icons/hicolor/256x256/apps/deluge.png) | [License](https://github.com/deluge-torrent/deluge/blob/41a41fcd9fe19a10dbe1aaba47fd03c739212319/LICENSE) |

## Sonarr connections

Each installation stores its URL (including proxy prefix) and API key as one Keychain record.
Test the draft and check the returned instance before saving. Forget clears that record but
keeps the integration. Removal clears it before dropping the UUID. If Keychain is locked,
the installation stays available for retry. Neither action modifies Sonarr.

### Sonarr search interaction notes (#113 and #114)

Keep a tap on a season for expanding its episodes and a tap on an episode for navigation.
When search lands, give each eligible row a visible More menu with named actions and
VoiceOver labels. Show the same actions on long press. On compact screens, a trailing
swipe can offer Interactive Search, with full swipe disabled. Never start a download
from a gesture alone. Keep the actions out of menus until they work.

- #114: Interactive Search opens ranked releases for that episode or season without grabbing anything.
- #113: Automatic Search asks Sonarr to choose. Show the server and scope before running a broad
  search, prevent repeat submissions, and distinguish command completion from a grab.
- #105 owns editing the monitoring indicators. Keep them read-only until then.
