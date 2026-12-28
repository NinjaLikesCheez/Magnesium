# NeuRelease

Magnesium links this local Swift package for offline release-name parsing. No app
feature calls it yet. The model adds about 5.2 MiB to the uncompressed app and
loads when you create a parser.

```swift
import NeuRelease

let parser = try ReleaseParser()
let release = try parser.parse("Lunar.Harbor.S02E03.1080p.WEB-DL.H264-EXAMPLE")
// release.title == "Lunar Harbor", release.season == 2, release.episode == 3
```

Construction and parsing are synchronous. Reuse an instance on a single actor
away from the main actor for bulk work. The returned values are independent of
the parser. Missing fields are nil. A degraded result means the model fell back
to title and year heuristics. Keep names and results out of logs and telemetry.

## Reproducing the native sources

[NeuRelease v0.3.0](https://github.com/bonejay/neurelease/tree/v0.3.0) ships a
C API over C++23. The package builds that source with the 8-bit Unicode
interpreter from [PCRE2 10.50](https://github.com/PCRE2Project/pcre2/tree/pcre2-10.50).
JIT is disabled. The model, manifest and both licenses ship as SwiftPM resources.
No build-time download, Python, CMake or system PCRE2 is required.

From this directory, pass clean checkouts of those tags to the import script.
It verifies the commit IDs and copies the source files and model. The two
Clang module maps are maintained here. The script applies one local change to
`segmenter.cpp` so vocabulary validation allocates space through `ContentKind::Series`
(12). Upstream stops at `Other` (10), which causes a bounds failure while
loading the supplied model.

```sh
./import-sources.sh /path/to/neurelease /path/to/pcre2
swift test
```

For an upgrade, update the pinned revisions, check the source list and model
manifest, and recheck whether the local fix is needed. Run the NeuRelease
scheme on an iPhone simulator as well as the native tests.
