"""Tests for the update server against a fake GitHub (standard library only).

    python3 -m unittest discover -s update-server -v
"""
import hashlib
import json
import os
import shutil
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import speaktext_update_server as srv

SPARKLE_NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def manifest_for(version, build, dmg, **extra):
    m = {
        "version": version, "build": str(build), "minimumSystemVersion": "14.0", "file": "SpeakText.dmg",
        "length": len(dmg), "sha256": hashlib.sha256(dmg).hexdigest(), "edSignature": f"sig-{version}",
        "published": "2026-12-20T10:00:00Z", "notes": "- **New:** things\n- Fixed `bugs`\n",
    }
    m.update(extra)
    return m


class FakeGitHub:
    """Releases API plus asset downloads that redirect to 'storage', which (like
    GitHub's) refuses requests that still carry the API token."""

    def __init__(self, token="tok"):
        self.token = token
        self.releases = []   # (tag, prerelease, draft, {asset name: bytes})
        self.requests = []
        self.fail = False
        fake = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                fake.requests.append(self.path)
                if fake.fail:
                    return self._send(500, b"boom")
                if self.path.startswith("/storage/"):
                    if self.headers.get("Authorization"):
                        return self._send(400, b"Only one auth mechanism allowed")
                    _, _, idx, name = self.path.split("/")
                    return self._send(200, fake.releases[int(idx)][3][name])
                if self.headers.get("Authorization") != f"Bearer {fake.token}":
                    return self._send(404, b"{}")
                if self.path.startswith("/repos/o/r/releases?"):
                    body = [{
                        "tag_name": tag, "prerelease": pre, "draft": draft,
                        "assets": [{"name": n, "url": f"http://127.0.0.1:{fake.port}/repos/o/r/releases/assets/{i}/{n}"}
                                   for n in assets],
                    } for i, (tag, pre, draft, assets) in enumerate(fake.releases)]
                    return self._send(200, json.dumps(body).encode())
                if self.path.startswith("/repos/o/r/releases/assets/"):
                    assert self.headers.get("Accept") == "application/octet-stream"
                    idx, name = self.path.split("/")[-2:]
                    self.send_response(302)
                    self.send_header("Location", f"/storage/{idx}/{name}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                self._send(404, b"")

            def _send(self, code, data):
                self.send_response(code)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def add(self, version, build, prerelease=False, draft=False, dmg=None, manifest_overrides=None):
        dmg = dmg if dmg is not None else f"dmg-{version}".encode() * 1000
        m = manifest_for(version, build, dmg, **(manifest_overrides or {}))
        self.releases.insert(0, (f"v{version}", prerelease, draft,
                                 {"SpeakText.dmg": dmg, "SpeakText-update.json": json.dumps(m).encode(),
                                  "SHA256SUMS": b"x"}))
        return dmg


class UpdateServerTest(unittest.TestCase):
    def setUp(self):
        self.gh = FakeGitHub()
        self.data = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.data, True)
        self.addCleanup(self.gh.httpd.server_close)
        self.addCleanup(self.gh.httpd.shutdown)

    def start(self, **env):
        base = {
            "PUBLIC_URL": "https://updates.example.com", "DATA_DIR": self.data, "GITHUB_REPOSITORY": "o/r",
            "GITHUB_TOKEN": "tok", "GITHUB_API_URL": f"http://127.0.0.1:{self.gh.port}", "REFRESH_INTERVAL": "300",
        }
        base.update(env)
        self.cfg = srv.Config(base)
        self.server = srv.Server(self.cfg)
        httpd = ThreadingHTTPServer(("127.0.0.1", 0), self.server.handler())
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{httpd.server_address[1]}"

    def get(self, path, method="GET"):
        with urllib.request.urlopen(urllib.request.Request(self.url + path, method=method)) as r:
            return r.status, r.read(), r.headers

    def items(self):
        _, body, headers = self.get("/appcast.xml")
        self.assertIn("rss", headers["Content-Type"])
        return ET.fromstring(body).findall("./channel/item")

    def test_picks_up_release_when_app_checks(self):
        dmg = self.gh.add("1.3.0", 40)
        self.start()
        items = self.items()
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item.find(f"{SPARKLE_NS}version").text, "40")
        self.assertEqual(item.find(f"{SPARKLE_NS}shortVersionString").text, "1.3.0")
        self.assertEqual(item.find(f"{SPARKLE_NS}minimumSystemVersion").text, "14.0")
        enc = item.find("enclosure")
        self.assertEqual(enc.get("url"), "https://updates.example.com/downloads/1.3.0/SpeakText.dmg")
        self.assertEqual(enc.get("length"), str(len(dmg)))
        self.assertEqual(enc.get(f"{SPARKLE_NS}edSignature"), "sig-1.3.0")
        self.assertIn("<b>New:</b>", item.find("description").text)
        self.assertIn("<code>bugs</code>", item.find("description").text)
        # The enclosure path serves the exact bytes.
        status, body, _ = self.get("/downloads/1.3.0/SpeakText.dmg")
        self.assertEqual((status, body), (200, dmg))

    def test_new_release_appears_after_refresh_interval(self):
        self.gh.add("1.3.0", 40)
        self.start(REFRESH_INTERVAL="0.3")
        self.assertEqual(len(self.items()), 1)
        self.gh.add("1.4.0", 45)
        calls = len(self.gh.requests)
        self.items()  # within the interval: GitHub isn't asked again
        self.assertEqual(len(self.gh.requests), calls)
        time.sleep(0.4)
        versions = [i.find(f"{SPARKLE_NS}shortVersionString").text for i in self.items()]
        self.assertEqual(versions, ["1.4.0", "1.3.0"])

    def test_skips_prereleases_and_drafts_unless_enabled(self):
        self.gh.add("1.3.0", 40)
        self.gh.add("1.4.0-rc.1", 44, prerelease=True)
        self.gh.add("1.4.0", 45, draft=True)
        self.start()
        self.assertEqual([i.find(f"{SPARKLE_NS}version").text for i in self.items()], ["40"])

        shutil.rmtree(self.data)
        os.makedirs(self.data)
        self.start(INCLUDE_PRERELEASES="1")
        self.assertEqual([i.find(f"{SPARKLE_NS}version").text for i in self.items()], ["44", "40"])

    def test_rejects_dmg_that_does_not_match_manifest(self):
        self.gh.add("1.3.0", 40, manifest_overrides={"sha256": "0" * 64})
        self.start()
        self.assertEqual(self.items(), [])
        self.assertIn("doesn't match", json.loads(self.get("/healthz")[1])["last_error"])
        self.assertEqual([n for n in os.listdir(self.cfg.releases_dir)], [])  # staging cleaned up

    def test_github_outage_keeps_serving_stored_releases(self):
        self.gh.add("1.3.0", 40)
        self.start(REFRESH_INTERVAL="0")
        self.assertEqual(len(self.items()), 1)
        self.gh.fail = True
        self.assertEqual(len(self.items()), 1)
        self.assertIn("HTTPError", json.loads(self.get("/healthz")[1])["last_error"])

    def test_keeps_only_newest_releases(self):
        for i, v in enumerate(["1.0.0", "1.1.0", "1.2.0", "1.3.0", "1.4.0"]):
            self.gh.add(v, 10 + i)
        self.start(KEEP_RELEASES="2", REFRESH_INTERVAL="0")
        self.assertEqual([i.find(f"{SPARKLE_NS}shortVersionString").text for i in self.items()], ["1.4.0", "1.3.0"])
        self.assertEqual(sorted(os.listdir(self.cfg.releases_dir)), ["1.3.0", "1.4.0"])

    def test_build_numbers_sort_numerically(self):
        self.gh.add("1.10.0", 100)
        self.gh.add("1.9.0", 99)  # listed first by GitHub, but older
        self.start()
        self.assertEqual([i.find(f"{SPARKLE_NS}version").text for i in self.items()], ["100", "99"])

    def test_release_added_by_hand(self):
        folder = os.path.join(self.data, "releases", "2.0.0")
        os.makedirs(folder)
        dmg = b"hand-made" * 50
        with open(os.path.join(folder, "SpeakText.dmg"), "wb") as f:
            f.write(dmg)
        with open(os.path.join(folder, "SpeakText-update.json"), "w") as f:
            json.dump(manifest_for("2.0.0", 50, dmg), f)
        self.start(GITHUB_REPOSITORY="")
        self.assertEqual(len(self.items()), 1)
        self.assertEqual(self.get("/downloads/2.0.0/SpeakText.dmg")[1], dmg)

    def test_downloads_only_serve_release_files(self):
        self.gh.add("1.3.0", 40)
        self.start()
        self.items()
        for bad in ("/downloads/../speaktext_update_server.py", "/downloads/1.3.0/other.txt",
                    "/downloads/%2e%2e/1.3.0/SpeakText.dmg", "/downloads/1.3.0", "/nope"):
            with self.assertRaises(urllib.error.HTTPError, msg=bad) as e:
                self.get(bad)
            self.assertEqual(e.exception.code, 404)
        status, body, headers = self.get("/downloads/1.3.0/SpeakText.dmg", method="HEAD")
        self.assertEqual((status, body), (200, b""))
        self.assertEqual(headers["Content-Length"], str(len(self.gh.releases[0][3]["SpeakText.dmg"])))

    def test_dual_stack_listens_on_ipv4_and_ipv6(self):
        httpd = srv.make_http_server("::", 0, srv.Server(srv.Config({"DATA_DIR": self.data})).handler())
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        port = httpd.server_address[1]
        urls = [f"http://127.0.0.1:{port}/appcast.xml"]
        if srv.ipv6_available():
            urls.append(f"http://[::1]:{port}/appcast.xml")
        for url in urls:
            with urllib.request.urlopen(url) as r:
                self.assertIn(b"<rss", r.read(), url)

    def test_refresh_endpoint_checks_now(self):
        self.start()
        self.assertEqual(self.items(), [])
        self.gh.add("1.3.0", 40)
        req = urllib.request.Request(self.url + "/refresh", method="POST")
        with urllib.request.urlopen(req) as r:
            self.assertEqual(r.status, 200)
        self.assertEqual(len(self.items()), 1)

    def test_signature_from_release_script_verifies(self):
        """The manifest script's signature is plain Ed25519 over the dmg (what Sparkle checks)."""
        try:
            from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
        except ImportError:
            self.skipTest("cryptography not installed")
        import base64
        import subprocess
        import sys
        key = Ed25519PrivateKey.generate()
        seed = key.private_bytes_raw()
        public = base64.b64encode(key.public_key().public_bytes_raw()).decode()
        dmg_path = os.path.join(self.data, "SpeakText.dmg")
        with open(dmg_path, "wb") as f:
            f.write(os.urandom(4096))
        out = os.path.join(self.data, "m.json")
        script = os.path.join(os.path.dirname(__file__), "..", ".github", "scripts", "sparkle_manifest.py")
        env = dict(os.environ, SPARKLE_PRIVATE_KEY=base64.b64encode(seed).decode())
        subprocess.run([sys.executable, script, "--dmg", dmg_path, "--version", "1.3.0", "--build", "40",
                        "--public-key", public, "--out", out], check=True, env=env, capture_output=True)
        with open(out) as f:
            m = json.load(f)
        with open(dmg_path, "rb") as f:
            Ed25519PublicKey.from_public_bytes(base64.b64decode(public)).verify(
                base64.b64decode(m["edSignature"]), f.read())
        # A key that doesn't match the app's public key is refused.
        other = base64.b64encode(Ed25519PrivateKey.generate().public_key().public_bytes_raw()).decode()
        r = subprocess.run([sys.executable, script, "--dmg", dmg_path, "--version", "1.3.0", "--build", "40",
                            "--public-key", other, "--out", out], env=env, capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("does not match", r.stderr)


class EnvFileTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        self.path = os.path.join(self.dir, ".env")

    def write(self, text, mode=0o600):
        with open(self.path, "w") as f:
            f.write(text)
        os.chmod(self.path, mode)

    def test_parses_comments_quotes_and_export(self):
        self.write("""
# a comment
DATA_DIR=/srv/releases
export GITHUB_REPOSITORY = keith/macOS-tts
GITHUB_TOKEN="abc # not a comment"
KEEP_RELEASES='5'
REFRESH_INTERVAL=60   # inline comment
EMPTY=
not a setting
""")
        with self.assertLogs("speaktext-updates", "WARNING") as logs:
            values = srv.read_env_file(self.path)
        self.assertEqual(values, {
            "DATA_DIR": "/srv/releases", "GITHUB_REPOSITORY": "keith/macOS-tts",
            "GITHUB_TOKEN": "abc # not a comment", "KEEP_RELEASES": "5", "REFRESH_INTERVAL": "60", "EMPTY": "",
        })
        self.assertIn(":9: ignored", "\n".join(logs.output))

    def test_environment_overrides_file_and_missing_file_is_fine(self):
        self.write("GITHUB_TOKEN=from-file\nKEEP_RELEASES=5\n")
        settings = srv.load_settings(self.path, {"KEEP_RELEASES": "9"})
        self.assertEqual((settings["GITHUB_TOKEN"], settings["KEEP_RELEASES"]), ("from-file", "9"))
        self.assertEqual(srv.load_settings(os.path.join(self.dir, "missing"), {"A": "1"}), {"A": "1"})

    def test_warns_when_others_can_read_it(self):
        self.write("GITHUB_TOKEN=secret\n", mode=0o644)
        with self.assertLogs("speaktext-updates", "WARNING") as logs:
            srv.read_env_file(self.path)
        self.assertIn("chmod 600", "\n".join(logs.output))

    def test_env_file_and_data_dir_live_in_update_server(self):
        here = os.path.dirname(os.path.abspath(srv.__file__))
        self.assertEqual(srv.ENV_FILE, os.path.join(here, ".env"))
        cfg = srv.Config({"GITHUB_TOKEN": "t"})
        self.assertEqual(cfg.data_dir, os.path.join(here, "data"))
        self.assertEqual(srv.Config({"GITHUB_TOKEN": "t", "DATA_DIR": "elsewhere"}).data_dir,
                         os.path.join(here, "elsewhere"))
        self.assertEqual((cfg.public_url, cfg.repo), ("http://taco.local:28411", "keith/macOS-tts"))

    def test_app_is_built_with_this_servers_address(self):
        import plistlib
        plist = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(srv.__file__))), "SpeakText", "Info.plist")
        with open(plist, "rb") as f:
            info = plistlib.load(f)
        self.assertEqual(info["SUFeedURL"], f"{srv.PUBLIC_URL}/appcast.xml")
        self.assertEqual(srv.PUBLIC_URL, f"http://taco.local:{srv.PORT}")
        ats = info["NSAppTransportSecurity"]
        self.assertTrue(ats["NSExceptionDomains"]["taco.local"]["NSExceptionAllowsInsecureHTTPLoads"])


if __name__ == "__main__":
    unittest.main()
