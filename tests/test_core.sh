#!/bin/sh
# POSIX shell tests for the pure logic in common.sh.
# Run from the project root with: busybox sh tests/test_core.sh
set -u

. files/usr/share/wifirepeater/common.sh

TMP="$PWD/tests/.tmp"
rm -rf "$TMP"
mkdir -p "$TMP"
WIFIREPEATER_STATE_DIR="$TMP/state"
WIFIREPEATER_STATE_FILE="$WIFIREPEATER_STATE_DIR/state"
WIFIREPEATER_FAIL_FILE="$WIFIREPEATER_STATE_DIR/failtimes"
WIFIREPEATER_CONTROL_FILE="$WIFIREPEATER_STATE_DIR/control"
WIFIREPEATER_PID_FILE="$WIFIREPEATER_STATE_DIR/wifirepeaterd.pid"
mkdir -p "$WIFIREPEATER_STATE_DIR"
UCI_LOG="$TMP/uci.log"
: > "$UCI_LOG"

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok %s - %s\n' "$PASS" "$1"; }
not_ok() { FAIL=$((FAIL + 1)); printf 'not ok - %s\n' "$1"; }
check() { # check <actual> <expected> <name>
	if [ "$1" = "$2" ]; then ok "$3"; else not_ok "$3 (got [$1], want [$2])"; fi
}

# ---- uci mock ----------------------------------------------------------
uci() {
	if [ "${1:-}" = '-q' ] && [ "${2:-}" = 'show' ] && [ "${3:-}" = 'wifirepeater' ]; then
		cat <<'EOF'
wifirepeater.main=wifirepeater
wifirepeater.node_high=node
wifirepeater.node_low=node
wifirepeater.node_disabled=node
wifirepeater.node_bad=node
EOF
		return 0
	fi
	if [ "${1:-}" = '-q' ] && [ "${2:-}" = 'get' ]; then
		case "${3:-}" in
			wifirepeater.main.enabled) echo 1 ;;
			wifirepeater.main.radio) echo radio0 ;;
			wifirepeater.main.check_interval) echo 10 ;;
			wifirepeater.main.failure_threshold) echo 3 ;;
			wifirepeater.main.probe_mode) echo gateway ;;
			wifirepeater.main.probe_timeout) echo 2 ;;
			wifirepeater.main.cooldown) echo 60 ;;
			wifirepeater.main.retry_wait) echo 30 ;;
			wifirepeater.main.settle_delay) echo 6 ;;
			wifirepeater.node_high.enabled) echo 1 ;;
			wifirepeater.node_high.priority) echo 5 ;;
			wifirepeater.node_high.name) echo High ;;
			wifirepeater.node_high.ssid) echo HighNet ;;
			wifirepeater.node_high.encryption) echo psk2 ;;
			wifirepeater.node_high.key) echo 12345678 ;;
			wifirepeater.node_low.enabled) echo 1 ;;
			wifirepeater.node_low.priority) echo 10 ;;
			wifirepeater.node_low.name) echo Low ;;
			wifirepeater.node_low.ssid) echo LowNet ;;
			wifirepeater.node_low.encryption) echo none ;;
			wifirepeater.node_disabled.enabled) echo 0 ;;
			wifirepeater.node_disabled.priority) echo 1 ;;
			wifirepeater.node_disabled.ssid) echo DisabledNet ;;
			wifirepeater.node_disabled.encryption) echo none ;;
			wifirepeater.node_bad.enabled) echo 1 ;;
			wifirepeater.node_bad.priority) echo 1 ;;
			wifirepeater.node_bad.name) echo Bad ;;
			wifirepeater.node_bad.ssid) echo BadNet ;;
			wifirepeater.node_bad.encryption) echo psk2 ;;
			wifirepeater.node_bad.key) echo short ;;
			wireless.radio0) echo wifi-device ;;
			wireless.radio0.channel) echo auto ;;
			wireless.radio0.disabled) echo 0 ;;
			*) return 1 ;;
		esac
		return 0
	fi
	printf '%s\n' "$*" >> "$UCI_LOG"
	return 0
}
logger() { :; }

load_config
check "$CFG_ENABLED" "1" "load main enabled"
check "$CFG_RADIO" "radio0" "load main radio"
check "$CFG_CHECK_INTERVAL" "10" "load numeric setting"
check "$CFG_FAILURE_THRESHOLD" "3" "load failure threshold"

# ---- validation and ordering ------------------------------------------
valid_node_ref '@node[0]' && ok "anonymous LuCI node section reference accepted" || not_ok "anonymous LuCI node section reference accepted"
valid_node_ref 'node_high' && ok "named node section reference accepted" || not_ok "named node section reference accepted"
valid_node_ref '@node[x]' && not_ok "malformed anonymous node reference rejected" || ok "malformed anonymous node reference rejected"
check "$(node_internal_id node_high)" "node_high" "named node internal id is its own id"
check "$(node_canonical_ref node_high)" "node_high" "canonical node reference keeps named nodes"
if node_canonical_ref node_missing >/dev/null 2>&1; then not_ok "unknown canonical node rejected"; else ok "unknown canonical node rejected"; fi

node_is_valid node_high && ok "valid psk2 node" || not_ok "valid psk2 node"
node_is_valid node_low && ok "valid open node" || not_ok "valid open node"
node_is_valid node_disabled && not_ok "disabled node is not a valid node" || ok "disabled node is not a valid node"
node_is_valid node_bad && not_ok "short key rejected" || ok "short key rejected"

order=$(node_order | tr '\n' ' ')
check "$order" "node_high node_low " "node_order sorts priority and filters invalid/disabled"
first=$(first_valid_node)
check "$first" "node_high" "first_valid_node returns highest priority"

# ---- cooldown and candidate selection ---------------------------------
rm -f "$WIFIREPEATER_FAIL_FILE"
failtime_set node_high 1000
check "$(failtime_get node_high)" "1000" "failtime_set/get"
check "$(cooldown_remaining node_high 1010)" "50" "cooldown_remaining mid-cooldown"
check "$(cooldown_remaining node_high 2000)" "0" "cooldown expires"
cand=$(choose_candidate 1010 "" ); check "$cand" "node_low" "choose_candidate skips cooling node"
cand=$(choose_candidate 2000 ""); check "$cand" "node_high" "choose_candidate returns highest when cool"
cand=$(choose_candidate 1010 node_low); [ -z "$cand" ] && ok "choose_candidate returns none when all skipped" || not_ok "choose_candidate returns none when all skipped (got $cand)"
failtime_set node_low 1010
failtime_clear node_high
check "$(failtime_get node_high)" "0" "failtime_clear removes one node"
check "$(failtime_get node_low)" "1010" "failtime_clear leaves other node"
failtime_clear_all
check "$(failtime_get node_low)" "0" "failtime_clear_all"

# ---- apply validation -------------------------------------------------
validate_apply_config && ok "apply config valid" || not_ok "apply config valid (error $VALIDATION_ERROR)"
CFG_RADIO=bad.radio
if validate_apply_config; then not_ok "invalid radio rejected"; else check "$VALIDATION_ERROR" "radio_missing" "invalid radio rejected"; fi
CFG_RADIO=radio0

# ---- state transitions / runtime key ----------------------------------
load_state
check "$ST_STATE" "disabled" "default state is disabled"
k1=$(runtime_key_for node_high)
k2=$(runtime_key_for node_high)
check "$k1" "$k2" "runtime key is deterministic"
CFG_RADIO=radio1
k3=$(runtime_key_for node_high)
[ "$k1" != "$k3" ] && ok "runtime key changes with selected WiFi adapter" || not_ok "runtime key changes with selected WiFi adapter"
CFG_RADIO=radio0

# ---- optional status LED ----------------------------------------------
WIFIREPEATER_LED_DIR="$TMP/leds"
WIFIREPEATER_LED_FILE="$WIFIREPEATER_STATE_DIR/led"
mkdir -p "$WIFIREPEATER_LED_DIR/testled"
printf '0\n' > "$WIFIREPEATER_LED_DIR/testled/brightness"
printf '1\n' > "$WIFIREPEATER_LED_DIR/testled/max_brightness"
printf 'none default [timer]\n' > "$WIFIREPEATER_LED_DIR/testled/trigger"
CFG_ENABLED=1
CFG_STATUS_LED=testled
status_led_sync connected
check "$(cat "$WIFIREPEATER_LED_DIR/testled/brightness")" "1" "status LED lights when connected"
check "$(cat "$WIFIREPEATER_LED_DIR/testled/trigger")" "none" "status LED trigger is taken over"
[ -f "$WIFIREPEATER_LED_FILE" ] && ok "status LED original state is saved" || not_ok "status LED original state is saved"
status_led_sync connecting
check "$(cat "$WIFIREPEATER_LED_DIR/testled/brightness")" "0" "status LED turns off while not connected"
CFG_STATUS_LED=''
status_led_sync connecting
check "$(cat "$WIFIREPEATER_LED_DIR/testled/trigger")" "timer" "status LED original trigger is restored"
check "$(cat "$WIFIREPEATER_LED_DIR/testled/brightness")" "0" "status LED original brightness is restored"
[ -f "$WIFIREPEATER_LED_FILE" ] && not_ok "status LED marker is removed after restore" || ok "status LED marker is removed after restore"

# ---- JSON status ------------------------------------------------------
iw() {
	if [ "$#" -eq 3 ] && [ "$1" = 'dev' ] && [ "$3" = 'link' ]; then
		printf 'Connected to 44:f7:70:b3:b9:cf (on wlan0)\n\tSSID: HighNet\n\tsignal: -47 dBm\n'
	fi
}
ubus() { printf '{"device":"wlan0","l3_device":"wlan0"}\n'; }
jsonfilter() {
	case "$*" in
		*'@.l3_device'*) printf 'wlan0\n' ;;
		*'@.device'*) printf 'wlan0\n' ;;
		*) return 1 ;;
	esac
}
echo $$ > "$WIFIREPEATER_PID_FILE"
ST_STATE=connected
ST_NODE=node_high
ST_FAILS=0
ST_LAST_PROBE=1700000000
ST_LAST_SWITCH=1699999999
ST_REASON=node_offline
ST_ERROR=''
ST_APPLIED_KEY=abc123
save_state
print_status_json > "$TMP/status.json"
# Output the JSON to the caller for validation by tests/check_status.js.
cat "$TMP/status.json"

printf '# pass=%s fail=%s\n' "$PASS" "$FAIL" >&2
[ "$FAIL" -eq 0 ]
