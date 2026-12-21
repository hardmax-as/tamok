"""Exercise the local release staging step with a fixture generator and no signing credentials."""

from pathlib import Path
import re
import runpy
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree as XML


MAC = Path(__file__).resolve().parents[1]
appcast = runpy.run_path(str(MAC.parents[1] / "scripts/workspace-appcast"))
install = runpy.run_path(str(MAC.parents[1] / "scripts/install-sparkle-tools"))
RESOLVED = '{"pins": [{"identity": "sparkle", "state": {"version": "2.10.1"}}]}'


class AppcastTests(unittest.TestCase):
    def test_versioned_notes_and_signed_enclosure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "Info.plist").write_bytes((MAC / "Info.plist").read_bytes())
            (root / "CHANGELOG.md").write_text("## Unreleased\n- Later\n## 2\n- Faster <tabs> & menus\n")
            image = root / "Tamok-Workspace-2.dmg"
            image.write_bytes(b"fixture")
            feed = root / "appcast.xml"
            feed.write_text("<rss><channel/></rss>")

            def command(args, check):
                self.assertTrue(check)
                if args[0] == "/usr/bin/xcrun":
                    self.assertEqual(args[1:], ["stapler", "validate", image])
                    return
                if Path(args[0]).name == "sign_update":
                    self.assertIn("--verify", args)
                    return
                stage = args[-1]
                self.assertIn("--embed-release-notes", args)
                max_versions_index = args.index("--maximum-versions")
                self.assertEqual(args[max_versions_index + 1], appcast["MAX_VERSIONS"])
                self.assertEqual((stage / image.name).read_bytes(), b"fixture")
                notes = (stage / image.with_suffix(".html").name).read_text()
                self.assertIn("Faster &lt;tabs&gt; &amp; menus", notes)
                self.assertNotIn("Later", notes)
                candidate = stage / feed.name
                doc = XML.parse(candidate)
                item = XML.SubElement(doc.find("channel"), "item")
                XML.SubElement(item, appcast["SPARKLE"] + "version").text = "2"
                XML.SubElement(item, "description").text = notes
                XML.SubElement(item, "enclosure", {"url": "https://tamok-updates.hardmax.no/" + image.name,
                                                    "length": "7", appcast["SPARKLE"] + "edSignature": "fixture"})
                doc.write(candidate)

            with patch.dict(appcast["generate"].__globals__, MAC=root), patch("subprocess.run", side_effect=command):
                appcast["generate"](root, "2")
                published = feed.read_bytes()
                self.assertIn(b"enclosure", published)
                with patch("subprocess.run"):
                    (root / "CHANGELOG.md").write_text("## 2\n- Different notes\n")
                    with self.assertRaises(ValueError):
                        appcast["generate"](root, "2")
                self.assertEqual(feed.read_bytes(), published)
                with self.assertRaises(ValueError):
                    appcast["release_notes"]("## 1\n- One\n", "2")

    def test_release_notes_link_github_contributors_without_touching_emails(self):
        notes = appcast["release_notes"](
            "## 0.3.0\n- Faster tabs (@octocat, thanks @jane-doe; contact dev@example.com).\n",
            "0.3.0",
        )
        self.assertIn('<a href="https://github.com/octocat">@octocat</a>', notes)
        self.assertIn('<a href="https://github.com/jane-doe">@jane-doe</a>', notes)
        self.assertIn("dev@example.com", notes)
        self.assertNotIn("https://github.com/example", notes)

    def test_release_notes_show_markdown_as_text_styles(self):
        notes = appcast["release_notes"](
            "## 1\n- No manual **Refresh** after `rosta new <name>`: `**kept** @here` "
            "([#2](https://github.com/hardmax-as/tamok/pull/2) by @octocat). 2 ** 3 < 9 & [x](javascript:a), "
            "**Settings (`⌘,`)**, *soon*\n", "1",
        )
        self.assertIn("<strong>Settings (<code>⌘,</code>)</strong>, <em>soon</em>", notes)
        self.assertIn("<strong>Refresh</strong>", notes)
        self.assertIn("<code>rosta new &lt;name&gt;</code>", notes)
        self.assertIn("<code>**kept** @here</code>", notes)
        self.assertIn('<a href="https://github.com/hardmax-as/tamok/pull/2">#2</a>', notes)
        self.assertIn('by <a href="https://github.com/octocat">@octocat</a>', notes)
        self.assertIn("2 ** 3 &lt; 9 &amp; [x](javascript:a)", notes)

    def test_every_published_section_renders_without_markdown_marks(self):
        changelog = (Path(__file__).resolve().parents[1] / "CHANGELOG.md").read_text()
        for version in re.findall(r"^## ([0-9.]+)$", changelog, flags=re.MULTILINE):
            text = re.sub(r"<code>.*?</code>", "", appcast["release_notes"](changelog, version))
            self.assertNotRegex(text, r"\*\*|`", version)


class SparkleToolsTests(unittest.TestCase):
    """One fixed copy of the pinned tools, so the Keychain's answer for them survives new worktrees (TAM-153)."""

    def fixture(self, root):
        mac = root / "mac"
        package = mac / ".build/artifacts/sparkle/Sparkle/bin"
        package.mkdir(parents=True)
        for tool in ["generate_appcast", "sign_update"]:
            (package / tool).write_bytes(b"pinned " + tool.encode())
        (mac / "Package.resolved").write_text(RESOLVED)
        return mac, package

    def test_the_installed_copy_wins_once_it_exists(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            mac, package = self.fixture(root)
            with patch.dict(appcast["sparkle_tools"].__globals__, MAC=mac):
                self.assertEqual(appcast["sparkle_tools"](home=root), package)
                with patch.dict(install["install"].__globals__, MAC=mac), patch("subprocess.run"):
                    target = install["install"](mac, home=root)
                self.assertEqual(target, root / ".local/libexec/tamok-sparkle/2.10.1/bin")
                self.assertEqual(appcast["sparkle_tools"](home=root), target)
                self.assertEqual((target / "sign_update").read_bytes(), b"pinned sign_update")

    def test_installing_again_keeps_an_identical_copy_and_refuses_a_different_one(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            mac, _ = self.fixture(root)
            with patch("subprocess.run"):
                target = install["install"](mac, home=root)
                before = (target / "generate_appcast").stat().st_mtime_ns
                install["install"](mac, home=root)
                self.assertEqual((target / "generate_appcast").stat().st_mtime_ns, before)
                (target / "sign_update").write_bytes(b"something else")
                with self.assertRaises(SystemExit):
                    install["install"](mac, home=root)
            self.assertEqual((target / "sign_update").read_bytes(), b"something else")


if __name__ == "__main__":
    unittest.main()
