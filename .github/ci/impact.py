"""Refine only reviewed Swift boundaries. Return None to keep the target-level plan."""
from collections import Counter, defaultdict
from pathlib import Path
import re
import subprocess

from tree_sitter import Language, Parser
import tree_sitter_swift

PARSER = Parser(Language(tree_sitter_swift.language()))
STORE = "Packages/MagnesiumModule/Sources/MagnesiumModule/IntegrationStore.swift"
MANAGER = "Packages/Torrent/Sources/TorrentManager/TorrentManager.swift"
METHODS = {
    STORE: {"IntegrationStore/canRename": "integrationRename", "IntegrationStore/rename": "integrationRename"},
    MANAGER: {"TorrentManager/verify": "torrentVerify", "TorrentManager/updateTrackers": "torrentTrackers"},
}
# Consumers include cross-target tests. UI edits need not run the API's own tests.
FILES = {
    "RadarrAPI/ReleaseCalendar": "radarrCalendar",
    "RadarrUI/ReleaseCalendar": "radarrCalendar",
    "RadarrUI/ReleaseCalendarModel": "radarrCalendar",
    "RadarrAPI/ServerBackup": "radarrRecovery",
    "RadarrAPI/BackupArchive": "radarrRecovery",
    "RadarrUI/BackupRecovery": "radarrRecovery",
    "RadarrUI/BackupRecoveryModel": "radarrRecovery",
    "SonarrAPI/Calendar": "sonarrSchedule",
    "SonarrUI/Schedule": "sonarrSchedule",
    "SonarrUI/ScheduleView": "sonarrSchedule",
    "SonarrUI/ScheduleExport": "sonarrSchedule",
}
REQUIRED = {
    "integrationRename": {"MagnesiumModuleTests", "RadarrUITests", "SonarrUITests", "MagnesiumTests"},
    "radarrCalendar": {"RadarrAPITests", "RadarrUITests", "MagnesiumTests"},
    "radarrRecovery": {"RadarrAPITests", "RadarrUITests"},
    "sonarrSchedule": {"SonarrAPITests", "SonarrUITests"},
    "torrentVerify": {"TorrentManagerTests"},
    "torrentTrackers": {"TorrentManagerTests"},
}


def declarations(source):
    tree = PARSER.parse(source)
    if tree.root_node.has_error:
        raise ValueError("unsupported Swift syntax")

    def visit(parent, prefix):
        for node in parent.named_children:
            if node.type not in ("class_declaration", "function_declaration"):
                continue
            name = node.child_by_field_name("name")
            body = node.child_by_field_name("body")
            if not name or not body or not re.fullmatch(rb"[A-Za-z_]\w*", name.text):
                continue
            key = prefix + name.text.decode()
            modifiers = next((child for child in node.named_children if child.type == "modifiers"), None)
            attrs = [a.text for a in modifiers.named_children if a.type == "attribute"] if modifiers else []
            if node.type == "class_declaration":
                if any(a.startswith(b"@Suite") for a in attrs):
                    yield key, node, attrs
                yield from visit(body, key + "/")
            elif not any(c.type == "parameter" for c in node.named_children):
                if any(a.startswith(b"@Test") for a in attrs):
                    yield key + "()", node, attrs
            if node.type == "function_declaration" and not any(a.startswith(b"@Test") for a in attrs):
                yield key, node, attrs

    yield from visit(tree.root_node, "")


def target(path):
    parts = Path(path).parts
    if parts[0] == "Tests":
        return "MagnesiumTests"
    if len(parts) >= 5 and parts[0] == "Packages" and parts[2] == "Tests":
        return parts[3]
    return None


def tagged(root):
    index = defaultdict(set)
    missing = Counter()
    category = re.compile(rb"\b(?:" + b"|".join(name.encode() for name in REQUIRED) + rb")\b")
    for folder in [root / "Tests", *(root / "Packages").glob("*/Tests")]:
        for file in folder.rglob("*.swift"):
            data = file.read_bytes()
            if b"tags" not in data or not category.search(data):
                continue
            # Count independently of declaration discovery. A parameterized test
            # or unsupported attribute must not disappear behind a tagged sibling.
            missing.update(category.findall(data))
            for key, _, attrs in declarations(data):
                for attr in attrs:
                    if attr.startswith((b"@Test(", b"@Suite(")):
                        for args in re.findall(rb"\.tags\s*\(([^()]*)\)", attr):
                            for tag in category.findall(args):
                                missing[tag] -= 1
                                index[tag.decode()].add(target(file.relative_to(root)) + "/" + key)
    for tag, count in missing.items():
        if count:
            index.pop(tag.decode(), None)
    return index


def snapshot(source, methods):
    # Compare everything outside the accepted regions byte-for-byte. Changes to
    # shared setup, helpers, signatures or unrecognised syntax keep broad coverage.
    regions = {}
    outline = bytearray(source)
    for key, node, attrs in reversed(list(declarations(source))):
        if methods:
            if key not in methods:
                continue
            node = node.child_by_field_name("body")
        elif not key.endswith("()"):
            continue
        if key in regions:
            raise ValueError("ambiguous declaration")
        regions[key] = node.text
        if not methods:
            node = node.child_by_field_name("body")
        outline[node.start_byte:node.end_byte] = b""
    return bytes(outline), regions


def narrow(root, path, base, index):
    file = root / path
    owner = target(path)
    if not file.is_file() or file.suffix != ".swift":
        return None
    parts = Path(path).parts
    feature = None
    if len(parts) == 5 and parts[0] == "Packages" and parts[2] == "Sources":
        feature = FILES.get(parts[3] + "/" + file.stem)
        if feature and parts[1] != parts[3].removesuffix("UI").removesuffix("API"):
            return None
    if not (feature or owner or path in METHODS):
        return None
    current = file.read_bytes()
    if owner and file.name == "ImpactTags.swift" and re.fullmatch(
        rb"import Testing\n\nextension Testing.Tag \{\n(?:\t@Tag static var \w+: Self\n)+\}\n", current
    ):
        return {entry for tag in re.findall(rb"static var (\w+):", current)
                for entry in index[tag.decode()] if entry.startswith(owner + "/")}
    previous = subprocess.check_output(["git", "show", f"{base}:{path}"], stderr=subprocess.DEVNULL)
    if feature:
        tags = {feature}
    else:
        methods = METHODS.get(path)
        before, old = snapshot(previous, methods)
        after, new = snapshot(current, methods)
        suites = set()
        if owner and before != after:
            # A pure addition of tags is safe; setup, helpers and signatures must match.
            after = re.sub(rb'@Test\(\.tags\(\.\w+\)\)', b'@Test', after)
            after = re.sub(rb'(@Test\("[^"\n]*"), \.tags\(\.\w+\)\)', rb'\1)', after)
            if before != after:
                after = re.sub(rb"@Suite\(\.tags\(\.\w+\)\)", b"@Suite", after)
                suites = {owner + "/" + key for key, _, attrs in declarations(current)
                          if any(a.startswith(b"@Suite(.tags(") for a in attrs)}
        if before != after or old.keys() != new.keys():
            return None
        changed = {key for key in new if old[key] != new[key]}
        if owner:
            return suites | {owner + "/" + key for key in changed}
        tags = {methods[key] for key in changed}
    result = set()
    for tag in tags:
        entries = index[tag]
        if not REQUIRED[tag] <= {entry.split("/")[0] for entry in entries}:
            return None
        if feature and parts[3].endswith("UI"):
            entries = {entry for entry in entries if not entry.startswith(parts[1] + "APITests/")}
        result.update(entries)
    return result
