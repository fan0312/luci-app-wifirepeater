#!/bin/sh
# Test the scan JSON wrapper with mocked uci/ubus/jsonfilter.
# Run from the project root with: busybox sh tests/test_scan.sh
set -u

. files/usr/share/wifirepeater/common.sh

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok %s - %s\n' "$PASS" "$1"; }
not_ok() { FAIL=$((FAIL + 1)); printf 'not ok - %s\n' "$1"; }
check() { if [ "$1" = "$2" ]; then ok "$3"; else not_ok "$3 (got [$1], want [$2])"; fi; }

SCAN_FAIL=0

uci() {
	local last
	for last in "$@"; do :; done
	case "$last" in
		wireless.radio2) printf 'wifi-device\n' ;;
		wireless.radio2.disabled) printf '0\n' ;;
		wireless.radio0) printf 'wifi-device\n' ;;
		wireless.radio0.disabled) printf '1\n' ;;
		wireless.radio4) printf 'wifi-device\n' ;;
		wireless.radio4.disabled) printf '0\n' ;;
		*) return 1 ;;
	esac
}

ubus() {
	case "$*" in
		'call network.wireless status')
			cat <<'EOF'
{"radio0":{"interfaces":[]},"radio2":{"interfaces":[{"section":"wifinet2","ifname":"wlan2"}]},"radio3":{"interfaces":[{"section":"x","ifname":"wlan3"}]}}
EOF
			;;
		'call iwinfo scan {"device":"wlan2"}')
			if [ "$SCAN_FAIL" = '1' ]; then return 1; fi
			cat <<'EOF'
{"results":[{"ssid":"Example","bssid":"AA:BB:CC:DD:EE:FF","signal":-50,"channel":36,"band":5,"encryption":{"enabled":true,"wpa":[2],"authentication":["psk"],"ciphers":["ccmp"]}}]}
EOF
			;;
		*) return 1 ;;
	esac
}

jsonfilter() {
	case "$*" in
		*"radio2"*) printf 'wlan2\n' ;;
		*"radio3"*) printf 'wlan3\n' ;;
		*) return 1 ;;
	esac
}

check "$(scan_get_ifname radio2)" "wlan2" "scan_get_ifname parses network.wireless status"
if scan_get_ifname radio0 >/dev/null; then not_ok "radio without interface yields no ifname"; else ok "radio without interface yields no ifname"; fi
check "$(scan_get_device radio2)" "wlan2" "scan_get_device prefers an existing interface"

out=$(scan_wifi_json radio2)
echo "$out" | grep -q '"ssid":"Example"' && ok "scan returns iwinfo results JSON" || not_ok "scan returns iwinfo results JSON"
echo "$out" | grep -q '"authentication":\["psk"\]' && ok "scan passes encryption details through" || not_ok "scan passes encryption details through"

err=$(scan_wifi_json radio0)
check "$err" '{"error":"radio_disabled"}' "disabled radio is reported"
err=$(scan_wifi_json radio9)
check "$err" '{"error":"radio_missing"}' "missing radio is reported"
err=$(scan_wifi_json radio4)
check "$err" '{"error":"no_device"}' "enabled radio without interface or phy is reported"
err=$(scan_wifi_json bad.radio)
check "$err" '{"error":"invalid_radio"}' "invalid radio id is rejected"

SCAN_FAIL=1
err=$(scan_wifi_json radio2)
check "$err" '{"error":"scan_failed"}' "failed ubus scan is reported"
SCAN_FAIL=0

printf '# pass=%s fail=%s\n' "$PASS" "$FAIL" >&2
[ "$FAIL" -eq 0 ]
