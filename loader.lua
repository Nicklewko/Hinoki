local BASE_URL = "https://github.com/Nicklewko/Hinoki/blob/main/"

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
