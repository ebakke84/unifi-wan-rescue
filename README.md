# UniFi WAN Rescue

A small Windows/macOS app that changes the public (WAN) IP on a UniFi UXG gateway
when it's offline and can't reach its controller. No factory reset, no terminal.

It connects to the gateway over SSH from the LAN, lists its ports, and runs the
bundled `uxg-wan-rescue.sh` with the new settings. It checks the IP, mask and
gateway before anything is sent, offers a test run, and shows clear OK/FAIL results.

## Use

1. Ask the UniFi admin to enter the new WAN IP in the controller first.
2. Plug the laptop into a LAN port on the gateway.
3. Open the app, enter the gateway password (user `root`) and click **Connect**.
4. Fill in the new IP, subnet mask and gateway from the provider.
5. Click **Test only**, then **Change IP**.

To undo, restart the gateway.

## Build

### Automatic (GitHub Actions)

Push this folder to a GitHub repo. Then either:
- run the **Build apps** workflow by hand (Actions tab → Build apps → Run workflow), and
  download the .exe and the macOS .zip from the run's artifacts, or
- push a tag (`git tag v1.0 && git push --tags`) to attach them to a release.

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

## First launch warnings (unsigned app)

- **Windows**: SmartScreen says "Windows protected your PC". Click *More info* → *Run anyway*.
- **macOS**: right-click the app → *Open* → *Open*. (Or System Settings → Privacy & Security → *Open Anyway*.)

To remove these warnings, sign the app: an Apple Developer ID (with notarization)
for macOS, and a code-signing certificate for Windows.

## Notes

- The SSH host key is accepted on first connection (the gateway is on the local LAN).
- The macOS build from `macos-latest` is for Apple Silicon. Build on an Intel Mac for Intel.
- Static IPv4 only; no PPPoE, DHCP or IPv6.
