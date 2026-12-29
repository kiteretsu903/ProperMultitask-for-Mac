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
        self.write("LICENSE", "GPL-3.0-only\n")
        self.write("THIRD_PARTY.md", "# Third Party\n- GenieWarpMesh (MIT)\n")
        self.write("Vendor/GenieWarpMesh/LICENSE", "MIT\n")
        self.write("scripts/swift-sdk-options.sh", "macos 14.0\n")
        self.write(
            "scripts/bundle.py",
            "LSMinimumSystemVersion='14.0'\n"
            'shutil.copy2("LICENSE", out)\n'
            'shutil.copy2("Vendor/GenieWarpMesh/LICENSE", out)\n'
            "def verify_build_metadata(executable):\n"
            "    return {'minimum': '14.0'}\n",
        )
        self.write("Sources/TaskbarCore/Model.swift", "import Foundation\npublic struct Model: Codable {}\n")
        self.write("Sources/ProperMultitask/Recovery.swift", 'import AppKit\nclass S { let defaults = UserDefaults.standard; func f() { _ = defaults.bool(forKey: "k") } }\n')
        self.write("Sources/ProperMultitask/Platform.swift", 'import Foundation\nlet p = dlsym(nil, "CGSMainConnectionID")\n')
        self.write("scripts/private_api_manifest.json", json.dumps({
            "retired_bans": {"SLSSetDockRectWithOrientation": "Retired."},
            "symbols": [{
                "symbol": "CGSMainConnectionID",
                "kind": "cgs",
                "owner": ["Sources/ProperMultitask/Platform.swift"],
                "failure_behavior": "returns 0",
                "last_verified_macos": "27.2",
            }],
        }))

    def test_valid_repo_passes(self):
        res = repo_lint.lint(self.root)
        self.assertTrue(res["ok"], res["errors"])

    def test_private_api_unlisted_stale_and_retired(self):
        self.write("Sources/ProperMultitask/Other.swift", 'let x = dlsym(nil, "CGSNewSecret")\nlet y = "SLSSetDockRectWithOrientation"\n')
        res = repo_lint.lint(self.root)
        self.assertFalse(res["ok"])
        joined = "\n".join(res["errors"])
        self.assertIn("Unlisted private API `CGSNewSecret`", joined)
        self.assertIn("Retired symbol `SLSSetDockRectWithOrientation`", joined)

        self.write("Sources/ProperMultitask/Other.swift", "")
        self.write("Sources/ProperMultitask/Platform.swift", "import Foundation\n")
        res2 = repo_lint.lint(self.root)
        self.assertFalse(res2["ok"])
        self.assertIn("Stale manifest entry `CGSMainConnectionID`", "\n".join(res2["errors"]))

    def test_prerelease_compat_rule(self):
        self.write("Sources/TaskbarCore/ShelfApplePreset.swift", 'let ids = ["com.apple.MigrateAssistant"]\n')
        self.assertTrue(repo_lint.lint(self.root)["ok"])

        self.write("Sources/TaskbarCore/NewModel.swift", "struct NewModel { var schemaVersion = 1 }\n")
        self.write("Sources/ProperMultitask/NewStore.swift", "struct Store: Codable { var legacyKey: String }\n")
        res = repo_lint.lint(self.root)
        self.assertFalse(res["ok"])
        joined = "\n".join(res["errors"])
        self.assertIn("[no-prerelease-compat] `schemaVersion` in Sources/TaskbarCore/NewModel.swift:1", joined)
        self.assertIn("[no-prerelease-compat] `legacyKey` in Sources/ProperMultitask/NewStore.swift:1", joined)

    def test_animation_flush_blur_and_motion_rate(self):
        self.write("Sources/ProperMultitask/ShelfMotionRate.swift", "let anim = CABasicAnimation()\n")
        self.assertTrue(repo_lint.lint(self.root)["ok"])

        self.write("Sources/ProperMultitask/PreviewExtra.swift", "CATransaction.flush()\n")
        self.write("Sources/ProperMultitask/ShelfCustom.swift", "layer.backgroundFilters = []\n")
        self.write("Sources/ProperMultitask/AnyAnimatedView.swift", "let anim = CABasicAnimation()\n")
        self.write("Sources/ProperMultitask/PanelAnim.swift", "NSAnimationContext.runAnimationGroup { _ in p.animator().alphaValue = 0 }\n")
        res = repo_lint.lint(self.root)
        joined = "\n".join(res["errors"])
        self.assertIn("[no-catransaction-flush]", joined)
        self.assertIn("[no-live-blur-filter]", joined)
        self.assertIn("[shelf-motion-rate] CAAnimation in Sources/ProperMultitask/AnyAnimatedView.swift:1", joined)
        self.assertIn("[no-appkit-animator]", joined)

        # Inline allow comments with reason pass for flush, blur, and animator.
        self.write("Sources/ProperMultitask/PreviewExtra.swift", "CATransaction.flush() // repo-lint: allow no-catransaction-flush: verified fence\n")
        self.write("Sources/ProperMultitask/ShelfCustom.swift", "layer.backgroundFilters = [] // repo-lint: allow no-live-blur-filter: bounded backdrop\n")
        self.write("Sources/ProperMultitask/AnyAnimatedView.swift", "let anim = CABasicAnimation(); ShelfMotionRate.configure(anim)\n")
        self.write("Sources/ProperMultitask/PanelAnim.swift", "")
        res2 = repo_lint.lint(self.root)
        self.assertTrue(res2["ok"], res2["errors"])

    def test_sdk_options_and_bundle_legal(self):
        self.write("scripts/bad_build.sh", "#!/bin/bash\nswift build\n")
        self.write(
            "scripts/bundle.py",
            "LSMinimumSystemVersion='15.0'\n"
            "# shutil.copy2(\"LICENSE\", out)\n"
            "shutil.copy2('Vendor/GenieWarpMesh/LICENSE', out)\n"
            "shutil.copy2(\"README.md\", out)\n",
        )
        self.write("LICENSES/ExampleLib.txt", "MIT\n")
        res = repo_lint.lint(self.root)
        joined = "\n".join(res["errors"])
        self.assertIn("[sdk-options]", joined)
        self.assertIn("[bundle-and-legal]", joined)
        self.assertIn("verify_build_metadata must check minos 14.0", joined)
        self.assertIn("scripts/bundle.py must copy root LICENSE into app bundle.", joined)
        self.assertNotIn("scripts/bundle.py must copy Vendor/GenieWarpMesh/LICENSE into app bundle.", joined)
        self.assertIn("LICENSES/ExampleLib.txt is not attributed in THIRD_PARTY.md (orphaned license?).", joined)
        self.assertIn("scripts/bundle.py must copy LICENSES/ExampleLib.txt into app bundle.", joined)

        (self.root / "LICENSE").unlink()
        res_no_license = repo_lint.lint(self.root)
        self.assertIn("[bundle-and-legal] Missing root LICENSE file.", "\n".join(res_no_license["errors"]))

    def test_taskbarcore_imports_settings_atomic_and_docs(self):
        self.write("Sources/TaskbarCore/Bad.swift", "import AppKit\n")
        self.write("Sources/ProperMultitask/Rogue.swift", 'let v = defaults.bool(forKey: "sneaky")\n')
        self.write("Sources/ProperMultitask/Writer.swift", 'try data.write(to: url)\n')
        self.write("README.md", "See [missing](missing.md) and `Sources/DoesNotExist.swift`.\n")
        res = repo_lint.lint(self.root)
        joined = "\n".join(res["errors"])
        self.assertIn("[taskbarcore-imports]", joined)
        self.assertIn("[settings-chokepoint]", joined)
        self.assertIn("[atomic-writes]", joined)
        self.assertIn("[doc-links-and-symbols]", joined)

    def test_doc_budget_and_allowed_locations(self):
        self.write("AGENTS.md", "# ProperMultitask\nSee [notes](docs/notes/sample.md).\n")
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
        self.write("Sources/ProperMultitask/Sample.swift", f"// Comment {em_dash} detail\n")
        self.write("scripts/sample.py", f"# Note {em_dash} detail\n")
        self.write("docs/notes/sample.md", f"# Note\nText {em_dash} detail.\n")
        res = repo_lint.lint(self.root)
        self.assertFalse(res["ok"])
        joined = "\n".join(res["errors"])
        self.assertIn("[no-em-dash] Em dash in Sources/ProperMultitask/Sample.swift:1", joined)
        self.assertIn("[no-em-dash] Em dash in scripts/sample.py:1", joined)
        self.assertIn("[no-em-dash] Em dash in docs/notes/sample.md:2", joined)

    def test_lazy_private_api_rules(self):
        self.write(
            "Sources/ProperMultitask/Lazy.swift",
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
        res = repo_lint.lint(self.root)
        self.assertFalse(res["ok"])
        joined = "\n".join(res["errors"])
        self.assertIn("Unsynchronized lazy private symbol lookup in Sources/ProperMultitask/Lazy.swift:2", joined)
        self.assertIn("Unsynchronized lazy private symbol lookup in Sources/ProperMultitask/Lazy.swift:3", joined)
        self.assertIn("Unsynchronized lazy private symbol lookup in Sources/ProperMultitask/Lazy.swift:5", joined)


if __name__ == "__main__":
    unittest.main()
