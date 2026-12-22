#!/usr/bin/env python3
"""Generate Proxica.xcodeproj from upstream Ghostty's Xcode project.

Proxica never edits vendor/ghostty. Instead this script reads
vendor/ghostty/macos/Ghostty.xcodeproj and writes Proxica.xcodeproj next to
this repo's root with:

  * the main group rooted at vendor/ghostty/macos, so every upstream
    relative path (Sources, Assets, zig-out/share, GhosttyKit.xcframework)
    keeps resolving without edits;
  * an extra synchronized folder group for Proxica/ (our own Swift code
    and assets), compiled into the app target;
  * Proxica branding: product name, display name, bundle id, app icon,
    usage strings, and our own Info.plist (no Ghostty update key, no
    dock tile plugin);
  * the Swift module name kept as "Ghostty", because upstream XIBs bind
    their classes to customModule="Ghostty".

Run it after every upstream bump (scripts/update-ghostty.sh does).
The script fails loudly when an anchor it relies on disappears upstream.
"""

from __future__ import annotations

import pathlib
import re
import shutil
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
UP_DIR = ROOT / "vendor" / "ghostty" / "macos"
UP_PROJ = UP_DIR / "Ghostty.xcodeproj"
OUT_PROJ = ROOT / "Proxica.xcodeproj"

VENDOR_MACOS = "vendor/ghostty/macos"

# Stable ids we add. 24 hex chars like Xcode's, prefixed so they never
# collide with upstream ids.
ID_PROXICA_GROUP = "5058CA000000000000000001"
# SQLCipher package (step 8): package reference, product, build file.
ID_SQLCIPHER_PACKAGE = "5058CA0000000000000000C1"
ID_SQLCIPHER_PRODUCT = "5058CA0000000000000000C2"
ID_SQLCIPHER_BUILDFILE = "5058CA0000000000000000C3"
SQLCIPHER_URL = "https://github.com/sqlcipher/SQLCipher.swift"
SQLCIPHER_VERSION = "4.19.0"

BUNDLE_ID = "com.yakppal.proxica"


def read_version() -> dict[str, str]:
    """MARKETING_VERSION and BUILD from the VERSION file. Upstream's project
    carries Ghostty's placeholder versions, so Proxica sets its own."""
    values = {}
    for line in (ROOT / "VERSION").read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            key, _, value = line.partition("=")
            values[key.strip()] = value.strip()
    for key in ("MARKETING_VERSION", "BUILD"):
        if not re.fullmatch(r"[0-9]+(\.[0-9]+)*", values.get(key, "")):
            raise SystemExit(f"VERSION: {key} must be a dotted number, got {values.get(key)!r}")
    return values


VERSION = read_version()


class GenError(RuntimeError):
    pass


def sub_once(pattern: str, repl: str, text: str, what: str, flags=0) -> str:
    new, n = re.subn(pattern, repl, text, count=1, flags=flags)
    if n != 1:
        raise GenError(f"anchor not found upstream: {what}")
    return new


def sub_all(pattern: str, repl: str, text: str, what: str, min_count=1, flags=0) -> str:
    new, n = re.subn(pattern, repl, text, flags=flags)
    if n < min_count:
        raise GenError(f"anchor not found upstream: {what} (matched {n})")
    return new


def find_block(text: str, obj_id: str) -> tuple[int, int]:
    """Return [start, end) of the pbxproj object whose id is obj_id."""
    m = re.search(r"^\t\t" + obj_id + r" (?:/\*.*?\*/ )?= \{", text, flags=re.M)
    if not m:
        raise GenError(f"object {obj_id} not found")
    start = m.start()
    # Single-line objects end on the same line.
    line_end = text.index("\n", start)
    if text[start:line_end].rstrip().endswith("};"):
        return start, line_end
    end = text.index("\n\t\t};", start) + len("\n\t\t};")
    return start, end


def app_target_id(text: str) -> str:
    m = re.search(
        r"^\t\t([A-F0-9]{24}) /\* Ghostty \*/ = \{\n\t\t\tisa = PBXNativeTarget;",
        text,
        flags=re.M,
    )
    if not m:
        raise GenError("app target 'Ghostty' not found")
    return m.group(1)


def app_config_ids(text: str, target_id: str) -> list[str]:
    s, e = find_block(text, target_id)
    m = re.search(r"buildConfigurationList = ([A-F0-9]{24})", text[s:e])
    if not m:
        raise GenError("app target has no buildConfigurationList")
    ls, le = find_block(text, m.group(1))
    ids = re.findall(r"([A-F0-9]{24}) /\*", text[ls:le])
    # first id in the block is the list itself
    return [i for i in ids if i != m.group(1)]


def transform_app_config(block: str) -> str:
    """Rebrand one XCBuildConfiguration of the app target."""
    name = re.search(r"\n\t\t\tname = (\w+);", block).group(1)

    def setting(key: str, value: str, b: str) -> str:
        pat = r"(\n\t\t\t\t)" + re.escape(key) + r" = [^\n]*;"
        if re.search(pat, b):
            return re.sub(pat, lambda m: f"{m.group(1)}{key} = {value};", b, count=1)
        # insert right after "buildSettings = {"
        return b.replace("buildSettings = {", f"buildSettings = {{\n\t\t\t\t{key} = {value};", 1)

    b = block
    b = setting("PRODUCT_NAME", "Proxica", b)
    b = setting("PRODUCT_MODULE_NAME", "Ghostty", b)
    b = setting("ASSETCATALOG_COMPILER_APPICON_NAME", "Proxica", b)
    b = setting("INFOPLIST_FILE", '"Resources/Proxica-Info.plist"', b)
    b = setting("MARKETING_VERSION", VERSION["MARKETING_VERSION"], b)
    b = setting("CURRENT_PROJECT_VERSION", VERSION["BUILD"], b)
    b = setting(
        "SWIFT_OBJC_BRIDGING_HEADER",
        f'"{VENDOR_MACOS}/Sources/App/ghostty-bridging-header.h"',
        b,
    )
    b = re.sub(
        r"CODE_SIGN_ENTITLEMENTS = (\w+\.entitlements);",
        lambda m: f'CODE_SIGN_ENTITLEMENTS = "{VENDOR_MACOS}/{m.group(1)}";',
        b,
    )
    if name == "Debug":
        b = setting("PRODUCT_BUNDLE_IDENTIFIER", f"{BUNDLE_ID}.debug", b)
        b = setting("INFOPLIST_KEY_CFBundleDisplayName", '"Proxica[DEBUG]"', b)
    else:
        b = setting("PRODUCT_BUNDLE_IDENTIFIER", BUNDLE_ID, b)
        b = setting("INFOPLIST_KEY_CFBundleDisplayName", "Proxica", b)
        # Strip the release binary so "Show Package Contents" and tools like
        # nm/strings reveal as little as possible. This does not hide logic
        # (a Mach-O can always be disassembled); it removes the symbol table
        # and Swift symbols, raising the bar for casual inspection. The .dSYM
        # produced alongside keeps our own crash symbolication working.
        #
        # DEPLOYMENT_POSTPROCESSING is required because build.sh runs a plain
        # `xcodebuild build` (not archive/install), where stripping otherwise
        # never runs.
        #
        # Not set on purpose: SWIFT_REFLECTION_METADATA_LEVEL. Dropping it to
        # "none" would hide Swift type/field names but can break SwiftUI state
        # (SwiftUI reads view fields via reflection metadata), and Proxica's UI
        # is SwiftUI-heavy. Change it only with a full UI test.
        b = setting("DEPLOYMENT_POSTPROCESSING", "YES", b)
        b = setting("STRIP_INSTALLED_PRODUCT", "YES", b)
        b = setting("STRIP_STYLE", "all", b)
        b = setting("STRIP_SWIFT_SYMBOLS", "YES", b)
        b = setting("COPY_PHASE_STRIP", "YES", b)
        b = setting("SYMBOLS_HIDDEN_BY_DEFAULT", "YES", b)
        b = setting("GCC_GENERATE_DEBUGGING_SYMBOLS", "YES", b)
        b = setting("DEBUG_INFORMATION_FORMAT", '"dwarf-with-dsym"', b)
    # Usage strings shown in macOS permission prompts.
    b = b.replace("running within Ghostty", "running within Proxica")
    return b


def check_name_clashes() -> None:
    """Proxica/ and upstream Sources/ compile into one module; two files with
    the same name produce the same object file and break the build with a
    confusing "Multiple commands produce" error. Fail early instead."""
    upstream = {p.name for p in (UP_DIR / "Sources").rglob("*") if p.suffix in (".swift", ".m")}
    ours = {p.name: p for p in (ROOT / "Proxica").rglob("*") if p.suffix in (".swift", ".m")}
    clashes = sorted(n for n in ours if n in upstream)
    if clashes:
        raise GenError("Proxica files share a name with upstream files: " + ", ".join(clashes)
                       + ". Rename them (prefix with Proxica).")


def add_sqlcipher(text: str) -> str:
    """Adds the SQLCipher package and links its product into the app target,
    mirroring how upstream references Sparkle."""
    pkg = f'{ID_SQLCIPHER_PACKAGE} /* XCRemoteSwiftPackageReference "SQLCipher.swift" */'
    prod = f"{ID_SQLCIPHER_PRODUCT} /* SQLCipher */"
    edits = [
        # Build file, and the app's Frameworks phase (the one linking Sparkle).
        ("/* Sparkle in Frameworks */ = {isa = PBXBuildFile; productRef = A51BFC262B30F1B800E92F16 /* Sparkle */; };\n",
         f"\t\t{ID_SQLCIPHER_BUILDFILE} /* SQLCipher in Frameworks */ = {{isa = PBXBuildFile; productRef = {prod}; }};\n"),
        ("\t\t\t\tA51BFC272B30F1B800E92F16 /* Sparkle in Frameworks */,\n",
         f"\t\t\t\t{ID_SQLCIPHER_BUILDFILE} /* SQLCipher in Frameworks */,\n"),
        # The app target's package products.
        ("\t\t\t\tA51BFC262B30F1B800E92F16 /* Sparkle */,\n", f"\t\t\t\t{prod},\n"),
        # The project's package references.
        ('\t\t\t\tA51BFC252B30F1B700E92F16 /* XCRemoteSwiftPackageReference "Sparkle" */,\n', f"\t\t\t\t{pkg},\n"),
        # Definitions.
        ("/* End XCRemoteSwiftPackageReference section */",
         f"\t\t{pkg} = {{\n\t\t\tisa = XCRemoteSwiftPackageReference;\n\t\t\trepositoryURL = \"{SQLCIPHER_URL}\";\n"
         f"\t\t\trequirement = {{\n\t\t\t\tkind = exactVersion;\n\t\t\t\tversion = {SQLCIPHER_VERSION};\n\t\t\t}};\n\t\t}};\n"),
        ("/* End XCSwiftPackageProductDependency section */",
         f"\t\t{prod} = {{\n\t\t\tisa = XCSwiftPackageProductDependency;\n\t\t\tpackage = {pkg};\n\t\t\tproductName = SQLCipher;\n\t\t}};\n"),
    ]
    for anchor, addition in edits:
        if text.count(anchor) != 1:
            raise GenError(f"SQLCipher step: expected one {anchor.strip()!r} in upstream's project; update add_sqlcipher.")
        if anchor.startswith("/* End "):
            text = text.replace(anchor, addition + anchor)
        else:
            text = text.replace(anchor, anchor + addition)
    return text


def main() -> int:
    check_name_clashes()
    src = (UP_PROJ / "project.pbxproj").read_text()
    text = src

    # 1. Root the main group at vendor/ghostty/macos.
    main_group = re.search(r"mainGroup = ([A-F0-9]{24})", text)
    if not main_group:
        raise GenError("mainGroup not found")
    mg = main_group.group(1)
    s, e = find_block(text, mg)
    block = text[s:e]
    if "\n\t\t\tpath = " in block:
        raise GenError("main group unexpectedly has a path already")
    block = block.replace(
        '\n\t\t\tsourceTree = "<group>";',
        f'\n\t\t\tpath = {VENDOR_MACOS};\n\t\t\tsourceTree = "<group>";',
        1,
    )
    # Add Proxica synced group to the main group's children.
    block = block.replace(
        "\t\t\tchildren = (\n",
        f"\t\t\tchildren = (\n\t\t\t\t{ID_PROXICA_GROUP} /* Proxica */,\n",
        1,
    )
    text = text[:s] + block + text[e:]

    # 2. SOURCE_ROOT-relative refs (e.g. ../images/Ghostty.icon) must point
    #    into the vendor tree since SOURCE_ROOT is now the repo root.
    text = re.sub(
        r'path = ("?)\.\./([^;"]*)\1; sourceTree = SOURCE_ROOT;',
        lambda m: f'path = "vendor/ghostty/{m.group(2)}"; sourceTree = SOURCE_ROOT;',
        text,
    )

    # 3. Declare the Proxica synchronized group (repo-root relative).
    text = sub_once(
        r"(/\* Begin PBXFileSystemSynchronizedRootGroup section \*/\n)",
        r"\1\t\t"
        + ID_PROXICA_GROUP
        + ' /* Proxica */ = {isa = PBXFileSystemSynchronizedRootGroup; explicitFileTypes = {}; explicitFolders = (); path = Proxica; sourceTree = SOURCE_ROOT; };\n',
        text,
        "PBXFileSystemSynchronizedRootGroup section",
    )

    # 4. App target: compile Proxica/, drop the dock tile plugin.
    tid = app_target_id(text)
    s, e = find_block(text, tid)
    block = text[s:e]
    block = sub_once(
        r"(\t\t\tfileSystemSynchronizedGroups = \(\n)",
        r"\1\t\t\t\t" + ID_PROXICA_GROUP + " /* Proxica */,\n",
        block,
        "app target fileSystemSynchronizedGroups",
    )
    # Remove the Copy DockTilePlugin phase and the dependency on it; our
    # Info.plist does not declare NSDockTilePlugIn and the plugin reads
    # Ghostty's own defaults domain.
    block = re.sub(r"\n\t\t\t\t[A-F0-9]{24} /\* Copy DockTilePlugin \*/,", "", block)
    block = re.sub(
        r"\t\t\tdependencies = \(\n(?:\t\t\t\t[A-F0-9]{24} /\* PBXTargetDependency \*/,\n)*\t\t\t\);",
        "\t\t\tdependencies = (\n\t\t\t);",
        block,
    )
    block = block.replace("productName = Ghostty;", "productName = Proxica;")
    text = text[:s] + block + text[e:]

    # 5. Rebrand the app target's build configurations.
    for cid in app_config_ids(text, tid):
        s, e = find_block(text, cid)
        text = text[:s] + transform_app_config(text[s:e]) + text[e:]

    # 6. Product reference and test host naming.
    text = text.replace("/* Ghostty.app */", "/* Proxica.app */")
    text = text.replace("path = Ghostty.app; sourceTree = BUILT_PRODUCTS_DIR;", "path = Proxica.app; sourceTree = BUILT_PRODUCTS_DIR;")
    text = text.replace("$(BUILT_PRODUCTS_DIR)/Ghostty.app/", "$(BUILT_PRODUCTS_DIR)/Proxica.app/")

    # 7. Upstream's "Run SwiftLint" phase lints whenever swiftlint is
    #    installed, from the project folder. Here that is pxdesktop, with no
    #    SwiftLint config, so it would lint Proxica's own code by default
    #    rules and fail the build. Proxica doesn't use SwiftLint: make the
    #    phase a no-op (upstream lints its own sources in its own repo).
    lint = re.search(r'(name = "Run SwiftLint";.*?shellScript = )"(?:[^"\\]|\\.)*";', text, re.S)
    if not lint:
        raise GenError("Run SwiftLint build phase not found; update step 7.")
    text = text[:lint.start()] + lint.group(1) + '"# Proxica does not run SwiftLint (scripts/gen-xcodeproj.py).\\nexit 0\\n";' + text[lint.end():]

    # 8. SQLCipher (encrypted metadata store): add the Swift package and link
    #    its product into the app, next to upstream's Sparkle.
    text = add_sqlcipher(text)

    # Write project.
    # Replace only the generated files; keep Xcode-managed ones such as
    # project.xcworkspace/xcshareddata/swiftpm/Package.resolved.
    schemes = OUT_PROJ / "xcshareddata" / "xcschemes"
    if schemes.exists():
        shutil.rmtree(schemes)
    schemes.mkdir(parents=True)
    (OUT_PROJ / "project.pbxproj").write_text(text)

    scheme = (UP_PROJ / "xcshareddata" / "xcschemes" / "Ghostty.xcscheme").read_text()
    scheme = scheme.replace('BuildableName = "Ghostty.app"', 'BuildableName = "Proxica.app"')
    scheme = scheme.replace("container:Ghostty.xcodeproj", "container:Proxica.xcodeproj")
    (OUT_PROJ / "xcshareddata" / "xcschemes" / "Proxica.xcscheme").write_text(scheme)

    write_info_plist()

    print(f"wrote {OUT_PROJ.relative_to(ROOT)} from upstream {UP_PROJ.relative_to(ROOT)}")
    return 0


# Random 32-byte Ed25519 public key with no private key anywhere. Sparkle
# needs a well-formed key to start; with this one no update, including
# Ghostty's own, can ever validate. Phase 5 replaces it with Proxica's
# real signing key.
INERT_SPARKLE_KEY = "QbrCalH1onJXolYc+Ak7R32e0CcvEoj+XgqDJKLZEiE="


def write_info_plist() -> None:
    import plistlib

    with open(UP_DIR / "Ghostty-Info.plist", "rb") as f:
        info = plistlib.load(f)

    for key in ("NSDockTilePlugIn", "SUPublicEDKey", "SUEnableAutomaticChecks"):
        if key not in info:
            raise GenError(f"Info.plist key missing upstream: {key}")

    del info["NSDockTilePlugIn"]
    info["SUPublicEDKey"] = INERT_SPARKLE_KEY
    # Upstream AppDelegate turns off automatic checks and downloads when
    # this is explicitly false; keep it false until Proxica has its feed.
    info["SUEnableAutomaticChecks"] = False

    out = ROOT / "Resources" / "Proxica-Info.plist"
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(out, "wb") as f:
        plistlib.dump(info, f, sort_keys=False)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except GenError as err:
        print(f"gen-xcodeproj: {err}", file=sys.stderr)
        print("Upstream project layout changed; update scripts/gen-xcodeproj.py.", file=sys.stderr)
        sys.exit(1)
