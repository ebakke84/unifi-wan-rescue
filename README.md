# UniFi WAN Rescue

A small Windows/macOS app that changes the public (WAN) IP on a UniFi UXG gateway
when it's offline and can't reach its controller. No factory reset, no terminal.

It connects to the gateway over SSH from the LAN, lists its ports, and runs the
bundled `uxg-wan-rescue.sh` with the new settings. It checks the IP, mask and
gateway before anything is sent, offers a test run, and shows clear OK/FAIL results.

**Download:** the latest version is always under **Releases** (right-hand side of the
repo page): `UniFi-WAN-Rescue.exe` for Windows, `UniFi-WAN-Rescue-macOS.zip` for Mac.

## Use

1. Ask the UniFi admin to enter the new WAN IP in the controller first.
2. Plug the laptop into a LAN port on the gateway.
3. Open the app. The gateway address is filled in for you. Enter the device SSH
   **username** (pre-filled with `root`) and **password**, and click **Connect**.
   The login is set in the UniFi controller under Settings → Control Plane/System →
   Advanced → Device Authentication.
4. Check the internet port (the current one is marked), then fill in the new IP,
   subnet mask and gateway from the provider.
5. Click **Test only**, then **Change IP**.

To undo, restart the gateway.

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
rm -rf "/Applications/UniFi WAN Rescue.app"
mv "$APP" "/Applications/UniFi WAN Rescue.app"
xattr -dr com.apple.quarantine "/Applications/UniFi WAN Rescue.app"
open "/Applications/UniFi WAN Rescue.app"
```

It always uses the newest zip in Downloads (also if the browser named it
`UniFi-WAN-Rescue-macOS (1).zip`), so an older copy left there is never installed by
mistake. If Safari already unzipped the download, it uses the newest app instead.

The same commands work for a first-time install.

## First launch warnings (unsigned app)

- **Windows**: SmartScreen says "Windows protected your PC". Click *More info* → *Run anyway*.
- **macOS**: the app is not notarized, so macOS blocks it ("can't be opened", "damaged",
  or "Apple could not verify…"). On macOS 15 and later, right-click → *Open* no longer
  helps. Use the Terminal commands above (the `xattr` line removes the "downloaded from
  the internet" flag), or System Settings → Privacy & Security → *Open Anyway*.
  This is needed once for every new download.

If it still won't start on a Mac, check the architecture: the release build is for Apple
Silicon (M1 or newer). On an Intel Mac (Apple menu → About This Mac shows *Intel*), build
it yourself (see *Build*).

To remove these warnings, sign the app: an Apple Developer ID (with notarization)
for macOS, and a code-signing certificate for Windows.

## Build

### Automatic (GitHub Actions)

Push this folder to a GitHub repo. Then either:
- run the **Build apps** workflow by hand (Actions tab → Build apps → Run workflow), and
  download the .exe and the macOS .zip from the run's artifacts, or
- publish a release with a new tag such as `v1.3` (or `git tag v1.3 && git push --tags`).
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

## Notes

- The SSH host key is accepted on first connection (the gateway is on the local LAN).
- The macOS build from `macos-latest` is for Apple Silicon. Build on an Intel Mac for Intel.
- Sets a static IPv4 address, also /32. If the WAN used DHCP or PPPoE before, the old
  DHCP client or PPPoE session on that port is stopped. IPv6 is not changed.
- The change is temporary until the controller provisions the gateway with the same
  settings. A reboot before that brings back the old settings.
