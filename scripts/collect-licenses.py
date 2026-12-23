#!/usr/bin/env python3
"""Collects the licences of all that's in the app into a folder, for
scripts/build-app.sh. Fails if one can't be found.

    scripts/collect-licenses.py <folder>
"""
import json
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
ghostty, archyne = root / "Vendor/ghostty", root / "Vendor/archyne"
out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)


def package(manifest, near):
    """Where Zig put a package: that with `near` in its address or name."""
    text = (ghostty / manifest).read_text()
    for block in re.findall(r"\.\w+ = \.\{[^{}]*\}", text):
        found = re.search(r'\.hash = "([^"]+)"', block)
        if found and near in block:
            return ghostty / "zig-pkg" / found[1]
    sys.exit(f"{manifest} has no package {near}")


def write(name, *sources, note=""):
    """Sources are files, or text."""
    parts = [note] if note else []
    for source in sources:
        if isinstance(source, Path):
            if not source.is_file():
                sys.exit(f"The licence of {name} isn't at {source}. Run scripts/build-ghostty.sh or scripts/build-archyne.sh.")
            source = source.read_text(errors="replace")
        if not source.strip():
            sys.exit(f"The licence of {name} is empty.")
        parts.append(source)
    (out / f"{name}.txt").write_text("\n\n".join(part.strip("\n") for part in parts) + "\n")


def between(file, start, end):
    """A licence that's only in a source file."""
    text = file.read_text(errors="replace")
    at = text.index(start)
    return text[at:text.index(end, at) + len(end)]


write("Yomi", root / "LICENSE")
write("Bonsplit", root / "Vendor/bonsplit/LICENSE")
write("swift-markdown-engine", root / "Vendor/swift-markdown-engine/LICENSE",
      note="Changed for Yomi; Vendor/swift-markdown-engine/YOMI.md in its source says how.")
write("highlight.js", root / "Vendor/swift-markdown-engine/Sources/MarkdownEngineCodeBlocks/Resources/highlight.js-LICENSE.txt")
math = root / ".build/checkouts/SwiftMath"
write("SwiftMath", math / "LICENSE")
fonts = math / "Sources/SwiftMath/mathFonts.bundle"
write("SwiftMath fonts", fonts / "LICENSE", fonts / "OFL.txt", fonts / "GUST-FONT-LICENSE.txt")

# Ghostty, and what it links to or holds.
write("Ghostty", ghostty / "LICENSE")
write("Zig", root / "licenses/Zig.txt")
for name, file in {
    "libxev": "LICENSE", "vaxis": "LICENSE", "uucode": "LICENSE.md", "zf": "LICENSE", "zig_objc": "LICENSE",
}.items():
    write(name, package("build.zig.zon", name) / file)
write("zigimg", next((ghostty / "zig-pkg").glob("zigimg-*")) / "LICENSE")
write("z2d", package("build.zig.zon", "z2d") / "LICENSE", package("build.zig.zon", "z2d") / "COPYING",
      note="Not changed. Its source: https://github.com/vancluever/z2d")
write("libintl", package("pkg/libintl/build.zig.zon", "gettext") / "gettext-runtime/intl/COPYING.LIB",
      note="libintl, from GNU gettext 0.24, is copyright the Free Software Foundation and used under the GNU\n"
           "Lesser General Public License 2.1, below. Not changed. Its source: https://ftp.gnu.org/gnu/gettext/\n"
           "It's linked into Yomi. To use another version, change Vendor/ghostty/pkg/libintl in Yomi's source\n"
           "and build that with scripts/build-ghostty.sh and scripts/build-app.sh.")
for name, near, files in [
    ("freetype", "freetype", ["LICENSE.TXT", "docs/FTL.TXT"]), ("glslang", "glslang", ["LICENSE.txt"]),
    ("highway", "highway", ["LICENSE-BSD3"]), ("libpng", "libpng", ["LICENSE"]), ("oniguruma", "oniguruma", ["COPYING"]),
    ("spirv-cross", "spirv_cross", ["LICENSE"]), ("wuffs", "wuffs-", ["LICENSE", "LICENSE-MIT"]),
    ("breakpad", "breakpad", ["LICENSE"]), ("sentry", "sentry", ["LICENSE"]),
]:
    folder = package(f"pkg/{name}/build.zig.zon", near)
    write(name, *(folder / file for file in files))
write("zlib", between(package("pkg/zlib/build.zig.zon", "zlib") / "zlib.h", "Copyright (C)", "jloup@gzip.org"))
write("Dear ImGui", package("pkg/dcimgui/build.zig.zon", ".imgui =") / "LICENSE.txt")
write("MPack", between(package("pkg/sentry/build.zig.zon", "sentry") / "vendor/mpack.h", "The MIT License", "SOFTWARE."))
write("simdutf", root / "licenses/simdutf.txt")
write("Dear Bindings", root / "licenses/Dear Bindings.txt")
write("JetBrains Mono", package("build.zig.zon", "JetBrainsMono") / "OFL.txt")
write("Nerd Fonts", package("build.zig.zon", "NerdFontsSymbolsOnly") / "LICENSE")
write("iTerm2-Color-Schemes", root / "licenses/iTerm2-Color-Schemes.txt")

# The diagram editor, and the packages built into its page.
write("Archyne", archyne / "LICENSE", note="Changed for Yomi; Vendor/archyne/YOMI.md in its source says how.")
installed = {}
for manifest in (archyne / "node_modules").rglob("package.json"):
    if manifest.parent.parent.name == "node_modules" or manifest.parent.parent.name.startswith("@"):
        about = json.loads(manifest.read_text())
        installed[about.get("name"), about.get("version")] = manifest.parent
notes = {
    "elkjs": "Used under the EPL-2.0. Not changed. Its source: https://github.com/kieler/elkjs",
    "dompurify": "Used under the Apache-2.0.",
}
parts, missing = [], []
for name, version, kind in re.findall(r"^\| ([^|\s]+) \| (\d[^|\s]*) \| ([^|]+) \|$", (archyne / "THIRD-PARTY-NOTICES.md").read_text(), re.M):
    folder = installed.get((name, version))
    files = sorted(f for f in folder.iterdir() if re.match(r"(?i)(licen[sc]e|copying|notice)", f.name) and f.is_file()) if folder else []
    if not files:
        missing.append(f"{name} {version}")
        continue
    texts = [notes[name]] if name in notes else []
    texts += [f.read_text(errors="replace").strip() for f in files]
    parts.append(f"{'=' * 72}\n{name} {version} ({kind.strip()})\n{'=' * 72}\n\n" + "\n\n".join(texts))
if missing or not parts:
    sys.exit("No licence found for " + ", ".join(missing or ["the diagram editor's packages"]) + ". Run scripts/build-archyne.sh.")
(out / "Archyne packages.txt").write_text("\n\n\n".join(parts) + "\n")
print(f"{len(list(out.iterdir()))} licence files, one for {len(parts)} packages")
