local fs = require "nixio.fs"
local sys = require "luci.sys"
local jsonc = require "luci.jsonc"
local util = require "luci.util"

local STATE_FILE = "/tmp/campus_portal_state.json"
local HISTORY_FILE = "/tmp/campus_portal_login_history.log"
local LOG_FILE = "/tmp/campus_portal.log"
local DETECT_SCRIPT = "/usr/sbin/campus_portal_detect.sh"

local function read_state()
	local raw = fs.readfile(STATE_FILE)
	if not raw or raw == "" then
		return {}
	end

	local obj = jsonc.parse(raw)
	if type(obj) ~= "table" then
		return {}
	end

	return obj
end

local function read_detect()
	local result = {
		iface = "",
		ip = "",
		mac = ""
	}

	if not fs.access(DETECT_SCRIPT) then
		return result
	end

	local raw = sys.exec(DETECT_SCRIPT .. " 2>/dev/null")
	for line in raw:gmatch("[^\r\n]+") do
		local key, value = line:match("^([%w_]+)=(.*)$")
		if key then
			result[key] = value
		end
	end

	return result
end

local function read_history()
	local records = {}
	local raw = fs.readfile(HISTORY_FILE)

	if not raw or raw == "" then
		return records
	end

	for line in raw:gmatch("[^\r\n]+") do
		local item = {}
		item.time, item.account, item.iface, item.ip, item.mac, item.gateway =
			line:match("^([^|]*)|([^|]*)|([^|]*)|([^|]*)|([^|]*)|([^|]*)$")

		if item.time then
			table.insert(records, 1, item)
		end
	end

	return records
end

local function read_log_tail(limit)
	local raw = fs.readfile(LOG_FILE)
	local lines = {}
	local start
	local out = {}
	local i

	if not raw or raw == "" then
		return ""
	end

	for line in raw:gmatch("[^\r\n]+") do
		table.insert(lines, line)
	end

	start = math.max(#lines - limit + 1, 1)
	for i = start, #lines do
		table.insert(out, lines[i])
	end

	return table.concat(out, "\n")
end

local function first_nonempty(...)
	local i

	for i = 1, select("#", ...) do
		local value = select(i, ...)
		if value and value ~= "" then
			return value
		end
	end

	return ""
end

local function map_login_state(value)
	if value == "online" then
		return "在线"
	elseif value == "offline" then
		return "离线"
	elseif value == "disabled" then
		return "已禁用"
	elseif value == "silent" then
		return "静默中"
	end

	return "未知"
end

local function map_check_state(value)
	if value == "ok" then
		return "成功"
	elseif value == "fail" then
		return "失败"
	elseif value == "skip" then
		return "跳过"
	end

	return "未知"
end

local function map_day_type(value)
	if value == "workday" then
		return "工作日"
	elseif value == "restday" then
		return "休息日/节假日"
	end

	return "未判定"
end

local function map_silent_state(value)
	if value == "silent" then
		return "静默中"
	elseif value == "active" then
		return "正常"
	end

	return "未知"
end

local function map_portal_state(value)
	if value == "ok" then
		return "联网正常"
	elseif value == "online" then
		return "门户在线"
	elseif value == "offline" then
		return "门户可达未登录"
	elseif value == "unreachable" then
		return "门户不可达"
	end

	return "未知"
end

local function map_fail_reason(value)
	if value == "dns" then
		return "DNS 解析失败"
	elseif value == "route" then
		return "路由不可达"
	elseif value == "gateway" then
		return "网关不可达"
	elseif value == "upstream" then
		return "上游/认证问题"
	end

	return "-"
end

local state = read_state()
local detect = read_detect()
local history = read_history()
local log_tail_text = read_log_tail(20)

m = Map("campus_portal", "校园网自动登录",
	"全程稳网不摸鱼₍ᐢ.ˬ.ᐢ₎♡~守护你的快乐冲浪")

s = m:section(NamedSection, "main", "campus_portal", "运行状态与配置")
s.anonymous = true
s.addremove = false

status = s:option(DummyValue, "_login_state", "当前登录状态")
function status.cfgvalue()
	return map_login_state(state.login_state)
end

check = s:option(DummyValue, "_last_check", "最后一次联网检查")
function check.cfgvalue()
	local result = map_check_state(state.internet_check)
	local time = state.last_check_time or "-"
	local target = state.last_check_target or "cn.bing.com"
	local detail = state.last_check_detail or "-"
	return string.format("%s (时间: %s, 目标: %s, 详情: %s)", result, time, target, detail)
end

action = s:option(DummyValue, "_last_action", "最后动作")
function action.cfgvalue()
	local name = state.last_action or "-"
	local time = state.last_action_time or "-"
	local message = state.last_message or "-"
	return string.format("%s (时间: %s, 说明: %s)", name, time, message)
end

day_type = s:option(DummyValue, "_day_type", "今日类型")
function day_type.cfgvalue()
	return map_day_type(state.day_type)
end

silent_state = s:option(DummyValue, "_silent_state", "静默状态")
function silent_state.cfgvalue()
	return map_silent_state(state.silent_state)
end

fail_count = s:option(DummyValue, "_fail_count", "连续失败次数 / 下次等待")
function fail_count.cfgvalue()
	local count = state.fail_count or "0"
	local next_sleep = state.next_sleep or "-"
	return string.format("连续失败: %s 次, 下次检测等待: %s 秒", count, next_sleep)
end

portal_state = s:option(DummyValue, "_portal_state", "门户可达性")
function portal_state.cfgvalue()
	return map_portal_state(state.portal_state)
end

fail_reason = s:option(DummyValue, "_fail_reason", "最近失败原因")
function fail_reason.cfgvalue()
	return map_fail_reason(state.last_fail_reason)
end

recover_info = s:option(DummyValue, "_recover_info", "链路自愈")
function recover_info.cfgvalue()
	local unreach = state.unreach_count or "0"
	local count = state.recover_count or "0"
	local level = state.recover_level or "0"
	local iface = first_nonempty(state.uplink_iface, state.detected_iface, "-")
	return string.format("连续不可达: %s 次, 已自愈: %s 次, 下次级别: %s, 自愈接口: %s", unreach, count, level, iface)
end

detected_iface = s:option(DummyValue, "_detected_iface", "自动识别接口")
function detected_iface.cfgvalue()
	return first_nonempty(state.detected_iface, detect.iface, "-")
end

detected_ip = s:option(DummyValue, "_resolved_client_ip", "自动识别终端 IPv4")
function detected_ip.cfgvalue()
	return first_nonempty(state.resolved_client_ip, detect.ip, "-")
end

detected_mac = s:option(DummyValue, "_resolved_client_mac", "自动识别终端 MAC")
function detected_mac.cfgvalue()
	return first_nonempty(state.resolved_client_mac, detect.mac, "-")
end

enabled = s:option(Flag, "enabled", "启用守护进程")
enabled.default = "1"
enabled.rmempty = false
enabled.description = "关闭后守护进程仍会运行，但不会执行任何检测或登录动作。"

account = s:option(Value, "account", "账号")
account.rmempty = true
account.placeholder = "请输入校园网账号（学号）"

password = s:option(Value, "password", "密码")
password.password = true
password.rmempty = true
password.placeholder = "请输入校园网密码"

history_title = s:option(DummyValue, "_history_title", "最近5次成功登录记录")
function history_title.cfgvalue()
	if #history == 0 then
		return "暂无成功登录记录"
	end
	return string.format("共显示最近 %d 条记录", math.min(#history, 5))
end

local i
for i = 1, 5 do
	local opt = s:option(DummyValue, "_history_" .. i, "成功记录 " .. i)
	function opt.cfgvalue()
		local item = history[i]
		if not item then
			return "-"
		end

		return string.format(
			"%s | 账号: %s | 接口: %s | IPv4: %s | MAC: %s | 网关: %s",
			item.time or "-",
			item.account or "-",
			item.iface or "-",
			item.ip or "-",
			item.mac or "-",
			item.gateway or "-"
		)
	end
end

log_path = s:option(DummyValue, "_log_path", "日志文件")
function log_path.cfgvalue()
	return LOG_FILE
end

log_tail = s:option(DummyValue, "_log_tail", "最近日志")
log_tail.rawhtml = true
function log_tail.cfgvalue()
	if log_tail_text == "" then
		return "暂无日志"
	end

	return "<pre style=\"white-space:pre-wrap;max-height:320px;overflow:auto;\">" ..
		util.pcdata(log_tail_text) ..
		"</pre>"
end

return m
