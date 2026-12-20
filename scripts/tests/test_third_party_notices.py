#!/usr/bin/env python3
"""Unit tests for scripts/generate-third-party-notices (offline)."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SCRIPT_PATH = REPO_ROOT / "scripts" / "generate-third-party-notices"


def load_generator():
    loader = importlib.machinery.SourceFileLoader("third_party_notices", str(SCRIPT_PATH))
    spec = importlib.util.spec_from_loader("third_party_notices", loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    # dataclasses resolves annotations through sys.modules.
    sys.modules[spec.name] = module
    loader.exec_module(module)
    return module


NOTICES = load_generator()


class ThirdPartyNoticesTests(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        inputs = [Path("LICENSE"), Path("NOTICE"), *(lockfile for lockfile, _ in NOTICES.LOCKFILES),
                  *(Path(path) for _, path, _ in NOTICES.FONTS), *NOTICES.OUTPUTS]
        for relative in inputs:
            (self.root / relative).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(REPO_ROOT / relative, self.root / relative)
        shutil.copytree(REPO_ROOT / NOTICES.VENDORED, self.root / NOTICES.VENDORED)

    def test_real_repository_passes(self) -> None:
        self.assertEqual(NOTICES.check(REPO_ROOT), [])

    def test_bundled_copies_carry_the_required_sections(self) -> None:
        text = (REPO_ROOT / NOTICES.OUTPUTS[0]).read_text(encoding="utf-8")
        for marker in ["Apache License", "APSL", "SwiftTerm", "xterm.js", "Sparkle", "EXTERNAL LICENSES",
                       "SIL OPEN FONT LICENSE", "KSCrash", "fishhook", "libghostty-vt", "simdutf", "Highway"]:
            self.assertIn(marker, text)
        self.assertIn("\nsentry-cocoa 9.36.1\nLicense: MIT", text)
        self.assertIn("\nSparkle 2.10.1\nLicense: MIT", text)

    def test_copy_that_differs_fails(self) -> None:
        ios = self.root / NOTICES.OUTPUTS[1]
        ios.write_text(ios.read_text(encoding="utf-8") + "drift\n", encoding="utf-8")
        self.assertIn(f"{NOTICES.OUTPUTS[1]} differs from {NOTICES.OUTPUTS[0]}", NOTICES.check(self.root))

    def test_missing_copy_fails(self) -> None:
        (self.root / NOTICES.OUTPUTS[2]).unlink()
        self.assertIn(f"{NOTICES.OUTPUTS[2]} is missing", NOTICES.check(self.root))

    def bump_swiftterm(self, lockfiles) -> None:
        for lockfile, _ in lockfiles:
            path = self.root / lockfile
            resolved = json.loads(path.read_text(encoding="utf-8"))
            for pin in resolved["pins"]:
                if pin["identity"] == "swiftterm":
                    pin["state"]["version"] = "1.99.6"
            path.write_text(json.dumps(resolved), encoding="utf-8")

    def test_bumped_pin_fails_until_regenerated(self) -> None:
        self.bump_swiftterm(NOTICES.LOCKFILES[:2])
        errors = NOTICES.check(self.root)
        self.assertTrue(any(error.startswith("SwiftTerm 1.99.6") for error in errors), errors)

    def test_lockfiles_that_disagree_fail(self) -> None:
        self.bump_swiftterm(NOTICES.LOCKFILES[1:2])
        self.assertIn("swiftterm is pinned at both 1.99.5 and 1.99.6; align the lockfiles", NOTICES.check(self.root))

    def test_test_only_pins_are_not_required(self) -> None:
        names = {pin.identity for pin in NOTICES.read_pins(REPO_ROOT)}
        self.assertFalse(names & NOTICES.TEST_ONLY)
        self.assertTrue({"sentry-cocoa", "swiftterm", "sparkle", "hummingbird", "swift-nio"} <= names)

    def test_changed_notice_fails(self) -> None:
        (self.root / "NOTICE").write_text("Tamok\nCopyright 2027 Hardmax AS\n", encoding="utf-8")
        self.assertIn("Tamok NOTICE is not embedded verbatim", NOTICES.check(self.root))

    def test_vendored_licence_is_checked_against_its_digest(self) -> None:
        path = self.root / NOTICES.VENDORED / "libghostty-vt-1.0.2/LICENSE"
        path.write_text("MIT License\n", encoding="utf-8")
        self.assertTrue(any("SHA-256" in error for error in NOTICES.check(self.root)))

    def test_render_prints_each_text_once(self) -> None:
        apache = (REPO_ROOT / "LICENSE").read_text(encoding="utf-8")
        parts = [
            NOTICES.Component("A", "1", "Apache-2.0", ["x"], "a", [("LICENSE", apache)]),
            NOTICES.Component("B", "2", "Apache-2.0", ["x"], "b", [("LICENSE.txt", "  " + apache.replace("\n", "\n "))]),
        ]
        text = NOTICES.render(parts)
        self.assertEqual(text.count("TERMS AND CONDITIONS FOR USE"), 1)
        self.assertIn("[The text of LICENSE.txt is identical to the one printed for A 1 above.]", text)

    def test_licence_detection_rejects_unknown_licences(self) -> None:
        self.assertEqual(NOTICES.detect_license("Permission is hereby granted, free of charge, to any person"), "MIT")
        self.assertEqual(
            NOTICES.detect_license("Redistribution and use in source and binary forms ... Neither the name"),
            "BSD-3-Clause",
        )
        with self.assertRaises(NOTICES.NoticesError):
            NOTICES.detect_license("GNU GENERAL PUBLIC LICENSE Version 3")


if __name__ == "__main__":
    unittest.main()
