#!/usr/bin/env python3
"""
UniFi WAN Rescue - GUI for uxg-wan-rescue.sh (Windows and macOS).

Connects to a UniFi UXG gateway over SSH from the LAN side, lists its ports,
and runs uxg-wan-rescue.sh with the new WAN IP, without the user needing a
terminal. The script is bundled with the app and streamed to the gateway
over SSH, so nothing has to be copied by hand.

Dependencies: Python 3.9+ with Tk, and paramiko.
"""
import ipaddress
import os
import platform
import queue
import re
import shlex
import subprocess
import sys
import threading
import tkinter as tk
from tkinter import messagebox, ttk

try:
    import paramiko
except ImportError:  # shown nicely in the GUI at start-up
    paramiko = None

APP_TITLE = "UniFi WAN Rescue"
SCRIPT_NAME = "uxg-wan-rescue.sh"
VERSION_FILE = "version.txt"  # written by the build (release tag)

# Lists ports on the gateway as: name|state|ips|default-mark|lan-mark
LIST_PORTS_CMD = r"""
export PATH="${PATH:-/usr/bin:/bin}:/usr/local/sbin:/usr/sbin:/sbin"
best_default() { awk '/^default/{m=0; d=""; for(i=1;i<NF;i++){if($i=="dev"&&d=="")d=$(i+1); if($i=="metric")m=$(i+1)} if(d!="")print m, d}' | sort -n | awk 'NR==1{print $2}'; }
DEF=$(ip -4 -o route show default 2>/dev/null | best_default)
[ -n "$DEF" ] || DEF=$(ip -4 -o route show table all 2>/dev/null | best_default)
# The LAN side: ports in a bridge/switch, and the port this SSH session arrives on
CDEV=""; SDEV=""
set -- ${SSH_CONNECTION:-}
if [ -n "${1:-}" ]; then
  CDEV=$(ip -4 route get "$1" 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}')
  SDEV=$(ip -4 -o addr show 2>/dev/null | awk -v a="$3" '{split($4,x,"/"); if(x[1]==a){print $2; exit}}')
fi
for ifc in $(ip -o link show | awk -F': ' '{print $2}' | cut -d@ -f1 | grep -E '^eth[0-9]+(\.[0-9]+)?$|^sfp'); do
  st=$(cat /sys/class/net/$ifc/operstate 2>/dev/null)
  ips=$(ip -4 -o addr show dev $ifc 2>/dev/null | awk '{print $4}' | paste -sd, -)
  d=""; [ "$ifc" = "$DEF" ] && d=default
  lan=""
  for i in "$ifc" "${ifc%%.*}"; do [ -e "/sys/class/net/$i/master" ] && lan=lan; done
  { [ "$ifc" = "$CDEV" ] || [ "$ifc" = "$SDEV" ]; } && lan=lan
  echo "$ifc|$st|$ips|$d|$lan"
done
"""


# ---------------------------------------------------------------- helpers
def resource_path(name: str) -> str:
    """Find a bundled file both when run from source and from PyInstaller."""
    base = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
    return os.path.join(base, name)


def app_version() -> str:
    try:
        with open(resource_path(VERSION_FILE), encoding="utf-8") as f:
            return f.read().strip() or "dev"
    except OSError:
        return "dev"


def guess_lan_gateway() -> str:
    """The laptop's default gateway is usually the UXG's LAN address."""
    try:
        if platform.system() == "Windows":
            out = subprocess.run(["route", "print", "-4", "0.0.0.0"], capture_output=True,
                                 text=True, timeout=5,
                                 creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).stdout
            # Several default routes (cable + Wi-Fi): Windows uses the lowest metric, and the
            # cable normally has the lowest metric, so pick that one.
            rows = re.findall(r"^\s*0\.0\.0\.0\s+0\.0\.0\.0\s+(\d+\.\d+\.\d+\.\d+)\s+\S+\s+(\d+)\s*$",
                              out, re.M)
            if rows:
                return min(rows, key=lambda r: int(r[1]))[0]
            m = None
        else:
            # With both Wi-Fi and a cable connected, prefer the gateway on the cable.
            hw = subprocess.run(["networksetup", "-listallhardwareports"], capture_output=True,
                                text=True, timeout=5).stdout
            wifi_devs = set(re.findall(r"Hardware Port: Wi-Fi\s*\nDevice:\s*(\S+)", hw))
            routes = subprocess.run(["netstat", "-rn", "-f", "inet"], capture_output=True,
                                    text=True, timeout=5).stdout
            gws = [(ln.split()[1], ln.split()[3]) for ln in routes.splitlines()
                   if ln.startswith("default") and len(ln.split()) >= 4
                   and re.fullmatch(r"\d+\.\d+\.\d+\.\d+", ln.split()[1])]
            wired = [g for g, dev in gws if dev not in wifi_devs]
            if wired or gws:
                return (wired or [g for g, _ in gws])[0]
            out = subprocess.run(["route", "-n", "get", "default"], capture_output=True,
                                 text=True, timeout=5).stdout
            m = re.search(r"gateway:\s*(\d+\.\d+\.\d+\.\d+)", out)
        if m:
            return m.group(1)
    except Exception:
        pass
    return "192.168.1.1"


def parse_prefix(mask: str) -> int:
    """'255.255.255.248', '/29' or '29' -> 29. Raises ValueError if invalid."""
    mask = mask.strip().lstrip("/")
    if not mask:
        raise ValueError("empty")
    prefix = ipaddress.IPv4Network(f"0.0.0.0/{mask}").prefixlen
    if not 8 <= prefix <= 32:
        raise ValueError("out of range")
    return prefix


def validate(ip: str, mask: str, gw: str):
    """Return (ip, prefix, gw) or raise ValueError with a user-friendly message."""
    try:
        ip_a = ipaddress.IPv4Address(ip.strip())
    except ValueError:
        raise ValueError("The new IP address isn't valid.\nUse four numbers with dots, e.g. 203.0.113.10")
    try:
        prefix = parse_prefix(mask)
    except ValueError:
        raise ValueError("The subnet mask isn't valid.\nExamples: 255.255.255.248 or 29")
    try:
        gw_a = ipaddress.IPv4Address(gw.strip())
    except ValueError:
        raise ValueError("The gateway address isn't valid.\nUse four numbers with dots, e.g. 203.0.113.9")
    if ip_a == gw_a:
        raise ValueError("The gateway can't be the same as the new IP address.")
    net = ipaddress.IPv4Network(f"{ip_a}/{prefix}", strict=False)
    if prefix < 31 and gw_a not in net:
        raise ValueError(f"The gateway {gw_a} isn't in the same network as {ip_a}/{prefix}.\n"
                         "Check the IP, mask and gateway against what the provider gave you.")
    if prefix < 31 and ip_a in (net.network_address, net.broadcast_address):
        raise ValueError(f"{ip_a} can't be used with this mask (it's the network or broadcast address).")
    if prefix < 31 and gw_a in (net.network_address, net.broadcast_address):
        raise ValueError(f"The gateway {gw_a} can't be used with this mask (it's the network or broadcast address).\n"
                         "Check the mask and gateway against what the provider gave you.")
    return str(ip_a), prefix, str(gw_a)


class NoAdminRights(Exception):
    pass


def run_cmd(client, cmd, stdin=None, timeout=20):
    """Run a short command over SSH. Returns (exit code, stdout)."""
    i, o, _ = client.exec_command(cmd, timeout=timeout)
    if stdin is not None:
        i.write(stdin)
        i.flush()
    i.channel.shutdown_write()
    out = o.read().decode(errors="replace")
    return o.channel.recv_exit_status(), out


def connect_hint(system=None):
    """What to check when the gateway can't be reached."""
    hint = ("Check the cable, and that the address is right. "
            "The gateway is usually your computer's default gateway (often 192.168.1.1).")
    if (system or platform.system()) == "Darwin":
        hint += ("\n\nOn a Mac: if macOS asked whether the app may find devices on your local network, "
                 "the answer must be Allow. Check System Settings \u2192 Privacy & Security \u2192 "
                 "Local Network, turn on UniFi WAN Rescue, then quit and reopen the app.")
    return hint


def build_remote_cmd(args, sudo):
    """The command that runs the script (sent on stdin) on the gateway.

    sudo: None (logged in as root), "nopass" (sudo without password) or "pass" (sudo
    with the password sent as the first stdin line).
    - "-k" makes sudo ignore any cached login and ALWAYS read exactly one password line.
      Without it, a cached login would leave the password line for bash to run, and
      bash would print it in an error message.
    - sudo normally drops SSH_CONNECTION, which the script uses to refuse the LAN port.
      The login shell expands $SSH_CONNECTION before sudo runs, and env passes it on.
    """
    cmd = "bash -s -- " + " ".join(shlex.quote(a) for a in args)
    keep_env = 'env "SSH_CONNECTION=${SSH_CONNECTION:-}" '
    if sudo == "nopass":
        return "sudo -n " + keep_env + cmd
    if sudo == "pass":
        return "sudo -k -S -p '' " + keep_env + cmd
    return cmd


def list_ports(client):
    """[(name, cable state, ips, "default" or "", "lan" or "")] for the gateway's ports."""
    _, out = run_cmd(client, LIST_PORTS_CMD)
    return [tuple((ln.split("|") + [""] * 5)[:5]) for ln in out.strip().splitlines() if ln.strip()]


# ---------------------------------------------------------------- app
class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.version = app_version()
        self.title(f"{APP_TITLE} {self.version}")
        self.minsize(640, 620)
        self.q: "queue.Queue[tuple]" = queue.Queue()
        self.client = None
        self.busy = False
        self.ports = []
        self.sudo = None      # None = logged in as root, "nopass" = sudo -n, "pass" = sudo -S
        self._pw = ""

        pad = {"padx": 10, "pady": 4}
        root = ttk.Frame(self, padding=12)
        root.pack(fill="both", expand=True)
        root.columnconfigure(1, weight=1)

        ttk.Label(root, text="Change the public IP on a UniFi gateway",
                  font=("TkDefaultFont", 14, "bold")).grid(row=0, column=0, columnspan=3, sticky="w")
        ttk.Label(root, text="Plug this computer into the gateway with a cable, then follow the steps.",
                  foreground="#555").grid(row=1, column=0, columnspan=3, sticky="w", pady=(0, 8))

        # Step 1 - connect
        s1 = ttk.LabelFrame(root, text=" 1. Connect to the gateway ", padding=8)
        s1.grid(row=2, column=0, columnspan=3, sticky="ew", pady=4)
        s1.columnconfigure(1, weight=1)
        ttk.Label(s1, text="Gateway address").grid(row=0, column=0, sticky="w", **pad)
        self.host = tk.StringVar(value=guess_lan_gateway())
        ttk.Entry(s1, textvariable=self.host, width=22).grid(row=0, column=1, sticky="w", **pad)
        ttk.Label(s1, text="Username").grid(row=1, column=0, sticky="w", **pad)
        self.user = tk.StringVar(value="root")
        ttk.Entry(s1, textvariable=self.user, width=22).grid(row=1, column=1, sticky="w", **pad)
        ttk.Label(s1, text="Password").grid(row=2, column=0, sticky="w", **pad)
        self.pw = tk.StringVar()
        pw_entry = ttk.Entry(s1, textvariable=self.pw, show="•", width=22)
        pw_entry.grid(row=2, column=1, sticky="w", **pad)
        pw_entry.bind("<Return>", lambda e: self.connect())
        ttk.Label(s1, text="(device SSH login from the UniFi controller)", foreground="#777").grid(
            row=2, column=2, sticky="w")
        self.btn_connect = ttk.Button(s1, text="Connect", command=self.connect)
        self.btn_connect.grid(row=0, column=2, rowspan=1, sticky="e", **pad)
        self.conn_status = ttk.Label(s1, text="Not connected", foreground="#777")
        self.conn_status.grid(row=3, column=0, columnspan=3, sticky="w", padx=10)

        # Step 2 - new settings
        s2 = ttk.LabelFrame(root, text=" 2. New settings from the internet provider ", padding=8)
        s2.grid(row=3, column=0, columnspan=3, sticky="ew", pady=4)
        s2.columnconfigure(1, weight=1)
        ttk.Label(s2, text="Internet port").grid(row=0, column=0, sticky="w", **pad)
        self.port = tk.StringVar()
        self.port_box = ttk.Combobox(s2, textvariable=self.port, state="disabled", width=44)
        self.port_box.grid(row=0, column=1, columnspan=2, sticky="w", **pad)
        self.ip = tk.StringVar(); self.mask = tk.StringVar(); self.gw = tk.StringVar()
        self.fields = []
        for r, (label, var, hint) in enumerate([
                ("New IP address", self.ip, "e.g. 203.0.113.10"),
                ("Subnet mask", self.mask, "e.g. 255.255.255.248 or 29"),
                ("Gateway", self.gw, "e.g. 203.0.113.9")], start=1):
            ttk.Label(s2, text=label).grid(row=r, column=0, sticky="w", **pad)
            e = ttk.Entry(s2, textvariable=var, width=22, state="disabled")
            e.grid(row=r, column=1, sticky="w", **pad)
            ttk.Label(s2, text=hint, foreground="#777").grid(row=r, column=2, sticky="w")
            self.fields.append(e)

        # Step 3 - apply
        s3 = ttk.LabelFrame(root, text=" 3. Apply ", padding=8)
        s3.grid(row=4, column=0, columnspan=3, sticky="ew", pady=4)
        self.btn_test = ttk.Button(s3, text="Test only (no changes)", command=lambda: self.apply(dry=True),
                                   state="disabled")
        self.btn_test.pack(side="left", padx=6)
        self.btn_apply = ttk.Button(s3, text="Change IP", command=lambda: self.apply(dry=False),
                                    state="disabled")
        self.btn_apply.pack(side="left", padx=6)
        self.progress = ttk.Progressbar(s3, mode="indeterminate", length=140)
        self.progress.pack(side="right", padx=6)

        # Result banner + log
        self.banner = tk.Label(root, text="", font=("TkDefaultFont", 13, "bold"), anchor="w",
                               justify="left", padx=8, pady=6)
        self.banner.grid(row=5, column=0, columnspan=3, sticky="ew", pady=(8, 2))
        self._banner_default = (self.banner.cget("background"), self.banner.cget("foreground"))
        logf = ttk.Frame(root)
        logf.grid(row=6, column=0, columnspan=3, sticky="nsew")
        root.rowconfigure(6, weight=1)
        self.log = tk.Text(logf, height=12, wrap="word", font=("Courier", 11), state="disabled",
                           background="#1e1e1e", foreground="#ddd", insertbackground="#ddd")
        sb = ttk.Scrollbar(logf, command=self.log.yview)
        self.log.configure(yscrollcommand=sb.set)
        self.log.pack(side="left", fill="both", expand=True)
        sb.pack(side="right", fill="y")
        self.log.tag_configure("ok", foreground="#5fd35f")
        self.log.tag_configure("fail", foreground="#ff6b6b")
        self.log.tag_configure("warn", foreground="#f0c040")
        self.log.tag_configure("info", foreground="#8ab4f8")

        self.protocol("WM_DELETE_WINDOW", self.on_close)
        self.after(100, self.poll)
        pw_entry.focus_set()

        if paramiko is None:
            messagebox.showerror(APP_TITLE, "The 'paramiko' package is missing.\nInstall it with: pip install paramiko")
        if not os.path.exists(resource_path(SCRIPT_NAME)):
            messagebox.showerror(APP_TITLE, f"{SCRIPT_NAME} was not found next to the app.")

    # ------------------------------------------------ ui helpers
    def write(self, text, tag=None):
        if tag is None:
            if "[OK]" in text or text.startswith("Done"):
                tag = "ok"
            elif "[FAIL]" in text or "Stopped:" in text or "didn't work" in text:
                tag = "fail"
            elif "[!]" in text or "Important" in text:
                tag = "warn"
        self.log.configure(state="normal")
        self.log.insert("end", text + "\n", tag)
        self.log.see("end")
        self.log.configure(state="disabled")

    def set_banner(self, text, kind):
        colors = {"ok": ("#1f7a1f", "white"), "fail": ("#b00020", "white"),
                  "info": ("#e8eef8", "#1a3d7c"), "warn": ("#f0c040", "#222")}
        bg, fg = colors.get(kind, self._banner_default)  # default follows light/dark mode
        self.banner.configure(text=text, background=bg, foreground=fg)

    def set_busy(self, busy):
        self.busy = busy
        if busy:
            self.progress.start(12)
        else:
            self.progress.stop()
        connected = self.client is not None
        st = "disabled" if busy else "normal"
        self.btn_connect.configure(state=st)
        for w in (self.btn_test, self.btn_apply, *self.fields):
            w.configure(state="disabled" if busy or not connected else "normal")
        self.port_box.configure(state="disabled" if busy or not connected else "readonly")

    def run_bg(self, fn, *args):
        self.set_busy(True)
        threading.Thread(target=fn, args=args, daemon=True).start()

    def poll(self):
        try:
            while True:
                kind, *data = self.q.get_nowait()
                getattr(self, "on_" + kind)(*data)
        except queue.Empty:
            pass
        finally:  # keep the window alive even if one message fails
            self.after(100, self.poll)

    # ------------------------------------------------ connect
    def connect(self):
        if self.busy or paramiko is None:
            return
        host, user, pw = self.host.get().strip(), self.user.get().strip(), self.pw.get()
        if not host or not user or not pw:
            messagebox.showwarning(APP_TITLE, "Fill in the gateway address, username and password.")
            return
        if self.client:
            self.client.close(); self.client = None
        self.ports = []
        self.port_box["values"] = []
        self.port_box.set("")
        self.conn_status.configure(text="Connecting...", foreground="#777")
        self.set_banner("Connecting...", "info")
        self.write(f"Connecting to {host}...", "info")
        self.run_bg(self._connect_worker, host, user, pw)

    def _connect_worker(self, host, user, pw):
        c = None
        try:
            c = paramiko.SSHClient()
            # Gateways are reached on the local LAN and often get reset/replaced,
            # so the host key is accepted on first contact.
            c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
            c.connect(host, username=user, password=pw, timeout=10,
                      look_for_keys=False, allow_agent=False)
            # Keep the session alive while the technician looks up the ISP details.
            c.get_transport().set_keepalive(15)
            sudo = self._detect_sudo(c, pw)
            ports = list_ports(c)
            self.q.put(("connected", c, ports, sudo, pw))
        except NoAdminRights as e:
            if c:
                c.close()
            self.q.put(("error", "This user can't make changes.", str(e)))
        except paramiko.AuthenticationException:
            if c:
                c.close()
            self.q.put(("error", "Login failed.",
                        "Check the username and password. Ask the UniFi admin for the device SSH "
                        "login (UniFi controller: Settings → Control Plane/System → Advanced → "
                        "Device Authentication)."))
        except Exception as e:
            if c:
                c.close()
            # paramiko hides the real reason ("No route to host") inside .errors
            e = next(iter(getattr(e, "errors", None).values())) if getattr(e, "errors", None) else e
            self.q.put(("error", "Couldn't reach the gateway.",
                        f"{e}\n\n{connect_hint()}"))

    def _detect_sudo(self, c, pw):
        """None if logged in as root, else how to get root with sudo."""
        if run_cmd(c, "id -u")[1].strip() == "0":
            return None
        # -k: ignore a cached sudo login, so we learn what sudo really requires
        if run_cmd(c, "sudo -k -n true")[0] == 0:
            return "nopass"
        if run_cmd(c, "sudo -k -S -p '' true", stdin=pw + "\n")[0] == 0:
            return "pass"
        raise NoAdminRights("The user is not root and can't use sudo. Log in as root "
                            "(UniFi controller: Device Authentication).")

    def show_ports(self, ports, keep=None):
        """Fill the port list. Pre-select the current internet port only if it is known and
        not a LAN port; otherwise leave it empty so the technician has to choose."""
        self.ports = ports
        labels, default_idx = [], None
        for i, (name, state, ips, d, lan) in enumerate(ports):
            lbl = f"{name}   cable: {state or '?'}   IP: {ips or '-'}"
            if lan:
                lbl += "   (LAN \u2013 can't be used)"
            elif d:
                lbl += "   \u2190 current internet port"
                default_idx = i
            if keep == name and not lan:
                default_idx = i
            labels.append(lbl)
        self.port_box["values"] = labels
        if default_idx is not None:
            self.port_box.current(default_idx)
        else:
            self.port_box.set("")
        return default_idx

    def on_connected(self, client, ports, sudo, pw):
        self.client = client
        self.sudo, self._pw = sudo, (pw if sudo == "pass" else "")
        default_idx = self.show_ports(ports)
        self.conn_status.configure(text=f"Connected to {self.host.get().strip()}", foreground="#1f7a1f")
        self.write(f"Connected. Found {len(ports)} port(s).", "ok")
        self.set_banner("Connected. Fill in the new settings from the provider.", "info")
        self.set_busy(False)
        if not ports:
            self.write("No ports found. Is this a UniFi gateway?", "fail")
        elif default_idx is None:
            self.write("[!] Couldn't detect the internet port. Pick it yourself, "
                       "and make sure it is NOT the LAN port.", "warn")
            self.set_banner("Pick the internet port yourself (not the LAN port), "
                            "then fill in the new settings.", "info")
        self.fields[0].focus_set()

    def on_refresh_failed(self, msg):
        self.set_busy(False)
        self.write(f"[!] The port list couldn't be updated ({msg}). "
                   "Click Connect to refresh it.", "warn")

    def on_ports(self, ports, keep):
        self.show_ports(ports, keep)
        self.set_busy(False)
        self.write("Port list updated.", "info")

    def on_error(self, title, detail):
        if self.client is None:
            self.conn_status.configure(text="Not connected", foreground="#b00020")
        self.set_busy(False)
        self.set_banner(title, "fail")
        self.write(f"{title} {detail.splitlines()[0] if detail else ''}", "fail")
        messagebox.showerror(APP_TITLE, f"{title}\n\n{detail}")

    # ------------------------------------------------ apply
    def apply(self, dry):
        if self.busy or not self.client:
            return
        try:
            ip, prefix, gw = validate(self.ip.get(), self.mask.get(), self.gw.get())
        except ValueError as e:
            messagebox.showwarning(APP_TITLE, str(e))
            return
        idx = self.port_box.current()
        if idx < 0:
            messagebox.showwarning(APP_TITLE, "Pick the internet port first.")
            return
        port, _, old_ips, _, lan = self.ports[idx]
        if lan:
            messagebox.showwarning(APP_TITLE, f"{port} is the LAN side (where this computer is "
                                   "connected). Changing it would cut the connection.\n\n"
                                   "Pick the internet port.")
            return
        transport = self.client.get_transport()
        if transport is None or not transport.is_active():
            self.client.close()
            self.client = None
            self.set_busy(False)
            self.conn_status.configure(text="Connection lost", foreground="#b00020")
            self.set_banner("The connection to the gateway was lost. Click Connect again.", "fail")
            messagebox.showwarning(APP_TITLE, "The connection to the gateway was lost.\n\n"
                                   "Click Connect again (the settings you typed are kept), then try again.")
            return
        if not dry:
            ok = messagebox.askyesno(
                APP_TITLE,
                "Change the gateway's public IP?\n\n"
                f"Internet port:  {port}\n"
                f"Old IP:  {old_ips.split(',')[0] or 'none'}\n"
                f"New IP:  {ip}/{prefix}\n"
                f"Gateway:  {gw}\n\n"
                + (f"This port also has other public IPs ({old_ips.split(',', 1)[1]}). They are kept, "
                   "but may stop working. Tell the UniFi admin.\n\n" if "," in old_ips else "") +
                "Before you continue: has the UniFi admin entered the same new IP in the "
                "UniFi controller? If not, the controller may change it back later.",
                icon="warning")
            if not ok:
                return
        args = ["-i", port, "-a", f"{ip}/{prefix}", "-g", gw, "-y"] + (["-n"] if dry else [])
        self.write("")
        self.write(("Test run (no changes): " if dry else "Applying: ") + " ".join(args), "info")
        self.set_banner("Working... this takes usually under a minute." if not dry else "Testing...", "info")
        self.run_bg(self._apply_worker, args, dry)

    def _apply_worker(self, args, dry):
        try:
            with open(resource_path(SCRIPT_NAME), "rb") as f:
                script = f.read().replace(b"\r\n", b"\n")
            cmd = build_remote_cmd(args, self.sudo)
            chan = self.client.get_transport().open_session()
            chan.settimeout(180)  # the script prints progress at least every ~20 s
            chan.set_combine_stderr(True)
            chan.exec_command(cmd)
            if self.sudo == "pass":
                chan.sendall((self._pw + "\n").encode())
            chan.sendall(script)
            chan.shutdown_write()
            buf = b""
            while True:
                data = chan.recv(4096)
                if not data:
                    break
                buf += data
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    self.q.put(("line", line.decode(errors="replace")))
            if buf:
                self.q.put(("line", buf.decode(errors="replace")))
            self.q.put(("finished", chan.recv_exit_status(), dry))
        except Exception as e:
            self.q.put(("error", "The connection was lost while working.",
                        f"{e}\n\nIf the IP was changed, restarting the gateway undoes it."))

    def _refresh_worker(self, keep):
        try:
            self.q.put(("ports", list_ports(self.client), keep))
        except Exception as e:
            # Must not replace the result of the change itself.
            self.q.put(("refresh_failed", str(e)))

    def on_line(self, line):
        line = re.sub(r"\x1b\[[0-9;]*m", "", line).rstrip()
        if line.startswith("+ ") or line.startswith("  [test]"):
            self.write(line, None if not line.startswith("  [test]") else "info")
        else:
            self.write(line)

    def on_finished(self, code, dry):
        self.set_busy(False)
        if dry:
            if code == 0:
                self.set_banner("Test OK. Nothing was changed. Click 'Change IP' to apply.", "info")
            else:
                self.set_banner("The test stopped. See the messages below.", "fail")
            return
        # The addresses may have changed also when something failed: show the current ones
        idx = self.port_box.current()
        self.run_bg(self._refresh_worker, self.ports[idx][0] if idx >= 0 else None)
        if code == 0:
            self.set_banner("Done! The gateway is back on the internet.\n"
                            "Don't restart it until the UniFi admin confirms the new settings.", "ok")
            messagebox.showinfo(APP_TITLE, "Done! The gateway is back on the internet.\n\n"
                                "It should show as online in UniFi within 1-2 minutes. "
                                "Tell the UniFi admin, and don't restart the gateway until they confirm.")
        elif code == 3:
            self.set_banner("The new IP works, but name lookup (DNS) does not.\n"
                            "Don't undo it. Wait a few minutes, then ask the UniFi admin.", "warn")
        else:
            self.set_banner("Something didn't work. See the messages below.\n"
                            "To undo, restart the gateway (unplug power for 10 seconds).", "fail")

    def on_close(self):
        if self.busy and not messagebox.askyesno(APP_TITLE, "Work is still running. Quit anyway?"):
            return
        if self.client:
            self.client.close()
        self.destroy()


def self_test() -> int:
    """Used by the build: can the finished app open its window, and is everything bundled?"""
    app = App()
    app.update()
    app.destroy()
    return 0 if paramiko is not None and os.path.exists(resource_path(SCRIPT_NAME)) else 1


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        sys.exit(self_test())
    App().mainloop()
