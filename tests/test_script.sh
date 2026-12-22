#!/usr/bin/env bash
# Runs uxg-wan-rescue.sh against a simulated UXG (fake ip/iptables/pgrep/ping/...)
# and checks what it would do. No root, no real network changes.
#   bash tests/test_script.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../uxg-wan-rescue.sh"
PASS=0; FAILS=0
pass() { PASS=$((PASS+1)); echo "  ok   $*"; }
fail() { FAILS=$((FAILS+1)); echo "  FAIL $*"; }
has()  { grep -qF -- "$2" "$1" && pass "$3" || { fail "$3"; echo "       expected: $2"; }; }
hasnt(){ grep -qF -- "$2" "$1" && { fail "$3"; echo "       unexpected: $2"; } || pass "$3"; }

# ---------------------------------------------------------------- fake gateway
setup() {
  T=$(mktemp -d); M="$T/mock"; mkdir -p "$M" "$T/bin" "$T/root/etc" "$T/root/sys/class/net" "$T/root/proc" "$T/root/etc/ppp/peers"
  for i in eth0 eth1 eth2 eth10 br0; do mkdir -p "$T/root/sys/class/net/$i"; echo up >"$T/root/sys/class/net/$i/operstate"; done
  ln -s ../br0 "$T/root/sys/class/net/eth0/master"           # eth0 is a LAN bridge member
  printf 'eth0\neth1\neth2\neth10\nbr0\n' >"$M/links"
  cat >"$M/routes_all" <<'R'
default via 203.0.113.9 dev eth1 table 201.eth1 proto static metric 100 linkdown
203.0.113.8/29 dev eth1 table 201.eth1 proto kernel scope link linkdown
default via 198.51.100.1 dev eth2 table 202.eth2 proto static metric 100
default via 203.0.113.9 dev eth1 proto static metric 100 linkdown
default via 198.51.100.1 dev eth2 proto static metric 200
203.0.113.8/29 dev eth1 proto kernel scope link src 203.0.113.10 linkdown
local 203.0.113.10 dev eth1 table local proto kernel scope host src 203.0.113.10
R
  printf 'default via 203.0.113.9 dev eth1 proto static metric 100 linkdown\ndefault via 198.51.100.1 dev eth2 proto static metric 200\n' >"$M/routes_main_default"
  printf 'default via 203.0.113.9 dev eth1 proto static metric 100 linkdown\ndefault via 198.51.100.1 dev eth2 proto static metric 200\n' >"$M/rt_default_main"
  printf 'default via 203.0.113.9 dev eth1 proto static metric 100 linkdown\nblackhole default metric 4278198272\n' >"$M/rt_default_201.eth1"
  printf 'default via 198.51.100.1 dev eth2 proto static metric 100\n' >"$M/rt_default_202.eth2"
  printf '0:\tfrom all lookup local\n31000:\tfrom 198.51.100.2 lookup 202.eth2\n31000:\tfrom 203.0.113.10 lookup 201.eth1\n32000:\tfrom all fwmark 0x1a0000/0x7e0000 lookup 201.eth1\n32001:\tfrom all fwmark 0x1c0000/0x7e0000 lookup 202.eth2\n32002:\tfrom all lookup 201.eth10\n32766:\tfrom all lookup main\n' >"$M/rules"
  echo "203.0.113.10/29" >"$M/addr_eth1"; echo "198.51.100.2/30" >"$M/addr_eth2"; echo "192.168.1.1/24" >"$M/addr_br0"
  cat >"$M/nat" <<'R'
-P POSTROUTING ACCEPT
-N UBIOS_POSTROUTING
-N UBIOS_PREROUTING
-A UBIOS_POSTROUTING -o eth1 -j MASQUERADE
-A UBIOS_POSTROUTING -s 192.168.1.0/24 -o eth1 -m comment --comment "wan snat $(touch /tmp/UXG_PWNED) `touch /tmp/UXG_PWNED2`" -j SNAT --to-source 203.0.113.10
-A UBIOS_POSTROUTING -s 192.168.2.0/24 -o eth1 -j SNAT --to-source 203.0.113.11
-A UBIOS_PREROUTING -d 203.0.113.10/32 -p tcp -m tcp --dport 443 -j DNAT --to-destination 192.168.1.5
-A UBIOS_PREROUTING -d 203.0.113.1/32 -p tcp -m tcp --dport 80 -j DNAT --to-destination 192.168.1.6
R
  : >"$T/root/resolv.target"; ln -s ../resolv.target "$T/root/etc/resolv.conf"   # empty file behind a symlink
  echo br0 >"$M/route_get_dev"; echo 1 >"$M/dns_fail"
  : >"$M/calls.log"

  cat >"$T/bin/ip" <<'EOF'
#!/bin/bash
M="$MOCK"; { printf 'ip'; for a in "$@"; do printf ' %s' "$a"; done; echo; } >>"$M/calls.log"
a="$*"; a="${a/-4 -o route/-4 route}"
case "$a" in
  "-4 route show table all") cat "$M/routes_all";;
  "rule show") cat "$M/rules";;
  "-4 route show default") cat "$M/routes_main_default";;
  "-4 route show default table "*) f="$M/rt_default_${a##* }"; [ -f "$f" ] && cat "$f";;
  "-o link show") n=1; while read -r l; do echo "$n: $l: <UP> mtu 1500"; n=$((n+1)); done <"$M/links";;
  "link show "*) grep -qx "${a##* }" "$M/links";;
  "-4 -o addr show dev "*) i="${a##* }"; [ -f "$M/addr_$i" ] && echo "5: $i    inet $(cat "$M/addr_$i") scope global $i";;
  "-4 -o addr show") for f in "$M"/addr_*; do i="${f##*addr_}"; echo "5: $i    inet $(cat "$f") scope global $i"; done;;
  "-4 route get "*) echo "${a##* } dev $(cat "$M/route_get_dev") src 192.168.1.1";;
  "-4 addr add "*) set -- $a; echo "$4" >"$M/new_addr";;
  "-4 addr show dev "*) [ -f "$M/new_addr" ] && echo "    inet $(cat "$M/new_addr") scope global";;
  "-4 route del "*) case "$a" in *linkdown*) echo 'Error: either "to" is duplicate, or "linkdown" is a garbage.' >&2; exit 1;; esac;;
esac
exit 0
EOF
  cat >"$T/bin/iptables" <<'EOF'
#!/bin/bash
M="$MOCK"; { printf 'iptables'; for a in "$@"; do printf ' [%s]' "$a"; done; echo; } >>"$M/calls.log"
case "$*" in
  "-t nat -S") cat "$M/nat";;
  "-t nat -S "*) grep -- "^-A ${@: -1} " "$M/nat";;
esac
exit 0
EOF
  cat >"$T/bin/pgrep" <<'EOF'
#!/bin/bash
[ "$1" = "-x" ] && [ -f "$MOCK/pgrep_$2" ] && cat "$MOCK/pgrep_$2"; exit 0
EOF
  cat >"$T/bin/getent" <<'EOF'
#!/bin/bash
# names resolve once a nameserver has been written to resolv.conf
grep -q '^nameserver' "$UXG_RESCUE_ROOT/etc/resolv.conf" 2>/dev/null && exit 0; exit 2
EOF
  printf '#!/bin/bash\necho "ping $*" >>"$MOCK/calls.log"; exit 0\n' >"$T/bin/ping"
  printf '#!/bin/bash\n[ "$1" = "-u" ] && echo 0 || /usr/bin/id "$@"\n' >"$T/bin/id"
  chmod +x "$T/bin/"*
  export MOCK="$M" UXG_RESCUE_ROOT="$T/root" UXG_RESCUE_LOG="$T/run.log" UXG_RESCUE_WAIT=0
  rm -f /tmp/UXG_PWNED /tmp/UXG_PWNED2
}
runit() { PATH="$T/bin:$PATH" bash "$SCRIPT" "$@" >"$T/out.txt" 2>&1; echo $? >"$T/rc"; }
cleanup() { rm -rf "$T"; unset SSH_CONNECTION; }

echo "1) Fixed IP change on eth1 (dual WAN, NAT, policy rule, linkdown, empty resolv.conf)"
setup
runit -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y
C="$M/calls.log"
has   "$T/rc" "0"                                                          "finishes successfully"
has   "$C" "ip -4 route del default via 203.0.113.9 dev eth1 metric 100 table 201.eth1" "old default removed in 201.eth1, without 'linkdown'"
has   "$C" "ip -4 route del default via 203.0.113.9 dev eth1 metric 100 table main"     "old default removed in main"
hasnt "$C" "blackhole"                                                     "blackhole route left alone"
hasnt "$C" "dev eth2 metric"                                               "eth2 routes left alone"
has   "$C" "ip -4 route add default via 203.0.113.17 dev eth1 onlink metric 100 table 201.eth1" "new default in 201.eth1"
has   "$C" "ip -4 route add default via 203.0.113.17 dev eth1 onlink metric 100 table main"     "new default in main"
hasnt "$C" "table 202.eth2"                                                "202.eth2 not changed"
hasnt "$C" "table 201.eth10"                                               "201.eth10 not changed"
hasnt "$C" "table local"                                                   "local table not touched"
has   "$C" "ip rule del from 203.0.113.10 lookup 201.eth1 priority 31000"  "old policy rule removed (exact rule)"
hasnt "$C" "ip rule del from 198.51.100.2"                                 "other rule with same priority kept"
hasnt "$C" "ip rule del priority"                                          "never deletes by priority alone"
has   "$C" "ip rule add from 203.0.113.20 lookup 201.eth1 priority 31000"  "policy rule moved to new IP"
has   "$C" "[-R] [UBIOS_POSTROUTING] [2]"                                  "SNAT rule replaced in place (position 2)"
has   "$C" "[--to-source] [203.0.113.20]"                                  "SNAT now uses new IP"
has   "$C" "[-R] [UBIOS_PREROUTING] [1] [-d] [203.0.113.20/32]"            "DNAT rule replaced in place"
hasnt "$C" "[--to-source] [203.0.113.21]"                                  "203.0.113.11 rule untouched"
hasnt "$C" "[-R] [UBIOS_PREROUTING] [2]"                                   "203.0.113.1 rule untouched"
grep -qF '[wan snat $(touch /tmp/UXG_PWNED) `touch /tmp/UXG_PWNED2`]' "$C" && pass "NAT comment passed as one literal argument" || fail "NAT comment passed as one literal argument"
[ ! -e /tmp/UXG_PWNED ] && [ ! -e /tmp/UXG_PWNED2 ] && pass "no shell code from NAT comments was run" || fail "shell code from a NAT comment was RUN"
[ "$(head -2 "$T/root/resolv.target" | tr '\n' ' ')" = "nameserver 1.1.1.1 nameserver 8.8.8.8 " ] && pass "DNS written to empty file, in order" || { fail "DNS written to empty file, in order"; cat "$T/root/resolv.target"; }
[ -L "$T/root/etc/resolv.conf" ] && pass "resolv.conf symlink kept" || fail "resolv.conf symlink kept"
has   "$C" "ping -c 3 -W 2 -I eth1 1.1.1.1"                                "internet test goes through the WAN port"
cleanup

echo "2) Refuses a LAN bridge member (eth0)"
setup; runit -i eth0 -a 203.0.113.20/29 -g 203.0.113.17 -y
has   "$T/rc" "1" "stops"; has "$T/out.txt" "eth0 is part of br0" "explains why"; hasnt "$M/calls.log" "addr flush" "nothing changed"
cleanup

echo "3) Refuses the port the SSH session runs over"
setup; echo eth1 >"$M/route_get_dev"; export SSH_CONNECTION="192.168.1.50 50000 203.0.113.10 22"
runit -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y
has   "$T/rc" "1" "stops"; has "$T/out.txt" "this SSH connection runs over eth1" "explains why"; hasnt "$M/calls.log" "addr flush" "nothing changed"
cleanup

echo "3b) Refuses the SSH port also under sudo (SSH_CONNECTION removed, found in the parent process)"
setup; echo eth1 >"$M/route_get_dev"
RC="$T/rc" SSH_CONNECTION="192.168.1.50 50000 203.0.113.10 22" PATH="$T/bin:$PATH" bash -c 'env -u SSH_CONNECTION bash "$@"; echo $? >"$RC"' _ \
  "$SCRIPT" -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y >"$T/out.txt" 2>&1
has   "$T/rc" "1" "stops"; has "$T/out.txt" "this SSH connection runs over eth1" "explains why"; hasnt "$M/calls.log" "addr flush" "nothing changed"
cleanup

echo "4) Refuses a DHCP WAN, but not because of a DHCP client on eth10"
setup; echo 4242 >"$M/pgrep_udhcpc"; mkdir -p "$T/root/proc/4242"; printf 'udhcpc\0-f\0-i\0eth10\0' >"$T/root/proc/4242/cmdline"
runit -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y
has   "$T/rc" "0" "eth10 DHCP does not block eth1"
cleanup
setup; echo 4242 >"$M/pgrep_udhcpc"; mkdir -p "$T/root/proc/4242"; printf 'udhcpc\0-f\0-i\0eth1\0' >"$T/root/proc/4242/cmdline"
runit -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y
has   "$T/rc" "1" "DHCP on eth1 stops"; has "$T/out.txt" "(DHCP)" "explains why"; hasnt "$M/calls.log" "addr flush" "nothing changed"
cleanup

echo "5) Refuses a PPPoE WAN"
setup; echo 77 >"$M/pgrep_pppd"; mkdir -p "$T/root/proc/77"; printf 'pppd\0call\0wan1\0' >"$T/root/proc/77/cmdline"; echo "plugin rp-pppoe.so nic-eth1" >"$T/root/etc/ppp/peers/wan1"
runit -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y
has   "$T/rc" "1" "stops"; has "$T/out.txt" "uses PPPoE" "explains why"
cleanup
setup; printf 'default dev ppp0 proto static metric 50\n' >"$M/routes_main_default"
runit -a 203.0.113.20/29 -g 203.0.113.17 -y
has   "$T/rc" "1" "auto-detected ppp0 stops"; has "$T/out.txt" "PPPoE (ppp0)" "explains why"
cleanup

echo "6) Input checks"
setup; runit -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -d 010.0.0.1 -y
has   "$T/rc" "1" "leading-zero DNS refused"
cleanup
setup; runit -i eth1 -a 203.0.113.020/29 -g 203.0.113.17 -y
has   "$T/rc" "1" "leading-zero IP refused"
cleanup

setup; runit -i eth1 -a 203.0.113.20/29 -g 8.8.4.4 -y
has   "$T/rc" "1" "gateway outside the subnet refused"; hasnt "$M/calls.log" "addr flush" "nothing changed"
cleanup
setup; runit -i eth1 -a 203.0.113.23/29 -g 203.0.113.17 -y
has   "$T/rc" "1" "broadcast address refused"
cleanup
setup; runit -h
has   "$T/rc" "0" "-h works"; has "$T/out.txt" "-g gateway" "-h lists the options"
cleanup

echo "6b) Internet works but DNS does not"
setup; printf '#!/bin/bash\nexit 2\n' >"$T/bin/getent"; runit -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y
has   "$T/rc" "3" "own exit code"; has "$T/out.txt" "Do NOT undo" "advises against undoing"
has   "$T/out.txt" "run.log" "log file name is shown"
cleanup

echo "7) Dry run changes nothing"
setup; runit -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -n
has   "$T/out.txt" "Test run only" "says it is a test"
hasnt "$M/calls.log" "addr flush" "no address change"; hasnt "$M/calls.log" "[-R]" "no NAT change"
[ ! -s "$T/root/resolv.target" ] && pass "resolv.conf unchanged" || fail "resolv.conf unchanged"
cleanup

echo
echo "$PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
