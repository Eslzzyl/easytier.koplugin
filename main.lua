local DataStorage = require("datastorage")
local InputDialog = require("ui/widget/inputdialog")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local _ = dofile((debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])") or "./") .. "translation.lua")
local ffiutil = require("ffi/util")
local T = ffiutil.template

local Plugin = WidgetContainer:extend{
    name = "easytier",
    is_doc_only = false,
}

local DEFAULT_CONFIG = [[# EasyTier core configuration. Add your own network settings; no TUN is enabled.
instance_name = "kindle"

[flags]
no_tun = true
]]

local function quote(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function tomlString(value)
    value = tostring(value):gsub("\\", "\\\\"):gsub('"', '\\"')
        :gsub("\n", "\\n"):gsub("\r", "\\r")
    return '"' .. value .. '"'
end

local function file_exists(path)
    local file = io.open(path, "r")
    if file then file:close(); return true end
    return false
end

local function linesOf(text)
    local lines = {}
    if text:sub(-1) ~= "\n" then text = text .. "\n" end
    for line in text:gmatch("(.-)\n") do
        lines[#lines + 1] = line
    end
    if #lines == 0 then lines[1] = "" end
    return lines
end

local function tomlTableName(line)
    return line:match("^%s*%[%[([%w_.%-]+)%]%]%s*$")
        or line:match("^%s*%[([%w_.%-]+)%]%s*$")
end
local function sectionAt(lines, wanted)
    local first, last, current = nil, nil, ""
    for index, line in ipairs(lines) do
        local section = tomlTableName(line)
        if section then
            if current == wanted and not last then last = index end
            current = section
            if current == wanted and not first then first = index end
        end
    end
    if wanted == "" then first = 0; last = #lines + 1 end
    if not first then return nil end
    if not last then last = #lines + 1 end
    return first, last
end

local function valueBalance(value)
    local square, curly, quoted, escaped = 0, 0, false, false
    for index = 1, #value do
        local char = value:sub(index, index)
        if quoted then
            if escaped then escaped = false
            elseif char == "\\" then escaped = true
            elseif char == '"' then quoted = false end
        elseif char == '"' then quoted = true
        elseif char == "#" then break
        elseif char == "[" then square = square + 1
        elseif char == "]" then square = square - 1
        elseif char == "{" then curly = curly + 1
        elseif char == "}" then curly = curly - 1 end
    end
    return square, curly
end

local function assignmentRange(lines, index)
    local value = lines[index]:match("^%s*[%w_%-]+%s*=%s*(.*)$") or ""
    local square, curly = valueBalance(value)
    local last = index
    while (square > 0 or curly > 0) and last < #lines do
        last = last + 1
        local s, c = valueBalance(lines[last])
        square, curly = square + s, curly + c
    end
    return last
end

local function getTomlAssignment(text, section, key)
    local lines = linesOf(text)
    local first, last = sectionAt(lines, section)
    if not first then return nil end
    local current = section == "" and "" or section
    local start_index = section == "" and 1 or first + 1
    for index = start_index, math.min(last - 1, #lines) do
        local named = tomlTableName(lines[index])
        if named then current = named end
        if current == section and lines[index]:match("^%s*" .. key .. "%s*=") then
            local finish = assignmentRange(lines, index)
            local value = {}
            for row = index, finish do
                value[#value + 1] = lines[row]
            end
            local raw = table.concat(value, "\n")
            return raw:sub(raw:find("=") + 1):gsub("^%s+", ""):gsub("%s+$", "")
        end
    end
    return nil
end

local function setTomlAssignment(text, section, key, assignment)
    local lines = linesOf(text)
    local first, last = sectionAt(lines, section)
    local start_index, end_index
    if section == "" then
        start_index, end_index = 1, #lines + 1
    elseif first then
        start_index, end_index = first + 1, last
    else
        lines[#lines + 1] = ""
        lines[#lines + 1] = "[" .. section .. "]"
        start_index, end_index = #lines + 1, #lines + 1
    end
    local insertion = end_index
    local index = start_index
    while index < end_index and index <= #lines do
        if tomlTableName(lines[index]) then
            insertion = index
            break
        end
        if lines[index]:match("^%s*" .. key .. "%s*=") then
            local finish = assignmentRange(lines, index)
            for row = finish, index, -1 do table.remove(lines, row) end
            if assignment then table.insert(lines, index, assignment) end
            return table.concat(lines, "\n") .. "\n"
        end
        index = index + 1
    end
    if assignment then table.insert(lines, insertion, assignment) end
    return table.concat(lines, "\n") .. "\n"
end

local function getArrayTableRows(text, table_name)
    local rows, current = {}, nil
    for _, line in ipairs(linesOf(text)) do
        local array_table = line:match("^%s*%[%[([%w_.%-]+)%]%]%s*$")
        if array_table then
            current = nil
            if array_table == table_name then
                current = {}
                rows[#rows + 1] = current
            end
        elseif tomlTableName(line) then
            current = nil
        elseif current then
            local key, value = line:match("^%s*([%w_%-]+)%s*=%s*(.-)%s*$")
            if key then current[key] = value end
        end
    end
    return rows
end

local function setArrayTableRows(text, table_name, rows)
    local source, retained, skipping = linesOf(text), {}, false
    for _, line in ipairs(source) do
        local array_table = line:match("^%s*%[%[([%w_.%-]+)%]%]%s*$")
        local table_header = tomlTableName(line)
        if array_table == table_name then
            skipping = true
        elseif table_header then
            skipping = false
        end
        if not skipping then retained[#retained + 1] = line end
    end
    local updated = setTomlAssignment(table.concat(retained, "\n"), "", table_name, nil)
        :gsub("\n+$", "")
    for _, values in ipairs(rows) do
        updated = updated .. "\n\n[[" .. table_name .. "]]\n"
        for key, value in pairs(values) do
            updated = updated .. key .. " = " .. value .. "\n"
        end
    end
    return updated .. "\n"
end

function Plugin:init()
    self.root = DataStorage:getFullDataDir() .. "/easytier"
    lfs.mkdir(self.root)
    self.config_path = self.root .. "/config.toml"
    self.pid_path = self.root .. "/easytier.pid"
    self.log_path = self.root .. "/easytier.log"
    self.settings = LuaSettings:open(self.root .. "/settings.lua")
    if not self.settings:has("binary") then
        local plugin_path = self.path
        if plugin_path:sub(1, 1) ~= "/" then plugin_path = lfs.currentdir() .. "/" .. plugin_path end
        self.settings:saveSetting("binary", plugin_path .. "/bin/easytier-core")
    end
    if not self.settings:has("start_on_launch") then
        self.settings:saveSetting("start_on_launch", self.settings:readSetting("start_on_reader_ready") or false)
    end
    self.settings:delSetting("start_on_reader_ready")
    if not self.settings:has("stop_on_exit") then
        self.settings:saveSetting("stop_on_exit", true)
    end
    if not self.settings:readSetting("safe_plugin_log") then
        -- Previous versions captured daemon output, which can contain the full TOML.
        os.remove(self.log_path)
        self.settings:saveSetting("safe_plugin_log", true)
    end
    self.settings:flush()
    if not file_exists(self.config_path) then
        if os.execute("umask 077; : > " .. quote(self.config_path) .. " 2>/dev/null") == 0 then
            local file = io.open(self.config_path, "w")
            if file then file:write(DEFAULT_CONFIG); file:close() end
        end
    end
    self.config_private = os.execute("chmod 600 " .. quote(self.config_path) .. " >/dev/null 2>&1") == 0
    self.ui.menu:registerToMainMenu(self)
    if not self.config_private then
        self:showMessage(_("Could not secure config.toml permissions; check the runtime filesystem."))
    end
    if self.settings:readSetting("start_on_launch") then
        local ok, message = self:start()
        if not ok then self:showMessage(message) end
    end
end

function Plugin:readConfig()
    local file = io.open(self.config_path, "r")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

function Plugin:writeConfig(text)
    local temp = self.config_path .. ".tmp"
    if os.execute("umask 077; : > " .. quote(temp) .. " 2>/dev/null && chmod 600 " .. quote(temp) .. " >/dev/null 2>&1") ~= 0 then
        return false, _("Could not create a private configuration file.")
    end
    local file = io.open(temp, "w")
    if not file then return false, _("Could not write the configuration file.") end
    local ok = file:write(text)
    file:close()
    if not ok then
        os.remove(temp)
        return false, _("Could not write the configuration file.")
    end
    if not os.rename(temp, self.config_path) then
        os.remove(temp)
        return false, _("Could not save the configuration file.")
    end
    self.config_private = true
    return true
end

function Plugin:appendLog(message)
    local file = io.open(self.log_path, "a")
    if not file then return end
    file:write(os.date("%Y-%m-%d %H:%M:%S"), " ", message, "\n")
    file:close()
end

local function tomlStringValue(value)
    if not value then return "" end
    local quoted = value:match('^"(.*)"$')
    if not quoted then return "" end
    return quoted:gsub("\\n", "\n"):gsub("\\r", "\r"):gsub('\\"', '"'):gsub("\\\\", "\\")
end

local function tomlStringList(value, field)
    local found = {}
    if value then
        for item in value:gmatch(field .. "%s*=%s*\"(.-)\"") do
            found[#found + 1] = tomlStringValue('"' .. item .. '"')
        end
    end
    return table.concat(found, "\n")
end

function Plugin:editBasicConfig(section, key, title, initial, formatter, text_type, multiline, hint)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = initial or "",
        input_hint = hint,
        text_type = text_type,
        fullscreen = multiline,
        condensed = multiline,
        allow_newline = multiline,
        add_nav_bar = multiline,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local assignment, err, array_rows = formatter(dialog:getInputText())
                if err then return self:showMessage(err) end
                local config = self:readConfig() or DEFAULT_CONFIG
                local updated
                if array_rows then
                    updated = setArrayTableRows(config, key, array_rows)
                else
                    updated = setTomlAssignment(config, section, key, assignment)
                end
                local ok, message = self:writeConfig(updated)
                if not ok then return self:showMessage(message) end
                UIManager:close(dialog)
                self:showMessage(_("Setting saved. Restart EasyTier to apply it."))
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Plugin:showBasicSettings()
    local config = self:readConfig() or DEFAULT_CONFIG
    local network_name = tomlStringValue(getTomlAssignment(config, "network_identity", "network_name"))
    local network_secret = tomlStringValue(getTomlAssignment(config, "network_identity", "network_secret"))
    local peer_rows = getArrayTableRows(config, "peer")
    local peer_uris = {}
    for _, peer in ipairs(peer_rows) do
        local uri = tomlStringValue(peer.uri)
        if uri ~= "" then peer_uris[#peer_uris + 1] = uri end
    end
    if #peer_uris == 0 then
        peer_uris = {}
        for uri in tomlStringList(getTomlAssignment(config, "", "peer"), "uri"):gmatch("[^\n]+") do
            peer_uris[#peer_uris + 1] = uri
        end
    end
    local ipv4 = tomlStringValue(getTomlAssignment(config, "", "ipv4"))
    local forwards, forward_rows = {}, getArrayTableRows(config, "port_forward")
    for _, rule in ipairs(forward_rows) do
        local proto = tomlStringValue(rule.proto)
        local bind = tomlStringValue(rule.bind_addr)
        local dst = tomlStringValue(rule.dst_addr)
        if proto ~= "" and bind ~= "" and dst ~= "" then
            forwards[#forwards + 1] = proto .. " | " .. bind .. " | " .. dst
        end
    end
    if #forwards == 0 then
        local forward_value = getTomlAssignment(config, "", "port_forward")
        if forward_value then
            for block in forward_value:gmatch("{(.-)}") do
                local proto = block:match('proto%s*=%s*"([^"]+)"')
                local bind = block:match('bind_addr%s*=%s*"([^"]+)"')
                local dst = block:match('dst_addr%s*=%s*"([^"]+)"')
                if proto and bind and dst then forwards[#forwards + 1] = proto .. " | " .. bind .. " | " .. dst end
            end
        end
    end
    local Menu = require("ui/widget/menu")
    local menu = Menu:new{
        title = _("EasyTier basic settings"),
        item_table = {
            { text = _("Network name"), callback = function()
                self:editBasicConfig("network_identity", "network_name", _("Network name"), network_name,
                    function(value) return "network_name = " .. tomlString(value) end)
            end },
            { text = _("Network secret (masked)"), callback = function()
                self:editBasicConfig("network_identity", "network_secret", _("Network secret"), network_secret,
                    function(value) return "network_secret = " .. tomlString(value) end, "password")
            end },
            { text = _("Entry node addresses (one per line)"), callback = function()
                self:editBasicConfig("", "peer", _("Entry node addresses, one per line"), table.concat(peer_uris, "\n"),
                    function(value)
                        local peers, unchanged = {}, {}
                        for _, peer in ipairs(peer_rows) do
                            local uri = tomlStringValue(peer.uri)
                            if uri ~= "" then unchanged[uri] = peer end
                        end
                        for uri in (value .. "\n"):gmatch("(.-)\n") do
                            uri = uri:match("^%s*(.-)%s*$")
                            if uri ~= "" then
                                local entry = {}
                                local old = unchanged[uri]
                                if old then
                                    for name, raw_value in pairs(old) do
                                        if name ~= "uri" then entry[name] = raw_value end
                                    end
                                end
                                entry.uri = tomlString(uri)
                                peers[#peers + 1] = entry
                            end
                        end
                        return nil, nil, peers
                    end, nil, true, _("Example: tcp://example.com:11010"))
            end },
            { text = _("IPv4 address (optional)"), callback = function()
                self:editBasicConfig("", "ipv4", _("IPv4 address (CIDR)"), ipv4,
                    function(value)
                        value = value:match("^%s*(.-)%s*$")
                        if value == "" then return nil end
                        return "ipv4 = " .. tomlString(value)
                    end)
            end },
            { text = _("Port forwards (proto | bind | destination)"), callback = function()
                self:editBasicConfig("", "port_forward", _("Port forwards, one rule per line"),
                    table.concat(forwards, "\n"), function(value)
                        local rules = {}
                        for line in (value .. "\n"):gmatch("(.-)\n") do
                            line = line:match("^%s*(.-)%s*$")
                            if line ~= "" then
                                local proto, bind, dst = line:match("^(%w+)%s*|%s*(.-)%s*|%s*(.-)%s*$")
                                if not proto or not bind or not dst or (proto ~= "tcp" and proto ~= "udp") then
                                    return nil, _("Use one rule per line: tcp | bind address | destination address.")
                                end
                                rules[#rules + 1] = {
                                    bind_addr = tomlString(bind),
                                    dst_addr = tomlString(dst),
                                    proto = tomlString(proto),
                                }
                            end
                        end
                        return nil, nil, rules
                    end, nil, true)
            end },
            { text = _("More network settings"), callback = function() self:showAdvancedSettings() end },
        },
    }
    UIManager:show(menu)
end

function Plugin:showAdvancedSettings()
    local Menu = require("ui/widget/menu")
    local menu
    local items = {}
    local function addString(label, section, key, hint, validate)
        items[#items + 1] = { text = label, callback = function()
            local config = self:readConfig() or DEFAULT_CONFIG
            local current = tomlStringValue(getTomlAssignment(config, section, key))
            self:editBasicConfig(section, key, label, current, function(value)
                value = value:match("^%s*(.-)%s*$")
                if validate and value ~= "" and not validate(value) then
                    return nil, _("Invalid value.")
                end
                return value ~= "" and key .. " = " .. tomlString(value) or nil
            end, nil, false, hint)
        end }
    end
    local function addToggle(label, section, key, default, inverted, warning)
        items[#items + 1] = { text = label, callback = function()
            local config = self:readConfig() or DEFAULT_CONFIG
            local raw = getTomlAssignment(config, section, key)
            local current = raw and raw:match("^%s*(%a+)") or nil
            local enabled = current == "true" or (current ~= "false" and default)
            if inverted then enabled = not enabled end
            local dialog
            dialog = require("ui/widget/confirmbox"):new{
                text = T(_("%1: %2\n\nChange this setting?"), label, enabled and _("On") or _("Off"))
                    .. (warning and "\n\n" .. warning or ""),
                ok_text = enabled and _("Turn off") or _("Turn on"),
                ok_callback = function()
                    local new_value = not enabled
                    if inverted then new_value = not new_value end
                    local latest = self:readConfig() or DEFAULT_CONFIG
                    local ok, err = self:writeConfig(setTomlAssignment(latest, section, key,
                        key .. " = " .. tostring(new_value)))
                    self:showMessage(ok and _("Setting saved. Restart EasyTier to apply it.") or err)
                end,
            }
            UIManager:show(dialog)
        end }
    end
    addString(_("Device name"), "", "hostname")
    addString(_("Instance name"), "", "instance_name")
    local tun_warning = _("TUN and subnet proxy require device and system support; TUN may also require elevated permissions.")
    addToggle(_("Automatic IPv4 address"), "", "dhcp", false, false, tun_warning)
    addToggle(_("TUN interface"), "flags", "no_tun", false, true, tun_warning)
    items[#items + 1] = { text = _("TUN MTU"), callback = function()
        local config = self:readConfig() or DEFAULT_CONFIG
        local raw = getTomlAssignment(config, "flags", "mtu")
        self:editBasicConfig("flags", "mtu", _("TUN MTU"), raw or "", function(value)
            value = value:match("^%s*(.-)%s*$")
            if value == "" then return nil end
            local n = tonumber(value)
            if not value:match("^%d+$") or not n or n < 1 or n > 65535 then
                return nil, _("Enter a number from 1 to 65535.")
            end
            return "mtu = " .. n
        end, nil, false, _("Leave empty to use the EasyTier default."))
    end }
    addString(_("Default connection protocol"), "flags", "default_protocol",
        _("For example: tcp, udp, ws, wss, quic or ring."), function(value)
            return value == "tcp" or value == "udp" or value == "ws" or value == "wss"
                or value == "quic" or value == "ring"
        end)
    addToggle(_("P2P connections"), "flags", "disable_p2p", false, true)
    addToggle(_("Prefer low latency"), "flags", "latency_first", false)
    addToggle(_("Encryption"), "flags", "enable_encryption", true, false,
        _("Peers must use the same encryption setting."))
    addToggle(_("Private mode"), "flags", "private_mode", false)
    items[#items + 1] = { text = _("Listener addresses"), callback = function()
        local config = self:readConfig() or DEFAULT_CONFIG
        local raw = getTomlAssignment(config, "", "listeners")
        local values = {}
        if raw then
            for value in raw:gmatch('"([^"]*)"') do values[#values + 1] = value end
        end
        self:editBasicConfig("", "listeners", _("Listener addresses, one per line"),
            table.concat(values, "\n"), function(value)
                local result = {}
                for line in (value .. "\n"):gmatch("(.-)\n") do
                    line = line:match("^%s*(.-)%s*$")
                    if line ~= "" then result[#result + 1] = tomlString(line) end
                end
                return "listeners = [" .. table.concat(result, ", ") .. "]"
            end, nil, true, _("Example: tcp://0.0.0.0:11010; empty disables listeners."))
    end }
    addString(_("SOCKS5 listen address"), "", "socks5_proxy",
        _("Example: socks5://127.0.0.1:1080; leave empty to disable."),
        function(value)
            local port = value:match("^socks5://[^/:%s]+:(%d+)$")
            return port and tonumber(port) > 0 and tonumber(port) <= 65535
        end)
    items[#items + 1] = { text = _("Subnet proxy networks"), callback = function()
        local config = self:readConfig() or DEFAULT_CONFIG
        if getTomlAssignment(config, "", "proxy_network") then
            return self:showMessage(_("Edit inline subnet proxy entries in the TOML editor."))
        end
        local lines, in_proxy = linesOf(config), false
        for index, line in ipairs(lines) do
            local header = tomlTableName(line)
            if header then in_proxy = line:match("^%s*%[%[proxy_network%]%]") ~= nil end
            if in_proxy and line:match("^%s*[%w_%-]+%s*=") and assignmentRange(lines, index) > index then
                return self:showMessage(_("Edit multiline subnet proxy entries in the TOML editor."))
            end
        end
        local rows = getArrayTableRows(config, "proxy_network")
        local values, old = {}, {}
        for _, row in ipairs(rows) do
            local cidr = tomlStringValue(row.cidr)
            if cidr ~= "" then
                values[#values + 1] = cidr
                old[cidr] = row
            end
        end
        self:editBasicConfig("", "proxy_network", _("Subnet proxy networks, one CIDR per line"),
            table.concat(values, "\n"), function(value)
                local result = {}
                for line in (value .. "\n"):gmatch("(.-)\n") do
                    line = line:match("^%s*(.-)%s*$")
                    if line ~= "" then
                        local row = old[line] or {}
                        row.cidr = tomlString(line)
                        result[#result + 1] = row
                    end
                end
                return nil, nil, result
            end, nil, true, tun_warning)
    end }
    menu = Menu:new{ title = _("More network settings"), item_table = items }
    UIManager:show(menu)
end
function Plugin:ownedPid()
    local file = io.open(self.pid_path, "r")
    if not file then return nil end
    local pid = file:read("*a")
    file:close()
    pid = tonumber((pid or ""):match("^%s*(%d+)%s*$"))
    if not pid or pid < 2 or pid ~= math.floor(pid) then return nil end
    -- Never signal a PID unless /proc confirms it is our configured executable
    -- and its command line references this plugin's private config file.
    local cmdline = "/proc/" .. pid .. "/cmdline"
    local proc = io.open(cmdline, "rb")
    if not proc then return nil end
    local args = proc:read("*a") or ""
    proc:close()
    local binary = self.settings:readSetting("binary")
    if binary and args:find(binary, 1, true) and args:find(self.config_path, 1, true) then return pid end
    return nil
end

function Plugin:status()
    local pid = self:ownedPid()
    if pid then return T(_("Running (PID %1)"), pid) end
    os.remove(self.pid_path)
    return _("Stopped")
end

function Plugin:updateStatusItem()
    if self.status_item then
        self.status_item.text = T(_("Status: %1"), self:status())
    end
end

function Plugin:start()
    if self:ownedPid() then
        self:updateStatusItem()
        return true, _("EasyTier is already running.")
    end
    if not self.config_private then
        return false, _("EasyTier config permissions are not private; save the TOML again to secure it.")
    end
    local binary = self.settings:readSetting("binary")
    if not binary or not file_exists(binary) then
        self:appendLog(_("Start failed: executable file is missing."))
        self:updateStatusItem()
        return false, _("EasyTier executable is missing. Set its path in the plugin settings.")
    end
    local command = "cd " .. quote(self.root) .. " || exit 1; nohup " .. quote(binary) ..
        " --config-file " .. quote(self.config_path) ..
        " >/dev/null 2>&1 </dev/null & pid=$!; echo $pid > " .. quote(self.pid_path) ..
        "; sleep 1; kill -0 $pid >/dev/null 2>&1"
    local result = os.execute(command)
    if result ~= 0 or not self:ownedPid() then
        os.remove(self.pid_path)
        self:appendLog(_("Start failed: process exited during launch; check executable, mount options, and TOML syntax."))
        self:updateStatusItem()
        return false, _("EasyTier did not start. Check the plugin log; the executable filesystem may be mounted noexec.")
    end
    self:appendLog(_("EasyTier started."))
    self:updateStatusItem()
    return true, _("EasyTier started.")
end

function Plugin:stop()
    local pid = self:ownedPid()
    if not pid then
        os.remove(self.pid_path)
        self:updateStatusItem()
        return true, _("EasyTier is not running.")
    end
    -- PID was checked against /proc immediately above; signal only that process.
    local result = os.execute("kill -TERM " .. tostring(pid) .. " >/dev/null 2>&1")
    if result ~= 0 then return false, _("Could not stop EasyTier.") end
    self:appendLog(_("TERM sent to EasyTier."))
    local function waitForExit(attempts)
        for _ = 1, attempts do
            if not self:ownedPid() then return true end
            ffiutil.sleep(0.1)
        end
        return not self:ownedPid()
    end
    local stopped = waitForExit(20)
    if not stopped and self:ownedPid() then
        os.execute("kill -KILL " .. tostring(pid) .. " >/dev/null 2>&1")
        stopped = waitForExit(10)
    end
    if not stopped then
        self:updateStatusItem()
        return false, _("Could not stop EasyTier.")
    end
    os.remove(self.pid_path)
    self:updateStatusItem()
    return true, _("EasyTier stopped.")
end

function Plugin:showMessage(text)
    UIManager:show(InfoMessage:new{ text = text })
end

function Plugin:showConfig()
    local dialog
    dialog = InputDialog:new{
        title = _("EasyTier TOML configuration"),
        input = self:readConfig() or DEFAULT_CONFIG,
        fullscreen = true,
        condensed = true,
        allow_newline = true,
        add_nav_bar = true,
        save_callback = function(text)
            local ok, err = self:writeConfig(text)
            if not ok then return false, err end
            return true, _("Configuration saved. Restart EasyTier to apply it.")
        end,
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Plugin:showLog()
    local file = io.open(self.log_path, "r")
    if not file then return self:showMessage(_("No EasyTier log yet.")) end
    local text = file:read("*a") or ""
    file:close()
    local config = self:readConfig() or ""
    local secret = tomlStringValue(getTomlAssignment(config, "network_identity", "network_secret"))
    if secret ~= "" then
        local pattern = secret:gsub("([^%w])", "%%%1")
        text = text:gsub(pattern, _("[redacted]"))
    end
    -- Keep the eink dialog responsive on large logs.
    if #text > 12000 then text = text:sub(-12000) end
    local viewer = TextViewer:new{
        title = _("EasyTier plugin log"),
        text = text,
        text_type = "code",
        alignment = "left",
        auto_para_direction = false,
        add_default_buttons = true,
    }
    UIManager:show(viewer)
end

function Plugin:editSetting(title, current, callback)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = tostring(current or ""),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local value = dialog:getInputText():match("^%s*(.-)%s*$")
                callback(value)
                UIManager:close(dialog)
                self:showMessage(_("Setting saved."))
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Plugin:toggleSetting(key, label)
    local value = not self.settings:readSetting(key)
    self.settings:saveSetting(key, value)
    self.settings:flush()
    self:showMessage(T(value and _("%1 enabled.") or _("%1 disabled."), label))
end

function Plugin:addToMainMenu(items)
    local status_item = {
        text = T(_("Status: %1"), self:status()),
        callback = function()
            self:updateStatusItem()
            self:showMessage(T(_("EasyTier: %1"), self:status()))
        end,
    }
    self.status_item = status_item
    items.easytier = {
        text = _("EasyTier"), sorting_hint = "network",
        sub_item_table = {
            status_item,
            { text = _("Start"), callback = function() local _, msg = self:start(); self:showMessage(msg) end },
            { text = _("Stop"), callback = function() local _, msg = self:stop(); self:showMessage(msg) end },
            { text = _("Basic network settings"), callback = function() self:showBasicSettings() end },
            { text = _("Edit TOML configuration"), callback = function() self:showConfig() end },
            { text = _("Set executable path"), callback = function()
                self:editSetting(_("EasyTier executable path"), self.settings:readSetting("binary"), function(value)
                    self.settings:saveSetting("binary", value); self.settings:flush()
                end)
            end },
            { text = _("View log"), callback = function() self:showLog() end },
            { text = T(_("Start on KOReader launch: %1"), self.settings:readSetting("start_on_launch") and _("On") or _("Off")), callback = function()
                self:toggleSetting("start_on_launch", _("Start on launch"))
            end },
            { text = T(_("Stop on KOReader exit: %1"), self.settings:readSetting("stop_on_exit") and _("On") or _("Off")), callback = function()
                self:toggleSetting("stop_on_exit", _("Stop on exit"))
            end },
        },
    }
end


function Plugin:stopPlugin()
    local ok, message = self:stop()
    if ok then return true end
    return false, message
end

function Plugin:onExit()
    if self.settings:readSetting("stop_on_exit") then self:stop() end
end

return Plugin
