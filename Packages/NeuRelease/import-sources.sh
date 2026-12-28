#!/bin/bash
# Run with clean checkouts of the upstream releases. No network access at build time.
set -euo pipefail
neu=$(cd "${1:?expected a NeuRelease checkout at v0.3.0}" && pwd)
pcre=$(cd "${2:?expected a PCRE2 checkout at pcre2-10.50}" && pwd)
test "$(git -C "$neu" rev-parse HEAD)" = bb53c9cd985f1867579d39e8f82a901aac47898b
test "$(git -C "$pcre" rev-parse HEAD)" = 0553d50c83f3862d5100518110f83ff7f7fe3e49
test -z "$(git -C "$neu" status --porcelain)"
test -z "$(git -C "$pcre" status --porcelain)"

cd "$(dirname "$0")"
resources=Sources/NeuRelease/Resources
mkdir -p "$resources" Vendor/NeuRelease Vendor/PCRE2/include
cp -R "$neu"/{src,include} Vendor/NeuRelease/
# The bundled model uses Movie (11) and Series (12), beyond Other (10).
sed -i '' 's/"content_kind", ContentKind::Other,/"content_kind", ContentKind::Series,/' \
	Vendor/NeuRelease/src/model/segmenter.cpp
cp -R "$neu/model" "$resources/"
cp "$neu/LICENSE" "$resources/NeuRelease-LICENSE.txt"
cp "$pcre/LICENCE.md" "$resources/PCRE2-LICENCE.md"

# PCRE2's non-Autotools build, using the core library file list from CMake.
sed -n '/^  PCRE2_SOURCES$/,/^)/s|^  \(src/.*\.c\)$|\1|p' "$pcre/CMakeLists.txt" |
while read -r file; do
	cp "$pcre/$file" Vendor/PCRE2/
done
cp "$pcre"/src/pcre2_{compile,internal,intmodedep,jit_match_inc,jit_misc_inc,ucp,ucptables_inc,util}.h Vendor/PCRE2/
cp "$pcre/src/config.h.generic" Vendor/PCRE2/config.h
cp "$pcre/src/pcre2.h.generic" Vendor/PCRE2/include/pcre2.h
cp "$pcre/src/pcre2_chartables.c.dist" Vendor/PCRE2/pcre2_chartables.c
