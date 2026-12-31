#!/usr/bin/env python3
"""Enforce structural, private-API, persistence, animation, build, and doc invariants."""
from __future__ import annotations

import argparse
import ast
import json
from pathlib import Path
import re
import sys
import unicodedata
from urllib.parse import unquote, urlsplit

TASKBAR_CORE_ALLOWED_IMPORTS = {"Foundation", "CoreGraphics", "CoreFoundation", "Darwin"}

SETTINGS_ACCESSOR_ALLOWLIST = {
    "Sources/ProperMultitask/Recovery.swift",
    "Sources/ProperMultitask/StageManagerPreview.swift",
    "Sources/ProperMultitask/ShelfPinchRecognizer.swift",
    "Sources/ProperMultitask/ExcludedApps.swift",
    "Sources/ProperMultitask/SelectionTint.swift",
    "Sources/ProperMultitask/PreviewCaptureQuality.swift",
    "Sources/ProperMultitask/ShelfGestureDisplay.swift",
}

LIVE_BLUR_ALLOWLIST = {
    "Sources/ProperMultitask/ShelfReveal.swift",
    "Sources/ProperMultitask/ShelfLaunchDeparture.swift",
}

CREATE_FILE_ALLOWLIST = {
    "Sources/ProperMultitask/RefreshDiagnostics.swift",
    "Sources/ProperMultitask/ShelfPortal.swift",
}

SHELF_MOTION_RATE_EXEMPT = {
    "Sources/ProperMultitask/ShelfMotionRate.swift",
}

BANNED_GHOST_SYMBOLS = ("NSCollectionView",)

KNOWN_MINOS = "14.0"

ALLOWED_DOC_FILES = {
    ".agents/skills/public-release/SKILL.md",
    "docs/clipboard.md",
    "docs/window-switcher.md",
    "AGENTS.md",
    "PRIVACY.md",
    "README.md",
    "SECURITY.md",
    "THIRD_PARTY.md",
    "Vendor/GenieWarpMesh/LOCAL_CHANGES.md",
}
ALLOWED_DOC_PREFIXES = ("docs/notes/", "docs/releases/")
RETIRED_DOC_DIRS = ("docs/wiki", "docs/raw", "docs/archive", "docs/plans")
MAX_AGENTS_MD_BYTES = 5000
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
    persistence_pat = re.compile(r'\b(Codable|Decodable|Encodable|JSONDecoder|JSONEncoder|PropertyListDecoder|PropertyListEncoder|StateFileWriter|UserDefaults)\b')
    apple_bundle_id_pat = re.compile(r'"com\.apple\.[^"]*"')

    candidates: list[Path] = []
    core_dir = root / "Sources/TaskbarCore"
    if core_dir.is_dir():
        candidates.extend(sorted(core_dir.glob("*.swift")))
    app_dir = root / "Sources/ProperMultitask"
    if app_dir.is_dir():
        for p in sorted(app_dir.glob("*.swift")):
            code = _strip_comments(p.read_text(encoding="utf-8", errors="replace"), ".swift")
            if persistence_pat.search(code):
                candidates.append(p)

    for p in candidates:
        rel = p.relative_to(root).as_posix()
        in_block_comment = False
        for lineno, line in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if "/*" in line:
                in_block_comment = True
            code_part = "" if in_block_comment else re.sub(r"//.*$", "", line)
            if "*/" in line:
                in_block_comment = False
            if not code_part or _has_allow_comment(line, "no-prerelease-compat"):
                continue
            cleaned = apple_bundle_id_pat.sub('""', code_part)
            m = pat.search(cleaned)
            if m:
                errors.append(f"[no-prerelease-compat] `{m.group(1)}` in {rel}:{lineno}; ProperMultitask is unreleased, so replace formats outright without version/migration layers.")


def check_animation_and_appkit(root: Path, errors: list[str]) -> None:
    blur_pats = [
        re.compile(r'CIGaussianBlur'),
        re.compile(r'layerUsesCoreImageFilters\s*=\s*true'),
        re.compile(r'\bbackgroundFilters\b'),
        re.compile(r'\bcompositingFilter\b'),
        re.compile(r'NSClassFromString\(\s*"CAFilter"\s*\)'),
        re.compile(r'\.filters\s*='),
    ]
    ca_anim_pat = re.compile(r'\bCA(?:Basic|Spring|Keyframe)Animation\(')
    for f in _source_files(root):
        rel = f.relative_to(root).as_posix()
        if not rel.startswith("Sources/"):
            continue
        raw = f.read_text(encoding="utf-8", errors="replace")
        has_motion_rate = "ShelfMotionRate" in raw
        lines = raw.splitlines()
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

            if rel not in SHELF_MOTION_RATE_EXEMPT:
                if "CADisplayLink(" in code_part or ".displayLink(target:" in code_part:
                    if not has_motion_rate and not _has_allow_comment(line, "shelf-motion-rate"):
                        errors.append(f"[shelf-motion-rate] CADisplayLink in {rel}:{lineno} must configure 80-120 Hz cadence via ShelfMotionRate.")

                if rel.startswith("Sources/ProperMultitask/") and ca_anim_pat.search(code_part):
                    if not has_motion_rate and not _has_allow_comment(line, "shelf-motion-rate"):
                        errors.append(f"[shelf-motion-rate] CAAnimation in {rel}:{lineno} must configure cadence via ShelfMotionRate.")

            if re.search(r'\bNSAnimationContext\b|\.animator\(\)', code_part):
                if not _has_allow_comment(line, "no-appkit-animator"):
                    errors.append(f"[no-appkit-animator] AppKit animator/NSAnimationContext in {rel}:{lineno}; use owned Core Animation tracks configured via ShelfMotionRate instead.")


def check_scripts_sdk_options(root: Path, errors: list[str]) -> None:
    scripts_dir = root / "scripts"
    if not scripts_dir.is_dir():
        return
    exempt = {"scripts/swift-sdk-options.sh", "scripts/repo_lint.py", "scripts/repo_lint_test.py"}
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
        if "swift-sdk-options.sh" not in raw:
            errors.append(f"[sdk-options] {rel} invokes swift build/test/swiftc without sourcing scripts/swift-sdk-options.sh; bare builds stamp the wrong macOS SDK.")


def _bundle_copy_sources(btext: str, errors: list[str]) -> list[str]:
    try:
        tree = ast.parse(btext)
    except SyntaxError as exc:
        errors.append(f"[bundle-and-legal] scripts/bundle.py failed to parse: {exc.msg}.")
        return []
    sources: list[str] = []
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        func = node.func
        is_copy2 = (
            isinstance(func, ast.Attribute)
            and func.attr == "copy2"
            and isinstance(func.value, ast.Name)
            and func.value.id == "shutil"
        )
        if is_copy2 and node.args and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str):
            sources.append(node.args[0].value)
    return sources


def check_bundle_and_legal(root: Path, errors: list[str]) -> None:
    third_party = root / "THIRD_PARTY.md"
    tp_text = third_party.read_text(encoding="utf-8", errors="replace") if third_party.is_file() else ""

    bundle_py = root / "scripts/bundle.py"
    btext = bundle_py.read_text(encoding="utf-8", errors="replace") if bundle_py.is_file() else ""
    copied_list = _bundle_copy_sources(btext, errors) if bundle_py.is_file() else []
    copied_sources = set(copied_list)

    has_root_license = (root / "LICENSE").is_file()
    if not has_root_license:
        errors.append("[bundle-and-legal] Missing root LICENSE file.")
    elif bundle_py.is_file() and "LICENSE" not in copied_sources:
        errors.append("[bundle-and-legal] scripts/bundle.py must copy root LICENSE into app bundle.")

    vendor_dir = root / "Vendor"
    if vendor_dir.is_dir():
        for sub in sorted(vendor_dir.iterdir()):
            if not sub.is_dir():
                continue
            if not (sub / "LICENSE").is_file():
                errors.append(f"[bundle-and-legal] Vendor/{sub.name} is missing LICENSE file.")
            if sub.name not in tp_text:
                errors.append(f"[bundle-and-legal] Vendor/{sub.name} is not attributed in THIRD_PARTY.md.")
            if bundle_py.is_file() and f"Vendor/{sub.name}/LICENSE" not in copied_sources:
                errors.append(f"[bundle-and-legal] scripts/bundle.py must copy Vendor/{sub.name}/LICENSE into app bundle.")

    licenses_dir = root / "LICENSES"
    if licenses_dir.is_dir():
        for f in sorted(licenses_dir.iterdir()):
            if not f.is_file() or f.name.startswith("."):
                continue
            if f.stem not in tp_text:
                errors.append(f"[bundle-and-legal] LICENSES/{f.name} is not attributed in THIRD_PARTY.md (orphaned license?).")
            if bundle_py.is_file() and f"LICENSES/{f.name}" not in copied_sources:
                errors.append(f"[bundle-and-legal] scripts/bundle.py must copy LICENSES/{f.name} into app bundle.")

    if bundle_py.is_file():
        for src_rel in copied_list:
            if src_rel.endswith(".md"):
                errors.append(f"[bundle-and-legal] scripts/bundle.py must not ship markdown doc `{src_rel}` inside app bundle.")
            if not (root / src_rel).is_file():
                errors.append(f"[bundle-and-legal] scripts/bundle.py copies missing file `{src_rel}`.")
        m_min = re.search(r"LSMinimumSystemVersion\s*=\s*'([^']+)'", btext)
        if not m_min or m_min.group(1) != KNOWN_MINOS:
            errors.append(f"[bundle-and-legal] scripts/bundle.py LSMinimumSystemVersion must match {KNOWN_MINOS}.")
        if "def verify_build_metadata" not in btext or not re.search(rf"""['"]{re.escape(KNOWN_MINOS)}['"]""", btext.split("def verify_build_metadata", 1)[1]):
            errors.append(f"[bundle-and-legal] scripts/bundle.py verify_build_metadata must check minos {KNOWN_MINOS}.")

    pkg = root / "Package.swift"
    if pkg.is_file() and ".macOS(.v14)" not in pkg.read_text(encoding="utf-8", errors="replace"):
        errors.append("[bundle-and-legal] Package.swift platforms must pin .macOS(.v14) matching minos 14.0.")

    sdk_sh = root / "scripts/swift-sdk-options.sh"
    if sdk_sh.is_file() and not re.search(rf"\bmacos(?:\s+-Xlinker)?\s+{re.escape(KNOWN_MINOS)}\b", sdk_sh.read_text(encoding="utf-8", errors="replace")):
        errors.append(f"[bundle-and-legal] scripts/swift-sdk-options.sh must pass macos {KNOWN_MINOS} to -platform_version.")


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
    src_dir = root / "Sources/ProperMultitask"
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


def lint(root: Path) -> dict:
    root = root.resolve()
    errors: list[str] = []
    check_private_apis(root, errors)
    check_prerelease_compat(root, errors)
    check_animation_and_appkit(root, errors)
    check_scripts_sdk_options(root, errors)
    check_bundle_and_legal(root, errors)
    check_taskbarcore_imports(root, errors)
    check_settings_chokepoint(root, errors)
    check_atomic_writes(root, errors)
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
