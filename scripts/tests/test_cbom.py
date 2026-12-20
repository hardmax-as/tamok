#!/usr/bin/env python3
"""Unit tests for scripts/check-cbom (TAM-256)."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SCRIPT_PATH = REPO_ROOT / "scripts" / "check-cbom"


def load_checker():
    loader = importlib.machinery.SourceFileLoader("check_cbom", str(SCRIPT_PATH))
    spec = importlib.util.spec_from_loader("check_cbom", loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


CBOM = load_checker()


class CheckCBOMTests(unittest.TestCase):
    def _make_repo(self, root: Path, cbom_body: str = "Cites `packages/host/Sources/Crypto.swift`.\n") -> None:
        (root / "docs").mkdir(parents=True, exist_ok=True)
        (root / "packages" / "host" / "Sources").mkdir(parents=True, exist_ok=True)
        (root / "packages" / "host" / "Sources" / "Crypto.swift").write_text(
            "import CryptoKit\nlet digest = SHA256.hash(data: Data())\n",
            encoding="utf-8",
        )
        (root / "docs" / "CBOM.md").write_text(cbom_body, encoding="utf-8")

    def test_real_repository_passes(self) -> None:
        errors, cited, scanned = CBOM.run_check(REPO_ROOT)
        self.assertEqual(errors, [])
        self.assertGreaterEqual(cited, 10)
        self.assertGreater(scanned, 100)

    def test_missing_cbom_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            errors, _, _ = CBOM.run_check(Path(tmp))
            self.assertTrue(any("missing Cryptographic Bill of Materials" in e for e in errors))

    def test_broken_citation_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._make_repo(root, cbom_body="Cites `packages/host/Sources/DoesNotExist.swift`.\n")
            errors, _, _ = CBOM.run_check(root)
            self.assertTrue(any("DoesNotExist.swift" in e for e in errors))

    def test_disallowed_legacy_primitives_are_rejected(self) -> None:
        cases = [
            ("packages/host/Sources/Bad1.swift", "let h = Insecure.MD5.hash(data: data)\n", "Insecure.MD5"),
            ("packages/host/Sources/Bad2.swift", "let h = Insecure.SHA1.hash(data: data)\n", "Insecure.SHA1"),
            ("packages/host/Sources/Bad3.swift", "CC_MD5(ptr, len, out)\n", "CC_MD5"),
            ("packages/host/Sources/Bad4.swift", "let alg = kCCAlgorithmDES\n", "kCCAlgorithmDES"),
            ("packages/host/Sources/Bad5.swift", "let alg = kCCAlgorithmRC4\n", "kCCAlgorithmRC4"),
            ("packages/host/Sources/Bad6.swift", "let opts = kCCOptionECBMode\n", "kCCOptionECBMode"),
            ("apps/site/src/bad.ts", "const k = { modulusLength: 1024 };\n", "RSA key size"),
            ("scripts/other.py", "import hashlib\nd = hashlib.md5(b'x')\n", "hashlib.md5"),
        ]
        for rel, body, expected in cases:
            with self.subTest(rel=rel), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                self._make_repo(root)
                target = root / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(body, encoding="utf-8")
                errors, _, _ = CBOM.run_check(root)
                self.assertTrue(any(expected in e for e in errors), f"expected {expected} in {errors}")

    def test_s3_content_md5_allowlist_is_scoped(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._make_repo(root)
            upload = root / "scripts" / "workspace-upload"
            upload.parent.mkdir(parents=True, exist_ok=True)
            upload.write_text(
                "#!/usr/bin/env python3\nimport hashlib\nd = hashlib.md5(b'payload')\n",
                encoding="utf-8",
            )
            errors, _, _ = CBOM.run_check(root)
            self.assertEqual(errors, [])

            # Non-MD5 legacy primitive inside the allowlisted file still fails.
            upload.write_text(
                "#!/usr/bin/env python3\n# fake\nopts = 'kCCOptionECBMode'\n",
                encoding="utf-8",
            )
            errors, _, _ = CBOM.run_check(root)
            self.assertTrue(any("kCCOptionECBMode" in e for e in errors))

    def test_disallowed_non_os_crypto_import_and_ios_lockfile_are_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._make_repo(root)
            bad_swift = root / "packages" / "client" / "Sources" / "BadSSL.swift"
            bad_swift.parent.mkdir(parents=True, exist_ok=True)
            bad_swift.write_text("import CNIOBoringSSL\n", encoding="utf-8")
            errors, _, _ = CBOM.run_check(root)
            self.assertTrue(any("non-OS crypto module import" in e for e in errors))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._make_repo(root)
            resolved = root / CBOM.IOS_PACKAGE_RESOLVED
            resolved.parent.mkdir(parents=True, exist_ok=True)
            resolved.write_text(
                '{"pins": [{"identity": "swift-nio-ssl", "location": "https://github.com/apple/swift-nio-ssl.git"}]}',
                encoding="utf-8",
            )
            errors, _, _ = CBOM.run_check(root)
            self.assertTrue(any("swift-nio-ssl" in e for e in errors))


if __name__ == "__main__":
    unittest.main()
