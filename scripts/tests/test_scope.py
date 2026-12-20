"""Exercise the PR diff and the arguments scripts/test passes to Xcode, without a simulator."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
MAP = json.loads((SCRIPTS / "ui-test-scope.json").read_text())
SMOKE = {"TamokUITests/" + case for case in MAP["smoke"]}


class ScopeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.repo = Path(temp.name)
        # Lint can run from a hook. Keep its Git directory and index out of the fixture repository.
        self.env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        (self.repo / "scripts").mkdir()
        for name in ("test", "test-package", "e2e", "test-scope", "ui-test-scope.json"):
            shutil.copy2(SCRIPTS / name, self.repo / "scripts")
        self.git("init", "-q")
        self.git("config", "user.name", "Scope Test")
        self.git("config", "user.email", "scope@example.invalid")
        self.change("docs/old.md")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        shutil.copy2(SCRIPTS / "ios-test-build", self.repo / "scripts")

    def git(self, *args):
        subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false", *args],
                       cwd=self.repo, env=self.env, check=True, capture_output=True)

    def change(self, *paths):
        for name in paths:
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fixture\n")
        self.git("add", "--", *paths)
        self.git("commit", "-qm", "fixture changes")

    def selection(self):
        result = subprocess.run(["scripts/test-scope"], cwd=self.repo, env=self.env, capture_output=True,
                                text=True, check=True)
        return set(result.stdout.splitlines())

    def test_mapped_diff_includes_smoke_and_union_of_suites(self):
        self.git("switch", "-c", "upstream")
        self.change("only-on-main/file")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.git("switch", "-")
        self.change("apps/ios/Tamok/Push/File With Space.swift", "apps/ios/TamokWidgets/Widget.swift",
                    "apps/ios/TamokUITests/PushUITests.swift", "docs/note.md")
        suites = {"TamokUITests/" + suite for suite in
                  ("PushUITests", "PushBannerTapUITests", "SessionViewUITests", "InboxSurfaceRoutingUITests")}
        self.assertEqual(self.selection(), suites | {case for case in SMOKE if case.rsplit("/", 1)[0] not in suites})

    def test_empty_mac_and_docs_diffs_select_only_smoke(self):
        self.assertEqual(self.selection(), SMOKE)
        self.change("docs/test.md", "apps/macos/File.swift")
        self.assertEqual(self.selection(), SMOKE)

    def test_host_protocol_and_keeper_each_select_all_fixture_suites(self):
        directory = SCRIPTS.parent / "apps/ios/TamokUITests"
        fixtures = {"TamokUITests/" + source.stem for source in directory.glob("Fixture*E2EUITests.swift")}
        self.assertTrue(fixtures)
        for path in ("packages/host/Host.swift", "packages/protocol/Frame.swift", "prototypes/keeper-m0/io.zig"):
            with self.subTest(path=path):
                self.git("update-ref", "refs/remotes/origin/main", "HEAD")
                self.change(path)
                self.assertEqual(self.selection(), SMOKE | fixtures)

    def test_nested_feature_uses_its_own_suite(self):
        self.change("apps/ios/Tamok/Session/Voice/VoiceAudio.swift")
        self.assertEqual(self.selection(), SMOKE | {"TamokUITests/FixtureHostE2EUITests"})

    def test_unknown_path_overrides_known_and_missing_base_selects_all(self):
        self.change("apps/ios/Tamok/Push/File.swift", "apps/ios/Tamok/PushExtra/New\nfile.swift")
        self.assertEqual(self.selection(), {"TamokUITests"})
        self.git("update-ref", "-d", "refs/remotes/origin/main")
        self.assertEqual(self.selection(), {"TamokUITests"})

    def test_rename_out_of_unknown_folder_selects_all(self):
        self.change("new-feature/note.md")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.git("mv", "new-feature/note.md", "docs/moved.md")
        self.git("commit", "-qm", "move")
        self.assertEqual(self.selection(), {"TamokUITests"})

    def test_ui_suite_file_selects_its_class_but_shared_helper_selects_all(self):
        self.change("apps/ios/TamokUITests/OnboardingUITests.swift")
        self.assertEqual(self.selection(), {"TamokUITests/OnboardingUITests"} |
                         {case for case in SMOKE if not case.startswith("TamokUITests/OnboardingUITests/")})
        self.change("apps/ios/TamokUITests/ElementReadiness.swift")
        self.assertEqual(self.selection(), {"TamokUITests"})

    def test_xcode_invocation(self):
        # Stand-ins record arguments. No package build, keychain access or simulator is needed.
        tools = self.repo / "bin"
        tools.mkdir()
        for tool in ("swift", "xcrun", "xcodebuild"):
            cmd = tools / tool
            cmd.write_text("#!/bin/sh\n" + ('printf "%s\\n" "$@" > "$SCOPE_ARGV"\n' if tool == "xcodebuild" else "exit 0\n"))
            cmd.chmod(0o755)
        # The E2E runner has its own stand-in test. Scope checks only verify that scripts/test invokes it.
        guard = self.repo / "scripts" / "test-e2e-simulator"
        guard.write_text("#!/bin/sh\nprintf 'guard ran\\n' > \"$SCOPE_GUARD\"\n")
        guard.chmod(0o755)
        for package in ("host", "client", "protocol"):
            (self.repo / "packages" / package).mkdir(parents=True)
        self.change("docs/guide.md")
        argv = self.repo / "xcode-args"
        env = dict(self.env, PATH=str(tools) + os.pathsep + self.env["PATH"], TAMOK_KEEPER_TESTS="0",
                   TAMOK_DERIVED=str(self.repo / "dd"), SCOPE_ARGV=str(argv),
                   SCOPE_GUARD=str(self.repo / "guard-ran"))
        env.pop("TAMOK_UI_SCOPE", None)
        env.pop("TAMOK_UI_WORKERS", None)
        env.pop("TAMOK_SIM_PREBOOT", None)

        def run(**options):
            subprocess.run(["scripts/test"], cwd=self.repo, env={**env, **options}, capture_output=True, check=True)
            self.assertEqual((self.repo / "guard-ran").read_text(), "guard ran\n")
            (self.repo / "guard-ran").unlink()
            return argv.read_text().splitlines()

        defaults = run()
        self.assertFalse(any(arg.startswith(("-only-testing", "-parallel-testing")) for arg in defaults))
        scoped = run(TAMOK_UI_SCOPE="auto", TAMOK_UI_WORKERS="2")
        self.assertEqual({arg for arg in scoped if arg.startswith("-only-testing:")},
                         {"-only-testing:" + name for name in SMOKE | {"TamokTests"}})
        self.assertEqual(scoped[-4:], ["-parallel-testing-enabled", "YES", "-parallel-testing-worker-count", "2"])
        parallel_full = run(TAMOK_UI_SCOPE="full", TAMOK_UI_WORKERS="2")
        self.assertEqual(parallel_full[-4:], scoped[-4:])
        self.assertFalse(any(arg.startswith("-only-testing:") for arg in parallel_full))
        self.change("some-new-target/file")
        self.assertEqual(run(TAMOK_UI_SCOPE="auto")[-2:], ["-only-testing:TamokTests", "-only-testing:TamokUITests"])
        with self.assertRaises(subprocess.CalledProcessError):
            run(TAMOK_UI_WORKERS="0")

    def test_fixture_build_reuse_requires_current_sources_and_products(self):
        dd = self.repo / "dd"
        (dd / "results").mkdir(parents=True)
        products = dd / "Build/Products/Debug-iphonesimulator"
        binaries = ("Tamok.app/Tamok", "Tamok.app/PlugIns/TamokTests.xctest/TamokTests",
                    "TamokUITests-Runner.app/TamokUITests-Runner",
                    "TamokUITests-Runner.app/PlugIns/TamokUITests.xctest/TamokUITests")
        for binary in binaries:
            path = products / binary
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
            path.chmod(0o755)

        tools = self.repo / "bin"
        tools.mkdir()
        for name in ("xcrun", "xcodebuild"):
            tool = tools / name
            tool.write_text("#!/bin/sh\necho fixture-toolchain\n")
            tool.chmod(0o755)
        env = dict(self.env, PATH=str(tools) + os.pathsep + self.env["PATH"])

        env.pop("TAMOK_CI_PROFILE", None)
        env.pop("TAMOK_CI_REUSE_TEST_BUILD", None)

        def build(*args):
            return subprocess.check_output(["scripts/ios-test-build", *args], cwd=self.repo, env=env,
                                           text=True).strip()

        def record():
            build("record", dd, build("inputs", "phone"))

        self.assertEqual(build("action", dd, "phone"), "test")
        record()
        self.assertEqual(build("action", dd, "phone"), "test-without-building")
        env["TAMOK_CI_PROFILE"] = "full"
        self.assertEqual(build("action", dd, "phone"), "test")
        env["TAMOK_CI_REUSE_TEST_BUILD"] = "1"
        self.assertEqual(build("action", dd, "phone"), "test-without-building")
        self.assertEqual(build("action", dd, "other phone"), "test")
        record()
        source = self.repo / "apps/ios/New.swift"
        source.parent.mkdir(parents=True)
        source.write_text("// pending local edit")
        self.assertEqual(build("action", dd, "phone"), "test")
        record()
        (products / binaries[0]).write_text("another app built into the same directory")
        self.assertEqual(build("action", dd, "phone"), "test")
        record()
        (products / binaries[-1]).unlink()
        self.assertEqual(build("action", dd, "phone"), "test")

    def test_fixture_runner_skips_or_selects_hosts_before_build(self):
        tools = self.repo / "bin"
        tools.mkdir()
        swift = tools / "swift"
        swift.write_text("#!/bin/sh\nexit 31\n")
        swift.chmod(0o755)
        (self.repo / "packages/host").mkdir(parents=True)
        env = dict(self.env, PATH=str(tools) + os.pathsep + self.env["PATH"])

        def fixture_run(*args, scope="auto"):
            return subprocess.run(["scripts/e2e", *args], cwd=self.repo, env={**env, "TAMOK_UI_SCOPE": scope},
                                  capture_output=True, text=True)

        self.assertEqual(fixture_run().returncode, 0)
        self.change("apps/ios/Tamok/Onboarding/Welcome.swift")
        result = fixture_run()
        self.assertEqual(result.returncode, 31)
        self.assertEqual(result.stdout.splitlines()[0],
                         "== selected fixture tests: -only-testing:TamokUITests/FixtureHostOnboardingE2EUITests")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.change("packages/host/Host.swift")
        host = fixture_run()
        full = fixture_run(scope="full")
        self.assertEqual(full.returncode, 31)
        self.assertEqual(host.returncode, 31)
        self.assertEqual(set(host.stdout.splitlines()[0].split()), set(full.stdout.splitlines()[0].split()))
        self.change("unknown/file")
        self.assertIn("-only-testing:TamokUITests/FixtureMultiHostE2EUITests", fixture_run().stdout)
        self.assertIn("/testFixtureHostKeepsLiveActivityPushOff", fixture_run("activity").stdout)

    def test_map_names_real_suites_and_smoke_methods(self):
        directory = SCRIPTS.parent / "apps/ios/TamokUITests"
        sources = "\n".join(file.read_text() for file in directory.glob("*.swift"))
        suites = set(re.findall(r"class (\w+): TimedUITestCase", sources))
        for mapped in MAP["paths"].values():
            self.assertFalse(set(mapped) - suites, set(mapped) - suites)
        self.assertEqual(len(SMOKE), 10)
        for case in MAP["smoke"]:
            suite, method = case.split("/")
            self.assertIn(suite, suites)
            self.assertRegex((directory / (suite + ".swift")).read_text(), rf"\bfunc {method}\(")


if __name__ == "__main__":
    unittest.main()
