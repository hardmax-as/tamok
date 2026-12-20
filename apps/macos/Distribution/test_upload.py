"""Run scripts/workspace-upload against a fake S3 endpoint on loopback that checks every SigV4 signature."""

import base64
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.parse import parse_qsl, quote, urlsplit

MAC = Path(__file__).resolve().parents[1]
SCRIPT = MAC.parents[1] / "scripts/workspace-upload"
upload = runpy.run_path(str(SCRIPT))
KEY_ID, SECRET = "fixture-key-id", "fixture/secret+value=="
FEED = "https://tamok-updates.hardmax.no/"


def sign(key, message):
    return hmac.new(key, message.encode(), hashlib.sha256).digest()


class FakeR2(BaseHTTPRequestHandler):
    """A bucket in memory. Every request must carry a valid AWS SigV4 signature for region auto and service s3."""

    objects = {}
    log = []
    on_get = None
    on_head = None

    def log_message(self, *_):
        pass

    def verified(self, body):
        authorization = self.headers.get("Authorization", "")
        if not authorization.startswith("AWS4-HMAC-SHA256 "):
            return False
        fields = dict(part.strip().split("=", 1) for part in authorization[len("AWS4-HMAC-SHA256 "):].split(","))
        key_id, date, region, service, terminator = fields["Credential"].split("/")
        if (key_id, region, service, terminator) != (KEY_ID, "auto", "s3", "aws4_request"):
            return False
        signed = fields["SignedHeaders"].split(";")
        payload = self.headers.get("x-amz-content-sha256") or hashlib.sha256(body).hexdigest()
        if payload != "UNSIGNED-PAYLOAD" and payload != hashlib.sha256(body).hexdigest():
            return False
        url = urlsplit(self.path)
        query = "&".join(f"{quote(k, safe='-_.~')}={quote(v, safe='-_.~')}"
                         for k, v in sorted(parse_qsl(url.query, keep_blank_values=True)))
        headers = "".join(f"{name}:{' '.join(self.headers.get(name, '').split())}\n" for name in signed)
        canonical = "\n".join([self.command, url.path, query, headers, ";".join(signed), payload])
        stamp = self.headers.get("x-amz-date", "")
        scope = f"{date}/{region}/{service}/aws4_request"
        text = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(canonical.encode()).hexdigest()])
        key = sign(sign(sign(sign(("AWS4" + SECRET).encode(), date), region), service), "aws4_request")
        return hmac.compare_digest(hmac.new(key, text.encode(), hashlib.sha256).hexdigest(), fields["Signature"])

    def reply(self, status, body=b"", headers=()):
        self.send_response(status)
        for name, value in headers:
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def handle_any(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0) or 0))
        url = urlsplit(self.path)
        FakeR2.log.append((self.command, url.path, dict(self.headers)))
        if SECRET in self.path or KEY_ID in self.path or not self.verified(body):
            return self.reply(403, b"<Error><Code>SignatureDoesNotMatch</Code><Detail>SERVER-BODY</Detail></Error>")
        if not url.path.startswith("/tamok-updates"):
            return self.reply(404)
        key = url.path[len("/tamok-updates/"):]
        stored = FakeR2.objects.get(key)
        if self.command == "GET" and key:
            if FakeR2.on_get:
                FakeR2.on_get(key)
            if stored is None:
                return self.reply(404, b"<Error><Code>NoSuchKey</Code></Error>")
            return self.reply(200, stored[0], [("ETag", f'"{hashlib.md5(stored[0]).hexdigest()}"')])
        if self.command == "GET" and not key:
            items = "".join(f"<Contents><Key>{name}</Key></Contents>" for name in sorted(FakeR2.objects))
            return self.reply(200, f"<ListBucketResult><KeyCount>{len(FakeR2.objects)}</KeyCount>{items}"
                                   "</ListBucketResult>".encode())
        if self.command == "HEAD":
            if FakeR2.on_head:
                FakeR2.on_head(key)
            if stored is None:
                return self.reply(404)
            data, cache, kind, disposition = (*stored, None, None)[:4]
            headers = [("ETag", f'"{hashlib.md5(data).hexdigest()}"'), ("Cache-Control", cache)]
            if kind:
                headers.append(("Content-Type", kind))
            if disposition:
                headers.append(("Content-Disposition", disposition))
            return self.reply(200, data, headers)
        if self.command == "PUT":
            if self.headers.get("If-None-Match") == "*" and stored is not None:
                return self.reply(412)
            expected = self.headers.get("If-Match")
            if expected is not None and (stored is None or expected != f'"{hashlib.md5(stored[0]).hexdigest()}"'):
                return self.reply(412)
            if self.headers.get("Content-MD5") != base64.b64encode(hashlib.md5(body).digest()).decode():
                return self.reply(400, b"<Error><Code>BadDigest</Code></Error>")
            FakeR2.objects[key] = (
                body,
                self.headers.get("Cache-Control", ""),
                self.headers.get("Content-Type"),
                self.headers.get("Content-Disposition"),
            )
            return self.reply(200, headers=[("ETag", f'"{hashlib.md5(body).hexdigest()}"')])
        return self.reply(405)

    do_GET = do_PUT = do_HEAD = handle_any


ARCHIVE = b"signed and stapled image" * 100
SIGNING = """
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
let signature = try key.signature(for: Data(CommandLine.arguments[1].utf8))
print(key.publicKey.rawRepresentation.base64EncodedString(), signature.base64EncodedString())
"""


class UploadTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # One real Ed25519 key pair and a signature over the fixture archive, as Sparkle's tools would make them.
        output = subprocess.run(["/usr/bin/xcrun", "swift", "-", ARCHIVE.decode()], input=SIGNING, capture_output=True,
                                text=True, timeout=300, check=True).stdout.split()
        cls.public_key, cls.signature = output

    def setUp(self):
        FakeR2.objects, FakeR2.log, FakeR2.on_get, FakeR2.on_head = {}, [], None, None
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), FakeR2)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.release = Path(temp.name)
        self.archive = self.release / "Tamok-Workspace-2.dmg"
        self.archive.write_bytes(ARCHIVE)
        self.feed()
        self.env = {**os.environ, "TAMOK_UPDATES_TEST_ENDPOINT":
                    f"http://127.0.0.1:{self.server.server_port}/tamok-updates",
                    "TAMOK_UPDATES_TEST_CREDENTIALS": f"{KEY_ID}:{SECRET}"}

    def feed(self, url=None, length=None, version="2", signature=None, extra=(), path=None):
        items = "".join(f"<item><sparkle:version>{v}</sparkle:version></item>" for v in extra)
        text = ('<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>'
                f"<sparkle:version>{version}</sparkle:version>"
                f'<enclosure url="{url or FEED + self.archive.name}" length="{length or self.archive.stat().st_size}" '
                f'sparkle:edSignature="{signature or self.signature}"/></item>{items}</channel></rss>')
        (path or self.release / "appcast.xml").write_text(text)
        return text.encode()

    def publish(self, dry_run=False, resume=False, verify=False, version="2"):
        # The DMG fixture is no disk image and has no notarization ticket: the stapler check and reading the app's
        # SUPublicEDKey are stood in for. The EdDSA check runs for real when `verify` is set.
        real = subprocess.run

        def run(command, *rest, **kwargs):
            if command[:3] == ["/usr/bin/xcrun", "stapler", "validate"]:
                return subprocess.CompletedProcess(command, 0)
            return real(command, *rest, **kwargs)
        stand_ins = {"dmg_public_key": lambda _: self.public_key}
        if not verify:
            stand_ins["verify_signature"] = lambda *_: None
        with patch("subprocess.run", side_effect=run), patch.dict(upload["publish"].__globals__, stand_ins):
            upload["publish"](self.release, version, dry_run=dry_run, resume=resume, environment=self.env)

    def test_dmg_goes_first_with_immutable_caching_then_feed_then_latest(self):
        self.publish()
        puts = [(path, headers.get("Cache-Control")) for method, path, headers in FakeR2.log if method == "PUT"]
        self.assertEqual(puts, [("/tamok-updates/Tamok-Workspace-2.dmg", "public, max-age=31536000, immutable"),
                                ("/tamok-updates/appcast.xml", "no-cache"),
                                ("/tamok-updates/Tamok-Workspace-latest.dmg", "no-cache")])
        dmg_put = next(h for m, p, h in FakeR2.log if m == "PUT" and p == "/tamok-updates/Tamok-Workspace-2.dmg")
        self.assertEqual(dmg_put.get("If-None-Match"), "*")
        self.assertEqual(dmg_put.get("Content-Type"), "application/x-apple-diskimage")
        self.assertIsNone(dmg_put.get("Content-Disposition"))
        feed_put = next(h for m, p, h in FakeR2.log if m == "PUT" and p.endswith(".xml"))
        self.assertEqual(feed_put.get("If-None-Match"), "*", "no live feed yet: create only")
        latest_put = next(h for m, p, h in FakeR2.log if m == "PUT" and p == "/tamok-updates/Tamok-Workspace-latest.dmg")
        self.assertEqual(latest_put.get("If-None-Match"), "*", "no latest alias yet: create only")
        self.assertEqual(latest_put.get("Content-Type"), "application/x-apple-diskimage")
        self.assertEqual(latest_put.get("Content-Disposition"), 'attachment; filename="Tamok-Workspace-2.dmg"')
        self.assertEqual(FakeR2.objects["Tamok-Workspace-2.dmg"][0], self.archive.read_bytes())
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][0], self.archive.read_bytes())
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][3], 'attachment; filename="Tamok-Workspace-2.dmg"')
        self.assertTrue(all(h.get("Authorization", "").startswith("AWS4-HMAC-SHA256") for _, _, h in FakeR2.log))

    def test_an_existing_dmg_is_never_replaced_and_the_feed_is_left_alone(self):
        FakeR2.objects["Tamok-Workspace-2.dmg"] = (b"earlier", "public, max-age=31536000, immutable")
        with self.assertRaisesRegex(upload["UploadError"], "already exists.*--resume"):
            self.publish()
        with self.assertRaisesRegex(upload["UploadError"], "is not this DMG"):
            self.publish(resume=True)
        self.assertEqual(FakeR2.objects["Tamok-Workspace-2.dmg"][0], b"earlier")
        self.assertNotIn("appcast.xml", FakeR2.objects)
        self.assertNotIn("Tamok-Workspace-latest.dmg", FakeR2.objects)
        self.assertFalse(any(method == "PUT" for method, _, _ in FakeR2.log))

    def test_a_feed_that_points_elsewhere_is_refused_before_any_request(self):
        for url, length in [("https://elsewhere.example/Tamok-Workspace-2.dmg", None), (None, 1)]:
            self.feed(url, length)
            with self.assertRaisesRegex(upload["UploadError"], "enclosure"):
                self.publish()
        self.feed(version="3")
        with self.assertRaisesRegex(upload["UploadError"], "no item for version 2"):
            self.publish()
        self.assertEqual(FakeR2.log, [])

    def test_dry_run_prints_the_plan_and_sends_nothing(self):
        with patch("builtins.print") as printed:
            self.publish(dry_run=True)
        text = "\n".join(str(call.args[0]) for call in printed.call_args_list)
        self.assertIn("1. PUT Tamok-Workspace-2.dmg", text)
        self.assertIn("2. PUT appcast.xml", text)
        self.assertIn("3. PUT Tamok-Workspace-latest.dmg", text)
        self.assertIn(FEED + "Tamok-Workspace-latest.dmg", text)
        self.assertEqual(FakeR2.log, [])

    def test_wrong_credentials_fail_without_printing_them(self):
        env = {**self.env, "TAMOK_UPDATES_TEST_CREDENTIALS": f"{KEY_ID}:not-the-secret"}
        result = subprocess.run([str(SCRIPT), "--check"], env=env, capture_output=True, text=True, timeout=60)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("403", result.stderr)
        self.assertNotIn("not-the-secret", result.stdout + result.stderr)
        self.assertNotIn("SERVER-BODY", result.stdout + result.stderr, "no server error body in release output")

    def test_check_lists_the_bucket_read_only(self):
        FakeR2.objects["appcast.xml"] = (b"<rss/>", "no-cache")
        result = subprocess.run([str(SCRIPT), "--check"], env=self.env, capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("lists 1 object(s): appcast.xml", result.stdout)
        self.assertEqual([method for method, _, _ in FakeR2.log], ["GET"])
        self.assertNotIn(SECRET, result.stdout + result.stderr)

    def test_credentials_reach_curl_only_on_its_standard_input(self):
        calls = []
        real = subprocess.run

        def run(command, *rest, **kwargs):
            calls.append((command, kwargs.get("input")))
            return real(command, *rest, **kwargs)
        with patch("subprocess.run", side_effect=run):
            upload["check"](environment=self.env)
        command, given = next((c, i) for c, i in calls if c[0] == "/usr/bin/curl")
        self.assertFalse(any(SECRET in part or KEY_ID in part for part in command))
        self.assertIn(KEY_ID, given)
        self.assertIn("--config", command)

    def test_a_hostile_curlrc_cannot_trace_the_signed_request(self):
        home = self.release / "home"
        home.mkdir()
        trace = self.release / "trace.txt"
        env = {**self.env, "HOME": str(home), "CURL_HOME": str(home), "SSLKEYLOGFILE": str(self.release / "keys")}
        # A verbose curlrc would print the request headers, the Authorization header among them.
        (home / ".curlrc").write_text("verbose\n")
        result = subprocess.run([str(SCRIPT), "--check"], env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("Authorization", result.stdout + result.stderr)
        self.assertNotIn(KEY_ID, result.stdout + result.stderr)
        # A tracing curlrc would write every request to a file.
        (home / ".curlrc").write_text(f'trace-ascii = "{trace}"\n')
        result = subprocess.run([str(SCRIPT), "--check"], env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(trace.exists(), "curl read the operator's curlrc")
        # The same curlrc does trace a plain curl run, so the test would notice if --disable stopped working.
        subprocess.run(["/usr/bin/curl", "--silent", "--output", "/dev/null", self.env["TAMOK_UPDATES_TEST_ENDPOINT"]],
                       env={"PATH": "/usr/bin:/bin", "HOME": str(home)}, timeout=60)
        self.assertTrue(trace.exists())

    def test_resume_publishes_the_feed_and_latest_when_the_same_dmg_is_already_uploaded(self):
        immutable = "public, max-age=31536000, immutable"
        # The same bytes and caching but served with the wrong type: the feed would point at a broken download.
        FakeR2.objects["Tamok-Workspace-2.dmg"] = (ARCHIVE, immutable, "application/octet-stream")
        with self.assertRaisesRegex(upload["UploadError"], "is not this DMG"):
            self.publish(resume=True)
        self.assertNotIn("appcast.xml", FakeR2.objects)
        self.assertNotIn("Tamok-Workspace-latest.dmg", FakeR2.objects)
        FakeR2.objects["Tamok-Workspace-2.dmg"] = (ARCHIVE, immutable, "application/x-apple-diskimage")
        self.publish(resume=True)
        self.assertEqual([p for m, p, _ in FakeR2.log if m == "PUT"],
                         ["/tamok-updates/appcast.xml", "/tamok-updates/Tamok-Workspace-latest.dmg"])

    def test_next_version_replaces_latest_with_if_match_and_keeps_previous_dmg(self):
        v1_bytes = b"version 1 notarized image" * 100
        v1_archive = self.release / "Tamok-Workspace-1.dmg"
        v1_archive.write_bytes(v1_bytes)
        self.feed(url=FEED + v1_archive.name, length=len(v1_bytes), version="1")
        self.publish(version="1")
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][3], 'attachment; filename="Tamok-Workspace-1.dmg"')

        FakeR2.log = []
        self.feed(version="2", extra=["1"])
        self.publish(version="2")

        puts = [(path, headers) for method, path, headers in FakeR2.log if method == "PUT"]
        self.assertEqual([path for path, _ in puts], [
            "/tamok-updates/Tamok-Workspace-2.dmg",
            "/tamok-updates/appcast.xml",
            "/tamok-updates/Tamok-Workspace-latest.dmg",
        ])
        latest_put = puts[2][1]
        self.assertEqual(latest_put.get("If-Match"), f'"{hashlib.md5(v1_bytes).hexdigest()}"')
        self.assertEqual(latest_put.get("Cache-Control"), "no-cache")
        self.assertEqual(latest_put.get("Content-Disposition"), 'attachment; filename="Tamok-Workspace-2.dmg"')
        self.assertEqual(FakeR2.objects["Tamok-Workspace-1.dmg"][0], v1_bytes)
        self.assertEqual(FakeR2.objects["Tamok-Workspace-2.dmg"][0], ARCHIVE)
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][0], ARCHIVE)
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][3], 'attachment; filename="Tamok-Workspace-2.dmg"')

    def test_concurrent_modification_of_latest_fails_with_412(self):
        v1_bytes = b"version 1 image" * 100
        racer_bytes = b"concurrent release image" * 100
        FakeR2.objects["Tamok-Workspace-latest.dmg"] = (
            v1_bytes,
            "no-cache",
            "application/x-apple-diskimage",
            'attachment; filename="Tamok-Workspace-1.dmg"',
        )
        FakeR2.on_head = lambda key: (
            FakeR2.objects.update({
                "Tamok-Workspace-latest.dmg": (
                    racer_bytes,
                    "no-cache",
                    "application/x-apple-diskimage",
                    'attachment; filename="Tamok-Workspace-3.dmg"',
                )
            }) if key == "Tamok-Workspace-latest.dmg" else None
        )
        with self.assertRaisesRegex(upload["UploadError"], "Tamok-Workspace-latest.dmg changed .* while publishing"):
            self.publish()
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][0], racer_bytes)
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][3], 'attachment; filename="Tamok-Workspace-3.dmg"')

    def test_resume_updates_latest_when_dmg_and_feed_are_already_live(self):
        immutable = "public, max-age=31536000, immutable"
        live_feed = (self.release / "appcast.xml").read_bytes()
        FakeR2.objects["Tamok-Workspace-2.dmg"] = (ARCHIVE, immutable, "application/x-apple-diskimage")
        FakeR2.objects["appcast.xml"] = (live_feed, "no-cache", "application/xml")

        # Case 1: latest alias missing after an interrupted publish (or backfilling an already-live release).
        self.publish(resume=True)
        puts = [(path, headers) for method, path, headers in FakeR2.log if method == "PUT"]
        self.assertEqual([path for path, _ in puts], ["/tamok-updates/Tamok-Workspace-latest.dmg"])
        self.assertEqual(puts[0][1].get("If-None-Match"), "*")
        self.assertEqual(puts[0][1].get("Content-Disposition"), 'attachment; filename="Tamok-Workspace-2.dmg"')
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][0], ARCHIVE)

        # Case 2: latest alias already matches -> clean no-op with zero PUTs.
        FakeR2.log = []
        with patch("builtins.print") as printed:
            self.publish(resume=True)
        self.assertEqual([path for method, path, _ in FakeR2.log if method == "PUT"], [])
        text = "\n".join(str(call.args[0]) for call in printed.call_args_list)
        self.assertIn("Tamok-Workspace-latest.dmg is already live", text)

        # Case 3: latest alias still points at an older release -> replaced with If-Match.
        old_bytes = b"older release" * 100
        FakeR2.objects["Tamok-Workspace-latest.dmg"] = (
            old_bytes,
            "no-cache",
            "application/x-apple-diskimage",
            'attachment; filename="Tamok-Workspace-1.dmg"',
        )
        FakeR2.log = []
        self.publish(resume=True)
        puts = [(path, headers) for method, path, headers in FakeR2.log if method == "PUT"]
        self.assertEqual([path for path, _ in puts], ["/tamok-updates/Tamok-Workspace-latest.dmg"])
        self.assertEqual(puts[0][1].get("If-Match"), f'"{hashlib.md5(old_bytes).hexdigest()}"')
        self.assertEqual(FakeR2.objects["Tamok-Workspace-latest.dmg"][0], ARCHIVE)

    def test_the_feed_never_rolls_back_or_drops_a_live_version(self):
        live = self.feed(version="3", path=self.release / "live.xml")
        FakeR2.objects["appcast.xml"] = (live, "no-cache")
        self.feed()
        with self.assertRaisesRegex(upload["UploadError"], "drops version"):
            self.publish()
        self.feed(extra=["3"])
        with self.assertRaisesRegex(upload["UploadError"], "newer version"):
            self.publish(resume=True)
        self.assertEqual(FakeR2.objects["appcast.xml"][0], live)
        self.assertNotIn("Tamok-Workspace-latest.dmg", FakeR2.objects)

    def test_the_feed_replaces_only_the_live_version_it_checked(self):
        live = self.feed(version="1", path=self.release / "live.xml")
        FakeR2.objects["appcast.xml"] = (live, "no-cache")
        self.feed(extra=["1"])
        self.publish()
        feed_put = next(h for m, p, h in FakeR2.log if m == "PUT" and p.endswith(".xml"))
        self.assertEqual(feed_put.get("If-Match"), f'"{hashlib.md5(live).hexdigest()}"')
        # Another publisher changes the feed between the check and the write: nothing is replaced.
        FakeR2.objects = {"appcast.xml": (live, "no-cache")}
        FakeR2.on_get = lambda key: FakeR2.objects.update({"appcast.xml": (b"<rss>newer</rss>", "no-cache")})
        with self.assertRaisesRegex(upload["UploadError"], "changed .* while publishing"):
            self.publish(resume=False)
        self.assertEqual(FakeR2.objects["appcast.xml"][0], b"<rss>newer</rss>")

    def test_the_eddsa_signature_is_checked_against_the_dmg_before_any_request(self):
        self.publish(verify=True)
        self.assertIn("Tamok-Workspace-2.dmg", FakeR2.objects)
        FakeR2.objects, FakeR2.log = {}, []
        damaged = base64.b64encode(bytes(64)).decode()
        self.feed(signature=damaged)
        with self.assertRaisesRegex(upload["UploadError"], "does not verify"):
            self.publish(verify=True)
        self.assertEqual(FakeR2.log, [])

    def test_the_test_endpoint_is_loopback_only(self):
        env = {**self.env, "TAMOK_UPDATES_TEST_ENDPOINT": "https://example.com/tamok-updates"}
        with self.assertRaisesRegex(upload["UploadError"], "loopback"):
            upload["connection"](env)


if __name__ == "__main__":
    unittest.main()
