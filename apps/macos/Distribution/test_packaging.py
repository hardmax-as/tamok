"""Synthetic checks for the candidate payload and an interrupted build."""

from pathlib import Path
import base64
import os
import plistlib
import runpy
import stat
import tempfile
import unittest
from unittest.mock import Mock, patch


package = runpy.run_path(str(Path(__file__).with_name("build-dmg")))


class PackagingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.products = self.root / "products"
        self.products.mkdir()
        self.output = self.root / "candidate.dmg"
        for name in ["TamokWorkspace", "tamok-host", "tamok-keeper", "rosta-attach", "devices.json", "provider-token"]:
            (self.products / name).write_text("fixture")
        for name, resources in [
            ("TamokClient_TamokClient.bundle", package["CLIENT_RESOURCES"]),
            ("swift-nio_NIOPosix.bundle", ["PrivacyInfo.xcprivacy"]),
            ("swift-nio__NIOFileSystem.bundle", ["PrivacyInfo.xcprivacy"]),
        ]:
            contents = self.products / name / "Contents"
            (contents / "Resources").mkdir(parents=True)
            (contents / "Info.plist").write_text("fixture")
            for filename in [*resources, "test-only.pem"]:
                resource = contents / "Resources" / filename
                resource.parent.mkdir(parents=True, exist_ok=True)
                resource.write_text("fixture")
        # Sparkle as SwiftPM leaves it: a versioned framework whose top-level entries are symlinks.
        framework = self.products / "Sparkle.framework"
        (framework / "Versions/B").mkdir(parents=True)
        (framework / "Versions/B/Sparkle").write_text("fixture")
        (framework / "Versions/Current").symlink_to("B")
        (framework / "Sparkle").symlink_to("Versions/Current/Sparkle")

    def build(self, identifier="local.tamok.distribution-fixture", release=False, include_keeper=True):
        argv = ["build-dmg", "--bundle-id", identifier, str(self.output)]
        if include_keeper:
            argv.extend(["--keeper", str(self.products / "tamok-keeper")])
            argv.extend(["--rosta-attach", str(self.products / "rosta-attach")])
        key = base64.b64encode(bytes(range(32))).decode()
        if release:
            argv.extend(["--release", "--version", "2", "--update-public-key", key])
        signed = []
        self.sealed = []
        self.identifiers = {}
        self.entitlements = {}
        def run(args, **kwargs):
            if args[0] == "/usr/bin/codesign" and "--sign" in args:
                target = Path(args[-1])
                self.sealed.append((target.name, "--options" in args and "runtime" in args))
                if "--identifier" in args:
                    self.identifiers[target.name] = args[args.index("--identifier") + 1]
                if "--entitlements" in args:
                    self.entitlements[target.name] = args[args.index("--entitlements") + 1]
                if target.is_dir() and (target / "Contents").is_dir():
                    sig_dir = target / "Contents/_CodeSignature"
                    sig_dir.mkdir(exist_ok=True)
                    (sig_dir / "CodeResources").write_text("fixture")
            if Path(args[0]).name == "build-icon":
                # Stands in for actool, which compiles apps/macos/AppIcon.icon into the bundle.
                Path(args[1]).mkdir(parents=True, exist_ok=True)
                for name in ["Assets.car", "AppIcon.icns"]:
                    (Path(args[1]) / name).write_text("fixture")
                return
            if args[0] == "/usr/bin/codesign" and "--sign" in args:
                signed.append(Path(args[-1]).name)
                if release:
                    self.assertIn("--timestamp", args)
                    self.assertTrue(args[args.index("--sign") + 1].startswith("Developer ID Application:"))
            if args[0] == "/usr/bin/hdiutil":
                payload = Path(args[args.index("-srcfolder") + 1])
                names = {path.name for path in payload.rglob("*")}
                self.payload_names = names
                self.assertTrue({"TamokWorkspace", "tamok-host", "PrivacyInfo.xcprivacy", "features.json"} <= names)
                self.payload_marks = {
                    p.name for p in (
                        payload / "Tamok Workspace.app/Contents/Resources"
                        / "TamokClient_TamokClient.bundle/Contents/Resources"
                    ).glob("agent-*.png")
                }
                sparkle = payload / "Tamok Workspace.app/Contents/Frameworks/Sparkle.framework"
                self.assertTrue((sparkle / "Sparkle").is_symlink() and (sparkle / "Sparkle").read_text() == "fixture")
                self.assertFalse({"test-only.pem", "devices.json", "provider-token"} & names)
                app = payload / "Tamok Workspace.app"
                info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
                self.assertEqual((info["CFBundleIconName"], info["CFBundleIconFile"]), ("AppIcon", "AppIcon"))
                self.assertTrue({"Assets.car", "AppIcon.icns"} <= {p.name for p in (app / "Contents/Resources").iterdir()})
                notices = app / "Contents/Resources/THIRD-PARTY-NOTICES.txt"
                self.payload_notices = notices.read_bytes() if notices.is_file() else None
                if release:
                    self.assertEqual((info["CFBundleVersion"], info["SUPublicEDKey"]), ("2", key))
                    self.assertTrue(info["SURequireSignedFeed"])
                agents = app / "Contents/Library/LaunchAgents"
                label = identifier + ".host-agent"
                self.assertEqual([p.name for p in agents.iterdir()], [label + ".plist"])
                job = plistlib.loads((agents / (label + ".plist")).read_bytes())
                self.assertEqual(job["Label"], label)
                self.assertTrue((app / job["BundleProgram"]).is_file())
                self.assertEqual(job["EnvironmentVariables"]["TAMOK_DATA_DIR"],
                                 "~/Library/Application Support/" + identifier + "/Host")
                self.assertEqual(job["EnvironmentVariables"]["MallocSpaceEfficient"], "1")
                self.assertEqual(job["ProgramArguments"], ["tamok-host", "serve", "--port", "0"])
                self.payload_modes = {
                    "root": stat.S_IMODE(payload.stat().st_mode),
                    "app": stat.S_IMODE(app.stat().st_mode),
                    "contents": stat.S_IMODE((app / "Contents").stat().st_mode),
                    "info_plist": stat.S_IMODE((app / "Contents/Info.plist").stat().st_mode),
                    "agents_dir": stat.S_IMODE(agents.stat().st_mode),
                    "agent_plist": stat.S_IMODE((agents / (label + ".plist")).stat().st_mode),
                    "executable": stat.S_IMODE((app / "Contents/MacOS/TamokWorkspace").stat().st_mode),
                    "codesig_dir": stat.S_IMODE((app / "Contents/_CodeSignature").stat().st_mode),
                    "codesig_file": stat.S_IMODE((app / "Contents/_CodeSignature/CodeResources").stat().st_mode),
                }
                Path(args[-1]).write_text("candidate")

        with patch.dict(
            package["main"].__globals__,
            build=lambda *_, **__: self.products,
            resolve_keeper=lambda explicit, release=False, **_: explicit,
        ), patch("subprocess.run", side_effect=run), patch("sys.argv", argv):
            package["main"]()
        return signed

    def test_release_signs_nested_helpers_before_workspace_and_image(self):
        signed = self.build("example.workspace", release=True)
        for name in ["Autoupdate", "Updater.app", "Downloader.xpc", "Installer.xpc"]:
            self.assertLess(signed.index(name), signed.index("Sparkle.framework"))
        self.assertEqual(signed[-3:], ["TamokHost.app", "Tamok Workspace.app", "candidate.dmg"])

    def test_bundled_host_is_sealed_with_the_hardened_runtime(self):
        self.build()
        sealed = dict(self.sealed)
        self.assertTrue(sealed["TamokHost.app"])
        # The app itself loads Sparkle, signed separately; only the host helper takes the runtime here.
        self.assertFalse(sealed["Tamok Workspace.app"])

    def test_workspace_carries_audio_input_entitlement_and_host_carries_none(self):
        self.build(identifier="com.hardmax.tamok.workspace", release=True)
        entitlements_path = self.entitlements.get("Tamok Workspace.app")
        self.assertIsNotNone(entitlements_path)
        entitlements = plistlib.loads(Path(entitlements_path).read_bytes())
        self.assertEqual(entitlements, {"com.apple.security.device.audio-input": True})
        self.assertNotIn("TamokHost.app", self.entitlements)
        self.assertNotIn("tamok-keeper", self.entitlements)
        self.assertNotIn("rosta-attach", self.entitlements)

    def test_bundled_host_is_signed_with_the_identifier_a_keeper_requires(self):
        """TAM-206: the keeper accepts only `com.hardmax.tamok-host`, in local and release builds alike."""
        for release in (False, True):
            self.setUp()
            self.build(identifier="local.tamok.signing-fixture", release=release)
            self.assertEqual(
                self.identifiers,
                {
                    "tamok-keeper": "com.hardmax.tamok-keeper.start-v1",
                    "rosta-attach": "com.hardmax.tamok-rosta",
                    "TamokHost.app": "com.hardmax.tamok-host",
                },
                f"release={release}",
            )

    def test_bundled_keeper_is_signed_with_hardened_runtime_before_helper(self):
        for release in (False, True):
            self.setUp()
            signed = self.build(identifier="local.tamok.keeper-fixture", release=release)
            self.assertIn("tamok-keeper", self.payload_names)
            self.assertLess(signed.index("tamok-keeper"), signed.index("TamokHost.app"))
            sealed = dict(self.sealed)
            self.assertTrue(sealed["tamok-keeper"], f"release={release}")

    def test_resolve_keeper_requires_binary_in_release_mode(self):
        empty = self.root / "empty-toolchain"
        empty.mkdir()
        missing = self.root / "no-keeper"
        self.assertIsNone(package["resolve_keeper"](None, release=False, toolchain=empty, local_bin=missing))
        with self.assertRaises(ValueError):
            package["resolve_keeper"](None, release=True, toolchain=empty, local_bin=missing)
        explicit = self.products / "tamok-keeper"
        self.assertEqual(package["resolve_keeper"](explicit, release=True, toolchain=empty, local_bin=missing), explicit)

    def test_incomplete_build_can_retry_without_stale_payload(self):
        host = self.products / "tamok-host"
        host.unlink()
        with self.assertRaises(FileNotFoundError):
            self.build()
        self.assertEqual(list(self.root.iterdir()), [self.products])
        host.write_text("fixture")
        self.build()
        self.assertEqual(self.output.read_text(), "candidate")

    def test_sparkle_notes_use_the_bundled_title_and_paragraphs(self):
        notes = package["release_notes"]()
        self.assertIn("<h2>Pick up a saved conversation</h2>", notes)
        self.assertIn("<p>Open an ended keeper session", notes)

    def test_update_keys_need_both_feed_and_key(self):
        template = plistlib.loads((Path(__file__).resolve().parents[1] / "Info.plist").read_bytes())
        key = base64.b64encode(bytes(range(32))).decode()
        plist = package["update_keys"](template.copy(), "2", "https://updates.example/appcast.xml", key)
        self.assertEqual((plist["CFBundleVersion"], plist["CFBundleShortVersionString"]), ("2", "2"))
        self.assertEqual((plist["SUEnableAutomaticChecks"], plist["SUAutomaticallyUpdate"]), (True, False))
        self.assertNotIn("SUFeedURL", package["update_keys"]({}, None, None, None))
        for feed, key in [("https://updates.example/appcast.xml", None), (None, "a2V5")]:
            with self.assertRaises(ValueError):
                package["update_keys"]({}, None, feed, key)

    def test_release_plist_uses_approved_feed_and_requires_signed_updates(self):
        template = plistlib.loads((Path(__file__).resolve().parents[1] / "Info.plist").read_bytes())
        key = base64.b64encode(bytes(range(32))).decode()
        plist = package["update_keys"](template.copy(), "2", None, key, release=True)
        self.assertEqual(plist["SUFeedURL"], "https://tamok-notify.hardmax.no/v1/appcast.xml")
        self.assertEqual(plist["SUPublicEDKey"], key)
        self.assertTrue(plist["SUVerifyUpdateBeforeExtraction"] and plist["SURequireSignedFeed"])
        with self.assertRaises(ValueError):
            package["update_keys"](template, "2", "https://example.org/feed.xml", key, release=True)

    def test_configured_identity_gets_its_own_service_and_store(self):
        self.build("local.fixture.second-app")

    def test_external_resource_link_is_rejected(self):
        artwork = next(self.products.rglob("agent-shell.png"))
        artwork.unlink()
        private = self.root / "private-file"
        private.write_text("fixture")
        artwork.symlink_to(private)
        with self.assertRaises(ValueError):
            self.build()
        self.assertFalse(self.output.exists())

    def test_mount_is_detached_when_verification_fails(self):
        check = runpy.run_path(str(Path(__file__).with_name("check-dmg")))
        calls = []

        def record(args, **kwargs):
            calls.append(args)

        def reject(*args):
            raise ValueError("fixture")

        with patch.dict(check["main"].__globals__, verify_app=reject), \
             patch("subprocess.run", side_effect=record), patch("sys.argv", ["check-dmg", str(self.output)]):
            with self.assertRaises(ValueError):
                check["main"]()
        self.assertEqual([command[1] for command in calls], ["attach", "detach"])
        mount = calls[1][-1]
        self.assertIn(mount, calls[0])
        self.assertFalse(mount.exists())

    def test_upgrade_failure_detaches_both_images(self):
        check = runpy.run_path(str(Path(__file__).with_name("check-dmg")))
        source = self.root / "previous.dmg"
        self.output.touch()
        source.touch()
        calls = []

        def verify(mount, identifier):
            return mount / "helper", {"EnvironmentVariables": {"TAMOK_DATA_DIR": "~/Host"}}

        def health(executable, manifest, home):
            (home / "Host").mkdir(mode=0o700, exist_ok=True)

        with patch.dict(check["main"].__globals__, verify_app=verify, check_health=health,
                        check_legacy_data=lambda *_: None, check_upgrade=Mock(side_effect=ValueError)), \
             patch("subprocess.run", side_effect=lambda cmd, **_: calls.append(cmd)), \
             patch("sys.argv", ["check-dmg", str(self.output), "--upgrade-from", str(source)]):
            with self.assertRaises(ValueError):
                check["main"]()
        self.assertEqual([cmd[1] for cmd in calls], ["attach", "attach", "detach", "detach"])
        self.assertEqual([calls[0][-2], calls[1][-2]], [calls[3][-1], calls[2][-1]])
        self.assertFalse(calls[3][-1].parent.exists())

    def test_existing_output_survives(self):
        self.output.write_text("previous")
        with self.assertRaises(SystemExit):
            self.build()
        self.assertEqual(self.output.read_text(), "previous")

    def test_agent_marks_stay_in_sync_with_client_bundle_and_verifier(self):
        marks_dir = Path(__file__).resolve().parents[3] / "packages/client/Sources/TamokClient/AgentMarks"
        expected = {path.name for path in marks_dir.glob("agent-*.png")}
        self.assertIn("agent-gemini.png", expected)
        self.assertEqual(set(package["MARKS"]), expected)
        check = runpy.run_path(str(Path(__file__).with_name("check-dmg")))
        checked = {"agent-" + name + ".png" for name in check["MARK_NAMES"]}
        self.assertEqual(checked, expected)
        self.build()
        self.assertEqual(self.payload_marks, expected)

    def test_sentry_dsn_is_empty_by_default_and_validated_when_injected(self):
        template = plistlib.loads((Path(__file__).resolve().parents[1] / "Info.plist").read_bytes())
        default_plist = package["update_keys"](template.copy(), "2", None, None)
        self.assertEqual(default_plist["TamokSentryDSN"], "")
        injected = package["update_keys"](
            template.copy(), "2", None, None, sentry_dsn="https://pub123@o99.ingest.de.sentry.io/456789"
        )
        self.assertEqual(injected["TamokSentryDSN"], "https://pub123@o99.ingest.de.sentry.io/456789")
        for bad in ["http://pub@o1.ingest.de.sentry.io/123", "https://o1.ingest.de.sentry.io/123", "not-a-url"]:
            with self.assertRaises(ValueError):
                package["update_keys"](template.copy(), "2", None, None, sentry_dsn=bad)

    def test_universal_build_passes_arm64_and_x86_64_flags(self):
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)

        with patch("subprocess.run", side_effect=fake_run), \
             patch("subprocess.check_output", return_value=str(self.products) + "\n"):
            out = package["build"](self.root, "TamokWorkspace", universal=True)
        self.assertEqual(out, self.products)
        self.assertEqual(len(calls), 1)
        self.assertIn("--arch", calls[0])
        self.assertIn("arm64", calls[0])
        self.assertIn("x86_64", calls[0])

    def test_bundle_permissions_are_normalized_under_strict_umask(self):
        previous = os.umask(0o077)
        try:
            self.build("example.workspace", release=True)
        finally:
            os.umask(previous)
        self.assertEqual(
            self.payload_modes,
            {
                "root": 0o755,
                "app": 0o755,
                "contents": 0o755,
                "info_plist": 0o644,
                "agents_dir": 0o755,
                "agent_plist": 0o644,
                "executable": 0o755,
                "codesig_dir": 0o755,
                "codesig_file": 0o644,
            },
        )


    def test_third_party_notices_ship_in_contents_resources(self):
        """The licences Open-Source Licenses… shows ship with every candidate, identical to the generated file."""
        repo = Path(__file__).resolve().parents[3]
        for release in (False, True):
            self.setUp()
            self.build("example.workspace", release=release)
            self.assertEqual(self.payload_notices, (repo / "THIRD-PARTY-NOTICES.txt").read_bytes(), f"release={release}")
        text = self.payload_notices.decode()
        for marker in ["Apache License", "APSL", "SwiftTerm", "Sparkle", "EXTERNAL LICENSES", "libghostty-vt"]:
            self.assertIn(marker, text)

    def test_release_plist_preserves_space_efficient_allocator(self):
        template = plistlib.loads((Path(__file__).resolve().parents[1] / "Info.plist").read_bytes())
        key = base64.b64encode(bytes(range(32))).decode()
        plist = package["update_keys"](template.copy(), "2", None, key, release=True)
        self.assertEqual(plist.get("LSEnvironment", {}).get("MallocSpaceEfficient"), "1")


if __name__ == "__main__":
    unittest.main()
