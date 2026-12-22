#!/usr/bin/env bash
#
# uxg-wan-rescue.sh - change the fixed (static) public WAN IP on a UniFi UXG gateway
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
# Only for a WAN that already uses a fixed IP. A WAN on DHCP or PPPoE is refused:
# the gateway manages those itself, and changing the type must be done in the controller.
#
# Run it as root, or with sudo. The port your SSH connection arrives on is always refused.
#
# Options: bash uxg-wan-rescue.sh -h

usage() {
  cat <<'EOF'
Change the fixed public (WAN) IP on a UniFi UXG gateway that is offline.

  bash uxg-wan-rescue.sh                      asks for everything it needs
  bash uxg-wan-rescue.sh -a 203.0.113.10/29 -g 203.0.113.9 [options]

  -a ip/prefix   new address, e.g. 203.0.113.10/29 or 203.0.113.10/255.255.255.248
  -g gateway     the provider's gateway
  -i port        internet port, e.g. eth1 (default: the current one)
  -d dns[,dns]   temporary DNS servers (default 1.1.1.1,8.8.8.8)
  -n             test only: show what would be done, change nothing
  -y             don't ask for confirmation
  -h             this help

Exit code: 0 = back online, 3 = internet works but DNS does not, anything else = failed.
EOF
}

set -uo pipefail

# Everything runs from main(), called on the last line. When the script is sent over SSH
# ("bash -s"), bash must then have received ALL of it before anything is run, so a broken
# connection can never leave a half-finished change.
main() {

# Commands we start must not read from our stdin (it may be the script itself).
[ -t 0 ] || exec </dev/null

# Non-login SSH sessions may lack the sbin directories. Append (not prepend) them,
# so nothing already on PATH is overridden.
export PATH="${PATH:-/usr/bin:/bin}:/usr/local/sbin:/usr/sbin:/sbin"

# Test hook: lets the test suite point the script at a fake /sys, /proc, /etc and /run.
# Empty on a real gateway.
ROOT="${UXG_RESCUE_ROOT:-}"

WAN=""; ADDR=""; GW=""; DNS="1.1.1.1,8.8.8.8"; DRY=0; YES=0
LOG="${UXG_RESCUE_LOG:-/tmp/uxg-wan-rescue.$(date +%Y%m%d-%H%M%S).log}"
WAIT="${UXG_RESCUE_WAIT:-1}"   # test hook: 0 skips the waits

# ---------- Display helpers ----------
if [ -t 1 ]; then G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'; else G=""; R=""; Y=""; B=""; N=""; fi
say()  { echo "$*"; }
ok()   { echo "  ${G}[OK]${N}   $*"; }
bad()  { echo "  ${R}[FAIL]${N} $*"; }
warn() { echo "  ${Y}[!]${N}    $*"; }
die()  { echo; echo "${R}${B}Stopped:${N} $*" >&2; echo "Nothing more was changed." >&2; exit 1; }
pause() { [ "$WAIT" = "1" ] && sleep "$1"; return 0; }
ask()  { local p="$1" d="${2:-}" a; if [ -n "$d" ]; then read -r -p "$p [$d]: " a; echo "${a:-$d}"; else read -r -p "$p: " a; echo "$a"; fi; }

# Run a command WITHOUT eval (arguments are passed as-is, never interpreted by the shell).
# Output and errors go to the log; a failure is also shown.
run() {
  if [ "$DRY" -eq 1 ]; then echo "  [test] $*"; return 0; fi
  local out rc
  out=$("$@" 2>&1); rc=$?
  { echo "+ $*"; [ -n "$out" ] && echo "$out"; [ "$rc" -ne 0 ] && echo "  (exit code $rc)"; } >>"$LOG"
  [ "$rc" -ne 0 ] && warn "Command failed: $*${out:+ ($out)}"
  return "$rc"
}

# One octet 0-255 without leading zeros (010 would be read as octal by some tools)
OCT='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
valid_ip() { [[ "$1" =~ ^$OCT\.$OCT\.$OCT\.$OCT$ ]]; }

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

ip2int() { local IFS=. a b c d; read -r a b c d <<<"$1"; echo $(( (a<<24) + (b<<16) + (c<<8) + d )); }
# Prints what is wrong with address $1, prefix $2 and gateway $3 together (nothing if OK)
net_problem() {
  [ "$1" = "$3" ] && { echo "the gateway can't be the same as the new IP."; return; }
  [ "$2" -ge 31 ] && return
  local ip gw mask net bc
  ip=$(ip2int "$1"); gw=$(ip2int "$3"); mask=$(( (0xFFFFFFFF << (32 - $2)) & 0xFFFFFFFF ))
  net=$(( ip & mask )); bc=$(( net | (~mask & 0xFFFFFFFF) ))
  if [ $(( gw & mask )) -ne "$net" ]; then echo "the gateway $3 is not in the same network as $1/$2. Check the IP, mask and gateway."
  elif [ "$ip" -eq "$net" ] || [ "$ip" -eq "$bc" ]; then echo "$1 can't be used with this mask (network or broadcast address)."
  elif [ "$gw" -eq "$net" ] || [ "$gw" -eq "$bc" ]; then echo "the gateway $3 can't be used with this mask (network or broadcast address)."; fi
}

# Value after a keyword in a line of "ip" output, e.g. field dev <<< "default via x dev eth1"
field() { awk -v k="$1" '{for(i=1;i<NF;i++) if($i==k){print $(i+1); exit}}'; }

# The current internet port: main-table default route with the lowest metric (same rule as
# the app). -o puts a load-balanced route on one line; its first port is used.
best_default() { awk '/^default/{m=0; d=""; for(i=1;i<NF;i++){if($i=="dev"&&d=="")d=$(i+1); if($i=="metric")m=$(i+1)} if(d!="")print m, d}' | sort -n | awk 'NR==1{print $2}'; }
detect_wan() {
  local d
  d=$(ip -4 -o route show default 2>/dev/null | best_default)
  [ -n "$d" ] || d=$(ip -4 -o route show table all 2>/dev/null | best_default)
  echo "$d"
}

# SSH_CONNECTION of the session this script runs in. sudo removes the variable, so look for
# it in the processes that started us. Other people's SSH sessions are deliberately not
# considered: an old one from the internet must not make the WAN look like the LAN.
own_ssh_connection() {
  [ -n "${SSH_CONNECTION:-}" ] && { echo "$SSH_CONNECTION"; return; }
  local p=$$ v
  while [ "${p:-0}" -gt 1 ]; do
    v=$(tr '\0' '\n' 2>/dev/null <"/proc/$p/environ" | sed -n 's/^SSH_CONNECTION=//p' | head -1)
    [ -n "$v" ] && { echo "$v"; return; }
    p=$(awk '/^PPid:/{print $2}' "/proc/$p/status" 2>/dev/null)
  done
}
# Ports used by our SSH connection: where the client is reached, and the port owning the
# address it connected to.
ssh_devs() {
  local c="" s="" _
  read -r c _ s _ <<<"$(own_ssh_connection)"
  {
    valid_ip "${c:-}" && ip -4 route get "$c" 2>/dev/null | field dev
    valid_ip "${s:-}" && ip -4 -o addr show 2>/dev/null | awk -v a="$s" '{split($4,x,"/"); if(x[1]==a){print $2; exit}}'
  } | sort -u
}

# Prints why a port must NOT be touched (LAN bridge/switch member, or carries an SSH session)
lan_reason() {
  local ifc="$1" i m
  for i in "$ifc" "${ifc%%.*}"; do
    if [ -e "$ROOT/sys/class/net/$i/master" ]; then
      m=$(basename "$(readlink -f "$ROOT/sys/class/net/$i/master")")
      echo "$i is part of $m (a LAN bridge/switch)"; return
    fi
  done
  for i in $(ssh_devs); do
    [ "$i" = "$ifc" ] && { echo "this SSH connection runs over $ifc (that is the LAN side you are plugged into)"; return; }
  done
}

ere() { printf '%s' "$1" | sed 's/[.[\*^$()+?{|]/\\&/g'; }

# PIDs of an IPv4 DHCP client on this exact port (eth1 must not match eth10 or eth1.100)
wan_dhcp_pids() {
  local p w
  for p in $(pgrep -x udhcpc 2>/dev/null; pgrep -x dhclient 2>/dev/null); do
    w=$(tr '\0' '\n' <"$ROOT/proc/$p/cmdline" 2>/dev/null) || continue
    grep -qx -- '-6' <<<"$w" && continue
    grep -qxE -- "(-i)?$(ere "$1")" <<<"$w" && echo "$p"
  done
}

# PIDs of a PPPoE session (pppd) running over this exact port
wan_ppp_pids() {
  local p w peer
  for p in $(pgrep -x pppd 2>/dev/null); do
    w=$(tr '\0' '\n' <"$ROOT/proc/$p/cmdline" 2>/dev/null) || continue
    peer=$(awk 'prev=="call"||prev=="file"{print; exit} {prev=$0}' <<<"$w")
    [ -n "$peer" ] && [ ! -f "$ROOT$peer" ] && peer="/etc/ppp/peers/$peer"
    if grep -qxE -- "(nic-)?$(ere "$1")" <<<"$w" || { [ -n "$peer" ] && [ -f "$ROOT$peer" ] && grep -qwE -- "(nic-)?$(ere "$1")" "$ROOT$peer"; }; then
      echo "$p"
    fi
  done
}

# Stop if this port is not a fixed-IP WAN that is safe to change
check_port() {
  local why
  case "$1" in
    br*|switch*) echo "'$1' is a LAN bridge, not the internet port." ; return 1 ;;
    ppp*) echo "the internet connection uses PPPoE ($1). This tool only changes a fixed IP; switching type must be done in the UniFi controller."; return 1 ;;
  esac
  ip link show "$1" >/dev/null 2>&1 || { echo "port '$1' does not exist."; return 1; }
  why=$(lan_reason "$1"); [ -n "$why" ] && { echo "$why. Changing it would cut the connection to the gateway."; return 1; }
  [ -n "$(wan_dhcp_pids "$1")" ] && { echo "port $1 gets its IP automatically (DHCP). It does not need a new fixed IP: it picks up an address by itself when the line works. To switch it to a fixed IP, change it in the UniFi controller."; return 1; }
  [ -n "$(wan_ppp_pids "$1")" ] && { echo "port $1 uses PPPoE. This tool only changes a fixed IP; switching type must be done in the UniFi controller."; return 1; }
  return 0
}

# ---------- Parse options (advanced mode) ----------
while getopts "i:a:g:d:nyh" o; do
  case "$o" in
    i) WAN="$OPTARG" ;; a) ADDR="$OPTARG" ;; g) GW="$OPTARG" ;;
    d) DNS="$OPTARG" ;; n) DRY=1 ;; y) YES=1 ;;
    h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

for d in ${DNS//,/ }; do valid_ip "$d" || die "bad DNS server: $d"; done

[ "$(id -u)" -eq 0 ] || die "this must be run as root (log in as root, or run it with sudo)."

# ---------- Wizard ----------
INTERACTIVE=0
[ -z "$ADDR" ] || [ -z "$GW" ] && INTERACTIVE=1

if [ "$INTERACTIVE" -eq 1 ]; then
  [ -t 0 ] || die "no keyboard input. Connect with 'ssh -t root@<gateway-ip>' and run the script again."
  clear 2>/dev/null
  say "${B}=== UniFi gateway: change public IP ===${N}"
  say
  say "This changes the fixed internet (WAN) IP address on this gateway, so it can"
  say "get back online. You need the new details from the internet provider:"
  say "  - the new IP address"
  say "  - the subnet mask (e.g. 255.255.255.248) or prefix (e.g. /29)"
  say "  - the gateway address"
  say
  say "Nothing changes until you confirm at the end."
  say
fi

# Step 1: which port is the internet port?
DETECTED=$(detect_wan)

if [ -z "$WAN" ] && [ "$INTERACTIVE" -eq 1 ]; then
  say "${B}Step 1 of 4: internet port${N}"
  mapfile -t IFACES < <(ip -o link show | awk -F': ' '{print $2}' | cut -d@ -f1 | grep -E '^eth[0-9]+(\.[0-9]+)?$|^sfp' )
  [ "${#IFACES[@]}" -gt 0 ] || die "couldn't find any network ports."
  i=1; DEFNUM=""
  for ifc in "${IFACES[@]}"; do
    st=$(cat "$ROOT/sys/class/net/$ifc/operstate" 2>/dev/null)
    ips=$(ip -4 -o addr show dev "$ifc" 2>/dev/null | awk '{print $4}' | paste -sd, -)
    mark=""
    [ -n "$(lan_reason "$ifc")" ] && mark="  (LAN - can't be used)"
    [ "$ifc" = "$DETECTED" ] && { mark="  <-- current internet port"; DEFNUM=$i; }
    printf "  %d) %-10s cable:%-5s IP: %s%s\n" "$i" "$ifc" "${st:-?}" "${ips:--}" "$mark"
    i=$((i+1))
  done
  [ -z "$DEFNUM" ] && warn "Couldn't detect the internet port. Pick it yourself, and make sure it is NOT the LAN port."
  while :; do
    n=$(ask "Pick the internet port (number)" "$DEFNUM")
    if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le "${#IFACES[@]}" ]; then
      WAN="${IFACES[$((n-1))]}"
      why=$(check_port "$WAN") && break
      warn "$why"; WAN=""
    else
      warn "Type one of the numbers in the list."
    fi
  done
  say
elif [ -z "$WAN" ]; then
  WAN="$DETECTED"; [ -n "$WAN" ] || die "couldn't work out the internet port. Give it with -i (e.g. -i eth1)."
fi
why=$(check_port "$WAN") || die "$why"

# Steps 2-4: address, mask, gateway
if [ "$INTERACTIVE" -eq 1 ]; then
  while :; do
    say "${B}Step 2 of 4: new IP address${N}"
    while :; do NEWIP=$(ask "New IP address (e.g. 203.0.113.10)"); valid_ip "$NEWIP" && break; warn "That isn't a valid IP address. Use four numbers with dots."; done
    say
    say "${B}Step 3 of 4: subnet mask${N}"
    while :; do m=$(ask "Subnet mask or prefix (e.g. 255.255.255.248 or 29)"); PREFIX=$(mask_to_prefix "$m"); [ -n "$PREFIX" ] && break; warn "Not a valid mask. Examples: 255.255.255.248, 255.255.255.0, 29, 24"; done
    say
    say "${B}Step 4 of 4: gateway${N}"
    while :; do GW=$(ask "Gateway address from the provider (e.g. 203.0.113.9)"); valid_ip "$GW" && break; warn "That isn't a valid IP address. Use four numbers with dots."; done
    why=$(net_problem "$NEWIP" "$PREFIX" "$GW"); [ -z "$why" ] && break
    say; warn "These don't fit together: $why"; warn "Please type them again."; say
  done
  say
else
  NEWIP="${ADDR%/*}"; PREFIX=$(mask_to_prefix "${ADDR#*/}")
  [ "$ADDR" != "$NEWIP" ] && [ -n "$PREFIX" ] || die "-a needs a prefix, e.g. 203.0.113.10/29"
  valid_ip "$NEWIP" || die "bad IP address: $NEWIP"
  valid_ip "$GW" || die "bad gateway: $GW"
  why=$(net_problem "$NEWIP" "$PREFIX" "$GW"); [ -z "$why" ] || die "$why"
fi
ADDR="$NEWIP/$PREFIX"

# The first address on the port is the one being replaced. Extra public IPs are kept.
OLDCIDR=""; OLDIP=""; EXTRA=""
for c in $(ip -4 -o addr show dev "$WAN" | awk '{print $4}'); do
  if [ -z "$OLDCIDR" ]; then OLDCIDR="$c"; OLDIP="${c%/*}"
  elif [ "${c%/*}" != "$NEWIP" ]; then EXTRA="$EXTRA $c"; fi
done
RESOLV=$(readlink -f "$ROOT/etc/resolv.conf" 2>/dev/null || echo "$ROOT/etc/resolv.conf")

# Back up the current state
{
  echo "### $(date)"; ip addr show dev "$WAN"
  echo "### routes"; ip -4 route show table all | grep -E "dev $WAN|^default"
  echo "### rules"; ip rule show
  echo "### nat"; iptables -t nat -S 2>/dev/null
  echo "### resolv.conf ($RESOLV)"; cat "$RESOLV" 2>/dev/null
} >"$LOG" 2>&1

say "${B}Please check:${N}"
say "  Internet port : $WAN"
say "  Old IP        : ${OLDCIDR:-none}"
say "  New IP        : ${B}$ADDR${N}"
say "  Gateway       : ${B}$GW${N}"
if [ -n "$EXTRA" ]; then
  say "  Extra IPs     :$EXTRA (kept)"
  warn "This port has more than one public IP. Only $OLDCIDR is replaced. The extra ones, and"
  warn "port forwards to them, are left as they are and may stop working. Tell the UniFi admin."
fi
say
if [ "$YES" -ne 1 ] && [ "$DRY" -ne 1 ]; then
  a=$(ask "Is this correct? Type yes to apply" "no")
  [[ "$a" =~ ^([Yy]|[Yy][Ee][Ss]|[Jj]|[Jj][Aa])$ ]] || { say "Cancelled. Nothing was changed."; exit 1; }
fi
say
say "Applying..."

# ---------- helpers for the apply phase ----------
# Exact IPv4 match: 10.0.0.2 must not match 10.0.0.20 or 110.0.0.2
has_ip()  { grep -Eq "(^|[^0-9.])$(ere "$1")([^0-9.]|\$)"; }
swap_ip() { local r; r="$(ere "$1")"; sed -E "s/(^|[^0-9.])$r([^0-9.]|\$)/\1$2\2/g; s/(^|[^0-9.])$r([^0-9.]|\$)/\1$2\2/g"; }
# Run with a time limit if "timeout" exists (a dead DNS server can otherwise hang for 30 s)
limit()   { local s="$1"; shift; if command -v timeout >/dev/null 2>&1; then timeout "$s" "$@"; else "$@"; fi; }
connected() { grep -qi 'connected' <<<"$1" && ! grep -qiE 'disconnected|unable' <<<"$1"; }
dns_ok()  { if command -v getent >/dev/null 2>&1; then limit 5 getent ahosts ui.com >/dev/null 2>&1; else limit 5 nslookup ui.com >/dev/null 2>&1; fi; }
# Does table name $1 belong to interface $2? (e.g. "201.eth1" -> eth1, not eth10)
tbl_for_if() { awk -v t="$1" -v w="$2" 'BEGIN{n=length(w); l=length(t); s=substr(t,l-n+1);
               if (s==w && (l==n || substr(t,l-n,1) ~ /[^A-Za-z0-9]/)) exit 0; exit 1}'; }
# Replace NAT rule number $2 in chain $1 with the rule text in $3.
# xargs splits the text like iptables-save quotes it, but never runs $(...) or `...` in it.
nat_replace() { printf '%s\n' "$3" | xargs iptables -t nat -R "$1" "$2"; }
# Put "nameserver $2" first in file $1. Works on an empty or missing file, and keeps a symlink.
add_ns() {
  local f="$1" tmp rc
  grep -qx "nameserver $2" "$f" 2>/dev/null && return 0
  tmp=$(mktemp) || return 1
  { echo "nameserver $2"; cat "$f" 2>/dev/null; } >"$tmp" && cat "$tmp" >"$f"; rc=$?
  rm -f "$tmp"; return "$rc"
}

# Losing the SSH connection from here on must not stop the change halfway.
[ "$DRY" -eq 1 ] || trap '' HUP PIPE

# 1. Policy rules that name the old IP ("from <old ip> lookup <table>"), and the tables that
#    may need a new default route. Found BEFORE the old address is removed: removing it
#    makes the kernel drop the routes that tell us this.
RULES=""
if [ -n "$OLDIP" ] && [ "$OLDIP" != "$NEWIP" ]; then
  RULES=$(ip rule show 2>/dev/null | awk -v o="$OLDIP" '{p=$0; sub(/:.*/,"",p); r=$0; sub(/^[0-9]+:[ \t]*/,"",r); sub(/[ \t]+$/,"",r);
           k="from " o " "; if (substr(r,1,length(k))==k) print p "|" r}')
fi
#    Only tables with a DEFAULT route through this port (or that belong to it by name or by
#    policy rule), plus main. Another WAN's table may mention our port in other routes.
TABLES=$( {
  ip -4 -o route show table all 2>/dev/null | awk -v w="$WAN" '
    /^default/ { hit=0; tbl="main";
      for(i=1;i<NF;i++){ if($i=="dev"&&$(i+1)==w)hit=1; if($i=="table")tbl=$(i+1) }
      if(hit) print tbl }'
  for t in $(ip rule show 2>/dev/null | grep -oE 'lookup [^ ]+' | awk '{print $2}' | sort -u); do
    tbl_for_if "$t" "$WAN" && echo "$t"
  done
  printf '%s\n' "$RULES" | sed -n 's/.*lookup \([^ ]*\).*/\1/p'
  echo main
} | grep -v '^$' | grep -vx local | sort -u )

# 2. Remove the old default routes on this port and plan the new ones in NEWROUTES
#    ("table|add or replace|route"). The metric is kept, so a backup WAN stays a backup.
#    In a load-balanced route only our part is changed.
NEWROUTES=()
for t in $TABLES; do
  found=0; other=""
  while read -r r; do
    case "$r" in default*) ;; *) continue ;; esac
    met=$(field metric <<<"$r")
    if [[ "$r" == *nexthop* ]]; then
      hops=$(awk -v w="$WAN" -v g="$GW" '
        function out() { if (dev=="") return; if (dev==w) { via=g; on=" onlink"; hit=1 }
          s=s " nexthop" (via!="" ? " via " via : "") " dev " dev " weight " (wt!="" ? wt : 1) on }
        { for(i=1;i<=NF;i++) {
            if($i=="nexthop"){ out(); via=dev=wt=on="" }
            else if($i=="via") via=$(i+1); else if($i=="dev") dev=$(i+1)
            else if($i=="weight") wt=$(i+1); else if($i=="onlink") on=" onlink" }
          out(); if(hit) print s }' <<<"$r")
      if [ -n "$hops" ]; then NEWROUTES+=("$t|replace|${met:+metric $met}$hops"); found=1; continue; fi
    elif [ "$(field dev <<<"$r")" = "$WAN" ]; then
      via=$(field via <<<"$r")
      run ip -4 route del default ${via:+via "$via"} dev "$WAN" ${met:+metric "$met"} table "$t"
      NEWROUTES+=("$t|add|via $GW dev $WAN onlink${met:+ metric $met}"); found=1; continue
    fi
    [ "${met:-0}" -ge "${other:-0}" ] && other="${met:-0}"
  done < <(ip -4 -o route show default table "$t" 2>/dev/null)
  # No default through this port: add one, but never ahead of another WAN's route
  [ "$found" -eq 1 ] || NEWROUTES+=("$t|add|via $GW dev $WAN onlink${other:+ metric $((other+100))}")
done

# 3. New address first (so it is the one used for outgoing traffic), then the extra ones
run ip -4 addr flush dev "$WAN"
run ip link set dev "$WAN" up
run ip -4 addr add "$ADDR" dev "$WAN"
for c in $EXTRA; do run ip -4 addr add "$c" dev "$WAN"; done

# 4. New default routes. "onlink" lets this work for /32 addresses, where the gateway is
#    outside the subnet.
for r in "${NEWROUTES[@]}"; do
  IFS='|' read -r t op spec <<<"$r"
  read -ra args <<<"$spec"
  if [ "$op" = replace ]; then run ip -4 route replace default table "$t" "${args[@]}"   # "nexthop" must come last
  else run ip -4 route add default "${args[@]}" table "$t"; fi
done

# 5. Policy rules "from <old ip> lookup X" -> "from <new ip> lookup X", same priority
while IFS='|' read -r prio rule; do
  [ -n "$prio" ] || continue
  if [[ "$rule" =~ ^from\ ([0-9.]+)\ lookup\ ([^ ]+)$ ]]; then
    # Delete exactly this rule: several rules can share a priority
    run ip rule del from "${BASH_REMATCH[1]}" lookup "${BASH_REMATCH[2]}" priority "$prio"
    run ip rule add from "$NEWIP" lookup "${BASH_REMATCH[2]}" priority "$prio"
  else
    warn "Policy rule not changed (unknown form): $prio: $rule"
  fi
done <<<"$RULES"

# 6. NAT rules that name the old IP: replaced IN PLACE (iptables -R), so rule order is kept.
#    Exact match only, so other public IPs in the same range are left alone.
for old in $OLDIP; do
  [ "$old" = "$NEWIP" ] && continue
  for chain in $(iptables -t nat -S 2>/dev/null | awk '$1=="-A"{print $2}' | sort -u); do
    n=0
    while read -r rule; do
      n=$((n+1))
      printf '%s\n' "$rule" | has_ip "$old" || continue
      spec=$(printf '%s\n' "${rule#-A "$chain" }" | swap_ip "$old" "$NEWIP")
      if [ "$DRY" -eq 1 ]; then echo "  [test] iptables -t nat -R $chain $n $spec"
      else run nat_replace "$chain" "$n" "$spec"; fi
    done < <(iptables -t nat -S "$chain" 2>/dev/null | grep '^-A')
  done
done

# 7. Forget open connections that used the old IP (only those; the LAN/SSH side is untouched)
if command -v conntrack >/dev/null 2>&1; then
  for old in $OLDIP; do
    [ "$old" = "$NEWIP" ] && continue
    if [ "$DRY" -eq 1 ]; then echo "  [test] conntrack -D --orig-src $old ; conntrack -D --reply-dst $old"
    else conntrack -D --orig-src "$old" >/dev/null 2>&1; conntrack -D --reply-dst "$old" >/dev/null 2>&1; fi
  done
fi

# 8. Temporary DNS (only if names don't resolve). Added in the order given.
if [ "$DRY" -eq 1 ] || ! dns_ok; then
  for d in $(printf '%s\n' ${DNS//,/ } | tac); do
    run add_ns "$RESOLV" "$d"
  done
fi

trap - HUP PIPE

[ "$DRY" -eq 1 ] && { say; say "Test run only. Nothing was changed."; exit 0; }

# ---------- Verify ----------
say
say "Testing the connection (about 20 seconds)..."
pause 5
F=0; GWFAIL=0; NET=0; DNSFAIL=0
if ping -c 3 -W 2 -I "$WAN" "$GW" >/dev/null 2>&1; then ok "Provider gateway answers"
else warn "Provider gateway does not answer ping (some providers block this)"; GWFAIL=1; fi
if ping -c 3 -W 2 -I "$WAN" 1.1.1.1 >/dev/null 2>&1; then ok "Internet works through $WAN"; NET=1
else bad "No internet through $WAN"; F=1; fi
if dns_ok; then ok "Name lookup (DNS) works"; else warn "Name lookup (DNS) does not work yet"; DNSFAIL=1; fi
# Check again after a while: if the gateway's own service put the old settings back, say so.
pause 10
if grep -Fq "inet $ADDR " <<<"$(ip -4 addr show dev "$WAN")"; then ok "New IP is still set on $WAN"
else bad "The new IP is gone from $WAN: the gateway put its old settings back"; F=1; fi

# Controller contact (information only: it can take a minute or two)
if [ "$NET" -eq 1 ] && command -v mca-cli-op >/dev/null 2>&1; then
  say "Checking contact with the UniFi controller (up to about 60 seconds)..."
  CS=""; INFO=""
  for k in 1 2 3 4 5 6; do
    say "  checking controller ($k/6)..."
    INFO=$(limit 8 mca-cli-op info 2>/dev/null)
    CS=$(printf '%s\n' "$INFO" | grep -E '^[[:space:]]*Status' | head -1 | sed 's/^[[:space:]]*//')
    connected "$CS" && break
    [ "$k" -lt 6 ] && pause 10
  done
  URL=$(printf '%s\n' "$INFO" | grep -iE '^[[:space:]]*inform' | head -1 | sed 's/^[[:space:]]*//')
  [ -n "$URL" ] && say "  $URL"
  if connected "$CS"; then
    ok "Controller: ${CS#*:}"
  else
    warn "Controller not confirmed yet (${CS:-no status}). Ask the UniFi admin to check in a few minutes."
    warn "If it stays offline, check that the controller allows the new IP (firewall/allowlist)."
  fi
fi

say
if [ "$F" -eq 0 ] && [ "$DNSFAIL" -eq 1 ]; then
  say "${Y}${B}The new IP works, but name lookup (DNS) does not.${N}"
  say "  - Do NOT undo the change. Wait a few minutes and see if the gateway comes online."
  say "  - If it doesn't, ask the UniFi admin to check the DNS servers for this WAN."
elif [ "$F" -eq 0 ]; then
  say "${G}${B}Done. The gateway is back on the internet.${N}"
  say "It should show as online in the UniFi controller within 1-2 minutes."
  say "${Y}Important:${N} don't restart the gateway until the controller has the new IP"
  say "settings. Otherwise the old IP comes back."
else
  say "${R}${B}Something didn't work.${N}"
  if [ "$GWFAIL" -eq 1 ] && [ "$NET" -eq 0 ]; then
    say "  - Check that the IP, mask and gateway match what the provider gave you."
    say "  - Check that the internet cable is plugged into port $WAN and the provider's box is on."
  fi
  say "  - To undo everything, restart the gateway: type ${B}reboot${N}"
fi
say "Details for support are saved on the gateway in: $LOG"
[ "$F" -eq 0 ] && [ "$DNSFAIL" -eq 1 ] && exit 3
exit "$F"
}

main "$@"
