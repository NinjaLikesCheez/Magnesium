# Magnesium test suite

## Run the full check

From the repository root on macOS, install Xcode with an iPhone 17 simulator runtime, XcodeGen and SwiftLint. Then run

```bash
./factory/check.sh
```

The [factory check](../factory/extensions/check.md) lints a temporary copy, generates the project, verifies first launch on a disposable simulator and runs the [Magnesium test plan](../Magnesium.xctestplan). Look for `Magnesium checks passed`. Xcode may require approval for changed package macros before it can build.

## Check CI selection without Xcode

Run `python3 -m unittest discover -s .github/ci` for the selector regressions, including the PR #352 replay.
Use `python3 .github/ci/select_tests.py origin/main` to inspect the jobs for a committed branch against that tree.
CI compares the tested merge commit to its first parent; manual runs and unavailable push bases use full coverage.
Shared configuration changes also use full coverage unless the project and plan diff only adds an integration.
Edits to files containing free-standing tests run the hosted bundle so new functions aren't silently omitted.

Keep package dependencies and hosted test identifiers in [the selector](../.github/ci/select_tests.py) in sync with
manifests, the app test plan and Swift Testing declarations. Add a path regression for new wiring. The app test action
builds the host and runs selected registered package targets once. Test-only package edits use standalone schemes.
Sonarr platform builds follow production dependencies, not edits to Sonarr tests.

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
  -only-testing:MagnesiumTests/FormattersTests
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
