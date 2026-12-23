#!/usr/bin/env python3
"""SpeakText update server: serves the Sparkle appcast and the dmgs it points to.

When the app asks for /appcast.xml, the server checks GitHub for new releases
(at most once every REFRESH_INTERVAL seconds), downloads any new release's
SpeakText.dmg and SpeakText-update.json, verifies the dmg against the manifest,
and answers with an appcast listing the newest releases. A release can also be
added by hand: put SpeakText.dmg and SpeakText-update.json in
$DATA_DIR/releases/<version>/.

The release workflow signs each dmg with the Ed25519 key whose public half is
built into the app, so the app (Sparkle) rejects anything this server, or
anyone between it and the app, didn't get from a real release.

Python 3.9+, standard library only. Configuration comes from the .env file at
the repository root (see .env.example), and environment variables, which win:

    PUBLIC_URL           Base URL the app uses to reach this server, e.g.
                         http://taco.local:8080 (required; no trailing /).
    DATA_DIR             Where releases are stored (default update-server/data;
                         a relative path is relative to the repository root).
    GITHUB_REPOSITORY    owner/name to pick up releases from (empty: only
                         releases added by hand are served).
    GITHUB_TOKEN         Token that can read that repository's releases
                         (fine-grained, read-only "Contents" permission).
    REFRESH_INTERVAL     Seconds between GitHub checks (default 300).
    INCLUDE_PRERELEASES  1 to also serve pre-releases (default 0).
    KEEP_RELEASES        How many releases to keep and list (default 3).
    HOST, PORT           Where to listen (default 0.0.0.0:8080). "::" listens on
                         IPv6 and IPv4 at once, best for names like taco.local
                         that Macs often reach over IPv6 first.
    GITHUB_API_URL       GitHub API base (default https://api.github.com).

Endpoints: GET /appcast.xml, GET /downloads/<version>/<file>, GET /healthz,
POST /refresh (check GitHub now).
"""
import email.utils
import hashlib
import html
import json
import logging
import os
import re
import shutil
import socket
import stat
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

log = logging.getLogger("speaktext-updates")

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENV_FILE = os.path.join(REPO_ROOT, ".env")
MANIFEST = "SpeakText-update.json"
DMG = "SpeakText.dmg"
_VERSION_RE = re.compile(r"^[0-9A-Za-z][0-9A-Za-z.+-]{0,63}$")


_ENV_KEY_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def read_env_file(path):
    """KEY=value lines from a .env file ({} if there is none).

    Blank lines and # comments are skipped, an "export " prefix is allowed, and
    a value may be wrapped in single or double quotes (kept verbatim inside).
    """
    try:
        f = open(path, encoding="utf-8")
    except FileNotFoundError:
        return {}
    values = {}
    with f:
        if os.fstat(f.fileno()).st_mode & (stat.S_IRWXG | stat.S_IRWXO):
            log.warning("%s can be read by other users and may hold GITHUB_TOKEN: run chmod 600 on it", path)
        for number, raw in enumerate(f, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("export "):
                line = line[len("export "):].lstrip()
            key, sep, value = line.partition("=")
            key = key.strip()
            if not sep or not _ENV_KEY_RE.match(key):
                log.warning("%s:%d: ignored (expected KEY=value)", path, number)
                continue
            value = value.strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            else:
                value = re.split(r"\s+#", value, maxsplit=1)[0]
            values[key] = value
    return values


def load_settings(env_file=ENV_FILE, environ=os.environ):
    """The .env file's settings, overridden by real environment variables."""
    settings = read_env_file(env_file)
    if settings:
        log.info("Read settings from %s", env_file)
    settings.update(environ)
    return settings


class Config:
    def __init__(self, env=os.environ):
        self.public_url = env.get("PUBLIC_URL", "").rstrip("/")
        self.data_dir = os.path.abspath(os.path.join(REPO_ROOT, env.get("DATA_DIR") or os.path.join("update-server", "data")))
        self.repo = env.get("GITHUB_REPOSITORY", "").strip()
        self.token = env.get("GITHUB_TOKEN", "").strip()
        self.refresh_interval = float(env.get("REFRESH_INTERVAL", "300"))
        self.include_prereleases = env.get("INCLUDE_PRERELEASES", "0").lower() in ("1", "true", "yes")
        self.keep = max(1, int(env.get("KEEP_RELEASES", "3")))
        self.host = env.get("HOST", "0.0.0.0")
        self.port = int(env.get("PORT", "8080"))
        self.api = env.get("GITHUB_API_URL", "https://api.github.com").rstrip("/")
        if not self.public_url:
            raise SystemExit(f"PUBLIC_URL is required: set it in {ENV_FILE} (see .env.example), "
                             "e.g. PUBLIC_URL=http://taco.local:8080")

    @property
    def releases_dir(self):
        return os.path.join(self.data_dir, "releases")


# ---- Stored releases ------------------------------------------------------------


def _build_key(build):
    """Sort key for build numbers: numerically when they are numbers."""
    parts = re.split(r"[.-]", str(build))
    return [(0, int(p), "") if p.isdigit() else (1, 0, p) for p in parts]


def load_releases(cfg):
    """Valid stored releases, newest build first."""
    releases = []
    if not os.path.isdir(cfg.releases_dir):
        return releases
    for name in os.listdir(cfg.releases_dir):
        folder = os.path.join(cfg.releases_dir, name)
        try:
            with open(os.path.join(folder, MANIFEST), encoding="utf-8") as f:
                m = json.load(f)
            dmg = os.path.join(folder, m.get("file", DMG))
            if not (os.path.isfile(dmg) and os.path.getsize(dmg) == int(m["length"])):
                log.warning("Skipping %s: dmg missing or the wrong size", name)
                continue
            for field in ("version", "build", "edSignature"):
                if not m.get(field):
                    raise ValueError(f"manifest has no {field}")
            m["_folder"] = name
            m["_mtime"] = os.path.getmtime(dmg)
            releases.append(m)
        except FileNotFoundError:
            continue
        except Exception as e:
            log.warning("Skipping %s: %s", name, e)
    releases.sort(key=lambda m: _build_key(m["build"]), reverse=True)
    return releases


def prune(cfg):
    """Delete all but the newest KEEP_RELEASES releases."""
    for m in load_releases(cfg)[cfg.keep:]:
        log.info("Removing old release %s (build %s)", m["version"], m["build"])
        shutil.rmtree(os.path.join(cfg.releases_dir, m["_folder"]), ignore_errors=True)


# ---- GitHub ------------------------------------------------------------------------


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def _github(cfg, url, accept="application/vnd.github+json", timeout=60):
    """GET from the GitHub API. Asset downloads redirect to storage that must not
    receive the GitHub token, so redirects are followed without it."""
    headers = {"Accept": accept, "User-Agent": "speaktext-update-server", "X-GitHub-Api-Version": "2022-11-28"}
    if cfg.token:
        headers["Authorization"] = f"Bearer {cfg.token}"
    opener = urllib.request.build_opener(_NoRedirect)
    try:
        return opener.open(urllib.request.Request(url, headers=headers), timeout=timeout)
    except urllib.error.HTTPError as e:
        if e.code in (301, 302, 303, 307, 308) and e.headers.get("Location"):
            location = urllib.parse.urljoin(url, e.headers["Location"])
            return urllib.request.urlopen(
                urllib.request.Request(location, headers={"User-Agent": "speaktext-update-server"}),
                timeout=timeout,
            )
        raise


def _download(cfg, asset_url, dest):
    with _github(cfg, asset_url, accept="application/octet-stream", timeout=600) as r, open(dest, "wb") as f:
        shutil.copyfileobj(r, f, 1 << 20)


def sync_github(cfg):
    """Download releases from GitHub that aren't stored yet. Returns how many were added."""
    if not cfg.repo:
        return 0
    with _github(cfg, f"{cfg.api}/repos/{cfg.repo}/releases?per_page=30") as r:
        releases = json.load(r)
    have = {m["version"] for m in load_releases(cfg)}
    candidates = []
    for rel in releases:
        if rel.get("draft") or (rel.get("prerelease") and not cfg.include_prereleases):
            continue
        assets = {a["name"]: a for a in rel.get("assets", [])}
        if MANIFEST in assets and DMG in assets:
            candidates.append((rel, assets))
    added = 0
    # Only the newest few matter; GitHub lists newest first.
    for rel, assets in candidates[: cfg.keep]:
        os.makedirs(cfg.releases_dir, exist_ok=True)
        staging = tempfile.mkdtemp(prefix=".incoming-", dir=cfg.releases_dir)
        try:
            manifest_path = os.path.join(staging, MANIFEST)
            _download(cfg, assets[MANIFEST]["url"], manifest_path)
            with open(manifest_path, encoding="utf-8") as f:
                m = json.load(f)
            version = str(m.get("version", ""))
            if not _VERSION_RE.match(version):
                raise ValueError(f"bad version {version!r} in {rel.get('tag_name')}")
            if version in have:
                continue
            if m.get("file", DMG) != DMG:
                raise ValueError(f"manifest names {m.get('file')!r}, expected {DMG}")
            log.info("Downloading %s (%s)", version, rel.get("tag_name"))
            dmg_path = os.path.join(staging, DMG)
            _download(cfg, assets[DMG]["url"], dmg_path)
            digest, size = hashlib.sha256(), 0
            with open(dmg_path, "rb") as f:
                for block in iter(lambda: f.read(1 << 20), b""):
                    digest.update(block)
                    size += len(block)
            if size != int(m["length"]) or digest.hexdigest() != m["sha256"]:
                raise ValueError(f"{rel.get('tag_name')}: dmg doesn't match its manifest (size or SHA-256)")
            final = os.path.join(cfg.releases_dir, version)
            if os.path.exists(final):
                shutil.rmtree(final)
            os.rename(staging, final)
            staging = None
            have.add(version)
            added += 1
            log.info("Added %s (build %s)", version, m["build"])
        finally:
            if staging:
                shutil.rmtree(staging, ignore_errors=True)
    if added:
        prune(cfg)
    return added


# ---- Appcast -------------------------------------------------------------------------


def _notes_html(markdown):
    """Just enough Markdown for release notes: headings, bullets, bold, code, links."""
    out, in_list = [], False
    for line in markdown.splitlines():
        text = html.escape(line.strip())
        text = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", text)
        text = re.sub(r"`(.+?)`", r"<code>\1</code>", text)
        text = re.sub(r"\[(.+?)\]\((https?://[^)\s]+)\)", r'<a href="\2">\1</a>', text)
        is_item = line.lstrip().startswith(("- ", "* "))
        if in_list and not is_item:
            out.append("</ul>")
            in_list = False
        if is_item:
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append(f"<li>{text[2:]}</li>")
        elif line.startswith("#"):
            out.append(f"<h3>{text.lstrip('#').strip()}</h3>")
        elif text:
            out.append(f"<p>{text}</p>")
    if in_list:
        out.append("</ul>")
    return "\n".join(out)


def appcast(cfg):
    items = []
    for m in load_releases(cfg)[: cfg.keep]:
        url = f"{cfg.public_url}/downloads/{urllib.parse.quote(m['_folder'])}/{urllib.parse.quote(m.get('file', DMG))}"
        try:
            published = datetime.strptime(m.get("published", ""), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        except ValueError:
            published = datetime.fromtimestamp(m["_mtime"], timezone.utc)
        q = lambda v: html.escape(str(v), quote=True)  # noqa: E731
        notes = _notes_html(m.get("notes", ""))
        items.append(f"""    <item>
      <title>SpeakText {q(m['version'])}</title>
      <pubDate>{email.utils.format_datetime(published)}</pubDate>
      <sparkle:version>{q(m['build'])}</sparkle:version>
      <sparkle:shortVersionString>{q(m['version'])}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{q(m.get('minimumSystemVersion', '14.0'))}</sparkle:minimumSystemVersion>
      <description><![CDATA[{notes.replace(']]>', ']]&gt;')}]]></description>
      <enclosure url="{q(url)}" length="{int(m['length'])}" type="application/octet-stream" sparkle:edSignature="{q(m['edSignature'])}"/>
    </item>""")
    body = "\n".join(items)
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>SpeakText</title>
    <link>{html.escape(cfg.public_url)}/appcast.xml</link>
    <description>SpeakText updates</description>
{body}
  </channel>
</rss>
"""


# ---- HTTP ----------------------------------------------------------------------------


class DualStackServer(ThreadingHTTPServer):
    """IPv6 socket that also accepts IPv4 (for HOST=:: or any IPv6 address)."""
    address_family = socket.AF_INET6

    def server_bind(self):
        try:
            self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        except (AttributeError, OSError):
            pass
        super().server_bind()


def ipv6_available():
    try:
        socket.socket(socket.AF_INET6, socket.SOCK_STREAM).close()
        return True
    except OSError:
        return False


def make_http_server(host, port, handler):
    if ":" in host:
        if ipv6_available():
            return DualStackServer((host, port), handler)
        if host == "::":
            log.warning("IPv6 is not available on this machine; listening on IPv4 only")
            host = "0.0.0.0"
    return ThreadingHTTPServer((host, port), handler)


class Server:
    def __init__(self, cfg):
        self.cfg = cfg
        self.lock = threading.Lock()
        self.last_sync = 0.0
        self.last_error = None

    def refresh(self, force=False):
        """Check GitHub if the last check is older than REFRESH_INTERVAL. Never raises:
        on failure the releases already stored keep being served."""
        with self.lock:
            if not force and time.time() - self.last_sync < self.cfg.refresh_interval:
                return
            try:
                added = sync_github(self.cfg)
                self.last_error = None
                if added:
                    log.info("Picked up %d new release(s)", added)
            except Exception as e:
                self.last_error = f"{type(e).__name__}: {e}"
                log.error("GitHub check failed: %s", self.last_error)
            self.last_sync = time.time()

    def handler(self):
        server = self

        class Handler(BaseHTTPRequestHandler):
            server_version = "SpeakTextUpdates/1"

            def log_message(self, fmt, *args):
                log.info("%s %s", self.address_string(), fmt % args)

            def _send(self, code, body, ctype, extra=None):
                data = body.encode("utf-8") if isinstance(body, str) else body
                self.send_response(code)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(data)))
                for k, v in (extra or {}).items():
                    self.send_header(k, v)
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(data)

            def do_HEAD(self):
                self.do_GET()

            def do_GET(self):
                path = urllib.parse.urlparse(self.path).path
                if path == "/appcast.xml":
                    server.refresh()
                    self._send(200, appcast(server.cfg), "application/rss+xml; charset=utf-8",
                               {"Cache-Control": "no-cache"})
                elif path.startswith("/downloads/"):
                    self._file(path[len("/downloads/"):])
                elif path == "/healthz":
                    info = {
                        "releases": [{"version": m["version"], "build": m["build"]} for m in load_releases(server.cfg)],
                        "github": server.cfg.repo or None,
                        "last_check": server.last_sync or None,
                        "last_error": server.last_error,
                    }
                    self._send(200, json.dumps(info, indent=2) + "\n", "application/json")
                else:
                    self._send(404, "not found\n", "text/plain")

            def do_POST(self):
                if urllib.parse.urlparse(self.path).path == "/refresh":
                    server.refresh(force=True)
                    self._send(200 if not server.last_error else 502,
                               json.dumps({"error": server.last_error}) + "\n", "application/json")
                else:
                    self._send(404, "not found\n", "text/plain")

            def _file(self, rel):
                parts = [urllib.parse.unquote(p) for p in rel.split("/")]
                if len(parts) != 2 or not _VERSION_RE.match(parts[0]) or parts[1] not in (DMG, MANIFEST):
                    return self._send(404, "not found\n", "text/plain")
                path = os.path.join(server.cfg.releases_dir, parts[0], parts[1])
                if not os.path.isfile(path):
                    return self._send(404, "not found\n", "text/plain")
                size = os.path.getsize(path)
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream" if parts[1] == DMG else "application/json")
                self.send_header("Content-Length", str(size))
                self.end_headers()
                if self.command == "HEAD":
                    return
                with open(path, "rb") as f:
                    shutil.copyfileobj(f, self.wfile, 1 << 20)

        return Handler

    def serve(self):
        httpd = make_http_server(self.cfg.host, self.cfg.port, self.handler())
        host, port = httpd.server_address[:2]
        where = f"[{host}]:{port}" if ":" in host else f"{host}:{port}"
        log.info("Serving %s on %s (releases in %s; GitHub: %s)", self.cfg.public_url, where,
                 self.cfg.releases_dir, self.cfg.repo or "off")
        threading.Thread(target=self.refresh, kwargs={"force": True}, daemon=True).start()
        httpd.serve_forever()


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    cfg = Config(load_settings())
    os.makedirs(cfg.releases_dir, exist_ok=True)
    Server(cfg).serve()


if __name__ == "__main__":
    main()
