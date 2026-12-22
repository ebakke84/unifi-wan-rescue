"""Unit tests for the non-GUI parts of uxg_wan_rescue_gui.py.

Run:  python -m unittest discover -s tests -v
Works without a display and without paramiko (tkinter is stubbed if missing).
"""
import os
import subprocess
import sys
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

try:  # a runner without Tk still has to be able to import the module
    import tkinter  # noqa: F401
except ImportError:
    tk = types.ModuleType("tkinter")
    tk.Tk = object
    tk.messagebox = types.ModuleType("tkinter.messagebox")
    tk.ttk = types.ModuleType("tkinter.ttk")
    sys.modules.update({"tkinter": tk, "tkinter.messagebox": tk.messagebox, "tkinter.ttk": tk.ttk})

import uxg_wan_rescue_gui as g  # noqa: E402


class Validate(unittest.TestCase):
    def ok(self, ip, mask, gw, expected):
        self.assertEqual(g.validate(ip, mask, gw), expected)

    def bad(self, ip, mask, gw):
        with self.assertRaises(ValueError):
            g.validate(ip, mask, gw)

    def test_valid(self):
        self.ok("203.0.113.10", "255.255.255.248", "203.0.113.9", ("203.0.113.10", 29, "203.0.113.9"))
        self.ok("203.0.113.10", "29", "203.0.113.9", ("203.0.113.10", 29, "203.0.113.9"))
        self.ok(" 203.0.113.10 ", "/29", "203.0.113.9", ("203.0.113.10", 29, "203.0.113.9"))
        self.ok("10.0.0.2", "31", "10.0.0.3", ("10.0.0.2", 31, "10.0.0.3"))
        self.ok("198.51.100.7", "32", "198.51.100.1", ("198.51.100.7", 32, "198.51.100.1"))

    def test_invalid(self):
        self.bad("300.1.1.1", "29", "1.1.1.1")
        self.bad("203.0.113.10", "255.0.255.0", "203.0.113.9")       # non-contiguous mask
        self.bad("203.0.113.10", "29", "198.51.100.1")               # gateway outside subnet
        self.bad("203.0.113.8", "29", "203.0.113.9")                 # network address
        self.bad("203.0.113.15", "29", "203.0.113.9")                # broadcast address
        self.bad("203.0.113.10", "29", "203.0.113.15")               # gateway = broadcast
        self.bad("203.0.113.10", "29", "203.0.113.8")                # gateway = network
        self.bad("203.0.113.10", "29", "203.0.113.10")               # gateway = own IP
        self.bad("203.0.113.010", "29", "203.0.113.9")               # leading zero
        self.bad("203.0.113.10", "", "203.0.113.9")

    def test_parse_prefix(self):
        self.assertEqual(g.parse_prefix("255.255.255.0"), 24)
        self.assertEqual(g.parse_prefix("/30"), 30)
        for bad in ("33", "7", "abc", "255.255.0.255"):
            with self.assertRaises(ValueError):
                g.parse_prefix(bad)


class WindowsGateway(unittest.TestCase):
    def test_lowest_metric_wins(self):
        route_print = """
IPv4 Route Table
===========================================================================
Active Routes:
Network Destination        Netmask          Gateway       Interface  Metric
          0.0.0.0          0.0.0.0      172.20.10.1     172.20.10.4     50
          0.0.0.0          0.0.0.0      192.168.1.1    192.168.1.50     25
===========================================================================
"""
        fake = mock.Mock(stdout=route_print)
        with mock.patch.object(g.platform, "system", return_value="Windows"), \
             mock.patch.object(g.subprocess, "run", return_value=fake):
            self.assertEqual(g.guess_lan_gateway(), "192.168.1.1")

    def test_fallback(self):
        with mock.patch.object(g.platform, "system", return_value="Windows"), \
             mock.patch.object(g.subprocess, "run", side_effect=OSError):
            self.assertEqual(g.guess_lan_gateway(), "192.168.1.1")


class Ports(unittest.TestCase):
    def test_list_ports_parsing(self):
        out = "eth0|up|192.168.1.1/24||lan\neth1|down|203.0.113.10/29|default|\neth2|up|||\n"
        with mock.patch.object(g, "run_cmd", return_value=(0, out)):
            ports = g.list_ports(object())
        self.assertEqual(ports[0], ("eth0", "up", "192.168.1.1/24", "", "lan"))
        self.assertEqual(ports[1], ("eth1", "down", "203.0.113.10/29", "default", ""))
        self.assertEqual(ports[2], ("eth2", "up", "", "", ""))

    def test_list_ports_command_is_valid_bash(self):
        r = subprocess.run(["bash", "-n", "-c", g.LIST_PORTS_CMD], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_version_fallback(self):
        with mock.patch.object(g, "resource_path", return_value="/nonexistent/version.txt"):
            self.assertEqual(g.app_version(), "dev")


class ConnectHint(unittest.TestCase):
    def test_mac_mentions_local_network(self):
        self.assertIn("Local Network", g.connect_hint("Darwin"))
        self.assertNotIn("Local Network", g.connect_hint("Windows"))


class RemoteCommand(unittest.TestCase):
    """The command that starts the script on the gateway, run in a real bash against a
    fake sudo that behaves like the real one (clears the environment, and with -S reads
    exactly one password line from stdin)."""

    FAKE_SUDO = """#!/bin/bash
pw=0
while [[ "$1" == -* ]]; do case "$1" in -S) pw=1;; -p) shift;; esac; shift; done
[ "$pw" = 1 ] && IFS= read -r _line
exec env -i PATH="$PATH" "$@"
"""

    def run_remote(self, sudo):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "sudo")
            with open(p, "w") as f:
                f.write(self.FAKE_SUDO)
            os.chmod(p, 0o755)
            cmd = g.build_remote_cmd(["-n", "-i", "eth1"], sudo)
            stdin = ("S3cret-pw\n" if sudo == "pass" else "") + 'echo "conn=$SSH_CONNECTION args=$*"\n'
            env = dict(os.environ, PATH=d + os.pathsep + os.environ["PATH"],
                       SSH_CONNECTION="192.168.1.50 50000 192.168.1.1 22")
            r = subprocess.run(["bash", "-c", cmd], input=stdin, capture_output=True, text=True, env=env)
            return cmd, r.stdout + r.stderr

    def test_root(self):
        cmd, out = self.run_remote(None)
        self.assertNotIn("sudo", cmd)
        self.assertIn("conn=192.168.1.50 50000 192.168.1.1 22 args=-n -i eth1", out)

    def test_sudo_without_password(self):
        cmd, out = self.run_remote("nopass")
        self.assertTrue(cmd.startswith("sudo -n "))
        self.assertIn("conn=192.168.1.50 50000 192.168.1.1 22", out)   # survives sudo

    def test_sudo_with_password(self):
        cmd, out = self.run_remote("pass")
        self.assertIn("sudo -k -S", cmd)                               # never uses a cached login
        self.assertIn("conn=192.168.1.50 50000 192.168.1.1 22", out)   # survives sudo
        self.assertNotIn("S3cret-pw", out)                              # password never reaches bash


if __name__ == "__main__":
    unittest.main()
