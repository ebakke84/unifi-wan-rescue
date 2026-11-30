#!/usr/bin/env bash
#
# uxg-wan-rescue.sh - change the public (WAN) IP on a UniFi UXG gateway
# when it is offline and can't reach its controller. No factory reset needed.
#
# EASY WAY: just run it and answer the questions:
#     bash /tmp/uxg-wan-rescue.sh
#
# The change is TEMPORARY until the controller has the new settings too:
#   1. Ask whoever manages the UniFi controller to enter the new WAN IP there first.
#   2. Run this script. The gateway comes back online.
#   3. The controller sends the gateway the new settings, and they are kept.
#   If the gateway restarts before step 3, the old settings come back.
#
# Advanced (no questions): bash uxg-wan-rescue.sh -a 203.0.113.10/29 -g 203.0.113.9 [-i eth1] [-d 1.1.1.1] [-n] [-y]
#   -a ip/prefix  -g gateway  -i WAN interface  -d DNS (comma separated)  -n dry run  -y no confirmation

set -uo pipefail

WAN=""; ADDR=""; GW=""; DNS="1.1.1.1,8.8.8.8"; DRY=0; YES=0
LOG="/tmp/uxg-wan-rescue.$(date +%Y%m%d-%H%M%S).log"

# ---------- Display helpers ----------
if [ -t 1 ]; then G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'; else G=""; R=""; Y=""; B=""; N=""; fi
say()  { echo "$*"; }
ok()   { echo "  ${G}[OK]${N}   $*"; }
bad()  { echo "  ${R}[FAIL]${N} $*"; }
warn() { echo "  ${Y}[!]${N}    $*"; }
die()  { echo; echo "${R}${B}Stopped:${N} $*" >&2; echo "Nothing more was changed." >&2; exit 1; }
run()  { if [ "$DRY" -eq 1 ]; then echo "  [test] $*"; else echo "+ $*" >>"$LOG"; eval "$@"; fi; }
ask()  { local p="$1" d="${2:-}" a; if [ -n "$d" ]; then read -r -p "$p [$d]: " a; echo "${a:-$d}"; else read -r -p "$p: " a; echo "$a"; fi; }

ipv4_re='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
valid_ip() { [[ "$1" =~ $ipv4_re ]] || return 1; local IFS=.; for o in $1; do [ "$o" -le 255 ] || return 1; done; }

# Convert 255.255.255.248 -> 29 (or pass through "29" / "/29")
mask_to_prefix() {
  local m="${1#/}"
  if [[ "$m" =~ ^[0-9]+$ ]]; then [ "$m" -ge 8 ] && [ "$m" -le 32 ] && echo "$m"; return; fi
  valid_ip "$m" || return
  local bits=0 IFS=. o done=0
  for o in $m; do
    [ "$done" -eq 1 ] && [ "$o" != 0 ] && return   # mask must be contiguous
    [ "$o" != 255 ] && done=1
    case $o in 255) bits=$((bits+8));; 254) bits=$((bits+7));; 252) bits=$((bits+6));; 248) bits=$((bits+5));;
      240) bits=$((bits+4));; 224) bits=$((bits+3));; 192) bits=$((bits+2));; 128) bits=$((bits+1));; 0) ;; *) return;; esac
  done
  [ "$bits" -ge 8 ] && echo "$bits"
}

# ---------- Parse options (advanced mode) ----------
while getopts "i:a:g:d:nyh" o; do
  case "$o" in
    i) WAN="$OPTARG" ;; a) ADDR="$OPTARG" ;; g) GW="$OPTARG" ;;
    d) DNS="$OPTARG" ;; n) DRY=1 ;; y) YES=1 ;;
    *) sed -n '2,18p' "$0"; exit 0 ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "this must be run as root. Log in with: ssh root@<gateway-ip>"

# ---------- Wizard ----------
INTERACTIVE=0
[ -z "$ADDR" ] || [ -z "$GW" ] && INTERACTIVE=1

if [ "$INTERACTIVE" -eq 1 ]; then
  [ -t 0 ] || die "no keyboard input. Connect with 'ssh -t root@<gateway-ip>' and run the script again."
  clear 2>/dev/null
  say "${B}=== UniFi gateway: change public IP ===${N}"
  say
  say "This changes the internet (WAN) IP address on this gateway, so it can"
  say "get back online. You need the new details from the internet provider:"
  say "  - the new IP address"
  say "  - the subnet mask (e.g. 255.255.255.248) or prefix (e.g. /29)"
  say "  - the gateway address"
  say
  say "Nothing changes until you confirm at the end."
  say
fi

# Step 1: which port is the internet port?
DETECTED=$(ip -4 route show table all 2>/dev/null | awk '/^default/ {for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')

if [ -z "$WAN" ] && [ "$INTERACTIVE" -eq 1 ]; then
  say "${B}Step 1 of 4: internet port${N}"
  mapfile -t IFACES < <(ip -o link show | awk -F': ' '{print $2}' | cut -d@ -f1 | grep -E '^eth[0-9]+(\.[0-9]+)?$|^sfp' )
  [ "${#IFACES[@]}" -gt 0 ] || die "couldn't find any network ports."
  i=1; DEFNUM=""
  for ifc in "${IFACES[@]}"; do
    st=$(cat "/sys/class/net/$ifc/operstate" 2>/dev/null)
    ips=$(ip -4 -o addr show dev "$ifc" 2>/dev/null | awk '{print $4}' | paste -sd, -)
    mark=""; [ "$ifc" = "$DETECTED" ] && { mark="  <-- current internet port"; DEFNUM=$i; }
    printf "  %d) %-10s cable:%-5s IP: %s%s\n" "$i" "$ifc" "${st:-?}" "${ips:--}" "$mark"
    i=$((i+1))
  done
  while :; do
    n=$(ask "Pick the internet port (number)" "$DEFNUM")
    if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le "${#IFACES[@]}" ]; then WAN="${IFACES[$((n-1))]}"; break; fi
    warn "Type one of the numbers in the list."
  done
  say
elif [ -z "$WAN" ]; then
  WAN="$DETECTED"; [ -n "$WAN" ] || die "couldn't work out the internet port. Give it with -i (e.g. -i eth1)."
fi
ip link show "$WAN" >/dev/null 2>&1 || die "port '$WAN' does not exist."
case "$WAN" in br*|switch*) die "'$WAN' is a LAN port, not the internet port." ;; esac

# Steps 2-4: address, mask, gateway
if [ "$INTERACTIVE" -eq 1 ]; then
  say "${B}Step 2 of 4: new IP address${N}"
  while :; do NEWIP=$(ask "New IP address (e.g. 203.0.113.10)"); valid_ip "$NEWIP" && break; warn "That isn't a valid IP address. Use four numbers with dots."; done
  say
  say "${B}Step 3 of 4: subnet mask${N}"
  while :; do m=$(ask "Subnet mask or prefix (e.g. 255.255.255.248 or 29)"); PREFIX=$(mask_to_prefix "$m"); [ -n "$PREFIX" ] && break; warn "Not a valid mask. Examples: 255.255.255.248, 255.255.255.0, 29, 24"; done
  say
  say "${B}Step 4 of 4: gateway${N}"
  while :; do GW=$(ask "Gateway address from the provider (e.g. 203.0.113.9)"); valid_ip "$GW" && [ "$GW" != "$NEWIP" ] && break; warn "Not valid (and it can't be the same as the new IP)."; done
  ADDR="$NEWIP/$PREFIX"
  say
else
  NEWIP="${ADDR%/*}"; PREFIX=$(mask_to_prefix "${ADDR#*/}")
  [ "$ADDR" != "$NEWIP" ] && [ -n "$PREFIX" ] || die "-a needs a prefix, e.g. 203.0.113.10/29"
  valid_ip "$NEWIP" || die "bad IP address: $NEWIP"
  valid_ip "$GW" || die "bad gateway: $GW"
  ADDR="$NEWIP/$PREFIX"
fi

OLDCIDRS=$(ip -4 -o addr show dev "$WAN" | awk '{print $4}' | paste -sd' ' -)
OLDIPS=$(for c in $OLDCIDRS; do echo "${c%/*}"; done)

# Back up the current state
{
  echo "### $(date)"; ip addr show dev "$WAN"
  echo "### routes"; ip -4 route show table all | grep -E "dev $WAN|^default"
  echo "### rules"; ip rule show
  echo "### nat"; iptables -t nat -S 2>/dev/null
  echo "### resolv.conf"; cat /etc/resolv.conf
} >"$LOG" 2>&1

say "${B}Please check:${N}"
say "  Internet port : $WAN"
say "  Old IP        : ${OLDCIDRS:-none}"
say "  New IP        : ${B}$ADDR${N}"
say "  Gateway       : ${B}$GW${N}"
say
if [ "$YES" -ne 1 ] && [ "$DRY" -ne 1 ]; then
  a=$(ask "Is this correct? Type yes to apply" "no")
  [[ "$a" =~ ^([Yy]|[Yy][Ee][Ss]|[Jj]|[Jj][Aa])$ ]] || { say "Cancelled. Nothing was changed."; exit 1; }
fi
say
say "Applying..."

# ---------- helpers for the apply phase ----------
# Exact IPv4 match: 10.0.0.2 must not match 10.0.0.20 or 110.0.0.2
ip_re()     { printf '%s' "$1" | sed 's/\./\\./g'; }
has_ip()    { grep -Eq "(^|[^0-9.])$(ip_re "$1")([^0-9.]|\$)"; }
swap_ip()   { local r; r="$(ip_re "$1")"; sed -E "s/(^|[^0-9.])$r([^0-9.]|\$)/\1$2\2/g; s/(^|[^0-9.])$r([^0-9.]|\$)/\1$2\2/g"; }
dns_ok()    { if command -v getent >/dev/null 2>&1; then getent ahosts ui.com >/dev/null 2>&1; else nslookup ui.com >/dev/null 2>&1; fi; }
# Does table name $1 belong to interface $2? (e.g. "201.eth1" -> eth1, not eth10)
tbl_for_if() { awk -v t="$1" -v w="$2" 'BEGIN{n=length(w); l=length(t); s=substr(t,l-n+1);
               if (s==w && (l==n || substr(t,l-n,1) ~ /[^A-Za-z0-9]/)) exit 0; exit 1}'; }

# 0. Find the routing tables this WAN uses BEFORE the old address is removed:
#    removing it can make the kernel drop the routes that tell us which tables to fix.
TABLES=$( {
  ip -4 route show table all 2>/dev/null | awk -v w="$WAN" '
    { dev=""; tbl="main";
      for(i=1;i<=NF;i++){ if($i=="dev")dev=$(i+1); if($i=="table")tbl=$(i+1) }
      if(dev==w && tbl!="local") print tbl }'
  for t in $(ip rule show 2>/dev/null | grep -oE 'lookup [^ ]+' | awk '{print $2}' | sort -u); do
    tbl_for_if "$t" "$WAN" && echo "$t"
  done
  echo main
} | grep -v '^$' | sort -u )

# 1. Stop any DHCP client and any PPPoE session on this WAN
for p in $(pgrep -f "udhcpc.*$WAN|dhclient.*$WAN" 2>/dev/null); do run "kill $p"; done
PPP_IFS=""
for p in $(pgrep -x pppd 2>/dev/null); do
  cmd=$(tr '\0' ' ' </proc/$p/cmdline 2>/dev/null)
  peer=$(echo "$cmd" | awk '{for(i=1;i<NF;i++) if($i=="call"||$i=="file"){print $(i+1); exit}}')
  [ -n "$peer" ] && [ ! -f "$peer" ] && peer="/etc/ppp/peers/$peer"
  if echo " $cmd " | grep -qE "[ =]$WAN[ ]" || { [ -f "$peer" ] && grep -qwE "(nic-)?$WAN" "$peer"; }; then
    for pf in /var/run/ppp*.pid /run/ppp*.pid; do
      [ -f "$pf" ] && [ "$(head -1 "$pf")" = "$p" ] && PPP_IFS="$PPP_IFS $(basename "$pf" .pid)"
    done
    warn "Stopping the old PPPoE session on $WAN (pppd $p)"
    run "kill $p"
  fi
done

# 2. New address
run "ip -4 addr flush dev $WAN"
run "ip link set dev $WAN up"
run "ip -4 addr add $ADDR dev $WAN"

# 3. Default routes in every table this WAN uses (UniFi uses per-WAN tables as well as main).
#    Old defaults on this WAN (or its PPPoE link) are removed first, so they can't win on metric.
#    "onlink" lets this work for /32 addresses where the gateway is outside the subnet.
for t in $TABLES; do
  ip -4 route show default table "$t" 2>/dev/null | while read -r r; do
    d=$(echo "$r" | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    case " $WAN $PPP_IFS " in *" $d "*) run "ip -4 route del $r table $t" ;; esac
  done
  run "ip -4 route replace default via $GW dev $WAN onlink table $t"
done

# 4. NAT rules that name the old IP: replaced IN PLACE (iptables -R), so rule order is kept.
#    Exact match only, so other public IPs in the same range are left alone.
for old in $OLDIPS; do
  [ "$old" = "$NEWIP" ] && continue
  for chain in $(iptables -t nat -S 2>/dev/null | awk '$1=="-A"{print $2}' | sort -u); do
    n=0
    while read -r rule; do
      n=$((n+1))
      printf '%s\n' "$rule" | has_ip "$old" || continue
      spec="${rule#-A $chain }"
      run "iptables -t nat -R $chain $n $(printf '%s\n' "$spec" | swap_ip "$old" "$NEWIP")"
    done < <(iptables -t nat -S "$chain" 2>/dev/null | grep '^-A')
  done
done

# 5. Temporary DNS (edits the real file if /etc/resolv.conf is a symlink, so the link is kept)
RESOLV=$(readlink -f /etc/resolv.conf 2>/dev/null || echo /etc/resolv.conf)
if [ "$DRY" -eq 1 ] || ! dns_ok; then
  for d in ${DNS//,/ }; do
    run "grep -q '^nameserver $d\$' '$RESOLV' || sed -i '1i nameserver $d' '$RESOLV'"
  done
fi

[ "$DRY" -eq 1 ] && { say; say "Test run only. Nothing was changed."; exit 0; }

# 6. Verify
say
say "Testing the connection (wait about 10 seconds)..."
sleep 5
F=0; GWFAIL=0
if ip -4 addr show dev "$WAN" | grep -q "inet $ADDR"; then ok "New IP is set on $WAN"; else bad "New IP is not on $WAN (the gateway may have put the old one back)"; F=1; fi
if ping -c 3 -W 2 -I "$WAN" "$GW" >/dev/null 2>&1; then ok "Provider gateway answers"; else bad "Provider gateway does not answer"; F=1; GWFAIL=1; fi
if ping -c 3 -W 2 1.1.1.1 >/dev/null 2>&1; then ok "Internet works"; else bad "No internet"; F=1; fi
if dns_ok; then ok "Name lookup (DNS) works"; else bad "Name lookup (DNS) does not work"; F=1; fi

# 7. Controller contact (information only: it can take a minute or two)
if [ "$F" -eq 0 ] && command -v mca-cli-op >/dev/null 2>&1; then
  say "Checking contact with the UniFi controller (up to 60 seconds)..."
  CS=""
  for _ in 1 2 3 4 5 6; do
    CS=$(mca-cli-op info 2>/dev/null | grep -E '^\s*Status' | head -1 | sed 's/^\s*//')
    echo "$CS" | grep -qi 'connected' && ! echo "$CS" | grep -qiE 'disconnected|unable' && break
    sleep 10
  done
  if echo "$CS" | grep -qi 'connected' && ! echo "$CS" | grep -qiE 'disconnected|unable'; then
    ok "Controller: ${CS#*:}"
  else
    warn "Controller not confirmed yet (${CS:-no status}). Ask the UniFi admin to check in a few minutes."
  fi
fi

say
if [ "$F" -eq 0 ]; then
  say "${G}${B}Done. The gateway is back on the internet.${N}"
  say "It should show as online in the UniFi controller within 1-2 minutes."
  say "${Y}Important:${N} don't restart the gateway until the controller has the new IP"
  say "settings. Otherwise the old IP comes back."
else
  say "${R}${B}Something didn't work.${N}"
  if [ "$GWFAIL" -eq 1 ]; then
    say "  - Check that the IP, mask and gateway match what the provider gave you."
    say "  - Check that the internet cable is plugged into port $WAN and the provider's box is on."
  fi
  say "  - To undo everything, restart the gateway: type ${B}reboot${N}"
  say "  - Details for support are saved in: $LOG"
fi
exit "$F"
