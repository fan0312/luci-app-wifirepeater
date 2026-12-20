#!/bin/sh
# Test the UCI rendering path (apply_runtime / teardown_runtime / cleanup_all)
# using a tiny stateful uci mock.  Run from the project root:
#   busybox sh tests/test_apply.sh
set -u

. files/usr/share/wifirepeater/common.sh

TMP="$PWD/tests/.tmp-apply"
rm -rf "$TMP"
mkdir -p "$TMP/uci-db" "$TMP/state"
DB="$TMP/uci-db"
WIFIREPEATER_STATE_DIR="$TMP/state"
WIFIREPEATER_STATE_FILE="$WIFIREPEATER_STATE_DIR/state"
WIFIREPEATER_FAIL_FILE="$WIFIREPEATER_STATE_DIR/failtimes"
WIFIREPEATER_CONTROL_FILE="$WIFIREPEATER_STATE_DIR/control"
WIFIREPEATER_PID_FILE="$WIFIREPEATER_STATE_DIR/wifirepeaterd.pid"
# Never invoke the host's network service reload commands during this test.
WIFIREPEATER_WIFI_BIN=/nonexistent/wifi
WIFIREPEATER_NETWORK_INIT=/nonexistent/network
WIFIREPEATER_FIREWALL_INIT=/nonexistent/firewall

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok %s - %s\n' "$PASS" "$1"; }
not_ok() { FAIL=$((FAIL + 1)); printf 'not ok - %s\n' "$1"; }
check() { if [ "$1" = "$2" ]; then ok "$3"; else not_ok "$3 (got [$1], want [$2])"; fi; }

# ---- tiny stateful uci mock -------------------------------------------
uci() {
	[ "${1:-}" = '-q' ] && shift
	local cmd="${1:-}" kv k v f out w
	[ $# -ge 1 ] && shift
	case "$cmd" in
		get)
			f="$DB/$1"
			[ -f "$f" ] || return 1
			cat "$f"
			return 0
			;;
		set)
			kv=$1
			k=${kv%%=*}
			v=${kv#*=}
			printf '%s' "$v" > "$DB/$k"
			return 0
			;;
		delete)
			k=$1
			for f in "$DB/$k" "$DB/$k".*; do
				[ -e "$f" ] && rm -f "$f"
			done
			return 0
			;;
		add_list)
			kv=$1
			k=${kv%%=*}
			v=${kv#*=}
			f="$DB/$k"
			if [ -f "$f" ] && [ -s "$f" ]; then
				printf ' %s' "$v" >> "$f"
			else
				printf '%s' "$v" > "$f"
			fi
			return 0
			;;
		del_list)
			kv=$1
			k=${kv%%=*}
			v=${kv#*=}
			f="$DB/$k"
			[ -f "$f" ] || return 1
			out=''
			for w in $(cat "$f"); do
				[ "$w" = "$v" ] && continue
				[ -z "$out" ] && out=$w || out="$out $w"
			done
			printf '%s' "$out" > "$f"
			return 0
			;;
		commit)
			return 0
			;;
		*)
			return 0
			;;
	esac
}
logger() { :; }
wifi() { :; }
ip() { :; }
iw() { :; }
ubus() { :; }

# Seed configuration.
for kv in \
	'wifirepeater.main.enabled=1' \
	'wifirepeater.main.radio=radio0' \
	'wifirepeater.main.check_interval=10' \
	'wifirepeater.main.failure_threshold=3' \
	'wifirepeater.main.probe_mode=gateway' \
	'wifirepeater.main.probe_timeout=2' \
	'wifirepeater.main.cooldown=60' \
	'wifirepeater.main.retry_wait=30' \
	'wifirepeater.main.settle_delay=6' \
	'wifirepeater.node_high.enabled=1' \
	'wifirepeater.node_high.priority=5' \
	'wifirepeater.node_high.name=High' \
	'wifirepeater.node_high.ssid=HighNet' \
	'wifirepeater.node_high.encryption=psk2' \
	'wifirepeater.node_high.key=12345678' \
	'wireless.radio0=wifi-device' \
	'wireless.radio0.channel=36' \
	'wireless.radio0.disabled=0' \
	'wireless.radio1=wifi-device' \
	'wireless.radio1.channel=6' \
	'wireless.radio1.disabled=0' \
	'wireless.ap_existing=wifi-iface' \
	'wireless.ap_existing.device=radio0' \
	'wireless.ap_existing.mode=ap' \
	'wireless.ap_existing.ssid=LocalAP' \
	'wireless.ap_existing.encryption=psk2' \
	'wireless.ap_existing.key=localpassword' \
	'wireless.ap_existing.network=lan' \
	'wireless.ap_existing.disabled=0' \
	'firewall.@zone[0].name=wan' \
	'firewall.@zone[0].network=wan wan6' \
	'firewall.@zone[0].masq=1'; do
	uci set "$kv"
done

load_config
validate_apply_config || { echo "seed config invalid: $VALIDATION_ERROR" >&2; exit 1; }
apply_runtime node_high || not_ok "apply_runtime returned failure"

check "$(uci get wireless.wifirepeater_sta.device)" "radio0" "STA device option"
check "$(uci get wireless.wifirepeater_sta.network)" "wifirepeater_wan" "STA logical network"
check "$(uci get wireless.wifirepeater_sta.mode)" "sta" "STA mode"
check "$(uci get wireless.wifirepeater_sta.ssid)" "HighNet" "STA ssid"
check "$(uci get wireless.wifirepeater_sta.encryption)" "psk2" "STA encryption"
check "$(uci get wireless.wifirepeater_sta.key)" "12345678" "STA key"
check "$(uci get wireless.wifirepeater_sta.disabled)" "0" "STA enabled"
check "$(uci get wireless.wifirepeater_sta.device)" "radio0" "selected WiFi adapter is written to STA"
[ -f "$DB/wireless.wifirepeater_ap.mode" ] && not_ok "plugin does not create an AP interface" || ok "plugin does not create an AP interface"
check "$(uci get wireless.ap_existing.ssid)" "LocalAP" "existing OpenWrt AP SSID untouched"
check "$(uci get wireless.ap_existing.key)" "localpassword" "existing OpenWrt AP key untouched"
check "$(uci get wireless.ap_existing.network)" "lan" "existing OpenWrt AP network untouched"
check "$(uci get network.wifirepeater_wan.proto)" "dhcp" "uplink network is DHCP"
check "$(uci get wireless.radio0.channel)" "36" "radio channel is not modified by the plugin"
case "$(cat "$DB/firewall.@zone[0].network")" in
	*"wifirepeater_wan"*) ok "uplink added to wan firewall zone" ;;
	*) not_ok "uplink added to wan firewall zone (got $(cat "$DB/firewall.@zone[0].network"))" ;;
esac

# Selecting another WiFi adapter (e.g. a second USB dongle) must move only
# the plugin's own STA to that radio.
uci set 'wifirepeater.main.radio=radio1'
load_config
apply_runtime node_high || not_ok "apply_runtime failed after selecting radio1"
check "$(uci get wireless.wifirepeater_sta.device)" "radio1" "can select another WiFi adapter for relay"
check "$(uci get wireless.radio1.channel)" "6" "radio1 channel is not modified"
check "$(uci get wireless.radio0.channel)" "36" "unselected radio0 channel is not modified"
check "$(uci get wireless.ap_existing.ssid)" "LocalAP" "existing AP on unselected radio stays intact"
check "$(uci get wireless.ap_existing.device)" "radio0" "existing AP remains on its original radio"

uci set 'wifirepeater.main.radio=radio0'
load_config
apply_runtime node_high
check "$(uci get wireless.wifirepeater_sta.device)" "radio0" "switching back to radio0 works"

# Second apply must be idempotent: no duplicate firewall list entry.
apply_runtime node_high
fc=$(cat "$DB/firewall.@zone[0].network")
check "$fc" "wan wan6 wifirepeater_wan" "firewall list not duplicated on re-apply"
check "$(uci get wireless.radio0.channel)" "36" "channel remains untouched after re-apply"

# Teardown removes only our own interface; OpenWrt's AP remains in place.
teardown_runtime
[ -f "$DB/wireless.wifirepeater_sta.ssid" ] && not_ok "STA removed by teardown" || ok "STA removed by teardown"
[ -f "$DB/wireless.ap_existing.ssid" ] && ok "existing OpenWrt AP survives teardown" || not_ok "existing OpenWrt AP survives teardown"
check "$(uci get wireless.ap_existing.ssid)" "LocalAP" "existing AP SSID still intact after teardown"
check "$(uci get wireless.radio0.channel)" "36" "radio channel remains unchanged after teardown"

# Full cleanup removes network/firewall attachments as well.
apply_runtime node_high
cleanup_all
[ -f "$DB/network.wifirepeater_wan.proto" ] && not_ok "cleanup removes uplink network" || ok "cleanup removes uplink network"
case "$(cat "$DB/firewall.@zone[0].network")" in
	*wifirepeater_wan*) not_ok "cleanup removes firewall attachment" ;;
	*) ok "cleanup removes firewall attachment" ;;
esac
check "$(uci get wireless.radio0.channel)" "36" "cleanup leaves radio channel unchanged"
check "$(uci get wireless.ap_existing.ssid)" "LocalAP" "cleanup leaves existing OpenWrt AP untouched"
[ -f "$WIFIREPEATER_STATE_FILE" ] && not_ok "cleanup removes state file" || ok "cleanup removes state file"

printf '# pass=%s fail=%s\n' "$PASS" "$FAIL" >&2
[ "$FAIL" -eq 0 ]
