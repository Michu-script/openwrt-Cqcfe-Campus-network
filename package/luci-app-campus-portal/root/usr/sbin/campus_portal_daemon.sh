#!/bin/sh

. /lib/functions.sh
. /usr/share/libubox/jshn.sh

DETECT_SCRIPT="/usr/sbin/campus_portal_detect.sh"
HISTORY_FILE="/tmp/campus_portal_login_history.log"
HISTORY_TMP="/tmp/campus_portal_login_history.log.tmp"
LOG_FILE="/tmp/campus_portal.log"
LOG_TMP="/tmp/campus_portal.log.tmp"
STATE_FILE="/tmp/campus_portal_state.json"
STATE_TMP="/tmp/campus_portal_state.json.tmp"
DAY_CACHE_FILE="/tmp/campus_portal_day.cache"
IDENTITY_CACHE_FILE="/tmp/campus_portal_identity.cache"

IDENTITY_TTL="60"

ENABLED=1
# 重庆财经职业学院门户固定参数，不再提供配置入口
GATEWAY="http://login.cqcfe.com:801"
LOGIN_API_PATH="/eportal/portal/login"
ONLINE_API_PATH="/eportal/portal/online_list"
ACCOUNT=""
PASSWORD=""
ACCOUNT_PREFIX=",0,"
CLIENT_IP=""
CLIENT_IPV6=""
CLIENT_MAC=""
PROGRAM_INDEX="ncVFE21678594699"
PAGE_INDEX="E9c9Ye1683864938"
LOGIN_METHOD="1"
TERMINAL_TYPE="1"
LANG_CODE="zh-cn"
JS_VERSION="4.2.1"
CHECK_URL="cn.bing.com"
CHECK_TIMEOUT="5"
CHECK_INTERVAL="5"

SILENT_ENABLED=1
SILENT_START="00:00"
SILENT_END="05:00"
SILENT_SLEEP="60"

HOLIDAY_ENABLED=1
HOLIDAY_API="https://timor.tech/api/holiday/info"

MAX_RETRY="10"
RETRY_COOLDOWN="1800"
BACKOFF_MAX="300"

AUTO_RECOVER=1
RECOVER_AFTER="6"
RECOVER_COOLDOWN="120"
RECOVER_WAIT="8"
RECOVER_IFACE=""

PORTAL_STATE="unknown"
LAST_FAIL_REASON=""
PORTAL_UNREACH_COUNT=0
RECOVER_COUNT=0
RECOVER_LEVEL=0
LAST_RECOVER_TIME=0
UPLINK_IFACE=""

LOGIN_STATE="unknown"
INTERNET_CHECK="unknown"
LAST_CHECK_HTTP="ping_unknown"
LAST_CHECK_DETAIL=""
LAST_CHECK_TARGET="cn.bing.com"
LAST_CHECK_TIME=""
LAST_ACTION="none"
LAST_ACTION_TIME=""
LAST_MESSAGE="starting"
ACCOUNT_MASKED=""
DETECTED_IFACE=""

DAY_TYPE="unknown"
SILENT_STATE="active"
FAIL_COUNT=0
NEXT_SLEEP=5

log() {
	local message="$*"

	logger -t campus-portal "$message"

	{
		if [ -f "$LOG_FILE" ]; then
			tail -n 499 "$LOG_FILE" 2>/dev/null || true
		fi
		printf '%s %s\n' "$(now_human)" "$message"
	} >"$LOG_TMP"

	mv "$LOG_TMP" "$LOG_FILE"
}

now_human() {
	date "+%Y-%m-%d %H:%M:%S"
}

mask_account() {
	local acc="$1"
	local len

	len="${#acc}"
	if [ "$len" -le 4 ]; then
		printf '****'
		return
	fi

	printf '%s****' "${acc%????}"
}

normalize_api_path() {
	local p="$1"
	[ -z "$p" ] && p="/"
	case "$p" in
	/*) printf '%s' "$p" ;;
	*) printf '/%s' "$p" ;;
	esac
}

join_url() {
	local base="$1"
	local path="$2"
	printf '%s%s' "${base%/}" "$(normalize_api_path "$path")"
}

extract_host_root() {
	printf '%s' "$GATEWAY" | sed -n 's#^\(https\?://[^/]*\).*$#\1/#p'
}

extract_jsonp() {
	local body="$1"
	body="${body#*\(}"
	body="${body%)}"
	body="${body%;}"
	printf '%s' "$body"
}

# eportal 新版门户对 eportal/portal/* 接口参数做异或加密：
# key = 终端 IPv4 各字符 ASCII 值异或；每个字节与 key 异或后输出两位十六进制。
portal_crypt_key() {
	LC_ALL=C awk -v ip="$1" '
	function xor8(a, b,   r, i, abit, bbit) {
		r = 0
		for (i = 0; i < 8; i++) {
			abit = a % 2
			bbit = b % 2
			if (abit != bbit) r += 2 ^ i
			a = (a - abit) / 2
			b = (b - bbit) / 2
		}
		return r
	}
	BEGIN {
		for (i = 32; i < 127; i++) ord[sprintf("%c", i)] = i
		k = 0
		for (i = 1; i <= length(ip); i++) {
			c = substr(ip, i, 1)
			k = xor8(k, (c in ord) ? ord[c] : 0)
		}
		printf "%d", k
	}'
}

encrypt_field() {
	local value="$1"
	local key="$2"

	[ -n "$value" ] || { printf ''; return 0; }

	LC_ALL=C awk -v v="$value" -v key="$key" '
	function xor8(a, b,   r, i, abit, bbit) {
		r = 0
		for (i = 0; i < 8; i++) {
			abit = a % 2
			bbit = b % 2
			if (abit != bbit) r += 2 ^ i
			a = (a - abit) / 2
			b = (b - bbit) / 2
		}
		return r
	}
	BEGIN {
		for (i = 32; i < 127; i++) ord[sprintf("%c", i)] = i
		out = ""
		for (i = 1; i <= length(v); i++) {
			c = substr(v, i, 1)
			out = out sprintf("%02x", xor8((c in ord) ? ord[c] : 63, key))
		}
		printf "%s", out
	}'
}

is_success_json() {
	local json="$1"
	printf '%s' "$json" | grep -Eq '"result"[[:space:]]*:[[:space:]]*(1|"ok")|"code"[[:space:]]*:[[:space:]]*(1|"ok")'
}

is_online_json() {
	local json="$1"
	printf '%s' "$json" | grep -Eq '"result"[[:space:]]*:[[:space:]]*(1|"ok")'
}

is_empty_client_ip() {
	[ -z "$1" ]
}

is_empty_client_mac() {
	case "$1" in
	''|'000000000000') return 0 ;;
	*) return 1 ;;
	esac
}

extract_ping_target() {
	local target="$CHECK_URL"

	target="${target#*://}"
	target="${target%%/*}"
	target="${target%%:*}"

	[ -n "$target" ] || target="cn.bing.com"
	printf '%s' "$target"
}

hm_to_min() {
	local hm="$1"
	local h="${hm%%:*}"
	local m="${hm#*:}"

	h="${h#0}"
	[ -n "$h" ] || h=0
	m="${m#0}"
	[ -n "$m" ] || m=0

	case "$h" in ''|*[!0-9]*) h=0 ;; esac
	case "$m" in ''|*[!0-9]*) m=0 ;; esac

	printf '%s' "$((h * 60 + m))"
}

fetch_day_type() {
	local d="$1"
	local resp=""
	local t=""

	[ "$HOLIDAY_ENABLED" -eq 1 ] || return 2
	[ -n "$HOLIDAY_API" ] || return 2

	resp="$(curl -s --connect-timeout 3 --max-time 5 "$HOLIDAY_API/$d" 2>/dev/null)"
	[ -n "$resp" ] || return 2

	t="$(printf '%s' "$resp" | sed -n 's/.*"type":[[:space:]]*{[[:space:]]*"type":[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)"
	[ -n "$t" ] || return 2

	case "$t" in
	0|3) printf '1' ;;
	*) printf '0' ;;
	esac
	return 0
}

day_type_of() {
	local d="$1"
	local dow="$2"
	local t=""

	t="$(fetch_day_type "$d")"
	case "$t" in
	1) printf '1'; return 0 ;;
	0) printf '0'; return 0 ;;
	esac

	case "$dow" in
	6|7) printf '0' ;;
	*) printf '1' ;;
	esac
	return 0
}

refresh_day_type() {
	local d=""
	local dow=""
	local cached_date=""
	local cached_type=""

	d="$(date +%Y-%m-%d)"
	dow="$(date +%u)"

	if [ -f "$DAY_CACHE_FILE" ]; then
		read cached_date cached_type <"$DAY_CACHE_FILE" 2>/dev/null
	fi

	if [ "$cached_date" = "$d" ] && [ -n "$cached_type" ]; then
		DAY_TYPE="$cached_type"
	else
		DAY_TYPE="$(day_type_of "$d" "$dow")"
		printf '%s %s\n' "$d" "$DAY_TYPE" >"$DAY_CACHE_FILE"
		log "day type resolved: date=$d dow=$dow type=$DAY_TYPE"
	fi

	if [ "$DAY_TYPE" = "1" ]; then
		DAY_TYPE="workday"
	else
		DAY_TYPE="restday"
	fi
}

refresh_client_identity() {
	local line=""
	local key=""
	local value=""
	local detected_ip=""
	local detected_mac=""
	local detected_iface=""
	local output=""
	local now=""
	local last=0
	local cache_iface=""
	local cache_ip=""
	local cache_mac=""

	if ! is_empty_client_ip "$CLIENT_IP" && ! is_empty_client_mac "$CLIENT_MAC"; then
		return 0
	fi

	now="$(date +%s)"
	if [ -f "$IDENTITY_CACHE_FILE" ]; then
		read last cache_iface cache_ip cache_mac <"$IDENTITY_CACHE_FILE" 2>/dev/null
		case "$last" in ''|*[!0-9]*) last=0 ;; esac
	fi

	if [ -n "$cache_ip$cache_mac" ] && [ $((now - last)) -lt "$IDENTITY_TTL" ]; then
		DETECTED_IFACE="$cache_iface"
		is_empty_client_ip "$CLIENT_IP" && CLIENT_IP="$cache_ip"
		is_empty_client_mac "$CLIENT_MAC" && CLIENT_MAC="$cache_mac"
		return 0
	fi

	[ -x "$DETECT_SCRIPT" ] || return 0

	output="$("$DETECT_SCRIPT" 2>/dev/null)" || return 0

	for line in $output; do
		key="${line%%=*}"
		value="${line#*=}"

		case "$key" in
		iface) detected_iface="$value" ;;
		ip) detected_ip="$value" ;;
		mac) detected_mac="$value" ;;
		esac
	done

	DETECTED_IFACE="$detected_iface"
	printf '%s %s %s %s\n' "$now" "$detected_iface" "$detected_ip" "$detected_mac" >"$IDENTITY_CACHE_FILE"

	is_empty_client_ip "$CLIENT_IP" && CLIENT_IP="$detected_ip"
	is_empty_client_mac "$CLIENT_MAC" && CLIENT_MAC="$detected_mac"
	return 0
}

is_silent_window() {
	local now_min=""
	local start_min=""
	local end_min=""

	[ "$SILENT_ENABLED" -eq 1 ] || return 1

	now_min="$(hm_to_min "$(date +%H:%M)")"
	start_min="$(hm_to_min "$SILENT_START")"
	end_min="$(hm_to_min "$SILENT_END")"

	[ "$start_min" -eq "$end_min" ] && return 1

	if [ "$start_min" -lt "$end_min" ]; then
		if [ "$now_min" -ge "$start_min" ] && [ "$now_min" -lt "$end_min" ]; then
			return 0
		fi
	else
		if [ "$now_min" -ge "$start_min" ] || [ "$now_min" -lt "$end_min" ]; then
			return 0
		fi
	fi

	return 1
}

next_backoff() {
	local failures="$1"

	case "$failures" in
	1) printf '%s' "$CHECK_INTERVAL" ;;
	2) printf '15' ;;
	3) printf '30' ;;
	4) printf '60' ;;
	5) printf '120' ;;
	*) printf '%s' "$BACKOFF_MAX" ;;
	esac
}

record_success_login() {
	local record_time=""
	local record_account=""
	local record_iface=""
	local record_ip=""
	local record_mac=""
	local record_gateway=""

	record_time="$(now_human)"
	record_account="${ACCOUNT_MASKED:-}"
	record_iface="${DETECTED_IFACE:-}"
	record_ip="${CLIENT_IP:-}"
	record_mac="${CLIENT_MAC:-}"
	record_gateway="${GATEWAY:-}"

	[ -n "$record_account" ] || record_account="-"
	[ -n "$record_iface" ] || record_iface="-"
	[ -n "$record_ip" ] || record_ip="-"
	[ -n "$record_mac" ] || record_mac="-"
	[ -n "$record_gateway" ] || record_gateway="-"

	{
		if [ -f "$HISTORY_FILE" ]; then
			tail -n 4 "$HISTORY_FILE" 2>/dev/null || true
		fi
		printf '%s|%s|%s|%s|%s|%s\n' \
			"$record_time" \
			"$record_account" \
			"$record_iface" \
			"$record_ip" \
			"$record_mac" \
			"$record_gateway"
	} >"$HISTORY_TMP"

	mv "$HISTORY_TMP" "$HISTORY_FILE"
	log "login history appended: account=$record_account iface=$record_iface ip=$record_ip mac=$record_mac gateway=$record_gateway"
}

verify_portal_online_after_login() {
	local try=1

	while [ "$try" -le 3 ]; do
		if check_portal_online; then
			return 0
		fi

		sleep 1
		try=$((try + 1))
	done

	return 1
}

write_state() {
	json_init
	json_add_string timestamp "$(now_human)"
	json_add_string service_enabled "$ENABLED"
	json_add_string login_state "$LOGIN_STATE"
	json_add_string internet_check "$INTERNET_CHECK"
	json_add_string last_check_http "$LAST_CHECK_HTTP"
	json_add_string last_check_detail "$LAST_CHECK_DETAIL"
	json_add_string last_check_target "$LAST_CHECK_TARGET"
	json_add_string last_check_time "$LAST_CHECK_TIME"
	json_add_string last_action "$LAST_ACTION"
	json_add_string last_action_time "$LAST_ACTION_TIME"
	json_add_string last_message "$LAST_MESSAGE"
	json_add_string account_masked "$ACCOUNT_MASKED"
	json_add_string detected_iface "$DETECTED_IFACE"
	json_add_string resolved_client_ip "$CLIENT_IP"
	json_add_string resolved_client_mac "$CLIENT_MAC"
	json_add_string day_type "$DAY_TYPE"
	json_add_string silent_state "$SILENT_STATE"
	json_add_string fail_count "$FAIL_COUNT"
	json_add_string next_sleep "$NEXT_SLEEP"
	json_add_string portal_state "$PORTAL_STATE"
	json_add_string last_fail_reason "$LAST_FAIL_REASON"
	json_add_string unreach_count "$PORTAL_UNREACH_COUNT"
	json_add_string recover_count "$RECOVER_COUNT"
	json_add_string recover_level "$RECOVER_LEVEL"
	json_add_string uplink_iface "$UPLINK_IFACE"
	json_dump >"$STATE_TMP"
	mv "$STATE_TMP" "$STATE_FILE"
}

load_cfg() {
	config_load campus_portal || return 1

	config_get_bool ENABLED main enabled 1
	config_get ACCOUNT main account ""
	config_get PASSWORD main password ""

	GATEWAY="${GATEWAY%/}"
	LAST_CHECK_TARGET="$(extract_ping_target)"

	ACCOUNT_MASKED="$(mask_account "$ACCOUNT")"

	refresh_client_identity
	CLIENT_MAC="$(printf '%s' "$CLIENT_MAC" | tr 'a-z' 'A-Z' | tr -d ':' | tr -d '-' | tr -d ' ')"
	refresh_day_type

	return 0
}

default_gateway() {
	ip route 2>/dev/null | awk '/^default/ { print $3; exit }'
}

classify_connectivity_failure() {
	local detail="$1"
	local gw=""

	gw="$(default_gateway)"

	if [ -n "$gw" ] && ping -c 1 -W "$CHECK_TIMEOUT" "$gw" >/dev/null 2>&1; then
		printf 'upstream'
		return 0
	fi

	case "$detail" in
	*bad\ address*) printf 'dns' ;;
	*[Uu]nreachable*) printf 'route' ;;
	*) printf 'gateway' ;;
	esac
}

resolve_uplink_iface() {
	local name=""
	local status=""
	local l3=""
	local dev=""

	if [ -n "$RECOVER_IFACE" ]; then
		printf '%s' "$RECOVER_IFACE"
		return 0
	fi

	command -v ubus >/dev/null 2>&1 || return 0

	if [ -n "$DETECTED_IFACE" ]; then
		for name in $(ubus list 2>/dev/null | grep '^network\.interface\.'); do
			status="$(ubus call "$name" status 2>/dev/null)" || continue
			json_load "$status" 2>/dev/null
			json_get_var l3 l3_device
			json_get_var dev device
			if [ "$l3" = "$DETECTED_IFACE" ] || [ "$dev" = "$DETECTED_IFACE" ]; then
				printf '%s' "${name#network.interface.}"
				return 0
			fi
		done
	fi

	for name in wwan wan; do
		status="$(ubus call "network.interface.$name" status 2>/dev/null)" || continue
		case "$status" in
		*'"up": true'*|*'"up":true'*) printf '%s' "$name"; return 0 ;;
		esac
	done

	for name in $(ubus list 2>/dev/null | grep '^network\.interface\.'); do
		status="$(ubus call "$name" status 2>/dev/null)" || continue
		case "$status" in
		*'"up": true'*|*'"up":true'*) printf '%s' "${name#network.interface.}"; return 0 ;;
		esac
	done

	return 0
}

recover_allowed() {
	local now=""

	[ "$RECOVER_COOLDOWN" -gt 0 ] || return 0

	now="$(date +%s)"
	if [ "$LAST_RECOVER_TIME" -gt 0 ] && [ $((now - LAST_RECOVER_TIME)) -lt "$RECOVER_COOLDOWN" ]; then
		return 1
	fi

	return 0
}

recover_link() {
	local iface=""

	RECOVER_LEVEL=$((RECOVER_LEVEL + 1))
	[ "$RECOVER_LEVEL" -gt 4 ] && RECOVER_LEVEL=1

	iface="$(resolve_uplink_iface)"
	UPLINK_IFACE="$iface"

	LAST_RECOVER_TIME="$(date +%s)"
	RECOVER_COUNT=$((RECOVER_COUNT + 1))
	LAST_ACTION="link_recover"
	LAST_ACTION_TIME="$(now_human)"

	case "$RECOVER_LEVEL" in
	1)
		LAST_MESSAGE="link_recover_renew"
		log "self-heal level 1: ubus renew ${iface:-unknown}"
		if [ -n "$iface" ]; then
			ubus call "network.interface.$iface" renew >/dev/null 2>&1
		fi
		;;
	2)
		LAST_MESSAGE="link_recover_ifup"
		log "self-heal level 2: ifup ${iface:-unknown}"
		if [ -n "$iface" ]; then
			ifup "$iface" >/dev/null 2>&1
		fi
		;;
	3)
		LAST_MESSAGE="link_recover_restart"
		log "self-heal level 3: ifdown+ifup ${iface:-unknown}"
		if [ -n "$iface" ]; then
			ifdown "$iface" >/dev/null 2>&1
			sleep 2
			ifup "$iface" >/dev/null 2>&1
		fi
		;;
	*)
		LAST_MESSAGE="link_recover_wifi"
		log "self-heal level 4: wifi reload"
		if command -v wifi >/dev/null 2>&1; then
			wifi reload >/dev/null 2>&1
		fi
		if [ -n "$iface" ]; then
			ifup "$iface" >/dev/null 2>&1
		fi
		;;
	esac

	sleep "$RECOVER_WAIT"
	return 0
}

check_connectivity() {
	local output=""
	local detail=""

	output="$(ping -c 1 -W "$CHECK_TIMEOUT" "$LAST_CHECK_TARGET" 2>&1)"
	if [ $? -eq 0 ]; then
		detail="$(printf '%s\n' "$output" | sed -n 's/.*time=\([0-9.]*\).*/\1 ms/p' | head -n 1)"
		[ -n "$detail" ] || detail="pong"
		LAST_CHECK_HTTP="ping_ok"
		LAST_CHECK_DETAIL="$detail"
		return 0
	fi

	LAST_CHECK_HTTP="ping_fail"
	LAST_CHECK_DETAIL="$(printf '%s\n' "$output" | tail -n 1 | tr -d '\r')"
	[ -n "$LAST_CHECK_DETAIL" ] || LAST_CHECK_DETAIL="ping failed"
	return 1
}

check_portal_online() {
	local callback
	local api
	local ip64
	local ipv664
	local response
	local json
	local rc=0
	local crypt_key=""
	local send_callback
	local send_mac
	local send_ip
	local send_ipv6
	local send_js
	local send_method

	PORTAL_STATE="unknown"

	[ -n "$CLIENT_IP" ] || return 2

	callback="dr$(date +%s)$$"
	api="$(join_url "$GATEWAY" "$ONLINE_API_PATH")"
	ip64="$(printf '%s' "$CLIENT_IP" | base64 | tr -d '\r\n')"
	ipv664="$(printf '%s' "$CLIENT_IPV6" | base64 | tr -d '\r\n')"

	crypt_key="$(portal_crypt_key "$CLIENT_IP")"
	send_callback="$(encrypt_field "$callback" "$crypt_key")"
	send_mac="$(encrypt_field "$CLIENT_MAC" "$crypt_key")"
	send_ip="$(encrypt_field "$ip64" "$crypt_key")"
	send_ipv6="$(encrypt_field "$ipv664" "$crypt_key")"
	send_js="$(encrypt_field "$JS_VERSION" "$crypt_key")"
	send_method="$(encrypt_field "$LOGIN_METHOD" "$crypt_key")"

	response="$(curl -4 -L -s --get \
		--connect-timeout "$CHECK_TIMEOUT" \
		--max-time "$CHECK_TIMEOUT" \
		"$api" \
		--data-urlencode "callback=$send_callback" \
		--data-urlencode "user_account=" \
		--data-urlencode "user_password=" \
		--data-urlencode "wlan_user_mac=$send_mac" \
		--data-urlencode "wlan_user_ip=$send_ip" \
		--data-urlencode "wlan_user_ipv6=$send_ipv6" \
		--data-urlencode "uuid=" \
		--data-urlencode "login_method=$send_method" \
		--data-urlencode "wlan_ac_ip=" \
		--data-urlencode "jsVersion=$send_js" \
		--data-urlencode "encrypt=1" \
		--data-urlencode "v=$(date +%s)" 2>/dev/null)"
	rc=$?

	if [ "$rc" -ne 0 ] || [ -z "$response" ]; then
		PORTAL_STATE="unreachable"
		return 2
	fi

	json="$(extract_jsonp "$response")"
	if is_online_json "$json"; then
		PORTAL_STATE="online"
		return 0
	fi

	PORTAL_STATE="offline"
	return 1
}

do_portal_login() {
	local callback
	local api
	local referer
	local response
	local json
	local crypt_key=""
	local send_callback
	local send_method
	local send_account
	local send_password
	local send_ip
	local send_ipv6
	local send_mac
	local send_js
	local send_terminal
	local send_lang
	local send_program
	local send_page

	[ -n "$CLIENT_IP" ] || return 1

	callback="dr$(date +%s)$$"
	api="$(join_url "$GATEWAY" "$LOGIN_API_PATH")"
	referer="$(extract_host_root)"
	[ -z "$referer" ] && referer="$GATEWAY/"

	crypt_key="$(portal_crypt_key "$CLIENT_IP")"
	send_callback="$(encrypt_field "$callback" "$crypt_key")"
	send_method="$(encrypt_field "$LOGIN_METHOD" "$crypt_key")"
	send_account="$(encrypt_field "${ACCOUNT_PREFIX}${ACCOUNT}" "$crypt_key")"
	send_password="$(encrypt_field "$PASSWORD" "$crypt_key")"
	send_ip="$(encrypt_field "$CLIENT_IP" "$crypt_key")"
	send_ipv6="$(encrypt_field "$CLIENT_IPV6" "$crypt_key")"
	send_mac="$(encrypt_field "$CLIENT_MAC" "$crypt_key")"
	send_js="$(encrypt_field "$JS_VERSION" "$crypt_key")"
	send_terminal="$(encrypt_field "$TERMINAL_TYPE" "$crypt_key")"
	send_lang="$(encrypt_field "$LANG_CODE" "$crypt_key")"
	send_program="$(encrypt_field "$PROGRAM_INDEX" "$crypt_key")"
	send_page="$(encrypt_field "$PAGE_INDEX" "$crypt_key")"

	response="$(curl -4 -L -s --get \
		--connect-timeout "$CHECK_TIMEOUT" \
		--max-time "$CHECK_TIMEOUT" \
		"$api" \
		-H "Accept: */*" \
		-H "User-Agent: openwrt-campus-portal/1.0" \
		-H "Referer: $referer" \
		--data-urlencode "callback=$send_callback" \
		--data-urlencode "login_method=$send_method" \
		--data-urlencode "user_account=$send_account" \
		--data-urlencode "user_password=$send_password" \
		--data-urlencode "wlan_user_ip=$send_ip" \
		--data-urlencode "wlan_user_ipv6=$send_ipv6" \
		--data-urlencode "wlan_user_mac=$send_mac" \
		--data-urlencode "wlan_ac_ip=" \
		--data-urlencode "wlan_ac_name=" \
		--data-urlencode "jsVersion=$send_js" \
		--data-urlencode "terminal_type=$send_terminal" \
		--data-urlencode "lang=$send_lang" \
		--data-urlencode "program_index=$send_program" \
		--data-urlencode "page_index=$send_page" \
		--data-urlencode "encrypt=1" \
		--data-urlencode "v=$(date +%s)" 2>/dev/null)"

	[ -z "$response" ] && return 1

	json="$(extract_jsonp "$response")"
	is_success_json "$json"
}

handle_exit() {
	LAST_ACTION="stopped"
	LAST_ACTION_TIME="$(now_human)"
	LAST_MESSAGE="daemon_stopped"
	write_state
	exit 0
}

run_once() {
	local portal_rc=0

	NEXT_SLEEP="$CHECK_INTERVAL"

	if ! load_cfg; then
		LAST_CHECK_TIME="$(now_human)"
		LAST_ACTION="error"
		LAST_ACTION_TIME="$LAST_CHECK_TIME"
		LAST_MESSAGE="load_config_failed"
		write_state
		NEXT_SLEEP=5
		return
	fi

	LAST_CHECK_TIME="$(now_human)"

	if [ "$ENABLED" -ne 1 ]; then
		LOGIN_STATE="disabled"
		INTERNET_CHECK="skip"
		SILENT_STATE="active"
		LAST_ACTION="none"
		LAST_ACTION_TIME="$LAST_CHECK_TIME"
		LAST_MESSAGE="service_disabled"
		log "service disabled"
		write_state
		NEXT_SLEEP="$CHECK_INTERVAL"
		return
	fi

	if [ "$DAY_TYPE" = "workday" ] && is_silent_window; then
		LOGIN_STATE="silent"
		INTERNET_CHECK="skip"
		SILENT_STATE="silent"
		LAST_ACTION="none"
		LAST_ACTION_TIME="$LAST_CHECK_TIME"
		LAST_MESSAGE="silent_hours_skip"
		log "silent hours (workday), skip all checks"
		write_state
		NEXT_SLEEP="$SILENT_SLEEP"
		return
	fi

	SILENT_STATE="active"

	if check_connectivity; then
		FAIL_COUNT=0
		PORTAL_UNREACH_COUNT=0
		RECOVER_LEVEL=0
		PORTAL_STATE="ok"
		LAST_FAIL_REASON=""
		LOGIN_STATE="online"
		INTERNET_CHECK="ok"
		LAST_ACTION="none"
		LAST_ACTION_TIME="$LAST_CHECK_TIME"
		LAST_MESSAGE="bing_reachable"
		write_state
		NEXT_SLEEP="$CHECK_INTERVAL"
		return
	fi

	INTERNET_CHECK="fail"
	log "ping failed: target=$LAST_CHECK_TARGET detail=$LAST_CHECK_DETAIL"

	if [ -z "$CLIENT_IP" ]; then
		LOGIN_STATE="unknown"
		LAST_ACTION="skip_login"
		LAST_ACTION_TIME="$LAST_CHECK_TIME"
		LAST_MESSAGE="missing_client_ip"
		log "skip login: missing client ip"
		write_state
		NEXT_SLEEP="$CHECK_INTERVAL"
		return
	fi

	check_portal_online
	portal_rc=$?

	if [ "$portal_rc" -eq 0 ]; then
		FAIL_COUNT=0
		PORTAL_UNREACH_COUNT=0
		RECOVER_LEVEL=0
		LAST_FAIL_REASON=""
		LOGIN_STATE="online"
		LAST_ACTION="none"
		LAST_ACTION_TIME="$LAST_CHECK_TIME"
		LAST_MESSAGE="bing_failed_but_portal_online"
		log "portal online while ping failed"
		write_state
		NEXT_SLEEP="$CHECK_INTERVAL"
		return
	fi

	if [ "$portal_rc" -eq 2 ]; then
		LAST_FAIL_REASON="$(classify_connectivity_failure "$LAST_CHECK_DETAIL")"
		PORTAL_UNREACH_COUNT=$((PORTAL_UNREACH_COUNT + 1))
		LOGIN_STATE="offline"
		log "portal unreachable (count=$PORTAL_UNREACH_COUNT reason=$LAST_FAIL_REASON)"

		if [ "$AUTO_RECOVER" -eq 1 ] && [ "$PORTAL_UNREACH_COUNT" -ge "$RECOVER_AFTER" ] && recover_allowed; then
			recover_link
			if check_connectivity; then
				FAIL_COUNT=0
				PORTAL_UNREACH_COUNT=0
				RECOVER_LEVEL=0
				PORTAL_STATE="ok"
				LAST_FAIL_REASON=""
				LOGIN_STATE="online"
				INTERNET_CHECK="ok"
				LAST_ACTION="link_recovered"
				LAST_ACTION_TIME="$(now_human)"
				LAST_MESSAGE="link_recovered_after_self_heal"
				log "link recovered after self-heal"
				write_state
				NEXT_SLEEP="$CHECK_INTERVAL"
				return
			fi

			LAST_MESSAGE="link_recover_failed"
			log "self-heal attempted but link still down"
		else
			LAST_ACTION="wait_link"
			LAST_ACTION_TIME="$LAST_CHECK_TIME"
			LAST_MESSAGE="portal_unreachable_wait_recover"
		fi

		write_state
		NEXT_SLEEP="$CHECK_INTERVAL"
		return
	fi

	LOGIN_STATE="offline"
	log "portal reported offline, login required"

	if [ -z "$ACCOUNT" ] || [ -z "$PASSWORD" ]; then
		LAST_ACTION="skip_login"
		LAST_ACTION_TIME="$LAST_CHECK_TIME"
		LAST_MESSAGE="missing_account_or_password"
		log "skip login: missing account or password"
		write_state
		NEXT_SLEEP="$CHECK_INTERVAL"
		return
	fi

	LAST_ACTION="login_attempt"
	LAST_ACTION_TIME="$(now_human)"
	log "login attempt: iface=$DETECTED_IFACE ip=$CLIENT_IP mac=$CLIENT_MAC fail_count=$FAIL_COUNT"

	if do_portal_login; then
		log "portal login api returned success"
		if verify_portal_online_after_login; then
			LOGIN_STATE="online"
			LAST_ACTION="login_success"
			LAST_MESSAGE="auto_login_success"
			record_success_login
			log "portal login verified online"
			FAIL_COUNT=0
			PORTAL_UNREACH_COUNT=0
			RECOVER_LEVEL=0
			LAST_FAIL_REASON=""
			write_state
			NEXT_SLEEP="$CHECK_INTERVAL"
			return
		fi

		LOGIN_STATE="unknown"
		LAST_ACTION="login_uncertain"
		LAST_MESSAGE="login_success_but_verify_failed"
		log "portal login api succeeded but online verification failed after retries"
	else
		LOGIN_STATE="offline"
		LAST_ACTION="login_failed"
		LAST_MESSAGE="auto_login_failed"
		log "portal login api failed"
	fi

	FAIL_COUNT=$((FAIL_COUNT + 1))

	if [ "$FAIL_COUNT" -ge "$MAX_RETRY" ]; then
		LAST_MESSAGE="auto_login_failed_cooldown_${RETRY_COOLDOWN}s"
		log "reached max retry=$MAX_RETRY, cooldown ${RETRY_COOLDOWN}s"
		FAIL_COUNT=0
		NEXT_SLEEP="$RETRY_COOLDOWN"
	else
		NEXT_SLEEP="$(next_backoff "$FAIL_COUNT")"
		log "consecutive failures=$FAIL_COUNT, next retry in ${NEXT_SLEEP}s"
	fi

	write_state
}

main() {
	if ! command -v curl >/dev/null 2>&1; then
		log "curl not found, daemon exits"
		exit 1
	fi

	if ! command -v ping >/dev/null 2>&1; then
		log "ping not found, daemon exits"
		exit 1
	fi

	trap handle_exit INT TERM
	log "daemon started"
	write_state

	while true; do
		run_once
		sleep "$NEXT_SLEEP"
	done
}

main "$@"
