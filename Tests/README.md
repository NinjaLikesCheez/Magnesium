# Magnesium test suite

## Run the full check

From the repository root on macOS, install Xcode with an iPhone 17 simulator runtime, XcodeGen and SwiftLint. Then run

```bash
./factory/check.sh
```

The [factory check](../factory/extensions/check.md) lints a temporary copy, generates the project, verifies first launch on a disposable simulator and runs the [Magnesium test plan](../Magnesium.xctestplan). Look for `Magnesium checks passed`. Xcode may require approval for changed package macros before it can build.

## Check CI selection without Xcode

Use Python 3.12+ in a virtual environment and Ruby (standard YAML library). From the repository root run
`python3 -m pip install --only-binary=:all: -r .github/ci/requirements.txt`, then
`python3 -m unittest discover -s .github/ci`. Inspect a committed branch with
`python3 .github/ci/select_tests.py origin/main`.

### Swift Testing categories

A change inside an existing zero-argument `@Test` can select that test alone. For production code,
[impact.py](../.github/ci/impact.py) maps reviewed feature files and method bodies to Swift Testing tags.
Define the same `@Tag` on `Testing.Tag` in each consuming test target and attach `.tags(.featureName)` to
an entire suite (including parameterized cases) or a zero-argument test. Multiple tags may share a `.tags(...)`
trait. Tag the enclosing suite for parameterized tests: a directly tagged parameterized method disables
narrowing for its category. Keep replay inputs in synthetic fixtures, not exact strings from live sources.
The Linux selector reads these
attributes and emits ordinary `-only-testing:` identifiers. It does not build a Swift dependency graph.

When adding consumers, update their tags, required targets and selector regressions together. Avoid mapping
shared files. A helper, signature, unsupported test shape, missing required target or unrecognized boundary
keeps the existing target-level selection. A broader target always covers narrower filters in a mixed diff.
Use a manual workflow dispatch for full coverage.

When adding an integration, update [the selector](../.github/ci/select_tests.py) and the app test plan together.
Add regression cases for its package sources, shared dependencies and hosted tests. Verify that unrelated suites
are absent and that non-registration changes to shared configuration still select full coverage.

### CI build scope and timing

Run formatter-only checks from `Packages/Common` with `-scheme Common -only-testing:CommonTests/FormattersTests`.
The suite uses Common and Foundation, not the app, its catalog, or feature products. Keep UIKit host journeys
and the live catalog check in the app. A moved test must retain its assertions and run in its destination.

Only the coordinated SwiftSyntax 601.0.1 → 602.0.0 pin change is recognized as a compiler-support migration.
The app compiles the macro consumers; focused tests exercise the catalog, preferences and Sonarr. Other shared
lockfile changes retain full selection. Check for MacroSupport in the build log and compare SwiftSyntax source
compile lines. A matching download alone does not prove that the build used it.

CI starts the simulator during package resolution instead of before Xcode initialization. Compare elapsed times
from Xcode startup to graph creation and first test against the same job type. The build summary lists inclusive
target durations; overlapping targets cannot be added to estimate wall time. Use Xcode's cacheable-task total,
not the number of repeated diagnostic lines. Keep raw logs and simulator data off published artifacts.

Torrent internals and list edits run in the package with downstream consumers. Module registration,
resources, preferences and app changes retain hosted coverage. Single-product checks use the product
scheme where available. The runner temporarily filters the app or Torrent test plan to selected bundles,
keeps required product dependencies and restores the original plan. It preboots one iPhone simulator.

Compare the actual target graph, boot elapsed time, compiler hit/miss remarks and test-run timestamps
in the job log. A restored Actions cache is not proof of compiler reuse. Do not upload raw result bundles
or simulator logs. Never count zero passing tests as evidence of a successful selection.

## Run a focused test

The repository root has no Swift package manifest. Use an iOS simulator because some SwiftUI APIs are unavailable on macOS. To run the Torrent core model suite from the repository root, use

```bash
(
  cd Packages/Torrent &&
  xcodebuild test -scheme Torrent-Package \
    -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
    -only-testing:TorrentCoreTests/StandardTorrentTests
)
```

Omit `-only-testing` to run the entire package. Add `-enableCodeCoverage YES` to collect coverage. The [CI matrix](../.github/workflows/ci.yml) pairs each package directory with its scheme.

| Working directory | Scheme | Test targets |
| --- | --- | --- |
| [Packages/Common](../Packages/Common/) | `Common-Package` | `CommonTests`, `CommonUITests` |
| [Packages/MagnesiumModule](../Packages/MagnesiumModule/) | `MagnesiumModule` | `MagnesiumModuleTests` |
| [Packages/Torrent](../Packages/Torrent/) | `Torrent-Package` | `TorrentCoreTests`, `TorrentManagerTests`, `TorrentMappingTests`, `TorrentPreferencesTests`, `TorrentSessionTests`, `TorrentUITests` |

The [app tests](./) run inside the Magnesium app. For direct runs, configure a development bundle ID in `config/Signing.xcconfig` using the [template](../config/Signing.xcconfig.template). From the repository root, run

```bash
xcodegen generate --spec project.yml
xcodebuild test -project Magnesium.xcodeproj -scheme Magnesium -testPlan Magnesium \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
  -only-testing:MagnesiumTests/IntegrationLifecycleTests
```

In Xcode, select the Magnesium scheme and an iPhone simulator. Use ⌘U for the full plan or the Test navigator for individual tests. Open the Report navigator to inspect coverage.

## Test Conventions

### Naming Conventions

#### Test Files
- Format: `[ClassName]Tests.swift`
- Example: `StandardTorrentTests.swift`

#### Test Suites
- Use descriptive names with `@Suite` attribute
- Group related tests logically
- Example: `@Suite("StandardTorrent Tests")`

#### Test Methods
- Use descriptive names that explain the scenario
- Format: `@Test("Description of what is being tested")`
- Example: `@Test("StandardTorrent initialization with all properties")`

### Fixtures and isolation

Use Swift Testing and arrange synthetic inputs, exercise the behavior and assert the result with `#expect`. Use `async throws` for operations that can suspend and fail. Parameterize cases with `@Test(arguments:)` when the assertions are identical.

In Torrent test targets that depend on `TorrentTestSupport`, use the [factory](../Packages/Torrent/Sources/TorrentTestSupport/Utilities/TestDataFactory.swift) through `@testable import TorrentTestSupport`. For example, inside a main-actor test, create a fixture with `TestDataFactory.createStandardTorrent(name: "Example", progress: 0.25)`.

For manager tests, inject [MockTorrentSession and MockTorrentClient](../Packages/Torrent/Sources/TorrentTestSupport/Mocks/). Use an isolated UserDefaults suite and an in-memory keychain. Disable automatic refresh when asserting manual call counts so a timer cannot change the result under CI load. See [TorrentManagerTests](../Packages/Torrent/Tests/TorrentManagerTests/TorrentManagerTests.swift) for setup and cleanup.

### Documentation Standards

#### Test Documentation
- Add inline comments for complex test scenarios
- Explain the purpose of non-obvious test setup
- Document expected behavior for edge cases

#### Mock Documentation
- Document mock behavior and limitations
- Explain configuration options
- Provide usage examples

## Coverage Goals

### Target Coverage Levels
- **Models**: 95%+ (critical for data integrity)
- **Utilities**: 90%+ (high-use components)
- **Business Logic**: 85%+ (complex logic paths)
- **Overall Target**: 80%+ code coverage

### Critical Paths
The following components require 90%+ coverage:
- StandardTorrent model and computed properties
- TorrentMapper filtering and sorting
- TorrentManager business logic
- TorrentSession management and error handling

## Best Practices

### Test Independence
- Each test should run independently
- Use fresh test data for each test
- Clean up resources after tests

### Error Testing
- Test both success and failure scenarios
- Verify appropriate error types are thrown
- Test error recovery behavior

### Performance Testing
- Set realistic performance expectations
- Test with representative data sizes
- Monitor memory usage in performance tests

### Maintainability
- Keep tests simple and focused
- Avoid testing implementation details
- Update tests when requirements change

## Troubleshooting

### Common Issues
1. **Flaky Tests**: Ensure tests don't depend on timing or external state
2. **Slow Tests**: Use mocks instead of real dependencies
3. **Coverage Gaps**: Review untested code paths and add targeted tests

### Debugging Tests
- Use `print()` statements for debugging test failures
- Set breakpoints in test methods
- Use Xcode's test failure debugging features

## Contributing

When adding new tests:
1. Follow the established naming conventions
2. Add appropriate documentation
3. Ensure tests are independent and reliable
4. Update this README if adding new test categories
5. Maintain the target coverage levels

## Resources

- [Swift Testing Documentation](https://developer.apple.com/documentation/testing)
- [Swift Testing Migration Guide](https://developer.apple.com/documentation/testing/migratingfromxctest)
- [Testing Best Practices](https://developer.apple.com/documentation/xcode/testing-your-apps-in-xcode)
