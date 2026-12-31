local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local T = require("ffi/util").template

local ACTIONS_CANDIDATES = {
    "/usr/local/chargelimit/actions.sh",
    "/var/local/chargelimit/actions.sh",
}

local VALID_ACTIONS = {
    status = true,
    toggle = true,
    limit = true,
    ["limit-off"] = true,
    ["limit-70"] = true,
    ["limit-80"] = true,
    ["limit-90"] = true,
    start = true,
    ["start-on"] = true,
    ["start-off"] = true,
    full = true,
    activity = true,
    diagnose = true,
    labels = true,
}

local ChargeLimit = WidgetContainer:extend{
    name = "chargelimit",
}

local function findActionsScript()
    local env_path = os.getenv("CHARGELIMIT_ACTIONS")
    if env_path and env_path ~= "" and lfs.attributes(env_path, "mode") == "file" then
        return env_path
    end
    for _i, path in ipairs(ACTIONS_CANDIDATES) do
        if lfs.attributes(path, "mode") == "file" then
            return path
        end
    end
    return nil
end

local function trim(s)
    return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function runAction(action)
    if not VALID_ACTIONS[action] then
        return nil, _("Unknown Charge Limit action.")
    end
    local script = findActionsScript()
    if not script then
        return nil, _("Charge Limit is not installed on this device.")
    end
    local quoted = "'" .. script:gsub("'", "'\\''") .. "'"
    local handle = io.popen("sh " .. quoted .. " " .. action .. " 2>&1")
    if not handle then
        return nil, _("Failed to run Charge Limit.")
    end
    local out = handle:read("*a") or ""
    handle:close()
    return trim(out)
end

local function readLabels()
    local out, err = runAction("labels")
    if not out then
        return nil, err
    end
    local state = {}
    for line in out:gmatch("[^\r\n]+") do
        local k, v = line:match("^([^=]+)=(.*)$")
        if k then
            state[k] = v
        end
    end
    state.enabled = state.enabled_value == "1"
    state.start = state.start_value == "1"
    state.limit = state.limit_value or "80"
    state.full = state.full_value == "1"
    return state
end

function ChargeLimit:init()
    self._state = nil
    self._state_loaded = false
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function ChargeLimit:getState(refresh)
    if refresh or not self._state_loaded then
        self._state = readLabels()
        self._state_loaded = true
    end
    return self._state
end

function ChargeLimit:onDispatcherRegisterActions()
    Dispatcher:registerAction("charge_limit_status", {
        category = "none",
        event = "ShowChargeLimitStatus",
        title = _("Charge Limit: show status"),
        general = true,
    })
    Dispatcher:registerAction("charge_limit_toggle", {
        category = "none",
        event = "ToggleChargeLimit",
        title = _("Charge Limit: toggle on/off"),
        general = true,
    })
end

function ChargeLimit:onShowChargeLimitStatus()
    self:showTextResult(_("Charge Limit Status"), "status")
    return true
end

function ChargeLimit:onToggleChargeLimit()
    local out, err = runAction("toggle")
    self:getState(true)
    UIManager:show(InfoMessage:new{
        text = out ~= "" and out or err,
        timeout = 3,
    })
    return true
end

function ChargeLimit:showTextResult(title, action)
    local out, err = runAction(action)
    local text = (out and out ~= "") and out or err or _("No output.")
    UIManager:show(TextViewer:new{
        title = title,
        text = text,
    })
end

function ChargeLimit:addToMainMenu(menu_items)
    local function buildLimitSubmenu()
        local function makeLimitItem(label, action, is_checked)
            return {
                text = label,
                radio = true,
                checked_func = is_checked,
                callback = function()
                    local out, err = runAction(action)
                    self:getState(true)
                    UIManager:show(InfoMessage:new{
                        text = out ~= "" and out or err,
                        timeout = 2,
                    })
                end,
            }
        end
        return {
            makeLimitItem(_("Off (charge to 100%)"), "limit-off", function()
                local s = self:getState(false)
                return s ~= nil and not s.enabled
            end),
            makeLimitItem("70%", "limit-70", function()
                local s = self:getState(false)
                return s ~= nil and s.enabled and s.limit == "70"
            end),
            makeLimitItem("80%", "limit-80", function()
                local s = self:getState(false)
                return s ~= nil and s.enabled and s.limit == "80"
            end),
            makeLimitItem("90%", "limit-90", function()
                local s = self:getState(false)
                return s ~= nil and s.enabled and s.limit == "90"
            end),
        }
    end

    menu_items.charge_limit = {
        text = _("Charge Limit"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            self:getState(true)
            return {
                {
                    text = _("Charge status"),
                    callback = function()
                        self:showTextResult(_("Charge Limit Status"), "status")
                    end,
                },
                {
                    text_func = function()
                        local s = self:getState(false)
                        if not s then return _("Limit (not installed)") end
                        if not s.enabled then return _("Limit: Off") end
                        return T(_("Limit: %1%"), s.limit)
                    end,
                    sub_item_table_func = buildLimitSubmenu,
                },
                {
                    text = _("On at restart"),
                    checked_func = function()
                        local s = self:getState(false)
                        return s ~= nil and s.start
                    end,
                    callback = function()
                        local out, err = runAction("start")
                        self:getState(true)
                        UIManager:show(InfoMessage:new{
                            text = out ~= "" and out or err,
                            timeout = 2,
                        })
                    end,
                },
                {
                    text = _("Full charge once"),
                    enabled_func = function()
                        local s = self:getState(false)
                        return s ~= nil and s.enabled
                    end,
                    checked_func = function()
                        local s = self:getState(false)
                        return s ~= nil and s.full
                    end,
                    callback = function()
                        local out, err = runAction("full")
                        self:getState(true)
                        UIManager:show(InfoMessage:new{
                            text = out ~= "" and out or err,
                            timeout = 3,
                        })
                    end,
                },
                {
                    text = _("Charge activity"),
                    separator = true,
                    callback = function()
                        self:showTextResult(_("Charge Activity"), "activity")
                    end,
                },
                {
                    text = _("Charge diagnostics"),
                    callback = function()
                        self:showTextResult(_("Charge Diagnostics"), "diagnose")
                    end,
                },
            }
        end,
    }
end

return ChargeLimit
