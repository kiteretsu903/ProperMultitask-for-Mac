#!/usr/bin/env python3
"""Enforce structural, private-API, persistence, animation, build, and doc invariants."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys
import unicodedata
from urllib.parse import unquote, urlsplit

TASKBAR_CORE_ALLOWED_IMPORTS = {"Foundation", "CoreGraphics", "CoreFoundation", "Darwin"}

SETTINGS_ACCESSOR_ALLOWLIST = {
    "Sources/MacTaskbar/Recovery.swift",
    "Sources/MacTaskbar/StageManagerPreview.swift",
    "Sources/MacTaskbar/ShelfPinchRecognizer.swift",
    "Sources/MacTaskbar/ExcludedApps.swift",
    "Sources/MacTaskbar/SelectionTint.swift",
    "Sources/MacTaskbar/PreviewCaptureQuality.swift",
    "Sources/MacTaskbar/ShelfGestureDisplay.swift",
}

COMPAT_CHECKED_MODELS = {
    "Sources/TaskbarCore/ShelfArrangement.swift",
    "Sources/TaskbarCore/ShelfCategories.swift",
    "Sources/TaskbarCore/TaskbarOrder.swift",
    "Sources/MacTaskbar/ShelfBrowse.swift",
    "Sources/MacTaskbar/Recovery.swift",
    "Sources/MacTaskbar/ShelfCategoryStore.swift",
    "Sources/MacTaskbar/StateFileWriter.swift",
}

LIVE_BLUR_ALLOWLIST = {
    "Sources/MacTaskbar/ShelfReveal.swift",
    "Sources/MacTaskbar/ShelfLaunchDeparture.swift",
}

CREATE_FILE_ALLOWLIST = {
    "Sources/MacTaskbar/RefreshDiagnostics.swift",
    "Sources/MacTaskbar/ShelfPortal.swift",
}

SHELF_MOTION_RATE_OWNERS = {
    "Sources/MacTaskbar/PanelMotion.swift",
    "Sources/MacTaskbar/Views.swift",
    "Sources/MacTaskbar/ShelfSurfaceMotion.swift",
    "Sources/MacTaskbar/ShelfPagePlayback.swift",
    "Sources/MacTaskbar/ShelfBrowseTransition.swift",
    "Sources/MacTaskbar/ShelfCategoryDensityMorph.swift",
    "Sources/MacTaskbar/ShelfModePicker.swift",
    "Sources/MacTaskbar/ShelfLaunchDeparture.swift",
    "Sources/MacTaskbar/ShelfReveal.swift",
    "Sources/MacTaskbar/ShelfGlassMotionPlate.swift",
    "Sources/MacTaskbar/ShelfGlassDepartureSurface.swift",
    "Sources/MacTaskbar/ShelfSpring.swift",
    "Sources/MacTaskbar/ShelfInteractionMotion.swift",
    "Sources/MacTaskbar/ShelfLetterIndex.swift",
    "Sources/MacTaskbar/ShelfCanvas.swift",
    "Sources/MacTaskbar/PointerLight.swift",
    "Sources/MacTaskbar/VistaLightView.swift",
    "Sources/MacTaskbar/StickiesContent.swift",
    "Sources/MacTaskbar/StickiesController.swift",
    "Sources/MacTaskbar/RunningAppsContent.swift",
    "Sources/MacTaskbar/RunningAppsController.swift",
    "Sources/MacTaskbar/StickyFloatingWindow.swift",
    "Sources/MacTaskbar/ShelfAlertPopover.swift",
    "Sources/MacTaskbar/TaskbarControl.swift",
}

BANNED_GHOST_SYMBOLS = ("NSCollectionView",)

KNOWN_MINOS = "14.0"

ALLOWED_DOC_FILES = {
    "AGENTS.md",
    "README.md",
    "THIRD_PARTY.md",
    "Vendor/GenieWarpMesh/LOCAL_CHANGES.md",
}
ALLOWED_DOC_PREFIXES = ("docs/notes/",)
RETIRED_DOC_DIRS = ("docs/wiki", "docs/raw", "docs/archive", "docs/plans")
MAX_AGENTS_MD_BYTES = 4000
MAX_NOTES_TOTAL_BYTES = 12288


def _strip_comments(text: str, ext: str) -> str:
    if ext == ".py":
        return "\n".join(re.sub(r"#.*$", "", line) for line in text.splitlines())
    out = re.sub(r"/\*.*?\*/", "", text, flags=re.DOTALL)
    return "\n".join(re.sub(r"//.*$", "", line) for line in out.splitlines())


def _has_allow_comment(line: str, rule: str) -> bool:
    m = re.search(r"//\s*repo-lint:\s*allow\s+([a-z0-9-]+)\s*(?::|--|-)\s*(.+)$", line)
    return bool(m and m.group(1) == rule and len(m.group(2).strip()) >= 4)


def _source_files(root: Path) -> list[Path]:
    files = []
    for base in ("Sources", "Vendor/GenieWarpMesh/Sources"):
        p = root / base
        if p.is_dir():
            for f in sorted(p.rglob("*")):
                if f.is_file() and f.suffix in (".swift", ".c", ".m", ".h"):
                    files.append(f)
    return files


def check_private_apis(root: Path, errors: list[str]) -> None:
    manifest_path = root / "scripts/private_api_manifest.json"
    if not manifest_path.is_file():
        errors.append("[private-api-manifest] Missing scripts/private_api_manifest.json; restore the private-API symbol registry.")
        return
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    retired = manifest.get("retired_bans", {})
    entries = manifest.get("symbols", [])
    registered = {e["symbol"]: e for e in entries if "symbol" in e}

    discovered: dict[str, set[str]] = {}

    def record(sym: str, rel: str) -> None:
        discovered.setdefault(sym, set()).add(rel)

    scan_paths = _source_files(root)
    pkg = root / "Package.swift"
    if pkg.is_file():
        scan_paths.append(pkg)

    re_dlopen = re.compile(r'dlopen\(\s*"([^"]+)"')
    re_dlsym = re.compile(r'dlsym\(\s*[^,]+,\s*"([^"]+)"')
    re_sym_helper = re.compile(r'(?<![.\w])(?:symbol|function)\(\s*"([^"]+)"')
    re_sel = re.compile(r'NSSelectorFromString\(\s*@?"([^"]+)"')
    re_cls = re.compile(r'NSClassFromString\(\s*@?"([^"]+)"')
    re_syspref = re.compile(r'(x-apple\.systempreferences:[^\s"\\]+)')
    re_ax = re.compile(r'"(AXFullScreen|AXExpose[^"]*)"')
    re_silgen = re.compile(r'@_silgen_name\(\s*"([^"]+)"')
    re_priv_fw = re.compile(r'(-F[^\s"]+/PrivateFrameworks|-framework\s+MultitouchSupport|/System/Library/PrivateFrameworks/[^"\s]+)')
    re_apple_domain = re.compile(r'"(com\.apple\.[^"]+)"')

    for f in scan_paths:
        rel = f.relative_to(root).as_posix()
        raw = f.read_text(encoding="utf-8", errors="replace")
        code = _strip_comments(raw, f.suffix)

        for sym, reason in retired.items():
            if sym in code:
                errors.append(f"[private-api-manifest] Retired symbol `{sym}` found in {rel}: {reason}")

        for pat in (re_dlopen, re_dlsym, re_sym_helper, re_sel, re_cls, re_syspref, re_ax, re_silgen, re_priv_fw):
            for m in pat.finditer(code):
                record(m.group(1), rel)

        for line in code.splitlines():
            if any(tok in line for tok in ("UserDefaults(suiteName:", "CFPreferences", "DistributedNotificationCenter")) or re.search(r'\bdomain\s*=', line):
                if "withBundleIdentifier:" in line:
                    continue
                for m in re_apple_domain.finditer(line):
                    record(m.group(1), rel)

        if f.suffix == ".swift":
            swift_lines = code.splitlines()
            for idx, line in enumerate(swift_lines):
                if not re.search(r"\blazy\s+var\b", line):
                    continue
                brace_depth = line.count("{") - line.count("}")
                paren_depth = line.count("(") - line.count(")")
                saw_brace = brace_depth > 0
                end = idx
                while end + 1 < len(swift_lines):
                    cur = swift_lines[end].strip()
                    if end > idx and brace_depth <= 0 and paren_depth <= 0:
                        if saw_brace or (cur and not cur.endswith(("=", ",", ".", "("))):
                            break
                    nxt = swift_lines[end + 1]
                    if end >= idx and brace_depth <= 0 and paren_depth <= 0 and not cur.endswith(("=", ",", ".", "(")):
                        if re.match(r"^\s*(?:@|\b(?:private|fileprivate|internal|public|static|class|func|let|var|lazy|init|deinit)\b|\})", nxt):
                            break
                    end += 1
                    brace_depth += nxt.count("{") - nxt.count("}")
                    paren_depth += nxt.count("(") - nxt.count(")")
                    if brace_depth > 0:
                        saw_brace = True
                    if end - idx >= 24:
                        break
                initializer = "\n".join(swift_lines[idx:end + 1])
                if re.search(r"\b(?:dlsym|symbol|function)\(", initializer):
                    errors.append(f"[private-api-manifest] Unsynchronized lazy private symbol lookup in {rel}:{idx + 1}; resolve eagerly in init().")

    for sym, locs in sorted(discovered.items()):
        if sym not in registered:
            errors.append(f"[private-api-manifest] Unlisted private API `{sym}` in {', '.join(sorted(locs))}; register it in scripts/private_api_manifest.json with owner, failure_behavior, and macOS version.")
    for sym, entry in sorted(registered.items()):
        if sym not in discovered:
            errors.append(f"[private-api-manifest] Stale manifest entry `{sym}` not found in Sources/ or Vendor/; delete unused entries from scripts/private_api_manifest.json.")
        else:
            owners = set(entry.get("owner", []))
            if owners and discovered[sym] != owners:
                errors.append(f"[private-api-manifest] Owner mismatch for `{sym}` in scripts/private_api_manifest.json: code={sorted(discovered[sym])} vs manifest={sorted(owners)}.")


def check_prerelease_compat(root: Path, errors: list[str]) -> None:
    pat = re.compile(r'\b(legacy\w*|migrat\w*|schemaVersion|formatVersion)\b', re.IGNORECASE)
    for rel in sorted(COMPAT_CHECKED_MODELS):
        p = root / rel
        if not p.is_file():
            continue
        for lineno, line in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            stripped = re.sub(r"//.*$", "", line)
            if _has_allow_comment(line, "no-prerelease-compat"):
                continue
            m = pat.search(stripped)
            if m:
                errors.append(f"[no-prerelease-compat] `{m.group(1)}` in {rel}:{lineno}; ProperTaskbar is unreleased, so replace formats outright without version/migration layers.")


def check_animation_and_appkit(root: Path, errors: list[str]) -> None:
    blur_pats = [
        re.compile(r'CIGaussianBlur'),
        re.compile(r'layerUsesCoreImageFilters\s*=\s*true'),
        re.compile(r'\bbackgroundFilters\b'),
        re.compile(r'\bcompositingFilter\b'),
        re.compile(r'NSClassFromString\(\s*"CAFilter"\s*\)'),
        re.compile(r'\.filters\s*='),
    ]
    for f in _source_files(root):
        rel = f.relative_to(root).as_posix()
        if not rel.startswith("Sources/"):
            continue
        lines = f.read_text(encoding="utf-8", errors="replace").splitlines()
        in_block_comment = False
        for lineno, line in enumerate(lines, 1):
            if "/*" in line:
                in_block_comment = True
            code_part = "" if in_block_comment else re.sub(r"//.*$", "", line)
            if "*/" in line:
                in_block_comment = False
            if not code_part:
                continue

            if "CATransaction.flush()" in code_part and Path(rel).name.startswith("Preview"):
                if not _has_allow_comment(line, "no-catransaction-flush"):
                    errors.append(f"[no-catransaction-flush] CATransaction.flush() in {rel}:{lineno}; causes layout artifacts during preview retargeting (add `// repo-lint: allow no-catransaction-flush: <reason>` only if proven essential).")

            if rel not in LIVE_BLUR_ALLOWLIST and not _has_allow_comment(line, "no-live-blur-filter"):
                for pat in blur_pats:
                    if pat.search(code_part):
                        if pat.pattern == "CIGaussianBlur" and "applyingFilter(" in code_part:
                            continue
                        errors.append(f"[no-live-blur-filter] Live layer blur/filter pattern in {rel}:{lineno}; pre-bake offscreen textures and animate CA opacity instead.")

            if "CADisplayLink(" in code_part or ".displayLink(target:" in code_part:
                if "ShelfMotionRate" not in "\n".join(lines) and not _has_allow_comment(line, "shelf-motion-rate"):
                    errors.append(f"[shelf-motion-rate] CADisplayLink in {rel}:{lineno} must configure 80-120 Hz cadence via ShelfMotionRate.")

            if rel in SHELF_MOTION_RATE_OWNERS and re.search(r'\bCA(?:Basic|Spring|Keyframe)Animation\(', code_part):
                if "ShelfMotionRate" not in "\n".join(lines) and not _has_allow_comment(line, "shelf-motion-rate"):
                    errors.append(f"[shelf-motion-rate] CAAnimation in {rel}:{lineno} must configure cadence via ShelfMotionRate.")

            if re.search(r'\bNSAnimationContext\b|\.animator\(\)', code_part):
                if not _has_allow_comment(line, "no-appkit-animator"):
                    errors.append(f"[no-appkit-animator] AppKit animator/NSAnimationContext in {rel}:{lineno}; use owned Core Animation tracks configured via ShelfMotionRate instead.")


def check_scripts_sdk_options(root: Path, errors: list[str]) -> None:
    scripts_dir = root / "scripts"
    if not scripts_dir.is_dir():
        return
    exempt = {"scripts/swift-sdk-options.sh", "scripts/proof_support.py", "scripts/repo_lint.py", "scripts/repo_lint_test.py"}
    for f in sorted(scripts_dir.rglob("*")):
        if not f.is_file() or f.suffix not in (".sh", ".py"):
            continue
        rel = f.relative_to(root).as_posix()
        if rel in exempt:
            continue
        raw = f.read_text(encoding="utf-8", errors="replace")
        code = _strip_comments(raw, f.suffix)
        has_swift_cmd = bool(re.search(r'\bswift\s+(build|test)\b|\bswiftc\b', code))
        if not has_swift_cmd:
            continue
        uses_shared = ("swift-sdk-options.sh" in raw) or ("swift_sdk_options" in raw) or ("swiftc_sdk_options" in raw)
        if not uses_shared:
            errors.append(f"[sdk-options] {rel} invokes swift build/test/swiftc without sourcing scripts/swift-sdk-options.sh or using scripts/proof_support.py; bare builds stamp the wrong macOS SDK.")


def check_bundle_and_legal(root: Path, errors: list[str]) -> None:
    third_party = root / "THIRD_PARTY.md"
    tp_text = third_party.read_text(encoding="utf-8", errors="replace") if third_party.is_file() else ""
    vendor_dir = root / "Vendor"
    if vendor_dir.is_dir():
        for sub in sorted(vendor_dir.iterdir()):
            if not sub.is_dir():
                continue
            if not (sub / "LICENSE").is_file():
                errors.append(f"[bundle-and-legal] Vendor/{sub.name} is missing LICENSE file.")
            if sub.name not in tp_text:
                errors.append(f"[bundle-and-legal] Vendor/{sub.name} is not attributed in THIRD_PARTY.md.")

    bundle_py = root / "scripts/bundle.py"
    if bundle_py.is_file():
        btext = bundle_py.read_text(encoding="utf-8", errors="replace")
        for m in re.finditer(r'shutil\.copy2\(\s*"([^"]+)"', btext):
            src_rel = m.group(1)
            if src_rel.endswith(".md"):
                errors.append(f"[bundle-and-legal] scripts/bundle.py must not ship markdown doc `{src_rel}` inside app bundle.")
            if not (root / src_rel).is_file():
                errors.append(f"[bundle-and-legal] scripts/bundle.py copies missing file `{src_rel}`.")
        m_min = re.search(r"LSMinimumSystemVersion\s*=\s*'([^']+)'", btext)
        if not m_min or m_min.group(1) != KNOWN_MINOS:
            errors.append(f"[bundle-and-legal] scripts/bundle.py LSMinimumSystemVersion must match {KNOWN_MINOS}.")

    pkg = root / "Package.swift"
    if pkg.is_file() and ".macOS(.v14)" not in pkg.read_text(encoding="utf-8", errors="replace"):
        errors.append("[bundle-and-legal] Package.swift platforms must pin .macOS(.v14) matching minos 14.0.")

    sdk_sh = root / "scripts/swift-sdk-options.sh"
    if sdk_sh.is_file() and not re.search(rf"\bmacos(?:\s+-Xlinker)?\s+{re.escape(KNOWN_MINOS)}\b", sdk_sh.read_text(encoding="utf-8", errors="replace")):
        errors.append(f"[bundle-and-legal] scripts/swift-sdk-options.sh must pass macos {KNOWN_MINOS} to -platform_version.")

    proof_py = root / "scripts/proof_support.py"
    if proof_py.is_file() and f'"{KNOWN_MINOS}"' not in proof_py.read_text(encoding="utf-8", errors="replace"):
        errors.append(f"[bundle-and-legal] scripts/proof_support.py verify_build_metadata must check minos {KNOWN_MINOS}.")


def check_taskbarcore_imports(root: Path, errors: list[str]) -> None:
    core_dir = root / "Sources/TaskbarCore"
    if not core_dir.is_dir():
        return
    for f in sorted(core_dir.rglob("*.swift")):
        rel = f.relative_to(root).as_posix()
        for lineno, line in enumerate(f.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            m = re.match(r"^\s*import\s+([A-Za-z0-9_]+)\b", line)
            if m and m.group(1) not in TASKBAR_CORE_ALLOWED_IMPORTS:
                errors.append(f"[taskbarcore-imports] Disallowed `import {m.group(1)}` in {rel}:{lineno}; TaskbarCore allows only {sorted(TASKBAR_CORE_ALLOWED_IMPORTS)}.")


def check_settings_chokepoint(root: Path, errors: list[str]) -> None:
    src_dir = root / "Sources/MacTaskbar"
    if not src_dir.is_dir():
        return
    re_defaults_key = re.compile(r'defaults\.\w+\([^)]*forKey:\s*"([^"]+)"')
    for f in sorted(src_dir.rglob("*.swift")):
        rel = f.relative_to(root).as_posix()
        if rel in SETTINGS_ACCESSOR_ALLOWLIST:
            continue
        code = _strip_comments(f.read_text(encoding="utf-8", errors="replace"), ".swift")
        for m in re_defaults_key.finditer(code):
            errors.append(f"[settings-chokepoint] Direct defaults `forKey: \"{m.group(1)}\"` in {rel}; route first-party preference access through Settings accessors.")


def check_atomic_writes(root: Path, errors: list[str]) -> None:
    for f in _source_files(root):
        rel = f.relative_to(root).as_posix()
        if not rel.startswith("Sources/") or f.suffix != ".swift":
            continue
        for lineno, line in enumerate(f.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            code = re.sub(r"//.*$", "", line)
            if ".write(to:" in code and ".atomic" not in code and not _has_allow_comment(line, "atomic-writes"):
                errors.append(f"[atomic-writes] Non-atomic `.write(to:)` in {rel}:{lineno}; pass `options: .atomic` to prevent torn state files.")
            if "createFile(atPath:" in code and rel not in CREATE_FILE_ALLOWLIST and not _has_allow_comment(line, "atomic-writes"):
                errors.append(f"[atomic-writes] Unlisted `createFile(atPath:)` in {rel}:{lineno}; use atomic write or document append-log necessity.")


def check_test_catalog_parity(root: Path, errors: list[str]) -> None:
    cat_path = root / "scripts/testing/catalog.py"
    tests_dir = root / "Tests"
    if not cat_path.is_file() or not tests_dir.is_dir():
        return
    ctext = cat_path.read_text(encoding="utf-8", errors="replace")
    m = re.search(r"DIRECTORIES\s*=\s*\{([^}]+)\}", ctext)
    if not m:
        errors.append("[test-catalog-parity] Cannot parse DIRECTORIES from scripts/testing/catalog.py.")
        return
    known_dirs = set(re.findall(r':\s*"([^"]+)"', m.group(1)))
    targets = ("TaskbarCoreTests", "ShelfRuntimeTests")
    for target in targets:
        tdir = tests_dir / target
        if not tdir.is_dir():
            continue
        for f in sorted(tdir.rglob("*.swift")):
            rel = f.relative_to(tdir)
            if not rel.parts or rel.parts[0] not in known_dirs:
                errors.append(f"[test-catalog-parity] Test file Tests/{target}/{rel.as_posix()} is outside catalog.py behavior groups {sorted(known_dirs)}.")
            classes = re.findall(r"\bclass\s+(\w+)\s*:\s*XCTestCase", f.read_text(encoding="utf-8", errors="replace"))
            if not classes:
                errors.append(f"[test-catalog-parity] Tests/{target}/{rel.as_posix()} defines no XCTestCase subclass discoverable by catalog.py.")


def _strip_code_fences(text: str) -> str:
    lines = []
    fence = None
    for line in text.splitlines():
        m = re.match(r"^\s*(`{3,}|~{3,})", line)
        if m:
            tok = m[1]
            if fence is None:
                fence = tok
            elif tok[0] == fence[0] and len(tok) >= len(fence):
                fence = None
            continue
        if fence is None:
            lines.append(line)
    return "\n".join(lines)


def check_docs(root: Path, errors: list[str]) -> None:
    for retired_dir in RETIRED_DOC_DIRS:
        if (root / retired_dir).exists():
            errors.append(
                f"[doc-budget] Retired directory `{retired_dir}/` must not be recreated; "
                "encode durable rules in code, scripts/repo_lint.py, --help, or tests."
            )

    doc_files: list[Path] = []
    notes_bytes = 0
    for p in sorted(root.rglob("*.md")):
        rel = p.relative_to(root).as_posix()
        if rel.startswith((".git/", ".build/", "build/", ".artifacts/", "dist/", "LICENSES/")):
            continue
        doc_files.append(p)
        if rel not in ALLOWED_DOC_FILES and not rel.startswith(ALLOWED_DOC_PREFIXES):
            errors.append(
                f"[doc-budget] Unapproved markdown file `{rel}`; encode rules in scripts/repo_lint.py, "
                "types, --help, or tests instead of adding prose (or update ALLOWED_DOC_FILES if genuinely required)."
            )
        if rel.startswith("docs/notes/"):
            notes_bytes += p.stat().st_size

    agents_md = root / "AGENTS.md"
    if agents_md.is_file():
        agents_bytes = agents_md.stat().st_size
        if agents_bytes > MAX_AGENTS_MD_BYTES:
            errors.append(
                f"[doc-budget] AGENTS.md is {agents_bytes} B (limit {MAX_AGENTS_MD_BYTES} B); "
                "move enforceable rules into scripts/repo_lint.py, types, or tests."
            )
    if notes_bytes > MAX_NOTES_TOTAL_BYTES:
        errors.append(
            f"[doc-budget] docs/notes/*.md total is {notes_bytes} B (limit {MAX_NOTES_TOTAL_BYTES} B); "
            "prune prose or convert rules into automated checks."
        )

    re_inline_link = re.compile(r"!?\[[^\]\n]*\]\(\s*(<[^>]+>|[^\s)]+)(?:\s+[\"'][^\n]*?[\"'])?\s*\)")
    re_backtick_path = re.compile(r"`((?:Sources|Tests|scripts|Vendor|docs)/[A-Za-z0-9_./-]+)`")

    for src in doc_files:
        rel = src.relative_to(root).as_posix()
        raw = src.read_text(encoding="utf-8", errors="replace")
        prose = _strip_code_fences(raw)

        if rel != "THIRD_PARTY.md":
            for line_no, line in enumerate(raw.splitlines(), 1):
                for ch in line:
                    if unicodedata.category(ch).startswith("L") and not unicodedata.name(ch, "").startswith("LATIN"):
                        errors.append(f"[doc-english] Non-English letter {ch!r} in {rel}:{line_no}; keep technical docs in English.")
                        break

        for ghost in BANNED_GHOST_SYMBOLS:
            if ghost in raw:
                errors.append(f"[doc-links-and-symbols] Ghost symbol `{ghost}` in {rel} does not exist in Sources/.")

        for m in re_inline_link.finditer(prose):
            target = m.group(1).strip("<>")
            parsed = urlsplit(target)
            if parsed.scheme or parsed.netloc:
                continue
            path = (src.parent / unquote(parsed.path)).resolve() if parsed.path else src
            if not path.exists():
                if ".artifacts" in path.parts:
                    continue
                errors.append(f"[doc-links-and-symbols] Broken link in {rel} -> {target}.")

        prose_no_links = re_inline_link.sub("", prose)
        for m in re_backtick_path.finditer(prose_no_links):
            bpath = m.group(1).rstrip(".,:;")
            if "*" in bpath:
                continue
            if not (root / bpath).exists():
                errors.append(f"[doc-links-and-symbols] Missing backticked path `{bpath}` referenced in {rel}.")


def check_no_em_dash(root: Path, errors: list[str]) -> None:
    em_dash = "\u2014"
    allowed_suffixes = {".swift", ".py", ".sh", ".md", ".c", ".m", ".h"}
    skip_parts = {".git", ".build", "build", ".artifacts", "dist", "Vendor", "LICENSES"}
    candidates: list[Path] = []
    for name in ("AGENTS.md", "README.md"):
        p = root / name
        if p.is_file():
            candidates.append(p)
    for base in ("Sources", "Tests", "scripts", "docs"):
        d = root / base
        if not d.is_dir():
            continue
        for f in sorted(d.rglob("*")):
            if not f.is_file() or f.suffix not in allowed_suffixes:
                continue
            rel_parts = f.relative_to(root).parts
            if any(part in skip_parts for part in rel_parts):
                continue
            candidates.append(f)
    for f in candidates:
        rel = f.relative_to(root).as_posix()
        for lineno, line in enumerate(f.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if em_dash in line:
                errors.append(f"[no-em-dash] Em dash in {rel}:{lineno}; rewrite using commas, colons, or separate sentences.")


def check_watch_registry(root: Path, errors: list[str]) -> None:
    watch_path = root / "scripts/watch_registry.json"
    if not watch_path.is_file():
        errors.append("[upstream-watch] Missing scripts/watch_registry.json; restore the upstream diff registry.")
        return
    try:
        data = json.loads(watch_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f"[upstream-watch] Invalid JSON in scripts/watch_registry.json: {exc}.")
        return

    third_party = root / "THIRD_PARTY.md"
    tp_text = third_party.read_text(encoding="utf-8", errors="replace") if third_party.is_file() else ""
    if not isinstance(data, dict):
        errors.append("[upstream-watch] scripts/watch_registry.json must be a JSON object.")
        return
    upstreams = data.get("upstreams")
    if not isinstance(upstreams, dict) or not upstreams:
        errors.append("[upstream-watch] scripts/watch_registry.json must define at least one upstream.")
        return
    for name, info in sorted(upstreams.items()):
        commit = info.get("reviewed_commit") if isinstance(info, dict) else None
        url = info.get("url") if isinstance(info, dict) else None
        if not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{40}", commit):
            errors.append(f"[upstream-watch] Upstream `{name}` must have a 40-char lowercase hex reviewed_commit.")
        if not isinstance(url, str) or not url.strip():
            errors.append(f"[upstream-watch] Upstream `{name}` is missing a repository url.")
        if name not in tp_text:
            errors.append(f"[upstream-watch] Watched upstream `{name}` is not attributed in THIRD_PARTY.md.")

    topics = data.get("topics")
    if not isinstance(topics, list) or not topics:
        errors.append("[upstream-watch] scripts/watch_registry.json must define at least one topic.")
        return
    for topic in topics:
        if not isinstance(topic, dict):
            errors.append("[upstream-watch] Topic entry must be a JSON object.")
            continue
        raw_id = topic.get("id")
        tid = raw_id.strip() if isinstance(raw_id, str) and raw_id.strip() else None
        label = tid or "<missing>"
        description = topic.get("description")
        owners = topic.get("local_owners")
        invariants = topic.get("invariants")
        watches = topic.get("watches")
        if tid is None:
            errors.append("[upstream-watch] Topic is missing a non-empty string `id`.")
        if not isinstance(description, str) or not description.strip():
            errors.append(f"[upstream-watch] Topic `{label}` must define a non-empty string `description`.")
        if not isinstance(invariants, list) or not invariants or not all(isinstance(i, str) and i.strip() for i in invariants):
            errors.append(f"[upstream-watch] Topic `{label}` must define a non-empty list of string `invariants`.")
        if not isinstance(owners, list) or not owners:
            errors.append(f"[upstream-watch] Topic `{label}` must define non-empty local_owners.")
        else:
            for owner in owners:
                if not isinstance(owner, str) or not owner.startswith("Sources/") or not (root / owner).is_file():
                    errors.append(f"[upstream-watch] Topic `{label}` references missing or non-Sources local_owner `{owner}`.")
        if not isinstance(watches, list) or not watches:
            errors.append(f"[upstream-watch] Topic `{label}` must define at least one upstream watch.")
        else:
            for watch in watches:
                if not isinstance(watch, dict):
                    errors.append(f"[upstream-watch] Topic `{label}` watch entry must be a JSON object.")
                    continue
                uname = watch.get("upstream", "")
                paths = watch.get("paths")
                if not isinstance(uname, str) or uname not in upstreams:
                    errors.append(f"[upstream-watch] Topic `{label}` references undeclared upstream `{uname}`.")
                if not isinstance(paths, list) or not paths or not all(isinstance(p, str) and p.strip() for p in paths):
                    errors.append(f"[upstream-watch] Topic `{label}` watch for `{uname}` must list non-empty string `paths`.")


def lint(root: Path) -> dict:
    root = root.resolve()
    errors: list[str] = []
    check_private_apis(root, errors)
    check_watch_registry(root, errors)
    check_prerelease_compat(root, errors)
    check_animation_and_appkit(root, errors)
    check_scripts_sdk_options(root, errors)
    check_bundle_and_legal(root, errors)
    check_taskbarcore_imports(root, errors)
    check_settings_chokepoint(root, errors)
    check_atomic_writes(root, errors)
    check_test_catalog_parity(root, errors)
    check_docs(root, errors)
    check_no_em_dash(root, errors)
    return {"ok": not errors, "error_count": len(errors), "errors": errors}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    result = lint(args.repo)
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        for err in result["errors"]:
            print(err)
        print("PASS" if result["ok"] else f"FAIL ({result['error_count']} errors)")
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
