# AGENTS.md

This file provides guidance to AI coding agents when working with code in this repository.

## Product

Magnesium is a SwiftUI client for people managing remote Deluge and qBittorrent daemons. Downloads stay on the server. The app and test host target iOS 26 in `project.yml`. The packages also declare macOS, tvOS and visionOS 26. Check the actual target before assuming a platform builds.

The codebase is mid-migration from a monolithic app target into standalone Swift packages (see git history: "Continue migration to modules", "Start extracting UI portions", "Start reworking the App startup flow"). Expect some duplication and half-finished cleanup — see "Known In-Progress State" below before assuming something is dead code.

## Design

Reuse the existing SwiftUI controls and adapt navigation to the size class. Preserve list identity during refresh and keep errors independent of the current destination. See [design checks](factory/extensions/design.md) for UI changes.

## Security

Treat server credentials, hostnames, torrent names and paths as private. Keep secrets in Keychain and out of server JSON, fixtures, logs and Sentry events. Use synthetic data for screenshots. The app permits HTTP for remote daemons, so never assume transport is encrypted. The simulator check exercises local behavior only.

## OpenFactory

Use the [roles](factory/roles/) and the relevant [workflow](factory/workflows/) for changes. The lead scopes work, the builder implements and tests it, and an independent reviewer checks it. Audit this setup with `npx --yes @agentlylabs/openfactory@1.22.0 audit` (Node 18+). The audit checks the instructions. Run the app check separately.

In Codex, request the `lead`, `builder` or `reviewer` subagent by name. Their [Codex definitions](.codex/agents/) and [Claude Code definitions](.claude/agents/) share the same role pages. The lead and reviewer must leave files unchanged. Codex subagents inherit the parent session’s permissions.

OpenFactory starts each workflow in a worktree from committed files. Once the setup is committed, a maintainer can use separate Codex sessions for implementation and review with the following command.

```bash
npx --yes @agentlylabs/openfactory@1.22.0 run "Describe the expected behavior" --workflow bug --with codex --review-with codex
```

For a Claude Code review, use `--review-with claude-code`. Choose installed, signed-in workers. The workflow stops for the maintainer's decision.

## Ask first

Local reads, edits within scope, builds and tests with disposable data can proceed. Ask before contacting live daemons, deleting torrents or data, using signing credentials, deploying to devices, publishing, sending messages, changing access, connecting services, scheduling work or spending money.

## Check your work

Run `./factory/check.sh` on macOS with Xcode, an iPhone 17 simulator runtime, XcodeGen and SwiftLint. It lints, generates a temporary project, checks first launch on a disposable simulator and runs the Magnesium test plan. Success ends with `Magnesium checks passed`. See [the check](factory/extensions/check.md) for details.

Keep Keychain data out of encoded servers, update progress in place for matching hashes and count only downloading and seeding torrents as active. First launch must show “Add your first torrent client” and offer only “Add Deluge Server”. Add regression coverage for changed behavior. Investigate failures and rerun after fixing the cause. Never weaken a test to pass.

## Code Review Rules

A second agent in a fresh session reviews every change before merge, including small fixes. Check for credential leaks, incorrect daemon mappings, lost identity on refresh, unintended deletions and navigation regressions. Report the failing case and file location. Leave formatting to the linters. State who reviewed the change or say “Not reviewed”.

After opening a pull request, fix failed checks and address review comments until all checks pass and findings are resolved. The maintainer decides every merge. Releases require separate approval.

When a correction, review or failed check reveals missing guidance, update the relevant instructions in the same change.

## Common Development Commands

### Project Generation
```bash
# Regenerate Magnesium.xcodeproj from project.yml — required after changing dependencies/targets
xcodegen generate --spec project.yml
```

### Building and testing

The shared scheme is `Magnesium`. The hosted `MagnesiumTests` bundle runs through that scheme. For direct runs, configure a development bundle ID using `config/Signing.xcconfig.template`. The factory check supplies a disposable ID and disables Sentry in its temporary copy.

```bash
xcodebuild build -project Magnesium.xcodeproj -scheme Magnesium -destination 'generic/platform=iOS Simulator'
xcodebuild test -project Magnesium.xcodeproj -scheme Magnesium -testPlan Magnesium -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest'
```

Append `-only-testing:MagnesiumTests/FormattersTests` for one suite. For package tests use the iOS simulator schemes from [CI](.github/workflows/ci.yml) in each package directory. Some SwiftUI APIs are unavailable to native macOS `swift test`.

### Code Quality
```bash
# Format (120-char lines, tab indentation — see .swift-format)
xcrun swift-format format --recursive --in-place Sources/ Tests/ Packages/*/Sources Packages/*/Tests

# Lint (trailing_comma rule disabled — see .swiftlint.yml)
swiftlint
```

## Architecture

### Package layout

The app target (`Sources/Magnesium`) depends on local SwiftPM packages under `Packages/` plus remote packages declared in `project.yml`:

- **`Packages/Common`** — cross-cutting utilities with no torrent-domain knowledge: `Keychain`/`SystemKeychain` abstractions, `Formatters`, `VisualError` protocol, `EnvironmentKeys`, and a `CommonUI` product (`Panel`/`PanelCard`, `ErrorView`) used for error presentation.
- **`Packages/MagnesiumModule`** — currently a near-empty scaffold module; other packages depend on it but it holds little logic yet.
- **`Packages/NeuRelease`** — offline release-name parser. See its README for the pinned native sources, model and import procedure.
- **`Packages/Torrent`** — the bulk of torrent domain logic and UI, split into fine-grained targets (see below). The app uses its `TorrentUI` product.

Remote dependencies (`project.yml` / `Packages/Torrent/Package.swift`): `Deluge-Swift`, `QBittorrent-Swift`, `swift-navigation` (`SwiftNavigation`/`SwiftUINavigation`, navigation — see Navigation System below), `ObservableDefaults`, `swift-log`, `sentry-cocoa`. `Deluge` and `QBittorrent` client packages are the same author's sibling repos. The older custom `Router` package that navigation used to run on has been fully removed — see Navigation System below.

### `Packages/Torrent` internal targets

Layered dependency chain, each target only depends on the ones below it:
```
TorrentUI
 ├─ TorrentManager ─ TorrentSession
 └─ TorrentSession ─ TorrentCore, TorrentPreferences, TorrentMapping (+ Deluge/QBittorrent clients)
      TorrentMapping ─ TorrentCore (+ Deluge/QBittorrent clients)
      TorrentPreferences ─ TorrentCore (+ ObservableDefaults)
      TorrentCore ─ Common
```
- **TorrentCore**: protocol-agnostic domain models (`StandardTorrent`, `StandardTorrentState`, `StandardLabel`, `TorrentServer`, filter/sort option types).
- **TorrentMapping**: converts wire-format models from the Deluge/qBittorrent client libraries into `StandardTorrent`/`StandardLabel` (see `Deluge/` and `qBittorrent/` subfolders and `TorrentMapper.swift`).
- **TorrentSession**: `TorrentSessionProtocol`/`TorrentClient` — abstracts an active connection to a specific daemon; `TorrentClientActing`-style protocol lets `Deluge`/`QBittorrent` implementations be swapped behind one interface.
- **TorrentPreferences**: persisted torrent-related settings (uses `ObservableDefaults`).
- **TorrentManager**: owns the live torrent collection, refresh timer, and torrent actions (pause/resume/delete), doing in-place updates so SwiftUI bindings survive refresh cycles.
- **TorrentUI**: all SwiftUI views/flows for onboarding, settings, and the torrent list/detail screens, using the swift-navigation pattern below.

### Navigation system (swift-navigation)

Navigation uses [pointfreeco/swift-navigation](https://github.com/pointfreeco/swift-navigation) (`SwiftNavigation`/`SwiftUINavigation`), documented in full in [documentation/navigation.md](documentation/navigation.md). Use the **swift-navigation** skill for general library anti-patterns (the two-enum split, `Identifiable` payloads, item- vs. array-based navigation) when writing or reviewing this code. Core shape:

- Each view that owns navigation state defines its **own nested `Model`** (`@Observable final class`, usually named `Model`, nested as an `extension` on the owning view or Flow) — there is **no single shared `<Feature>Model.swift` file**. Examples:
  - `TorrentListView.Model` — nested directly in [TorrentListView.swift](Packages/Torrent/Sources/TorrentUI/TorrentList/TorrentListView.swift), used by the Flow at the top of the stack.
  - `TorrentSettingsListView.Model` owns the add and edit destinations. The settings flow supplies the session and preferences. Prefer this per-view-model chaining over `NavigationStack(path:)` + `.navigationDestination(for:)` when the "multi-level" need is really just "each screen pushes the next" — reserve the array/path form for when the same screen type can recur at arbitrary depth.
- Every model splits presentation state **by surface, not by feature**: a `destination` property (`@CasePathable enum Destination`) for push targets driving `.navigationDestination(item:)`, and a separate `error` property (`@CasePathable enum Error`) for modal/panel error state driving `.panel(item:)` (see Error handling below) — never one enum covering both. This keeps each presentation modifier's switch exhaustive over only its own cases, and means an error can appear without silently popping whatever's pushed, since the two are independent optionals.
- `Error` enum cases get `Identifiable` via `var id: Self { self }` on the enum itself rather than a wrapper type, since the cases are already `Hashable`.
- There are no `push`/`pop`/`presentError`/`dismissError` wrapper methods — call sites assign the model's property directly (`model.destination = .foo`, `model.destination = nil`).
- The migration off the older custom `Router` package is complete; all navigation now follows this pattern.

### Error handling

Documented in [documentation/error_handling.md](documentation/error_handling.md). Any error shown to the user must conform to `VisualError` (in `Packages/Common`), which supplies `title`/`systemName`/`subtitle` for presentation. User-facing errors are wrapped in a feature's `Error` enum (nested on that feature's `Model`, see Navigation System above) and rendered via `ErrorPanelCard`/`panel(item:)` — always route errors through this mechanism rather than presenting ad hoc alerts.

### Dependency injection: `Current`

`Sources/Magnesium/Preferences/Environment.swift` defines `AppEnvironment` (torrent client factories, preferences, keychain, locale, calendar) and a global `Current` instance — mutable in `DEBUG` builds for test/dependency substitution, immutable in release. This file is explicitly marked `// TODO: remove all of this...` in-source — it's being phased out as more state moves into the package layer; don't extend it without checking whether the intended replacement already exists in `Packages/Torrent/Sources/TorrentSession` or `TorrentPreferences`.

### Known in-progress state

- App settings live in `Sources/Magnesium/Features/Settings/`. Server configuration and credentials are handled by the Torrent package. Edit server forms in `Packages/Torrent/Sources/TorrentUI/Settings/`.
- Follow `MagnesiumApp.swift`, `AppView.swift` and `AppState.swift` for startup. The active torrent module determines whether onboarding appears.
- The navigation migration to swift-navigation (see Navigation System above) is now complete across the whole codebase, and the `Router` package dependency has been removed entirely. If you see a reference to it, it's likely stale — check first rather than assuming any feature still uses it.

## Code Style

- **Formatting**: `swift-format`, 120-char lines, tab indentation (tab width 2), `OrderedImports` enabled — config in `.swift-format`.
- **Linting**: SwiftLint with `trailing_comma` disabled — config in `.swiftlint.yml`.
- Prefer functional style and existing patterns in the codebase over new abstractions; don't remove comments unless the change makes them inaccurate (see `.cursor/rules/swiftui.mdc`).

## Testing

Full conventions in [Tests/README.md](Tests/README.md). Highlights:

- Framework is **Swift Testing** (`@Suite`/`@Test`/`#expect`), not XCTest.
- Coverage targets: 95%+ models, 90%+ utilities, 85%+ business logic, 80%+ overall. Critical paths requiring 90%+: `StandardTorrent`, `TorrentMapper`, `TorrentManager`, `TorrentSession`.
- `Packages/Torrent/Sources/TorrentTestSupport/Utilities/TestDataFactory.swift` is the standard way to construct test fixtures (`TestDataFactory.createStandardTorrent(...)`) — use it instead of hand-building models.
- `Packages/Torrent/Sources/TorrentTestSupport/Mocks/` holds the mock client and session. Use isolated preferences and test keychains. Substitute app dependencies through `Current` where applicable.
