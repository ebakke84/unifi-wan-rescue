# unifi-wan-rescue

UniFi WAN Rescue has a Python UI in `uxg_wan_rescue_gui.py` and gateway logic in `uxg-wan-rescue.sh`. Keep input validation consistent across both.

## Working in this repository

- Check `git status` first and read relevant sections of `README.md`. Preserve unrelated edits.
- Keep credentials and real customer data out of commits. Use offline test data by default.
- Update the README when usage changes. Report which checks ran and any limitations.

## Context and safety

- Inspect only task-relevant files and documentation; avoid full repository scans unless necessary.
- Make minimal, targeted changes. Run relevant tests and expand coverage when needed.
- Avoid unnecessary command output and keep responses concise.
- Never deploy or modify live systems or network devices without explicit approval.
- Preserve test-only mode and protection against selecting LAN ports; validate WAN settings before sending changes.

## Verification

Run `python3 -m unittest discover -s tests -v` and `bash -n uxg-wan-rescue.sh`. Use simulated routes and check that cancellation leaves settings unchanged.
