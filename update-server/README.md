# SpeakText update server

SpeakText updates itself with [Sparkle](https://sparkle-project.org). The app
checks this server at launch and every hour, downloads new versions in the
background without asking, and asks only before restarting. If you choose
"Later", the update installs the next time you quit.

This server is one Python file with no dependencies. When the app asks for
`/appcast.xml`, the server checks GitHub for new releases (at most every
`REFRESH_INTERVAL` seconds). It downloads any new release's `SpeakText.dmg`,
checks it against the release's `SpeakText-update.json`, and lists it for the
app.

```
release workflow ──▶ GitHub release (SpeakText.dmg + SpeakText-update.json, signed)
                          ▲ checked when the app asks, at most every 5 minutes
app ── /appcast.xml ──▶ this server ── /downloads/<version>/SpeakText.dmg ──▶ app
```

Each release's dmg is signed with an Ed25519 key in the release workflow. The
app has the matching public key built in, and Sparkle refuses any update not
signed with it. A compromised or impersonated server therefore can't push code
to the app; it can only hold updates back.

## One-time setup

### 1. Create the signing key

From the repository, on any machine with [uv](https://docs.astral.sh/uv/):

```bash
uv run --with cryptography update-server/generate_keys.py
```

This writes `sparkle_private_key.txt`, prints the public key, and prints the
commands for step 2. **Back up the private key** somewhere safe, such as a
password manager. Without it, installed copies can't be updated automatically
any more, and everyone would have to reinstall by hand once.

### 2. Configure the repository

Under **Settings → Secrets and variables → Actions**, or with `gh`:

| Name | Kind | Value |
|---|---|---|
| `SPARKLE_PRIVATE_KEY` | Secret | Contents of `sparkle_private_key.txt` |
| `SPARKLE_PUBLIC_KEY` | Variable | The public key printed in step 1 |
| `SPARKLE_FEED_URL` | Variable | Your server's appcast URL, e.g. `https://updates.example.com/appcast.xml` |

```bash
gh secret set SPARKLE_PRIVATE_KEY < sparkle_private_key.txt
gh variable set SPARKLE_PUBLIC_KEY --body '<public key>'
gh variable set SPARKLE_FEED_URL --body 'https://updates.example.com/appcast.xml'
```

Then delete `sparkle_private_key.txt` from disk once it's backed up. Builds
include the updater only when both variables are set. Releases are signed only
when the secret is set; otherwise the release workflow warns and publishes
without update support.

### 3. Give the server read access to releases

Create a [fine-grained personal access token](https://github.com/settings/personal-access-tokens/new)
with access to **only this repository** and the single permission
**Contents: Read-only**. The server uses it to list releases and download
their assets.

### 4. Run the server

On the server machine (Linux with systemd and Python 3.9 or newer; nothing
else to install), from a copy of this folder:

```bash
sudo install -D -m 644 speaktext_update_server.py /opt/speaktext-updates/speaktext_update_server.py
sudo install -m 644 speaktext-updates.service /etc/systemd/system/
sudo install -m 600 speaktext-updates.env.example /etc/speaktext-updates.env
sudo nano /etc/speaktext-updates.env    # set PUBLIC_URL and GITHUB_TOKEN
sudo systemctl daemon-reload
sudo systemctl enable --now speaktext-updates
curl http://127.0.0.1:8080/healthz      # lists the releases it picked up
journalctl -u speaktext-updates -f      # its log
```

The service runs as a throwaway system user that can write only to
`/var/lib/speaktext-updates`, where it keeps the releases. To update the
server later, copy the new `speaktext_update_server.py` over the old one and
run `sudo systemctl restart speaktext-updates`.

`PUBLIC_URL` is the address the app uses. It must match `SPARKLE_FEED_URL`
without the `/appcast.xml` part, because the download links in the appcast are
built from it.

To try it without installing anything, run it in a terminal:

```bash
PUBLIC_URL=https://updates.example.com GITHUB_REPOSITORY=keith/macOS-tts \
GITHUB_TOKEN=github_pat_... DATA_DIR=./data python3 speaktext_update_server.py
```

### 5. Serve it over HTTPS

Put the server behind a reverse proxy with TLS. For example, with
[Caddy](https://caddyserver.com/), which gets the certificate itself:

```
updates.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

#### Or: plain HTTP on your home network, e.g. `taco.local`

A server that's only reachable on your own network (or a VPN) can skip HTTPS
and be addressed by its `.local` name. Here, for a server named `taco`:

1. In `/etc/speaktext-updates.env`, set
   `PUBLIC_URL=http://taco.local:8080` and `HOST=::`, then
   `sudo systemctl restart speaktext-updates`.
2. Make sure the name resolves. Linux machines announce `<hostname>.local`
   with Avahi; desktop installs usually have it, servers often don't:
   `sudo apt install avahi-daemon` (Debian/Ubuntu) or
   `sudo dnf install avahi && sudo systemctl enable --now avahi-daemon` (Fedora).
   From a Mac, `curl http://taco.local:8080/healthz` should answer.
3. Open the port if the server has a firewall, e.g. `sudo ufw allow 8080/tcp`.
4. Set the repository variable `SPARKLE_FEED_URL` to
   `http://taco.local:8080/appcast.xml`.

The build allows plain HTTP to that one host, and every download is still
checked against your signing key, so nobody on the network can slip in a
different app. Away from home the check just fails quietly until you're back.

**The first check asks once:** macOS 15 and later ask before an app connects
to a device on your network ("SpeakText would like to find and connect to
devices on your local network"). Click **Allow**. If you clicked Don't Allow,
turn SpeakText on under **System Settings → Privacy & Security → Local
Network**.

### 6. Release as usual

The next release (Actions → **Release** → Run workflow) is signed
automatically. Installed apps see it the next time they check, within an hour
or at their next launch. You can force the server to check GitHub now with
`curl -X POST https://updates.example.com/refresh`.

**The first build with updates has to be installed by hand once.** Versions
built before the variables were set have no updater.

## Configuration

| Variable | Default | |
|---|---|---|
| `PUBLIC_URL` | (required) | Base URL the app reaches the server at |
| `DATA_DIR` | `./data` | Where releases are stored |
| `GITHUB_REPOSITORY` | (none) | `owner/name` to pick up releases from; empty serves only releases added by hand |
| `GITHUB_TOKEN` | (none) | Read-only token for that repository |
| `REFRESH_INTERVAL` | `300` | Seconds between GitHub checks |
| `INCLUDE_PRERELEASES` | `0` | `1` to also serve pre-releases (versions like `1.4.0-rc.1`) |
| `KEEP_RELEASES` | `3` | Releases kept on disk and listed |
| `HOST`, `PORT` | `0.0.0.0`, `8080` | Where to listen. `::` listens over IPv6 and IPv4 |

## Endpoints

- `GET /appcast.xml`: the feed the app checks. Asking for it triggers the GitHub check.
- `GET /downloads/<version>/SpeakText.dmg`: the update itself.
- `GET /healthz`: stored releases and the last GitHub error, if any.
- `POST /refresh`: check GitHub now.

## Adding a release by hand

Copy a release's `SpeakText.dmg` and `SpeakText-update.json` into
`$DATA_DIR/releases/<version>/`. The server lists it on the next request.

## Tests

```bash
python3 -m unittest discover -s update-server -v
```

CI also runs an end-to-end test on macOS (`.github/scripts/update_e2e_test.sh`).
An installed build points at a local copy of this server, and the test checks
that Sparkle downloads, verifies, installs and relaunches a newer version.
