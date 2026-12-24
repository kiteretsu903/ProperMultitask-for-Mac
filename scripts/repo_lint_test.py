#!/usr/bin/env python3
"""Positive and negative fixture tests for scripts/repo_lint.py."""
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import repo_lint


class RepoLintTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self._seed_valid_repo()

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def _seed_valid_repo(self):
        self.write("Package.swift", "// swift-tools-version: 5.9\nlet platforms = [.macOS(.v14)]\n")
        self.write("THIRD_PARTY.md", "# Third Party\n- GenieWarpMesh (MIT)\n- ExampleLib (GPL-3.0-or-later)\n")
        self.write("Vendor/GenieWarpMesh/LICENSE", "MIT\n")
        self.write("scripts/swift-sdk-options.sh", "macos 14.0\n")
        self.write("scripts/proof_support.py", 'return {"minimum": "14.0"}\n')
        self.write("scripts/bundle.py", "LSMinimumSystemVersion='14.0'\nshutil.copy2(\"Vendor/GenieWarpMesh/LICENSE\", out)\n")
        self.write("scripts/testing/catalog.py", 'DIRECTORIES = {"taskbar": "Taskbar"}\n')
        self.write("Tests/TaskbarCoreTests/Taskbar/SampleTests.swift", "final class SampleTests: XCTestCase {}\n")
        self.write("Sources/TaskbarCore/Model.swift", "import Foundation\npublic struct Model: Codable {}\n")
        self.write("Sources/MacTaskbar/Recovery.swift", 'import AppKit\nclass S { let defaults = UserDefaults.standard; func f() { _ = defaults.bool(forKey: "k") } }\n')
        self.write("Sources/MacTaskbar/Platform.swift", 'import Foundation\nlet p = dlsym(nil, "CGSMainConnectionID")\n')
        self.write("scripts/private_api_manifest.json", json.dumps({
            "retired_bans": {"SLSSetDockRectWithOrientation": "Retired."},
            "symbols": [{
                "symbol": "CGSMainConnectionID",
                "kind": "cgs",
                "owner": ["Sources/MacTaskbar/Platform.swift"],
                "failure_behavior": "returns 0",
                "last_verified_macos": "27.2",
            }],
        }))
        self.write("scripts/watch_registry.json", json.dumps({
            "upstreams": {
                "ExampleLib": {
                    "url": "https://github.com/exampleorg/ExampleLib.git",
                    "license": "GPL-3.0-or-later",
                    "reviewed_commit": "f1bcd988c04ef8a8756a49530425deb8b923e158",
                }
            },
            "topics": [{
                "id": "skylight-spaces",
                "description": "Spaces",
                "local_owners": ["Sources/MacTaskbar/Platform.swift"],
                "invariants": ["Keep dynamic lookup."],
                "watches": [{"upstream": "ExampleLib", "paths": ["ExampleLib/Utilities/PrivateApis.swift"]}],
            }],
        }))

    def test_valid_repo_passes(self):
        res = repo_lint.lint(self.root)
        self.assertTrue(res["ok"], res["errors"])

    def test_private_api_unlisted_stale_and_retired(self):
        self.write("Sources/MacTaskbar/Other.swift", 'let x = dlsym(nil, "CGSNewSecret")\nlet y = "SLSSetDockRectWithOrientation"\n')
        res = repo_lint.lint(self.root)
        self.assertFalse(res["ok"])
        joined = "\n".join(res["errors"])
        self.assertIn("Unlisted private API `CGSNewSecret`", joined)
        self.assertIn("Retired symbol `SLSSetDockRectWithOrientation`", joined)

        self.write("Sources/MacTaskbar/Other.swift", "")
        self.write("Sources/MacTaskbar/Platform.swift", "import Foundation\n")
        res2 = repo_lint.lint(self.root)
        self.assertFalse(res2["ok"])
        self.assertIn("Stale manifest entry `CGSMainConnectionID`", "\n".join(res2["errors"]))

    def test_prerelease_compat_rule(self):
        self.write("Sources/TaskbarCore/ShelfArrangement.swift", "struct ShelfArrangement { var schemaVersion = 1 }\n")
        res = repo_lint.lint(self.root)
        self.assertFalse(res["ok"])
        self.assertIn("[no-prerelease-compat]", res["errors"][0])

    def test_animation_flush_blur_and_motion_rate(self):
        self.write("Sources/MacTaskbar/PreviewExtra.swift", "CATransaction.flush()\n")
        self.write("Sources/MacTaskbar/ShelfCustom.swift", "layer.backgroundFilters = []\n")
        self.write("Sources/MacTaskbar/ShelfPagePlayback.swift", "let anim = CABasicAnimation()\n")
        self.write("Sources/MacTaskbar/PanelAnim.swift", "NSAnimationContext.runAnimationGroup { _ in p.animator().alphaValue = 0 }\n")
        res = repo_lint.lint(self.root)
        joined = "\n".join(res["errors"])
        self.assertIn("[no-catransaction-flush]", joined)
        self.assertIn("[no-live-blur-filter]", joined)
        self.assertIn("[shelf-motion-rate]", joined)
        self.assertIn("[no-appkit-animator]", joined)

        # Inline allow comments with reason pass for flush, blur, and animator.
        self.write("Sources/MacTaskbar/PreviewExtra.swift", "CATransaction.flush() // repo-lint: allow no-catransaction-flush: verified fence\n")
        self.write("Sources/MacTaskbar/ShelfCustom.swift", "layer.backgroundFilters = [] // repo-lint: allow no-live-blur-filter: bounded backdrop\n")
        self.write("Sources/MacTaskbar/ShelfPagePlayback.swift", "let anim = CABasicAnimation(); ShelfMotionRate.configure(anim)\n")
        self.write("Sources/MacTaskbar/PanelAnim.swift", "")
        res2 = repo_lint.lint(self.root)
        self.assertTrue(res2["ok"], res2["errors"])

    def test_sdk_options_and_bundle_legal(self):
        self.write("scripts/bad_build.sh", "#!/bin/bash\nswift build\n")
        self.write("scripts/bundle.py", "LSMinimumSystemVersion='15.0'\nshutil.copy2(\"README.md\", out)\n")
        res = repo_lint.lint(self.root)
        joined = "\n".join(res["errors"])
        self.assertIn("[sdk-options]", joined)
        self.assertIn("[bundle-and-legal]", joined)

    def test_taskbarcore_imports_settings_atomic_catalog_and_docs(self):
        self.write("Sources/TaskbarCore/Bad.swift", "import AppKit\n")
        self.write("Sources/MacTaskbar/Rogue.swift", 'let v = defaults.bool(forKey: "sneaky")\n')
        self.write("Sources/MacTaskbar/Writer.swift", 'try data.write(to: url)\n')
        self.write("Tests/TaskbarCoreTests/Orphan/MissingGroupTests.swift", "final class MissingGroupTests: XCTestCase {}\n")
        self.write("README.md", "See [missing](missing.md) and `Sources/DoesNotExist.swift`.\n")
        res = repo_lint.lint(self.root)
        joined = "\n".join(res["errors"])
        self.assertIn("[taskbarcore-imports]", joined)
        self.assertIn("[settings-chokepoint]", joined)
        self.assertIn("[atomic-writes]", joined)
        self.assertIn("[test-catalog-parity]", joined)
        self.assertIn("[doc-links-and-symbols]", joined)

    def test_doc_budget_and_allowed_locations(self):
        self.write("AGENTS.md", "# ProperTaskbar\nSee [notes](docs/notes/sample.md).\n")
        self.write("docs/notes/sample.md", "# Sample Note\nNon-derivable OS constraint.\n")
        res = repo_lint.lint(self.root)
        self.assertTrue(res["ok"], res["errors"])

        self.write("scripts/demo/README.md", "# Scripts\n")
        self.write("docs/wiki/note.md", "# Wiki\n")
        self.write("AGENTS.md", "a" * (repo_lint.MAX_AGENTS_MD_BYTES + 1))
        self.write("docs/notes/big.md", "b" * (repo_lint.MAX_NOTES_TOTAL_BYTES + 1))
        self.write("docs/notes/zh.md", "# 中文\n")
        res_bad = repo_lint.lint(self.root)
        self.assertFalse(res_bad["ok"])
        joined = "\n".join(res_bad["errors"])
        self.assertIn("Unapproved markdown file `scripts/demo/README.md`", joined)
        self.assertIn("Retired directory `docs/wiki/`", joined)
        self.assertIn("AGENTS.md is", joined)
        self.assertIn("docs/notes/*.md total is", joined)
        self.assertIn("[doc-english]", joined)

    def test_no_em_dash_rule(self):
        em_dash = "\u2014"
        self.write("Sources/MacTaskbar/Sample.swift", f"// Comment {em_dash} detail\n")
        self.write("scripts/sample.py", f"# Note {em_dash} detail\n")
        self.write("docs/notes/sample.md", f"# Note\nText {em_dash} detail.\n")
        res = repo_lint.lint(self.root)
        self.assertFalse(res["ok"])
        joined = "\n".join(res["errors"])
        self.assertIn("[no-em-dash] Em dash in Sources/MacTaskbar/Sample.swift:1", joined)
        self.assertIn("[no-em-dash] Em dash in scripts/sample.py:1", joined)
        self.assertIn("[no-em-dash] Em dash in docs/notes/sample.md:2", joined)

    def test_lazy_private_api_and_watch_registry_rules(self):
        self.write(
            "Sources/MacTaskbar/Lazy.swift",
            "final class C {\n"
            '    private lazy var single = dlsym(nil, "CGSMainConnectionID")\n'
            "    private lazy var split =\n"
            '        dlsym(nil, "CGSMainConnectionID")\n'
            "    private lazy var closure: Int? = {\n"
            '        _ = symbol("CGSMainConnectionID", Int.self)\n'
            "        return nil\n"
            "    }()\n"
            "}\n",
        )
        self.write("scripts/watch_registry.json", json.dumps({
            "upstreams": {
                "UnknownUpstream": {
                    "url": "",
                    "reviewed_commit": "short",
                }
            },
            "topics": [{
                "local_owners": ["Sources/MacTaskbar/Missing.swift"],
                "invariants": [],
                "watches": [{"upstream": "ExampleLib", "paths": "ExampleLib/PrivateApis.swift"}],
            }],
        }))
        res = repo_lint.lint(self.root)
        self.assertFalse(res["ok"])
        joined = "\n".join(res["errors"])
        self.assertIn("Unsynchronized lazy private symbol lookup in Sources/MacTaskbar/Lazy.swift:2", joined)
        self.assertIn("Unsynchronized lazy private symbol lookup in Sources/MacTaskbar/Lazy.swift:3", joined)
        self.assertIn("Unsynchronized lazy private symbol lookup in Sources/MacTaskbar/Lazy.swift:5", joined)
        self.assertIn("[upstream-watch] Upstream `UnknownUpstream` must have a 40-char lowercase hex reviewed_commit", joined)
        self.assertIn("[upstream-watch] Watched upstream `UnknownUpstream` is not attributed in THIRD_PARTY.md", joined)
        self.assertIn("[upstream-watch] Topic is missing a non-empty string `id`", joined)
        self.assertIn("[upstream-watch] Topic `<missing>` must define a non-empty string `description`", joined)
        self.assertIn("[upstream-watch] Topic `<missing>` references missing or non-Sources local_owner", joined)
        self.assertIn("[upstream-watch] Topic `<missing>` references undeclared upstream `ExampleLib`", joined)
        self.assertIn("[upstream-watch] Topic `<missing>` watch for `ExampleLib` must list non-empty string `paths`", joined)


if __name__ == "__main__":
    unittest.main()
