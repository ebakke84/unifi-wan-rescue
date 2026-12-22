#!/usr/bin/env bash
# Runs uxg-wan-rescue.sh against REAL Linux routing, in a private network namespace with
# two WAN ports. Needs root and iproute2 + iptables; the machine's own network is untouched.
#   sudo bash tests/test_routes.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
export SCRIPT="${SCRIPT:-$HERE/../uxg-wan-rescue.sh}"
[ "$(id -u)" -eq 0 ] || { echo "run as root: sudo bash tests/test_routes.sh"; exit 2; }
PASS=0; FAILS=0
check() { # name, expected text, actual text
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"
  else FAILS=$((FAILS+1)); echo "  FAIL $1"; echo "       expected: $2"; echo "       got:      $3"; fi
}
TMP=$(mktemp -d); trap 'rm -rf "${TMP:?}"' EXIT
export TMP

# No internet in the lab: let ping and name lookup succeed, only routing is tested here
mkdir "$TMP/bin"; printf '#!/bin/bash\nexit 0\n' >"$TMP/bin/ping"; cp "$TMP/bin/ping" "$TMP/bin/getent"; chmod +x "$TMP/bin/"*

cat >"$TMP/lab.sh" <<'LAB'
export PATH="$TMP/bin:$PATH"
mkdir -p /etc/iproute2; mount -t tmpfs none /etc/iproute2     # private mount namespace
printf '255 local\n254 main\n253 default\n201 201.eth1\n202 202.eth2\n' >/etc/iproute2/rt_tables
export UXG_RESCUE_ROOT=$(mktemp -d -p "$TMP") UXG_RESCUE_WAIT=0; export UXG_RESCUE_LOG=$UXG_RESCUE_ROOT/log
mkdir -p "$UXG_RESCUE_ROOT/etc"; echo "nameserver 127.0.0.1" >"$UXG_RESCUE_ROOT/etc/resolv.conf"
unset SSH_CONNECTION
ip link set lo up
for i in 1 2; do ip link add eth$i type veth peer name isp$i; ip link set eth$i up; ip link set isp$i up; done
ip link add br0 type bridge; ip link set br0 up; ip addr add 192.168.1.1/24 dev br0
ip addr add 203.0.113.10/29 dev eth1; ip addr add 198.51.100.2/30 dev eth2
ip route add default via 203.0.113.9 dev eth1 table 201.eth1; ip route add default via 198.51.100.1 dev eth2 table 202.eth2
ip route add default via 203.0.113.9 dev eth1 metric 100; ip route add default via 198.51.100.1 dev eth2 metric 200
wan1() { bash "$SCRIPT" -i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y >"$UXG_RESCUE_ROOT/out" 2>&1; grep "Command failed" "$UXG_RESCUE_ROOT/out"; }
wan2() { bash "$SCRIPT" -i eth2 -a 198.51.100.6/30 -g 198.51.100.5 -y >"$UXG_RESCUE_ROOT/out" 2>&1; grep "Command failed" "$UXG_RESCUE_ROOT/out"; }
defs() { ip -o route show default ${1:+table $1} | sed 's/\\//g' | tr -s ' \t' ' ' | sed 's/ *$//' | paste -sd';' -; }
egress() { ip route get 1.1.1.1 | grep -o 'dev eth[0-9]* src [0-9.]*'; }
LAB
lab() { unshare -n -m bash -c '. "$TMP/lab.sh"; '"$1" 2>&1; }

echo "1) Main WAN changed"
check "main: new gateway, metric kept, WAN2 untouched" \
  "default via 203.0.113.17 dev eth1 metric 100 onlink;default via 198.51.100.1 dev eth2 metric 200" "$(lab 'wan1; defs')"
check "WAN1 table" "default via 203.0.113.17 dev eth1 onlink" "$(lab 'wan1; defs 201.eth1')"
check "WAN2 table untouched" "default via 198.51.100.1 dev eth2" "$(lab 'wan1; defs 202.eth2')"
check "traffic leaves with the new IP" "dev eth1 src 203.0.113.20" "$(lab 'wan1; egress')"
check "/32 address with gateway outside the subnet" "dev eth1 src 192.0.2.7" \
  "$(lab 'bash "$SCRIPT" -i eth1 -a 192.0.2.7/32 -g 10.9.9.1 -y | grep "Command failed"; egress')"
check "running it twice gives the same result" \
  "default via 203.0.113.17 dev eth1 metric 100 onlink;default via 198.51.100.1 dev eth2 metric 200" "$(lab 'wan1; wan1; defs')"

echo "2) Backup WAN changed"
check "backup stays backup" \
  "default via 203.0.113.9 dev eth1 metric 100;default via 198.51.100.5 dev eth2 metric 200 onlink" "$(lab 'wan2; defs')"
check "traffic still uses the main WAN" "dev eth1 src 203.0.113.10" "$(lab 'wan2; egress')"

echo "3) Other tables that mention the port"
check "WAN2 table with a WAN1 subnet route keeps its default" "default via 198.51.100.1 dev eth2" \
  "$(lab 'ip route add 203.0.113.8/29 dev eth1 table 202.eth2; wan1; defs 202.eth2')"

echo "4) Load balancing"
check "both WANs stay in the route, weights kept" \
  "default nexthop via 203.0.113.17 dev eth1 weight 3 onlink nexthop via 198.51.100.1 dev eth2 weight 1" \
  "$(lab 'ip route del default metric 100; ip route del default metric 200
          ip route add default nexthop via 203.0.113.9 dev eth1 weight 3 nexthop via 198.51.100.1 dev eth2 weight 1; wan1; defs')"

echo "5) No default route left on the port"
check "WAN1 is added behind the working WAN2" \
  "default via 198.51.100.1 dev eth2 metric 200;default via 203.0.113.17 dev eth1 metric 300 onlink" \
  "$(lab 'ip route del default metric 100; wan1; defs')"
check "only WAN: plain default route" "default via 203.0.113.17 dev eth1 onlink" \
  "$(lab 'ip route del default metric 100; ip route del default metric 200; wan1; defs')"
check "per-WAN table found by name" "default via 203.0.113.17 dev eth1 onlink" \
  "$(lab 'ip route flush table 201.eth1; ip rule add fwmark 1 lookup 201.eth1; wan1; defs 201.eth1')"
check "blackhole route in the table is kept" "default via 203.0.113.17 dev eth1 onlink;blackhole default metric 4278198272" \
  "$(lab 'ip route add blackhole default metric 4278198272 table 201.eth1; wan1; defs 201.eth1')"

echo "6) Extra public IPs"
X='ip addr add 203.0.113.11/29 dev eth1
   iptables -t nat -A PREROUTING -d 203.0.113.10 -p tcp --dport 443 -j DNAT --to 192.168.1.5
   iptables -t nat -A PREROUTING -d 203.0.113.11 -p tcp --dport 443 -j DNAT --to 192.168.1.6; wan1; '
check "extra IP is kept, new IP first" "203.0.113.20/29 203.0.113.11/29" \
  "$(lab "$X"'ip -4 -o addr show dev eth1 | awk "{print \$4}" | paste -sd" " -')"
check "only port forwards for the replaced IP are moved" "203.0.113.20/32 192.168.1.5;203.0.113.11/32 192.168.1.6" \
  "$(lab "$X"'iptables -t nat -S PREROUTING | awk "/^-A/{print \$4, \$NF}" | paste -sd";" -')"
check "the technician is told" "1" "$(lab "$X"'grep -c "more than one public IP" "$UXG_RESCUE_ROOT/out"')"

echo "7) Policy rule for the old IP"
check "moved to the new IP" "31000: from 203.0.113.20 lookup 201.eth1" \
  "$(lab 'ip rule add from 203.0.113.10 lookup 201.eth1 priority 31000; wan1; ip rule show | grep ^31000 | tr "\t" " "')"

echo "8) Script sent over SSH (bash -s)"
A='-i eth1 -a 203.0.113.20/29 -g 203.0.113.17 -y'
check "cut anywhere on the way: nothing is changed" "" \
  "$(lab 'n=$(wc -l <"$SCRIPT"); for p in 30 60 75 85 95 99; do head -$((n*p/100)) "$SCRIPT" | bash -s -- '"$A"' >/dev/null 2>&1
          ip -4 -o addr show dev eth1 | grep -q 203.0.113.10/29 || echo "changed at $p%"; done')"
check "a command that reads stdin can't swallow the script" "Done. The gateway is back on the internet." \
  "$(lab 'b=$(mktemp -d -p "$TMP"); printf "#!/bin/bash\ncat >/dev/null; echo Status: Connected\n" >$b/mca-cli-op; chmod +x $b/*
          PATH=$b:$PATH bash -s -- '"$A"' <"$SCRIPT" | grep Done')"
check "losing the connection halfway doesn't stop the change" "203.0.113.20/29 dev eth1 src 203.0.113.20" \
  "$(lab 'bash "$SCRIPT" '"$A"' 2>&1 | sed "/Applying/q" >/dev/null; sleep 1; echo "$(ip -4 -o addr show dev eth1 | awk "{print \$4}") $(egress)"')"

echo "9) SSH protection"
check "an old SSH session from the internet doesn't block the WAN" "203.0.113.20/29" \
  "$(lab 'export SSH_CONNECTION="192.168.1.50 50000 192.168.1.1 22"; b=$(mktemp -d -p "$TMP")
          printf "#!/bin/bash\necho \"0 0 203.0.113.10:22 85.200.1.2:51000\"\n" >$b/ss; chmod +x $b/ss
          PATH=$b:$PATH; wan1; ip -4 -o addr show dev eth1 | awk "{print \$4}"')"
check "our own session over the port blocks it" "203.0.113.10/29" \
  "$(lab 'export SSH_CONNECTION="203.0.113.12 50000 203.0.113.10 22"; wan1; ip -4 -o addr show dev eth1 | awk "{print \$4}"')"

echo; echo "$PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
