# SpeakText update server

SpeakText updates itself with [Sparkle](https://sparkle-project.org). The app
checks this server at launch and every hour, downloads new versions in the
background without asking, and asks only before restarting. If you choose
"Later", the update installs the next time you quit.

The app is built to check `http://taco.local:28411/appcast.xml`: this server,
on port 28411 of the machine named `taco` on the home network. The address is
fixed in the app (`SpeakText/Info.plist`, `SUFeedURL`) and in the server.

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

### 1. Create the signing key and store it in GitHub

On any machine with [uv](https://docs.astral.sh/uv/) and a logged-in
[`gh`](https://cli.github.com/), from the repository:

```bash
uv run --with cryptography update-server/generate_keys.py
```

It writes the private key to `~/sparkle_private_key.txt` (readable only by
you; pass another path as an argument), prints the public key, and asks
before storing them in the repository with `gh`:

| Name | Kind | Value |
|---|---|---|
| `SPARKLE_PRIVATE_KEY` | Secret | The private key (signs each release) |
| `SPARKLE_PUBLIC_KEY` | Variable | The public key (built into the app) |

If you say no, or `gh` isn't set up, it prints the commands to run instead.
Running it again reuses the key in that file rather than making a new one.

**Back up the private key** somewhere safe, such as a password manager, then
delete the file. Without it, installed copies can't be updated automatically
any more, and everyone would have to reinstall by hand once.

### 2. What the key changes

Builds include the updater only when `SPARKLE_PUBLIC_KEY` is set, and each
release is signed with `SPARKLE_PRIVATE_KEY`. The release workflow refuses to
run unless both are set, so no release can ship without its updater.

### 3. Give the server read access to releases

Create a [fine-grained personal access token](https://github.com/settings/personal-access-tokens/new)
with access to **only this repository** and the single permission
**Contents: Read-only**. The server uses it to list releases and download
their assets.

### 4. Run the server on taco

The server runs from the clone at `~/dev/keith/macOS-tts` as a systemd
**user** service (Python 3.9 or newer; nothing else to install). It reads its
settings from `update-server/.env`, which only needs the token from step 3.

```bash
cd ~/dev/keith/macOS-tts/update-server
cp .env.example .env && chmod 600 .env
$EDITOR .env                            # set GITHUB_TOKEN
mkdir -p ~/.config/systemd/user
ln -sf "$PWD/speaktext-updates.service" ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now speaktext-updates.service
loginctl enable-linger "$USER"          # keep it running when you're logged out
curl http://taco.local:28411/healthz    # lists the releases it picked up
journalctl --user -u speaktext-updates -f
```

Releases are kept in `update-server/data/` (git ignores it and `.env`). To
update the server: `git pull`, then `systemctl --user daemon-reload && systemctl --user restart speaktext-updates`
(the service file is a symlink into the clone, so a pull updates it too).
To try it without the service: `python3 speaktext_update_server.py`.

### 5. Make sure Macs can reach it

1. `taco.local` must resolve: Linux announces `<hostname>.local` with Avahi
   (`sudo systemctl enable --now avahi-daemon`). From a Mac,
   `curl http://taco.local:28411/healthz` should answer.
2. If taco has a firewall, open the port, e.g. `sudo ufw allow 28411/tcp`.

The server listens over IPv6 and IPv4, since Macs often reach `.local` names
over IPv6 first. The app allows plain HTTP to `taco.local` only, and every
download is still checked against your signing key, so nobody on the network
can slip in a different app. Away from home the check just fails quietly until
you're back.

**The first check asks once:** macOS 15 and later ask before an app connects
to a device on your network ("SpeakText would like to find and connect to
devices on your local network"). Click **Allow**. If you clicked Don't Allow,
turn SpeakText on under **System Settings → Privacy & Security → Local
Network**.

### 6. Release as usual

The next release (Actions → **Release** → Run workflow) is signed
automatically. Installed apps see it the next time they check, within an hour
or at their next launch. You can force the server to check GitHub now with
`curl -X POST http://taco.local:28411/refresh`.

**The first build with updates has to be installed by hand once.** Versions
built before the variables were set have no updater.

## Configuration

The port (28411) and address (`http://taco.local:28411`) are fixed. Everything
else is optional apart from the token, set in `update-server/.env` (see
`.env.example`) or as environment variables, which override `.env`.

| Variable | Default | |
|---|---|---|
| `GITHUB_TOKEN` | (none) | Read-only token for the repository |
| `GITHUB_REPOSITORY` | `keith/macOS-tts` | `owner/name` to pick up releases from; empty serves only releases added by hand |
| `DATA_DIR` | `data` | Where releases are stored; a relative path is relative to `update-server/` |
| `REFRESH_INTERVAL` | `300` | Seconds between GitHub checks |
| `INCLUDE_PRERELEASES` | `0` | `1` to also serve pre-releases (versions like `1.4.0-rc.1`) |
| `KEEP_RELEASES` | `3` | Releases kept on disk and listed |

To move the server to another machine or port, change `SUFeedURL` and the
`taco.local` exception in `SpeakText/Info.plist` and `PORT`/`PUBLIC_URL` in
`speaktext_update_server.py` (a test checks they match), then install the
next build by hand once.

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
