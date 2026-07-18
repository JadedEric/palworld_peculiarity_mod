---@diagnostic disable: undefined-global
--[[
  main.lua
  --------
  Entry point. Deliberately thin: adding a unit should never require editing
  this file. Everything is driven by `settings.lua` and each unit's own
  declared dependencies.
]]

local Loader = require("core/loader")

Loader.boot()

-- Exposed for the UE4SS console during development:
--   Peculiarity.reload()
--   Peculiarity.status()
_G.Peculiarity = {
    reload   = Loader.reload,
    status   = Loader.status,
    shutdown = Loader.shutdown,
    get      = Loader.get,
}