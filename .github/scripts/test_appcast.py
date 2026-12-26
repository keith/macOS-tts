"""Tests for appcast.py: python3 -m unittest discover -s .github/scripts"""
import base64
import os
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "appcast.py")
S = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


class AppcastTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.appcast = os.path.join(self.dir.name, "appcast.xml")
        self.zip = os.path.join(self.dir.name, "SpeakText.zip")
        with open(self.zip, "wb") as f:
            f.write(b"not really a zip" * 100)
        key = Ed25519PrivateKey.generate()
        self.private = base64.b64encode(key.private_bytes_raw()).decode()
        self.public = base64.b64encode(key.public_key().public_bytes_raw()).decode()

    def run_script(self, *args, key=None):
        env = dict(os.environ, SPARKLE_PRIVATE_KEY=self.private if key is None else key)
        return subprocess.run([sys.executable, SCRIPT, *args], env=env, capture_output=True, text=True)

    def add(self, version, build, *extra, key=None):
        return self.run_script(
            "add", "--appcast", self.appcast, "--zip", self.zip, "--version", version, "--build", build,
            "--url", f"https://example.com/v{version}/SpeakText.zip", *extra, key=key)

    def items(self):
        return ET.parse(self.appcast).getroot().findall("./channel/item")

    def test_add_then_check(self):
        notes = os.path.join(self.dir.name, "notes.md")
        with open(notes, "w") as f:
            f.write("- **Fixed** a <bug> in `code`\n")
        result = self.add("1.4.1", "97.3", "--notes-file", notes, "--public-key", self.public)
        self.assertEqual(result.returncode, 0, result.stderr)
        (item,) = self.items()
        self.assertEqual(item.findtext(S + "version"), "97.3")
        self.assertEqual(item.findtext(S + "shortVersionString"), "1.4.1")
        self.assertEqual(item.findtext(S + "minimumSystemVersion"), "14.0")
        self.assertEqual(item.find("enclosure").get("url"), "https://example.com/v1.4.1/SpeakText.zip")
        self.assertEqual(int(item.find("enclosure").get("length")), os.path.getsize(self.zip))
        self.assertIn("<li><b>Fixed</b> a &lt;bug&gt; in <code>code</code></li>", item.findtext("description"))
        result = self.run_script("check", "--appcast", self.appcast, "--zip", self.zip, "--public-key", self.public)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_newest_first_and_same_version_replaced(self):
        for version, build in (("1.4.1", "97.1"), ("1.4.2", "99.1"), ("1.4.2", "99.2")):
            self.assertEqual(self.add(version, build).returncode, 0)
        self.assertEqual([(i.findtext(S + "shortVersionString"), i.findtext(S + "version")) for i in self.items()],
                         [("1.4.2", "99.2"), ("1.4.1", "97.1")])

    def test_keep_drops_the_oldest(self):
        for n in range(4):
            self.assertEqual(self.add(f"1.0.{n}", str(n), "--keep", "3").returncode, 0)
        self.assertEqual([i.findtext(S + "shortVersionString") for i in self.items()], ["1.0.3", "1.0.2", "1.0.1"])

    def test_adds_to_the_empty_feed_in_the_repository(self):
        root = os.path.dirname(os.path.dirname(os.path.dirname(SCRIPT)))
        with open(os.path.join(root, "appcast.xml")) as f, open(self.appcast, "w") as out:
            feed = f.read()
            out.write(feed)
        self.assertEqual(self.add("9.9.9", "1").returncode, 0)
        # Entries already in the committed feed are kept, below the new one.
        self.assertEqual(len(self.items()), feed.count("<item>") + 1)

    def test_wrong_public_key_is_refused(self):
        other = base64.b64encode(Ed25519PrivateKey.generate().public_key().public_bytes_raw()).decode()
        result = self.add("1.4.1", "97.3", "--public-key", other)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not match", result.stderr)
        self.assertFalse(os.path.exists(self.appcast))

    def test_missing_key_is_refused(self):
        self.assertNotEqual(self.add("1.4.1", "97.3", key="").returncode, 0)

    def test_check_fails_for_another_file_or_key(self):
        self.assertEqual(self.add("1.4.1", "97.3").returncode, 0)
        other = base64.b64encode(Ed25519PrivateKey.generate().public_key().public_bytes_raw()).decode()
        result = self.run_script("check", "--appcast", self.appcast, "--zip", self.zip, "--public-key", other)
        self.assertNotEqual(result.returncode, 0)
        with open(self.zip, "r+b") as f:
            f.write(b"X")  # same length, different bytes
        result = self.run_script("check", "--appcast", self.appcast, "--zip", self.zip, "--public-key", self.public)
        self.assertNotEqual(result.returncode, 0)
        with open(self.zip, "ab") as f:
            f.write(b"more")
        result = self.run_script("check", "--appcast", self.appcast, "--zip", self.zip, "--public-key", self.public)
        self.assertIn("bytes", result.stderr)


if __name__ == "__main__":
    unittest.main()
