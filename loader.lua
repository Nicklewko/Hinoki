--=====================================================================
--  Hinoki Roblox Client - loader
--  Downloads and runs each module from GitHub via HttpGet + loadstring,
--  in dependency order. Edit BASE_URL below to point at your own repo.
--=====================================================================

local BASE_URL = "https://raw.githubusercontent.com/<user>/<repo>/<branch>/src/"

-- load order matters only at the two ends: core.lua must run first (other
-- modules call its helpers immediately, not just from deferred functions),
-- and agent.lua must run last (its startup code calls into every other
-- module directly). Everything in between only touches other modules from
-- inside functions that run later, once all modules are loaded, so their
-- relative order does not matter.
local MODULES = {
    "core",
    "remote",
    "ai",
    "memory",
    "viewers",
    "spy",
    "explorer",
    "ui",
    "agent",
}

local function fetch(name)
    local url = BASE_URL .. name .. ".lua"

    local ok, source = pcall(game.HttpGet, game, url, true)
    if not ok or type(source) ~= "string" or source == "" then
        error("[HINOKI] failed to download " .. name .. ".lua from " .. url .. ": " .. tostring(source))
    end

    local chunk, compileErr = loadstring(source, "=" .. name .. ".lua")
    if not chunk then
        error("[HINOKI] failed to compile " .. name .. ".lua: " .. tostring(compileErr))
    end

    return chunk
end

print("[HINOKI] Loading " .. #MODULES .. " modules from " .. BASE_URL)

for _, name in ipairs(MODULES) do
    local chunk = fetch(name)
    local ok, err = pcall(chunk)

    if not ok then
        warn("[HINOKI] " .. name .. ".lua errored: " .. tostring(err))
        warn("[HINOKI] Stopping - later modules depend on this one.")
        return
    end

    print("[HINOKI] loaded " .. name .. ".lua")
end

print("[HINOKI] All modules loaded.")
