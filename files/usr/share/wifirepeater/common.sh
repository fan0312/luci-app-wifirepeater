#!/bin/sh
# Shared helpers for luci-app-wifirepeater.
# This file is sourced by wifirepeaterd and the wifirepeater CLI.

PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

WIFIREPEATER_VERSION='1.10.4'
WIFIREPEATER_STATE_DIR=/var/run/wifirepeater
WIFIREPEATER_STATE_FILE="$WIFIREPEATER_STATE_DIR/state"
WIFIREPEATER_FAIL_FILE="$WIFIREPEATER_STATE_DIR/failtimes"
WIFIREPEATER_CONTROL_FILE="$WIFIREPEATER_STATE_DIR/control"
WIFIREPEATER_PID_FILE="$WIFIREPEATER_STATE_DIR/wifirepeaterd.pid"
WIFIREPEATER_SCANLIST_FILE=/etc/wifirepeater.orig_scan_list
WIFIREPEATER_LED_FILE="$WIFIREPEATER_STATE_DIR/led"
WIFIREPEATER_LED_DIR="${WIFIREPEATER_LED_DIR:-/sys/class/leds}"
WIFIREPEATER_UPLINK_NET=wifirepeater_wan
WIFIREPEATER_STA_SECTION=wifirepeater_sta
# Kept only so a legacy AP interface created by version 1.0.0 can be removed.
# Version 1.1+ never creates an AP: OpenWrt's own wireless config owns all APs.
WIFIREPEATER_AP_SECTION=wifirepeater_ap
WIFIREPEATER_WIFI_BIN=/sbin/wifi
WIFIREPEATER_NETWORK_INIT=/etc/init.d/network
WIFIREPEATER_FIREWALL_INIT=/etc/init.d/firewall

wf_log() {
	logger -t wifirepeater "$*" 2>/dev/null || true
}

now_epoch() {
	date +%s
}

# Return $1 when it is a plain unsigned decimal integer, otherwise $2.
num_default() {
	case "$1" in
		''|*[!0-9]*) printf '%s\n' "$2" ;;
		*) printf '%s\n' "$1" ;;
	esac
}

clamp_uint() {
	local v m n
	v=$(num_default "$1" "$2")
	m=$2
	n=$3
	[ "$v" -lt "$m" ] && v=$m
	[ "$v" -gt "$n" ] && v=$n
	printf '%s\n' "$v"
}

json_escape() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n\r\t' '   '
}

# UCI list values may come back space- or newline-separated; test membership
# without relying on the separator.
list_contains() {
	printf '%s\n' "$1" | tr ' \t' '\n\n' | grep -Fxq "$2"
}

valid_uci_id() {
	case "$1" in
		''|*[!A-Za-z0-9_-]*) return 1 ;;
	esac
	return 0
}

# LuCI's GridSection creates anonymous UCI sections, displayed by `uci show`
# as @node[0], @node[1], ... . Accept those as well as named node sections.
valid_node_ref() {
	case "$1" in
		'@node['*']')
			printf '%s\n' "$1" | grep -Eq '^@node\[[0-9]+\]$'
			return $?
			;;
	esac
	valid_uci_id "$1"
}

# ---- UCI access ---------------------------------------------------------

u_get() {
	uci -q get "wifirepeater.$1" 2>/dev/null || true
}

node_get() {
	uci -q get "wifirepeater.$1.$2" 2>/dev/null || true
}

node_sections() {
	uci -q show wifirepeater 2>/dev/null |
		sed -n 's/^wifirepeater\.\([^.]*\)=node$/\1/p'
}

# LuCI's GridSection row ids (cfgXXXXXX) are aliases for anonymous UCI
# sections. Return the underlying internal UCI id for a node reference.
node_internal_id() {
	local s="$1" id
	id=$(uci -q show "wifirepeater.$s" 2>/dev/null |
		sed -n '1s/^wifirepeater\.\([^=]*\)=node$/\1/p')
	[ -n "$id" ] || id="$s"
	printf '%s\n' "$id"
}

# Map a LuCI cfgXXXXXX alias or a canonical node section back to the
# @node[N] / named section used by node_sections() and the daemon.
node_canonical_ref() {
	local wanted="$1" s id
	for s in $(node_sections); do
		id=$(node_internal_id "$s")
		if [ "$id" = "$wanted" ] || [ "$s" = "$wanted" ]; then
			printf '%s\n' "$s"
			return 0
		fi
	done
	return 1
}

node_enabled() {
	local v
	v=$(node_get "$1" enabled)
	[ "$v" != '0' ]
}

node_needs_key() {
	case "$1" in
		none|owe|'') return 1 ;;
		*) return 0 ;;
	esac
}

encryption_allowed() {
	case "$1" in
		none|owe|psk|psk2|psk-mixed|sae|sae-mixed) return 0 ;;
	esac
	return 1
}

node_encryption() {
	local v
	v=$(node_get "$1" encryption)
	[ -n "$v" ] || v=psk2
	printf '%s\n' "$v"
}

node_key() {
	node_get "$1" key
}

node_ssid() {
	node_get "$1" ssid
}

node_name() {
	local v
	v=$(node_get "$1" name)
	[ -n "$v" ] || v=$1
	printf '%s\n' "$v"
}

node_is_valid() {
	local s="$1" ssid enc key
	valid_node_ref "$s" || return 1
	node_enabled "$s" || return 1
	ssid=$(node_ssid "$s")
	[ -n "$ssid" ] || return 1
	[ "${#ssid}" -le 32 ] || return 1
	enc=$(node_encryption "$s")
	encryption_allowed "$enc" || return 1
	if node_needs_key "$enc"; then
		key=$(node_key "$s")
		[ "${#key}" -ge 8 ] || return 1
		[ "${#key}" -le 64 ] || return 1
	fi
	return 0
}

# Enabled and valid nodes ordered by priority ascending, then UCI order.
node_order() {
	local s i=0 pr
	for s in $(node_sections); do
		node_enabled "$s" || continue
		node_is_valid "$s" || continue
		pr=$(num_default "$(node_get "$s" priority)" 100)
		i=$((i + 1))
		printf '%05d %05d %s\n' "$pr" "$i" "$s"
	done | sort -n -k1,1 -k2,2 | awk '{ print $3 }'
}

# Return the first enabled, valid node (highest priority), if any.
first_valid_node() {
	local s
	for s in $(node_sections); do
		node_enabled "$s" || continue
		node_is_valid "$s" && { printf '%s\n' "$s"; return 0; }
	done
	return 1
}

# ---- Failure cooldown bookkeeping --------------------------------------

failtime_get() {
	[ -f "$WIFIREPEATER_FAIL_FILE" ] || { printf '0\n'; return 0; }
	awk -v s="$1" '$1 == s { t = $2 } END { print t + 0 }' "$WIFIREPEATER_FAIL_FILE"
}

failtime_set() {
	local tmp="$WIFIREPEATER_FAIL_FILE.tmp.$$"
	mkdir -p "$WIFIREPEATER_STATE_DIR"
	if [ -f "$WIFIREPEATER_FAIL_FILE" ]; then
		awk -v s="$1" '$1 != s' "$WIFIREPEATER_FAIL_FILE" > "$tmp"
	else
		: > "$tmp"
	fi
	printf '%s %s\n' "$1" "$2" >> "$tmp"
	mv "$tmp" "$WIFIREPEATER_FAIL_FILE"
}

failtime_clear() {
	local tmp="$WIFIREPEATER_FAIL_FILE.tmp.$$"
	[ -f "$WIFIREPEATER_FAIL_FILE" ] || return 0
	awk -v s="$1" '$1 != s' "$WIFIREPEATER_FAIL_FILE" > "$tmp"
	mv "$tmp" "$WIFIREPEATER_FAIL_FILE"
}

failtime_clear_all() {
	mkdir -p "$WIFIREPEATER_STATE_DIR"
	: > "$WIFIREPEATER_FAIL_FILE"
}

cooldown_remaining() {
	local s now t remain
	s=$1
	now=$2
	t=$(failtime_get "$s")
	[ "$t" -le 0 ] && { printf '0\n'; return 0; }
	remain=$(( t + CFG_COOLDOWN - now ))
	[ "$remain" -lt 0 ] && remain=0
	printf '%s\n' "$remain"
}

# Choose the highest-priority enabled/valid node that is not $2 and is not
# in failure cooldown.  $1 is the current epoch, $2 the node to skip (may
# be empty).  Returns 1 when no candidate is currently eligible.
choose_candidate() {
	local now="$1" skip="${2:-}" s
	for s in $(node_order); do
		[ -n "$skip" ] && [ "$s" = "$skip" ] && continue
		[ "$(cooldown_remaining "$s" "$now")" -le 0 ] || continue
		printf '%s\n' "$s"
		return 0
	done
	return 1
}

# ---- Configuration -----------------------------------------------------

load_config() {
	CFG_ENABLED=$(u_get main.enabled)
	[ "$CFG_ENABLED" = '1' ] || CFG_ENABLED=0
	CFG_RADIO=$(u_get main.radio)
	CFG_STATUS_LED=$(u_get main.status_led)

	CFG_CHECK_INTERVAL=$(clamp_uint "$(u_get main.check_interval)" 3 300)
	CFG_FAILURE_THRESHOLD=$(clamp_uint "$(u_get main.failure_threshold)" 1 20)
	CFG_PROBE_MODE=$(u_get main.probe_mode)
	case "$CFG_PROBE_MODE" in
		link|gateway|target) ;;
		*) CFG_PROBE_MODE=gateway ;;
	esac
	CFG_PROBE_TARGET=$(u_get main.probe_target)
	CFG_PROBE_TIMEOUT=$(clamp_uint "$(u_get main.probe_timeout)" 1 10)
	CFG_COOLDOWN=$(clamp_uint "$(u_get main.cooldown)" 0 86400)
	CFG_RETRY_WAIT=$(clamp_uint "$(u_get main.retry_wait)" 1 3600)
	CFG_SETTLE_DELAY=$(clamp_uint "$(u_get main.settle_delay)" 0 120)
}

# Validate the parts of the main configuration that are required to apply.
# On failure VALIDATION_ERROR is set to a short machine-readable code.
validate_apply_config() {
	VALIDATION_ERROR=''
	valid_uci_id "$CFG_RADIO" || { VALIDATION_ERROR=radio_missing; return 1; }
	uci -q get "wireless.$CFG_RADIO" >/dev/null 2>&1 ||
		{ VALIDATION_ERROR=radio_missing; return 1; }
	[ "$(uci -q get "wireless.$CFG_RADIO.disabled" 2>/dev/null)" != '1' ] ||
		{ VALIDATION_ERROR=radio_disabled; return 1; }
	return 0
}

# ---- State file --------------------------------------------------------

load_state() {
	ST_STATE=disabled
	ST_NODE=''
	ST_FAILS=0
	ST_LAST_PROBE=0
	ST_LAST_SWITCH=0
	ST_REASON=''
	ST_ERROR=''
	ST_APPLIED_KEY=''
	if [ -f "$WIFIREPEATER_STATE_FILE" ]; then
		# Values are written only from known state constants / validated section ids.
		. "$WIFIREPEATER_STATE_FILE"
	fi
}

# ---- Optional status LED ------------------------------------------------

status_led_valid_name() {
	local name="$1"
	case "$name" in
		''|.|..|*/*) return 1 ;;
	esac
	case "$name" in
		*[!A-Za-z0-9._:-]*) return 1 ;;
	esac
	return 0
}

status_led_read_trigger() {
	local file="$1/trigger"
	[ -r "$file" ] || return 1
	sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$file" 2>/dev/null | head -n 1
}

# Restore the LED trigger/brightness that existed before the plugin took over.
status_led_restore() {
	local file="$WIFIREPEATER_LED_FILE" name trigger brightness dir
	[ -f "$file" ] || return 0
	name=$(sed -n '1p' "$file" 2>/dev/null)
	trigger=$(sed -n '2p' "$file" 2>/dev/null)
	brightness=$(sed -n '3p' "$file" 2>/dev/null)
	rm -f "$file"
	status_led_valid_name "$name" || return 0
	dir="$WIFIREPEATER_LED_DIR/$name"
	if [ -d "$dir" ]; then
		if [ -n "$trigger" ] && [ -w "$dir/trigger" ]; then
			printf '%s\n' "$trigger" > "$dir/trigger" 2>/dev/null || true
		fi
		if [ -n "$brightness" ] && [ -w "$dir/brightness" ]; then
			printf '%s\n' "$brightness" > "$dir/brightness" 2>/dev/null || true
		fi
		# Re-apply OpenWrt's LED configuration so netdev device/mode and
		# other trigger-specific attributes are restored exactly.
		if [ -x /etc/init.d/led ]; then
			/etc/init.d/led start >/dev/null 2>&1 || true
		fi
	fi
	return 0
}

# Keep the selected system LED lit only while the uplink state is connected.
# The LED is taken over while the plugin is enabled and restored on disable,
# cleanup, or when the selected LED is changed.
status_led_sync() {
	local state="${1:-}" name dir trigger brightness max target current
	name="${CFG_STATUS_LED:-}"
	if [ "${CFG_ENABLED:-0}" != '1' ] || [ -z "$name" ] ||
		! status_led_valid_name "$name" || [ ! -d "$WIFIREPEATER_LED_DIR/$name" ]; then
		status_led_restore
		return 0
	fi

	if [ -f "$WIFIREPEATER_LED_FILE" ] &&
		[ "$(sed -n '1p' "$WIFIREPEATER_LED_FILE" 2>/dev/null)" != "$name" ]; then
		status_led_restore
	fi

	dir="$WIFIREPEATER_LED_DIR/$name"
	if [ ! -f "$WIFIREPEATER_LED_FILE" ]; then
		trigger=$(status_led_read_trigger "$dir")
		brightness=$(cat "$dir/brightness" 2>/dev/null)
		[ -n "$brightness" ] || brightness=0
		printf '%s\n%s\n%s\n' "$name" "$trigger" "$brightness" > "$WIFIREPEATER_LED_FILE" || return 1
	fi

	current=$(status_led_read_trigger "$dir")
	if [ "$current" != 'none' ]; then
		printf 'none\n' > "$dir/trigger" 2>/dev/null || return 1
	fi

	if [ "$state" = 'connected' ]; then
		max=$(cat "$dir/max_brightness" 2>/dev/null)
		case "$max" in ''|*[!0-9]*) max=1 ;; esac
		[ "$max" -gt 0 ] 2>/dev/null || max=1
		target=$max
	else
		target=0
	fi
	current=$(cat "$dir/brightness" 2>/dev/null)
	[ "$current" = "$target" ] || printf '%s\n' "$target" > "$dir/brightness" 2>/dev/null || true
	return 0
}

save_state() {
	local tmp="$WIFIREPEATER_STATE_FILE.tmp.$$"
	mkdir -p "$WIFIREPEATER_STATE_DIR"
	{
		printf 'ST_STATE=%s\n' "$ST_STATE"
		printf 'ST_NODE=%s\n' "$ST_NODE"
		printf 'ST_FAILS=%s\n' "$ST_FAILS"
		printf 'ST_LAST_PROBE=%s\n' "$ST_LAST_PROBE"
		printf 'ST_LAST_SWITCH=%s\n' "$ST_LAST_SWITCH"
		printf 'ST_REASON=%s\n' "$ST_REASON"
		printf 'ST_ERROR=%s\n' "$ST_ERROR"
		printf 'ST_APPLIED_KEY=%s\n' "$ST_APPLIED_KEY"
	} > "$tmp" && mv "$tmp" "$WIFIREPEATER_STATE_FILE"
	status_led_sync "$ST_STATE"
}

daemon_running() {
	local pid
	[ -f "$WIFIREPEATER_PID_FILE" ] || return 1
	pid=$(cat "$WIFIREPEATER_PID_FILE" 2>/dev/null)
	[ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

write_control() {
	mkdir -p "$WIFIREPEATER_STATE_DIR"
	printf '%s\n' "$*" > "$WIFIREPEATER_CONTROL_FILE.tmp.$$" &&
		mv "$WIFIREPEATER_CONTROL_FILE.tmp.$$" "$WIFIREPEATER_CONTROL_FILE"
}

take_control() {
	local line
	[ -f "$WIFIREPEATER_CONTROL_FILE" ] || return 1
	line=$(head -n 1 "$WIFIREPEATER_CONTROL_FILE" 2>/dev/null)
	rm -f "$WIFIREPEATER_CONTROL_FILE"
	printf '%s\n' "$line"
}

# ---- Wireless/network runtime -----------------------------------------

wireless_runtime_exists() {
	uci -q get "wireless.$WIFIREPEATER_STA_SECTION" >/dev/null 2>&1 ||
		uci -q get "wireless.$WIFIREPEATER_AP_SECTION" >/dev/null 2>&1 ||
		[ -f "$WIFIREPEATER_SCANLIST_FILE" ]
}

ensure_uplink_network() {
	local changed=0
	if ! uci -q get "network.$WIFIREPEATER_UPLINK_NET" >/dev/null 2>&1; then
		uci set "network.$WIFIREPEATER_UPLINK_NET=interface"
		changed=1
	fi
	if [ "$(uci -q get "network.$WIFIREPEATER_UPLINK_NET.proto" 2>/dev/null)" != 'dhcp' ]; then
		uci set "network.$WIFIREPEATER_UPLINK_NET.proto=dhcp"
		changed=1
	fi
	if [ "$changed" = '1' ]; then
		uci commit network
		return 0
	fi
	return 1
}

find_firewall_zone() {
	local wanted="$1" i=0 z
	while :; do
		z=$(uci -q get "firewall.@zone[$i].name" 2>/dev/null)
		[ -n "$z" ] || return 1
		if [ "$z" = "$wanted" ]; then
			printf '%s\n' "$i"
			return 0
		fi
		i=$((i + 1))
	done
}

# Attach wifirepeater_wan to the existing wan firewall zone.  If there is
# no wan zone, create a small dedicated NAT zone with lan -> it forwarding.
ensure_firewall() {
	local idx z changed=0 nets masq
	idx=$(find_firewall_zone wan 2>/dev/null)
	if [ -n "$idx" ]; then
		nets=$(uci -q get "firewall.@zone[$idx].network" 2>/dev/null)
		if ! list_contains "$nets" "$WIFIREPEATER_UPLINK_NET"; then
			uci add_list "firewall.@zone[$idx].network=$WIFIREPEATER_UPLINK_NET"
			changed=1
		fi
		masq=$(uci -q get "firewall.@zone[$idx].masq" 2>/dev/null)
		if [ "$masq" != '1' ]; then
			uci set "firewall.@zone[$idx].masq=1"
			changed=1
		fi
	else
		if ! uci -q get firewall.wifirepeater >/dev/null 2>&1; then
			uci set firewall.wifirepeater=zone
			uci set firewall.wifirepeater.name=wifirepeater
			uci set firewall.wifirepeater.input=REJECT
			uci set firewall.wifirepeater.output=ACCEPT
			uci set firewall.wifirepeater.forward=REJECT
			uci set firewall.wifirepeater.masq=1
			uci set firewall.wifirepeater.mtu_fix=1
			uci add_list firewall.wifirepeater.network="$WIFIREPEATER_UPLINK_NET"
			changed=1
		else
			nets=$(uci -q get firewall.wifirepeater.network 2>/dev/null)
			if ! list_contains "$nets" "$WIFIREPEATER_UPLINK_NET"; then
				uci add_list firewall.wifirepeater.network="$WIFIREPEATER_UPLINK_NET"
				changed=1
			fi
		fi
		if ! uci -q get firewall.wifirepeater_fwd >/dev/null 2>&1; then
			uci set firewall.wifirepeater_fwd=forwarding
			uci set firewall.wifirepeater_fwd.src=lan
			uci set firewall.wifirepeater_fwd.dest=wifirepeater
			changed=1
		fi
	fi
	if [ "$changed" = '1' ]; then
		uci commit firewall
		return 0
	fi
	return 1
}

apply_services() {
	local net_changed="$1" fw_changed="$2" rc=0
	if [ "$net_changed" = '1' ] && [ -x "$WIFIREPEATER_NETWORK_INIT" ]; then
		"$WIFIREPEATER_NETWORK_INIT" reload >/dev/null 2>&1 || rc=1
	fi
	if [ "$fw_changed" = '1' ] && [ -x "$WIFIREPEATER_FIREWALL_INIT" ]; then
		"$WIFIREPEATER_FIREWALL_INIT" reload >/dev/null 2>&1 || rc=1
	fi
	[ -x "$WIFIREPEATER_WIFI_BIN" ] && "$WIFIREPEATER_WIFI_BIN" reload >/dev/null 2>&1 || rc=1
	return "$rc"
}

# Build the complete generated wireless config for the selected node.
# Returns non-zero on failure (the caller sets ST_ERROR).
apply_runtime() {
	local node="$1" ssid bssid enc key hidden
	ssid=$(node_ssid "$node")
	[ -n "$ssid" ] || return 1
	enc=$(node_encryption "$node")
	key=$(node_key "$node")
	bssid=$(node_get "$node" bssid)
	hidden=$(node_get "$node" hidden)
	[ "$hidden" = '1' ] || hidden=0

	NET_CHANGED=0
	FW_CHANGED=0
	if ensure_uplink_network; then NET_CHANGED=1; fi
	if ensure_firewall; then FW_CHANGED=1; fi

	# Delete and recreate only our own STA section. APs and radio channel
	# settings are owned by OpenWrt's normal wireless configuration.
	uci -q delete "wireless.$WIFIREPEATER_STA_SECTION"
	uci set "wireless.$WIFIREPEATER_STA_SECTION=wifi-iface"
	uci set "wireless.$WIFIREPEATER_STA_SECTION.device=$CFG_RADIO"
	uci set "wireless.$WIFIREPEATER_STA_SECTION.network=$WIFIREPEATER_UPLINK_NET"
	uci set "wireless.$WIFIREPEATER_STA_SECTION.mode=sta"
	uci set "wireless.$WIFIREPEATER_STA_SECTION.ssid=$ssid"
	uci set "wireless.$WIFIREPEATER_STA_SECTION.encryption=$enc"
	if node_needs_key "$enc"; then
		uci set "wireless.$WIFIREPEATER_STA_SECTION.key=$key"
	fi
	if [ -n "$bssid" ]; then
		uci set "wireless.$WIFIREPEATER_STA_SECTION.bssid=$bssid"
	fi
	if [ "$hidden" = '1' ]; then
		uci set "wireless.$WIFIREPEATER_STA_SECTION.scan_ssid=1"
	fi
	uci set "wireless.$WIFIREPEATER_STA_SECTION.disabled=0"

	# Remove an AP interface left behind by version 1.0.0. Version 1.1+
	# never creates or changes an AP.
	uci -q delete "wireless.$WIFIREPEATER_AP_SECTION"

	# Let the STA use both 2.4G and 5G frequencies. wifi-scripts uses the
	# wifi-device scan_list as wpa_supplicant's frequency list, even though
	# the AP-facing band option stays exactly as configured in OpenWrt.
	prepare_radio_scanlist "$CFG_RADIO" || true

	uci commit wireless
	apply_services "$NET_CHANGED" "$FW_CHANGED"
	# The return value of apply_services is advisory; the probe will catch
	# a failed reload.  Keep applying the state machine.
	return 0
}

# Remove our generated STA (and any legacy AP section).
# Returns 0 if a wifi reload was issued.
teardown_runtime() {
	local had_wireless=0 restored_scanlist=0
	if wireless_runtime_exists; then
		uci -q delete "wireless.$WIFIREPEATER_STA_SECTION"
		uci -q delete "wireless.$WIFIREPEATER_AP_SECTION"
		had_wireless=1
	fi
	if restore_radio_scanlist; then
		restored_scanlist=1
	fi
	if [ "$had_wireless" = '1' ] || [ "$restored_scanlist" = '1' ]; then
		uci commit wireless
		[ -x "$WIFIREPEATER_WIFI_BIN" ] && "$WIFIREPEATER_WIFI_BIN" reload >/dev/null 2>&1
		return 0
	fi
	return 1
}

# Remove all artifacts from /etc/config/{wireless,network,firewall} as well.
cleanup_all() {
	status_led_restore
	teardown_runtime
	if uci -q get network.$WIFIREPEATER_UPLINK_NET >/dev/null 2>&1; then
		uci -q delete network.$WIFIREPEATER_UPLINK_NET
		uci commit network
		[ -x "$WIFIREPEATER_NETWORK_INIT" ] && "$WIFIREPEATER_NETWORK_INIT" reload >/dev/null 2>&1
	fi
	local i=0 changed=0 nets zname
	while :; do
		zname=$(uci -q get "firewall.@zone[$i].name" 2>/dev/null)
		[ -n "$zname" ] || break
		nets=$(uci -q get "firewall.@zone[$i].network" 2>/dev/null)
		if list_contains "$nets" "$WIFIREPEATER_UPLINK_NET"; then
			uci -q del_list "firewall.@zone[$i].network=$WIFIREPEATER_UPLINK_NET"
			changed=1
		fi
		i=$((i + 1))
	done
	if uci -q get firewall.wifirepeater >/dev/null 2>&1; then
		uci -q delete firewall.wifirepeater
		changed=1
	fi
	if uci -q get firewall.wifirepeater_fwd >/dev/null 2>&1; then
		uci -q delete firewall.wifirepeater_fwd
		changed=1
	fi
	if [ "$changed" = '1' ]; then
		uci commit firewall
		[ -x "$WIFIREPEATER_FIREWALL_INIT" ] && "$WIFIREPEATER_FIREWALL_INIT" reload >/dev/null 2>&1
	fi
	failtime_clear_all
	rm -f "$WIFIREPEATER_STATE_FILE" "$WIFIREPEATER_CONTROL_FILE" \
		/etc/wifirepeater.orig_channel "$WIFIREPEATER_SCANLIST_FILE" "$WIFIREPEATER_LED_FILE"
}

# ---- Runtime status / probing ------------------------------------------

get_sta_ifname() {
	local json ifname
	ifname=''
	json=$(ubus call "network.interface.$WIFIREPEATER_UPLINK_NET" status 2>/dev/null) || json=''
	[ -n "$json" ] || return 1
	ifname=$(printf '%s' "$json" | jsonfilter -e '@.l3_device' 2>/dev/null)
	[ -n "$ifname" ] || ifname=$(printf '%s' "$json" | jsonfilter -e '@.device' 2>/dev/null)
	[ -n "$ifname" ] || return 1
	printf '%s\n' "$ifname"
}

# Return the first wireless interface name of a wifi-device UCI section.
scan_get_ifname() {
	local radio="$1" ifname
	valid_uci_id "$radio" || return 1
	ifname=$(ubus call network.wireless status 2>/dev/null |
		jsonfilter -e "@['$radio'].interfaces[0].ifname" 2>/dev/null) || ifname=''
	[ -n "$ifname" ] || return 1
	printf '%s\n' "$ifname"
}

# Scan works on the phy name too when the radio currently has no interface.
# Resolve the UCI wifi-device path against /sys/class/ieee80211/*/device.
# A trailing "+N" in the UCI path selects the Nth phy sharing one device.
scan_find_phy() {
	local radio="$1" path suffix rel dev p seen=0
	path=$(uci -q get "wireless.$radio.path" 2>/dev/null) || path=''
	[ -n "$path" ] || return 1
	suffix=0
	case "$path" in
		*+*)
			suffix=${path##*+}
			case "$suffix" in ''|*[!0-9]*) suffix=0 ;; esac
			path=${path%+*}
			;;
	esac
	path=${path#/}
	path=${path#platform/}
	for p in /sys/class/ieee80211/phy*; do
		[ -e "$p/device" ] || continue
		dev=$(readlink -f "$p/device" 2>/dev/null) || continue
		case "$dev" in
			/sys/devices/*) ;;
			*) continue ;;
		esac
		rel=${dev#/sys/devices/}
		rel=${rel#platform/}
		[ "$rel" = "$path" ] || continue
		if [ "$seen" -eq "$suffix" ]; then
			printf '%s\n' "${p##*/}"
			return 0
		fi
		seen=$((seen + 1))
	done
	return 1
}

# All non-disabled frequencies advertised by a phy (normally both 2.4G and 5G
# for a dual-band adapter).
scan_supported_frequencies() {
	local phy="$1"
	[ -n "$phy" ] || return 1
	iw phy "$phy" info 2>/dev/null | awk '
		$1 == "*" && $3 == "MHz" && $2 ~ /^[0-9]+(\.[0-9]+)?$/ {
			if (index($0, "(disabled)"))
				next;
			printf "%.0f\n", $2 + 0;
		}' | sort -n | uniq
}

# Restore the wifi-device scan_list value saved before the plugin took it over.
# Returns 0 when a saved marker existed (and was processed).
restore_radio_scanlist() {
	local file="$WIFIREPEATER_SCANLIST_FILE" radio orig value
	[ -f "$file" ] || return 1
	radio=$(sed -n '1p' "$file" 2>/dev/null)
	orig=$(sed -n '2p' "$file" 2>/dev/null)
	rm -f "$file"
	valid_uci_id "$radio" || return 0
	uci -q delete "wireless.$radio.scan_list"
	for value in $orig; do
		case "$value" in
			''|*[!0-9]*) continue ;;
		esac
		uci add_list "wireless.$radio.scan_list=$value" >/dev/null 2>&1
	done
	return 0
}

# Save the original wifi-device scan_list once, then replace it with the full
# frequency list of this phy so a single STA can use 2.4G and 5G nodes.
prepare_radio_scanlist() {
	local radio="$1" saved phy freqs value orig
	if [ -f "$WIFIREPEATER_SCANLIST_FILE" ]; then
		saved=$(sed -n '1p' "$WIFIREPEATER_SCANLIST_FILE" 2>/dev/null)
		if [ -n "$saved" ] && [ "$saved" != "$radio" ]; then
			restore_radio_scanlist
		fi
	fi

	if [ ! -f "$WIFIREPEATER_SCANLIST_FILE" ]; then
		orig=$(uci -q get "wireless.$radio.scan_list" 2>/dev/null | tr '\n' ' ')
		orig=$(printf '%s' "$orig" | tr -s ' ')
		(umask 077; printf '%s\n%s\n' "$radio" "$orig" > "$WIFIREPEATER_SCANLIST_FILE") || return 1
	fi

	phy=$(scan_find_phy "$radio" 2>/dev/null) || phy=''
	[ -n "$phy" ] || return 1
	freqs=$(scan_supported_frequencies "$phy" 2>/dev/null | tr '\n' ' ')
	[ -n "$freqs" ] || return 1

	uci -q delete "wireless.$radio.scan_list"
	for value in $freqs; do
		uci add_list "wireless.$radio.scan_list=$value"
	done
	return 0
}

# Return an interface name or phy name that iwinfo can scan for this radio.
scan_get_device() {
	local radio="$1" dev
	valid_uci_id "$radio" || return 1
	dev=$(scan_get_ifname "$radio" 2>/dev/null) || dev=''
	if [ -z "$dev" ]; then
		dev=$(scan_find_phy "$radio" 2>/dev/null) || dev=''
	fi
	[ -n "$dev" ] || return 1
	printf '%s\n' "$dev"
}

# Print an iwinfo scan result JSON for the given wifi-device section.
# Errors are reported as JSON too, with a nonzero exit status.
scan_wifi_json() {
	local radio="$1" device ifname phy freqs json
	valid_uci_id "$radio" || { printf '{"error":"invalid_radio"}\n'; return 1; }
	uci -q get "wireless.$radio" >/dev/null 2>&1 ||
		{ printf '{"error":"radio_missing"}\n'; return 1; }
	[ "$(uci -q get "wireless.$radio.disabled" 2>/dev/null)" != '1' ] ||
		{ printf '{"error":"radio_disabled"}\n'; return 1; }
	device=$(scan_get_device "$radio") ||
		{ printf '{"error":"no_device"}\n'; return 1; }

	# iwinfo scan walks only the current band on an associated interface.
	# First scan every frequency of the phy with iw; the following iwinfo
	# call then returns the combined 2.4G + 5G cache.
	ifname=$(scan_get_ifname "$radio" 2>/dev/null) || ifname=''
	if [ -n "$ifname" ]; then
		phy=$(scan_find_phy "$radio" 2>/dev/null) || phy=''
		if [ -n "$phy" ]; then
			freqs=$(scan_supported_frequencies "$phy" 2>/dev/null | tr '\n' ' ')
			if [ -n "$freqs" ]; then
				iw dev "$ifname" scan freq $freqs >/dev/null 2>&1 || true
			fi
		fi
	fi

	json=$(ubus call iwinfo scan "{\"device\":\"$device\"}" 2>/dev/null) || json=''
	if [ -z "$json" ]; then
		printf '{"error":"scan_failed"}\n'
		return 1
	fi
	printf '%s\n' "$json"
}

get_gateway_for() {
	local ifn="$1"
	ip -4 route show default 2>/dev/null |
		awk -v dev="$ifn" '{
			for (i = 1; i <= NF; i++) {
				if ($i == "dev" && $(i+1) == dev) {
					for (j = 1; j <= NF; j++)
						if ($j == "via") { print $(j+1); exit }
				}
			}
		}' | head -n 1
}

probe_link() {
	local ifn="$1" link
	[ -n "$ifn" ] || return 1
	link=$(iw dev "$ifn" link 2>/dev/null) || return 1
	printf '%s\n' "$link" | grep -q '^Connected to '
}

probe_current() {
	local ifn gw
	ifn=$(get_sta_ifname)
	[ -n "$ifn" ] || return 1
	probe_link "$ifn" || return 1
	case "$CFG_PROBE_MODE" in
		link)
			return 0
			;;
		gateway)
			gw=$(get_gateway_for "$ifn")
			[ -n "$gw" ] || return 1
			ping -c 1 -W "$CFG_PROBE_TIMEOUT" -I "$ifn" "$gw" >/dev/null 2>&1
			return $?
			;;
		target)
			[ -n "$CFG_PROBE_TARGET" ] || return 1
			ping -c 1 -W "$CFG_PROBE_TIMEOUT" -I "$ifn" "$CFG_PROBE_TARGET" >/dev/null 2>&1
			return $?
			;;
	esac
	return 1
}

# An opaque key describing everything that must be rewritten via UCI.
# It includes the selected adapter, chosen node and credentials.
runtime_key_for() {
	local s="$1" enc
	enc=$(node_encryption "$s")
	{
		printf 'v=%s\n' "$WIFIREPEATER_VERSION"
		printf 'rad=%s\n' "$CFG_RADIO"
		printf 'node=%s\n' "$s"
		printf 'ssid=%s\n' "$(node_ssid "$s")"
		printf 'enc=%s\n' "$enc"
		if node_needs_key "$enc"; then printf 'key=%s\n' "$(node_key "$s")"; fi
		printf 'bssid=%s\n' "$(node_get "$s" bssid)"
		printf 'hidden=%s\n' "$(node_get "$s" hidden)"
	} | sha256sum | awk '{ print $1 }'
}

# ---- JSON status for LuCI ---------------------------------------------

print_status_json() {
	local running=false state='stopped' cur='' cur_name='' cur_ssid='' radio
	local ifn='' link='' sig='' fails=0 last_probe=0 last_switch=0 reason='' err=''
	local now s node_id first=1 enabled_bool active_bool cooldown last_fail
	load_state
	load_config
	now=$(now_epoch)
	if daemon_running; then
		running=true
		state=$ST_STATE
		cur=$ST_NODE
		cur_name=$(node_name "$cur" 2>/dev/null)
		cur_ssid=$(node_ssid "$cur")
		fails=$ST_FAILS
		last_probe=$ST_LAST_PROBE
		last_switch=$ST_LAST_SWITCH
		reason=$ST_REASON
		err=$ST_ERROR
		if [ "$CFG_ENABLED" = '1' ] && [ -n "$cur" ]; then
			ifn=$(get_sta_ifname) || ifn=''
			if [ -n "$ifn" ]; then
				link=$(iw dev "$ifn" link 2>/dev/null) || link=''
				if printf '%s\n' "$link" | grep -q '^Connected to '; then
					sig=$(printf '%s\n' "$link" | sed -n 's/.*signal: *\(-*[0-9][0-9]*\) *dBm.*/\1/p' | head -n 1)
				fi
			fi
		fi
	fi
	[ "$CFG_ENABLED" = '1' ] && enabled_bool=true || enabled_bool=false
	printf '{"ok":true,"version":"%s","running":%s,"enabled":%s,"state":"%s"' \
		"$WIFIREPEATER_VERSION" "$running" "$enabled_bool" "$state"
	printf ',"current_node":"%s","current_name":"%s","current_ssid":"%s"' \
		"$(json_escape "$cur")" "$(json_escape "$cur_name")" "$(json_escape "$cur_ssid")"
	printf ',"radio":"%s","sta_ifname":"%s","signal":' "$(json_escape "$CFG_RADIO")" "$(json_escape "$ifn")"
	if [ -n "$sig" ]; then printf '%s' "$sig"; else printf 'null'; fi
	printf ',"fails":%s,"failure_threshold":%s,"check_interval":%s' "$fails" "$CFG_FAILURE_THRESHOLD" "$CFG_CHECK_INTERVAL"
	printf ',"probe_mode":"%s","last_probe":%s,"last_switch":%s,"reason":"%s","error":"%s"' \
		"$(json_escape "$CFG_PROBE_MODE")" "$last_probe" "$last_switch" "$(json_escape "$reason")" "$(json_escape "$err")"
	printf ',"nodes":['
	for s in $(node_sections); do
		[ "$first" = '1' ] || printf ','
		first=0
		node_id=$(node_internal_id "$s")
		[ "$(node_get "$s" enabled)" = '0' ] && enabled_bool=false || enabled_bool=true
		active_bool=false
		[ "$running" = true ] && [ "$s" = "$cur" ] && active_bool=true
		cooldown=$(cooldown_remaining "$s" "$now")
		last_fail=$(failtime_get "$s")
		printf '{"section":"%s","id":"%s","name":"%s","ssid":"%s","priority":%s,"enabled":%s,"active":%s,"cooldown":%s,"last_failure":%s}' \
			"$(json_escape "$s")" "$(json_escape "$node_id")" "$(json_escape "$(node_name "$s")")" "$(json_escape "$(node_ssid "$s")")" \
			"$(num_default "$(node_get "$s" priority)" 100)" "$enabled_bool" "$active_bool" "$cooldown" "$last_fail"
	done
	printf ']}\n'
}
