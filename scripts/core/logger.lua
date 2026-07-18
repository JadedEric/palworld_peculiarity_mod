---@diagnostic disable: undefined-global
--[[
  core/logger.lua
  ---------------
  Levelled, namespaced logging.

  Every unit gets its own scoped logger from the loader, so output is always
  attributable to a specific module without the module having to remember to
  say who it is. Level is set once from settings and applies globally.
]]

local logger = {}

local LEVELS = {
    trace = 10,
    debug = 20,
    info  = 30,
    warn  = 40,
    error = 50,
    off   = 100,
}

local ORDER = { "trace", "debug", "info", "warn", "error" }

local threshold = LEVELS.info
local tag       = "Peculiarity"

--- Set the global minimum level. Unknown names fall back to info.
---@param name string
---@return boolean ok  false when the name was not recognised
function logger.setLevel(name)
    local level = LEVELS[tostring(name):lower()]
    if not level then
        threshold = LEVELS.info
        return false
    end
    threshold = level
    return true
end

---@return string
function logger.getLevel()
    for name, value in pairs(LEVELS) do
        if value == threshold then return name end
    end
    return "info"
end

local function emit(levelName, scope, message)
    if LEVELS[levelName] < threshold then return end
    print(string.format("[%s][%s][%s] %s\n",
        tag, levelName:upper(), scope, tostring(message)))
end

--- Build a logger bound to a scope name.
---@param scope string
function logger.scoped(scope)
    local scoped = {}
    for _, levelName in ipairs(ORDER) do
        scoped[levelName] = function(message)
            emit(levelName, scope, message)
        end
    end

    --- Convenience for the common "label: value" shape.
    function scoped.kv(levelName, label, value)
        local fn = scoped[levelName] or scoped.info
        fn(string.format("%s: %s", label, tostring(value)))
    end

    return scoped
end

return logger