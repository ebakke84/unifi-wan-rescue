# unifi-wan-rescue

UniFi WAN Rescue has a Python UI in `uxg_wan_rescue_gui.py` and gateway logic in `uxg-wan-rescue.sh`. Keep input validation consistent across both.

## Working in this repository

- Read `README.md` and check `git status` first. Preserve unrelated edits.
- Keep credentials and real customer data out of commits. Use offline test data by default.
- Update the README when usage changes. Report which checks ran and any limitations.

## Verification

Run `python3 -m unittest discover -s tests -v` and `bash -n uxg-wan-rescue.sh`. Use simulated routes and check that cancellation leaves settings unchanged.
