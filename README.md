# UniFi WAN Rescue

A small Windows/macOS app that changes the fixed public (WAN) IP on a UniFi UXG gateway
when it's offline and can't reach its controller. No factory reset, no terminal.

It connects to the gateway over SSH from the LAN, lists its ports, and runs the
bundled `uxg-wan-rescue.sh` with the new settings. It checks the IP, mask and
gateway before anything is sent, offers a test run, and shows clear OK/FAIL results.

**Download:** the latest version is always under **Releases** (right-hand side of the
repo page): `UniFi-WAN-Rescue.exe` for Windows, `UniFi-WAN-Rescue-macOS.zip` for Mac.

**For support staff:** step-by-step guide in Norwegian:
[docs/BRUKERVEILEDNING.md](docs/BRUKERVEILEDNING.md).

## Use

1. Ask the UniFi admin to enter the new WAN IP in the controller first.
2. Plug the laptop into a LAN port on the gateway.
3. Open the app. The gateway address is filled in for you. Enter the device SSH
   **username** (pre-filled with `root`) and **password**, and click **Connect**.
   The login is set in the UniFi controller under Settings → Control Plane/System →
   Advanced → Device Authentication. A user other than root needs sudo rights
   (with or without a password; the app detects which).
4. Check the internet port. The current one is marked; if it can't be detected, the
   list is left empty and you pick it yourself. LAN ports (where the laptop is
   connected) are marked and can't be chosen. Then fill in the new IP, subnet mask
   and gateway from the provider.
5. Click **Test only**, then **Change IP**.

To undo, restart the gateway.

The version is shown in the app's title bar (for example *UniFi WAN Rescue v1.5*).

## Updating to a new version

The app does not update itself. Download the new version from the latest release and
replace the old one. Your settings are not stored, so nothing is lost.

### Windows

1. Download `UniFi-WAN-Rescue.exe` from the latest release.
2. Close the app if it is open, and replace the old `.exe` with the new one.
3. The first time you open it, SmartScreen warns again: *More info* → *Run anyway*.

### macOS

1. Download `UniFi-WAN-Rescue-macOS.zip` from the latest release.
2. Close the app if it is open (Cmd+Q).
3. Paste this into Terminal. It installs the newest download in Applications,
   replaces the old version and unblocks it:

```bash
cd ~/Downloads
Z=$(ls -t | grep -E '^UniFi-WAN-Rescue-macOS.*\.zip$' | head -1)
if [ -n "$Z" ]; then
  rm -rf "UniFi WAN Rescue.app"
  unzip -oq "$Z"
  APP="UniFi WAN Rescue.app"
else
  APP=$(ls -t | grep -E '^UniFi WAN Rescue.*\.app$' | head -1)
fi
if [ -n "$APP" ] && [ -d "$APP" ]; then
  rm -rf "/Applications/UniFi WAN Rescue.app"
  mv "$APP" "/Applications/UniFi WAN Rescue.app"
  xattr -dr com.apple.quarantine "/Applications/UniFi WAN Rescue.app"
  open "/Applications/UniFi WAN Rescue.app"
else
  echo "Found no UniFi WAN Rescue download in Downloads. Nothing was changed."
fi
```

It always uses the newest zip in Downloads (also if the browser named it
`UniFi-WAN-Rescue-macOS (1).zip`), so an older copy left there is never installed by
mistake. If Safari already unzipped the download, it uses the newest app instead.
If no download is found, the installed app is left alone.

The same commands work for a first-time install.

## First launch warnings (unsigned app)

- **Windows**: SmartScreen says "Windows protected your PC". Click *More info* → *Run anyway*.
- **macOS**: the app is not notarized, so macOS blocks it ("can't be opened", "damaged",
  or "Apple could not verify…"). On macOS 15 and later, right-click → *Open* no longer
  helps. Use the Terminal commands above (the `xattr` line removes the "downloaded from
  the internet" flag), or System Settings → Privacy & Security → *Open Anyway*.
  This is needed once for every new download.

**macOS: allow the local network.** macOS 15 and later may ask whether the app can find
devices on your local network. Choose *Allow*. Otherwise the connection fails, often with
"No route to host". To change it later: System Settings → Privacy & Security → *Local
Network* → turn on *UniFi WAN Rescue*, then quit and reopen the app.

If it still won't start on a Mac, check the architecture: the release build is for Apple
Silicon (M1 or newer). On an Intel Mac (Apple menu → About This Mac shows *Intel*), build
it yourself (see *Build*).

To remove these warnings, sign the app: an Apple Developer ID (with notarization)
for macOS, and a code-signing certificate for Windows.

## Build

### Automatic (GitHub Actions)

The tests (see *Tests*) run on every push to `main` and on pull requests. The apps are
built only for a release tag or a manual run, and only if the tests pass.

Push this folder to a GitHub repo. Then either:
- run the **Build apps** workflow by hand (Actions tab → Build apps → Run workflow), and
  download the .exe and the macOS .zip from the run's artifacts, or
- publish a release with a new tag such as `v1.6` (or `git tag v1.6 && git push --tags`).
  The workflow builds both apps and attaches them to that release.

### By hand

On each platform (Python 3.9+ from python.org, which includes Tk):

```
pip install -r requirements.txt pyinstaller
# Windows
pyinstaller --onefile --windowed --name "UniFi WAN Rescue" --add-data "uxg-wan-rescue.sh;." uxg_wan_rescue_gui.py
# macOS
pyinstaller --windowed --name "UniFi WAN Rescue" --add-data "uxg-wan-rescue.sh:." uxg_wan_rescue_gui.py
```

To run from source: `pip install paramiko` then `python uxg_wan_rescue_gui.py`.

## Tests

```
bash tests/test_script.sh                    # the script against a simulated UXG
sudo bash tests/test_routes.sh               # the script against real Linux routing
python -m unittest discover -s tests -v      # the app's checks (no display needed)
```

The script test fakes `ip`, `iptables`, `pgrep` and friends, so it needs no root and
changes nothing. It covers dual WAN, NAT rules (exact IP match, order kept, comments
never executed), policy rules, `linkdown` routes, an empty `resolv.conf` behind a
symlink, policy rules sharing a priority, and that LAN, DHCP and PPPoE ports and the
SSH port (also under sudo) are refused. The routing
test runs the script in a private Linux network namespace with two WAN ports (the
machine's own network is not touched). It covers backup WAN, load balancing, extra public
IPs and a broken SSH connection. The app tests also run the sudo command in a
real shell against a fake sudo, to check that the password never reaches the script.

## Notes

- The SSH host key is accepted on first connection (the gateway is on the local LAN).
- The macOS build from `macos-latest` is for Apple Silicon. Build on an Intel Mac for Intel.
- Only for a WAN that already has a fixed IPv4 address (also /32). A WAN on DHCP or
  PPPoE is refused: the gateway manages those itself, and changing the connection type
  must be done in the UniFi controller. IPv6 is not changed.
- An existing VLAN-tagged WAN (e.g. `eth2.102`) can be changed, but the tool can't
  create a VLAN or change its ID.
- The port the laptop is connected through, and ports in a LAN bridge, are refused,
  so the tool can't cut its own connection. This also works when the script is run by
  hand with `sudo`. Other people's SSH sessions are ignored.
- Two WANs: the priority (metric) of each WAN is kept, and in a load-balanced route only
  the changed WAN's part is replaced.
- Several public IPs on the port: only the first one is replaced. The others, and port
  forwards to them, are kept, and the app says so.
- The script runs only after the gateway has received all of it, and it finishes the
  change even if the SSH connection is lost halfway.
- With sudo and a password, the app runs `sudo -k -S`: sudo always reads the password
  line itself, so it can never be passed on to the script.
- NAT rules are changed with `xargs`, which never runs code from rule text. A rule
  comment containing an escaped quote (`\"`) can't be parsed that way; that one rule is
  then left unchanged and a warning is shown.
- The change is temporary until the controller provisions the gateway with the same
  settings. A reboot before that brings back the old settings.
