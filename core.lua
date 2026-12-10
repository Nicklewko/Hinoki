--=====================================================================
--  Hinoki Roblox Client v4  (executor side) 2
--  ---------------------------------------------------------------
--    inspect    read object tree
--    decompile  script decompiler (list/source/search/bundle/info)
--    remotespy  remote spy (start/stop/clear/stats/remotes/summary/log/export/ignore/block)
--    remote     fire/invoke remotes + observe the reaction
--    analyze    overview/player/world/tree/gui/nearby/interactables/remotes/scripts
--    action     movement, GUI, chat, properties, control, spy_*
--    code       execute Luau (can be disabled in Settings)
--
--  Spy: the hook does almost nothing (queue), processing runs on Heartbeat.
--  The original is always called -> remotes stay unchanged.
--  UI: Right Shift (Status / Spy / Chat / Settings + output).
--=====================================================================

local HttpService = game:GetService("HttpService")
local Players     = game:GetService("Players")

local http_request = http_request
    or request
    or (syn and syn.request)
    or (http and http.request)

if not http_request then
    warn("[HINOKI] HTTP requests are not supported by this executor.")
    return
end

local genv = (getgenv and getgenv()) or _G

local unpack = table.unpack or unpack

if type(genv.Hinoki) == "table" and type(genv.Hinoki.Shutdown) == "function" then
    pcall(genv.Hinoki.Shutdown)
end

Janitor = { conns = {}, guis = {}, alive = true }

function track(conn)
    Janitor.conns[conn] = true
    return conn
end

function untrack(conn)
    Janitor.conns[conn] = nil
end

function trackGui(gui)
    Janitor.guis[#Janitor.guis + 1] = gui
    return gui
end

--=====================================================================
--  Helfer
--=====================================================================

function trim(text, maxLen)
    text = tostring(text)
    if maxLen and #text > maxLen then
        return text:sub(1, maxLen) .. "..."
    end
    return text
end

function pack(...)
    return { n = select("#", ...), ... }
end

local function splitPath(path)
    local out = {}
    for part in tostring(path):gmatch("[^%.]+") do
        out[#out + 1] = part
    end
    return out
end

-- "Workspace.House.Door" -> Instance (services are resolved via GetService)
function resolveInstance(path)
    if type(path) ~= "string" or path == "" then return nil end
    if path == "game" then return game end

    -- "game.ReplicatedStorage.X" -> "ReplicatedStorage.X"
    -- GetFullName() never contains a "game." prefix, so strip it if present
    path = path:gsub("^game%.", "", 1)

    local current = game

    for _, part in ipairs(splitPath(path)) do
        local child

        if current == game then
            local ok, svc = pcall(function() return game:GetService(part) end)
            if ok and svc then child = svc end
        end

        if not child then
            local ok, c = pcall(function() return current:FindFirstChild(part) end)
            if ok then child = c end
        end

        if not child then return nil end
        current = child
    end

    return current
end

--=====================================================================
--  JSON
--=====================================================================

function json_decode(text)
    if HttpService then
        local ok, res = pcall(function()
            return HttpService:JSONDecode(text)
        end)
        if ok and res ~= nil then
            return res
        end
    end

    if type(text) ~= "string" then return nil end

    local pos = 1

    local function skip()
        while pos <= #text and text:sub(pos, pos):match("%s") do
            pos = pos + 1
        end
    end

    local parseValue

    local function parseString()
        pos = pos + 1
        local out = {}
        while true do
            local c = text:sub(pos, pos)
            if c == "" then error("json: unterminated string") end
            if c == '"' then
                pos = pos + 1
                break
            end
            if c == "\\" then
                local n = text:sub(pos + 1, pos + 1)
                pos = pos + 2
                if n == "n" then out[#out + 1] = "\n"
                elseif n == "t" then out[#out + 1] = "\t"
                elseif n == "r" then out[#out + 1] = "\r"
                elseif n == "u" then
                    local hex = text:sub(pos, pos + 3)
                    pos = pos + 4
                    local code = tonumber(hex, 16)
                    out[#out + 1] = code and string.char(code % 256) or "?"
                else
                    out[#out + 1] = n
                end
            else
                out[#out + 1] = c
                pos = pos + 1
            end
        end
        return table.concat(out)
    end

    parseValue = function()
        skip()
        local c = text:sub(pos, pos)

        if c == "" then return nil end

        if c == "{" then
            pos = pos + 1
            local obj = {}
            skip()
            if text:sub(pos, pos) == "}" then
                pos = pos + 1
                return obj
            end
            while true do
                skip()
                local key = parseString()
                skip()
                pos = pos + 1 -- ':'
                obj[key] = parseValue()
                skip()
                local sep = text:sub(pos, pos)
                pos = pos + 1
                if sep == "}" then break end
            end
            return obj
        end

        if c == "[" then
            pos = pos + 1
            local arr = {}
            skip()
            if text:sub(pos, pos) == "]" then
                pos = pos + 1
                return arr
            end
            while true do
                arr[#arr + 1] = parseValue()
                skip()
                local sep = text:sub(pos, pos)
                pos = pos + 1
                if sep == "]" then break end
            end
            return arr
        end

        if c == '"' then
            return parseString()
        end

        if text:sub(pos, pos + 3) == "true" then
            pos = pos + 4
            return true
        end
        if text:sub(pos, pos + 4) == "false" then
            pos = pos + 5
            return false
        end
        if text:sub(pos, pos + 3) == "null" then
            pos = pos + 4
            return nil
        end

        local num = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
        if not num then return nil end
        pos = pos + #num
        return tonumber(num)
    end

    local ok, value = pcall(parseValue)
    if ok then return value end
    return nil
end

function json_encode(value)
    if HttpService then
        local ok, out = pcall(function()
            return HttpService:JSONEncode(value)
        end)
        if ok and out then
            return out
        end
    end

    local function escape(str)
        str = tostring(str)
        str = str:gsub("\\", "\\\\")
        str = str:gsub('"', '\\"')
        str = str:gsub("\n", "\\n")
        str = str:gsub("\r", "\\r")
        str = str:gsub("\t", "\\t")
        return str
    end

    local function isArray(tbl)
        local n = 0
        for k in pairs(tbl) do
            if type(k) ~= "number" then return false end
            n = n + 1
        end
        return n == #tbl
    end

    local encodeValue

    encodeValue = function(v, depth)
        local t = type(v)
        if v == nil then return "null" end
        if t == "boolean" or t == "number" then return tostring(v) end
        if t == "string" then return '"' .. escape(v) .. '"' end

        if t == "table" then
            if depth > 8 then return '"<deep>"' end
            local parts = {}
            if isArray(v) then
                for _, item in ipairs(v) do
                    parts[#parts + 1] = encodeValue(item, depth + 1)
                end
                return "[" .. table.concat(parts, ",") .. "]"
            end
            for k, item in pairs(v) do
                parts[#parts + 1] = '"' .. escape(k) .. '":' .. encodeValue(item, depth + 1)
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end

        return '"' .. escape(tostring(v)) .. '"'
    end

    local ok, out = pcall(encodeValue, value, 0)
    if ok then return out end
    return "{}"
end

--=====================================================================
--  Typed values  (JSON <-> Luau)
--=====================================================================

function typeName(value)
    if typeof then
        local ok, t = pcall(typeof, value)
        if ok then return t end
    end
    return type(value)
end

-- JSON -> Luau (for remote arguments and property values)
function fromJSON(v)
    if type(v) ~= "table" then return v end

    local tag = v.__type

    if tag == "Vector3" then
        local p = v.value or {}
        return Vector3.new(p[1] or 0, p[2] or 0, p[3] or 0)
    end
    if tag == "Vector2" then
        local p = v.value or {}
        return Vector2.new(p[1] or 0, p[2] or 0)
    end
    if tag == "CFrame" then
        local p = v.value or {}
        return CFrame.new(p[1] or 0, p[2] or 0, p[3] or 0)
    end
    if tag == "Color3" then
        local p = v.value or {}
        return Color3.new(p[1] or 0, p[2] or 0, p[3] or 0)
    end
    if tag == "UDim2" then
        local p = v.value or {}
        return UDim2.new(p[1] or 0, p[2] or 0, p[3] or 0, p[4] or 0)
    end
    if tag == "Instance" then
        return resolveInstance(v.path or v.fullName or v.value)
    end
    if tag == "EnumItem" then
        local enumName, itemName = tostring(v.value):match("^Enum%.([%w_]+)%.([%w_]+)$")
        if enumName and itemName then
            local ok, enum = pcall(function() return Enum[enumName] end)
            if ok and enum then
                local ok2, item = pcall(function() return enum[itemName] end)
                if ok2 then return item end
            end
        end
        return nil
    end
    if tag == "number" then return tonumber(v.value) end
    if tag == "string" then return tostring(v.value) end
    if tag == "bool" or tag == "boolean" then return v.value and true or false end
    if tag == "nil" then return nil end

    local out = {}
    for k, val in pairs(v) do
        out[k] = fromJSON(val)
    end
    return out
end

-- Luau -> JSON (with type tags so the AI can send the values back)
function sanitize(value, depth, seen)
    depth = depth or 0
    seen  = seen or {}

    local t = type(value)
    if t == "nil" or t == "boolean" or t == "number" then
        return value
    end
    if t == "string" then
        return trim(value, 8000)
    end

    if t == "table" then
        if seen[value] then return "<cycle>" end
        if depth > 5 then return "<deep>" end
        seen[value] = true

        local out, count = {}, 0
        for k, v in pairs(value) do
            count = count + 1
            if count > 150 then
                out["__truncated"] = true
                break
            end
            local key = k
            if type(key) ~= "string" and type(key) ~= "number" then
                key = tostring(key)
            end
            out[key] = sanitize(v, depth + 1, seen)
        end

        seen[value] = nil
        return out
    end

    if typeof then
        local ok, tn = pcall(typeof, value)
        if ok then
            if tn == "Instance" then
                local ok2, full = pcall(function() return value:GetFullName() end)
                return {
                    __type = "Instance",
                    className = value.ClassName,
                    fullName = ok2 and full or value.Name,
                }
            end
            if tn == "Vector3" then
                return { __type = "Vector3", value = { value.X, value.Y, value.Z } }
            end
            if tn == "Vector2" then
                return { __type = "Vector2", value = { value.X, value.Y } }
            end
            if tn == "CFrame" then
                local p = value.Position
                return { __type = "CFrame", value = { p.X, p.Y, p.Z } }
            end
            if tn == "Color3" then
                return { __type = "Color3", value = { value.R, value.G, value.B } }
            end
            if tn == "UDim2" then
                return {
                    __type = "UDim2",
                    value = { value.X.Scale, value.X.Offset, value.Y.Scale, value.Y.Offset },
                }
            end
            if tn == "EnumItem" then
                return { __type = "EnumItem", value = tostring(value) }
            end
            if tn == "buffer" then
                -- buffers are opaque to tostring(); without this they would
                -- silently lose all their bytes on the way into a JSON result
                -- and the agent/spy AI would have nothing to decode
                local okLen, len = pcall(buffer.len, value)
                if okLen then
                    local bytes = {}
                    for i = 0, math.min(len, 4096) - 1 do
                        local okB, b = pcall(buffer.readu8, value, i)
                        bytes[#bytes + 1] = okB and string.format("%02X", b) or "??"
                    end
                    return { __type = "buffer", length = len, hex = table.concat(bytes) }
                end
                return { __type = "buffer", length = 0, hex = "" }
            end
        end
    end

    local ok, s = pcall(tostring, value)
    return ok and trim(s, 300) or ("<" .. t .. ">")
end

-- short text representation for spy logs
function preview(value, depth, seen)
    depth = depth or 0
    seen  = seen or {}

    if value == nil then return "nil" end

    local t = type(value)
    if t == "boolean" or t == "number" then return tostring(value) end
    if t == "string" then return '"' .. trim(value, 120) .. '"' end

    if t == "function" then
        local name = "?"
        if type(debug.info) == "function" then
            local ok, n = pcall(debug.info, value, "n")
            if ok and n then name = tostring(n) end
        end
        return "function(" .. name .. ")"
    end

    if t == "table" then
        if seen[value] then return "<cycle>" end
        if depth >= 2 then return "{...}" end
        seen[value] = true

        local parts, n = {}, 0
        for k, v in pairs(value) do
            n = n + 1
            if n > 8 then
                parts[#parts + 1] = "..."
                break
            end
            parts[#parts + 1] = tostring(k) .. "=" .. preview(v, depth + 1, seen)
        end

        seen[value] = nil
        return "{" .. table.concat(parts, ", ") .. "}"
    end

    if typeof then
        local ok, tn = pcall(typeof, value)
        if ok and tn == "Instance" then
            local ok2, full = pcall(function() return value:GetFullName() end)
            return "Instance<" .. value.ClassName .. ">(" .. tostring(ok2 and full or value.Name) .. ")"
        end
        if ok and tn == "buffer" then
            local okLen, len = pcall(buffer.len, value)
            local bytes = {}
            if okLen then
                for i = 0, math.min(len, 16) - 1 do
                    local okB, b = pcall(buffer.readu8, value, i)
                    bytes[#bytes + 1] = okB and string.format("%02X", b) or "??"
                end
            end
            return "buffer(" .. tostring(okLen and len or "?") .. "B: "
                .. table.concat(bytes) .. (okLen and len > 16 and "..." or "") .. ")"
        end
    end

    local ok, s = pcall(tostring, value)
    return ok and trim(s, 80) or ("<" .. t .. ">")
end

--=====================================================================
--  HTTP / Bridge
--=====================================================================

function httpCall(method, url, body, headers, timeoutSeconds)
    local options = {
        Url = url,
        Method = method,
        Headers = headers or { ["Content-Type"] = "application/json" },
    }

    if body then
        options.Body = json_encode(body)
    end

    -- not every executor's request()/http_request() respects this field, but
    -- the ones that do (most do) otherwise fall back to their own default,
    -- which is often a hard ~30s -- too short for a slow AI provider reply
    if timeoutSeconds then
        options.Timeout = timeoutSeconds
    end

    local success, response = pcall(function()
        return http_request(options)
    end)

    if not success or not response then
        warn("[HINOKI] HTTP error:", response)
        return nil
    end

    -- also parse the body on 4xx/5xx: it usually holds the real error
    local decoded
    if response.Body and response.Body ~= "" then
        local ok, value = pcall(json_decode, response.Body)
        if ok then decoded = value end
    end

    if not response.Success then
        if decoded then
            decoded.__status = response.StatusCode
            return decoded
        end
        warn("[HINOKI] HTTP", tostring(response.StatusCode), tostring(response.Body))
        return nil
    end

    return decoded
end

--=====================================================================
--  Services
--=====================================================================

SERVICES = {
    Workspace           = game:GetService("Workspace"),
    Players             = game:GetService("Players"),
    ReplicatedStorage   = game:GetService("ReplicatedStorage"),
    ServerStorage       = game:GetService("ServerStorage"),
    ServerScriptService = game:GetService("ServerScriptService"),
    StarterGui          = game:GetService("StarterGui"),
    StarterPack         = game:GetService("StarterPack"),
    StarterPlayer       = game:GetService("StarterPlayer"),
    Lighting            = game:GetService("Lighting"),
    SoundService        = game:GetService("SoundService"),
    Teams               = game:GetService("Teams"),
    ReplicatedFirst    = game:GetService("ReplicatedFirst"),
}

function getProperties(object)
    local properties = {}

    if object:IsA("BasePart") then
        properties.position = { object.Position.X, object.Position.Y, object.Position.Z }
        properties.size = { object.Size.X, object.Size.Y, object.Size.Z }
        properties.anchored = object.Anchored
        properties.transparency = object.Transparency
        properties.canCollide = object.CanCollide
        properties.material = tostring(object.Material)
    elseif object:IsA("Model") then
        properties.primaryPart = object.PrimaryPart and object.PrimaryPart.Name or nil
        properties.childCount = #object:GetChildren()
    elseif object:IsA("Humanoid") then
        properties.health = object.Health
        properties.maxHealth = object.MaxHealth
        properties.walkSpeed = object.WalkSpeed
        properties.jumpPower = object.JumpPower
    elseif object:IsA("ValueBase") then
        properties.value = object.Value
    elseif object:IsA("Script") or object:IsA("LocalScript") or object:IsA("ModuleScript") then
        properties.disabled = object.Disabled
        properties.sourceLength = #tostring(object.Source or "")
    elseif object:IsA("RemoteEvent") or object:IsA("RemoteFunction")
        or object:IsA("UnreliableRemoteEvent") then
        properties.isRemote = true
    end

    properties.name = object.Name
    properties.className = object.ClassName
    properties.fullName = object:GetFullName()

    return properties
end

--=====================================================================
--  inspect
--=====================================================================

local function resolvePath(serviceName, path)
    local current = SERVICES[serviceName]
    if not current then
        return nil, "Unknown target: " .. tostring(serviceName)
    end

    for _, name in ipairs(path or {}) do
        local child = current:FindFirstChild(name)
        if not child then
            return nil, "Path not found: " .. tostring(name)
        end
        current = child
    end

    return current
end

function inspectTarget(target, query, method)
    query  = query or {}
    method = method or "GetChildren"

    local current, err = resolvePath(target, query.path)
    if not current then
        return { success = false, error = err }
    end

    if method == "Properties" then
        return {
            success = true,
            method = method,
            fullName = current:GetFullName(),
            className = current.ClassName,
            properties = getProperties(current),
        }
    end

    local pool

    if method == "GetDescendants" then
        pool = current:GetDescendants()
    elseif method == "Search" then
        local needle = tostring(query.name or query.filter or ""):lower()
        local classFilter = query.className
        pool = {}
        for _, obj in ipairs(current:GetDescendants()) do
            local nameOk = (needle == "") or (obj.Name:lower():find(needle, 1, true) ~= nil)
            local classOk = (classFilter == nil) or (obj.ClassName == classFilter)
            if nameOk and classOk then
                pool[#pool + 1] = obj
            end
        end
    else
        method = "GetChildren"
        pool = current:GetChildren()
    end

    local offset = math.max(0, tonumber(query.offset) or 0)
    local limit  = math.clamp(tonumber(query.limit) or 40, 1, 80)
    local withProps = query.withProperties == true

    local output = {
        success = true,
        target = target,
        path = query.path or {},
        method = method,
        objects = {},
        count = 0,
        total = #pool,
        offset = offset,
        limit = limit,
    }

    local lastIndex = math.min(offset + limit, #pool)

    for index = offset + 1, lastIndex do
        local object = pool[index]
        local row = {
            name = object.Name,
            className = object.ClassName,
            fullName = object:GetFullName(),
        }
        if withProps then
            row.properties = getProperties(object)
        end
        table.insert(output.objects, row)
    end

    output.count = #output.objects
    output.nextOffset = lastIndex
    output.hasMore = lastIndex < #pool

    return output
end

--=====================================================================
--  DECOMPILER
--  Uses decompile(script) directly, without requiring executor libs.
--=====================================================================

Decompiler = {}

local function isScriptObject(obj)
    if type(obj) ~= "userdata" then return false end
    local ok, res = pcall(function() return obj:IsA("LuaSourceContainer") end)
    return ok and res
end

-- a full game:GetDescendants() scan (plus getnilinstances/getloadedmodules/
-- getscripts) is the single most expensive thing this client does, and the
-- agent calls into decompile/search/bundle several times per run -- cache
-- the result briefly so a 6-step !ai run doesn't rescan the whole game tree
-- 6 times in a row (this is the main source of the per-step lag spikes).
local scriptCache = { list = nil, at = 0 }
local SCRIPT_CACHE_TTL = 2.5

function Decompiler.invalidateCache()
    scriptCache.list = nil
end

function Decompiler.collectScripts()
    if scriptCache.list and (os.clock() - scriptCache.at) < SCRIPT_CACHE_TTL then
        return scriptCache.list
    end

    local list, seen = {}, {}

    local function add(obj)
        if obj and not seen[obj] and isScriptObject(obj) then
            seen[obj] = true
            list[#list + 1] = obj
        end
    end

    pcall(function()
        for _, obj in ipairs(game:GetDescendants()) do add(obj) end
    end)

    if type(getnilinstances) == "function" then
        pcall(function()
            for _, obj in ipairs(getnilinstances()) do add(obj) end
        end)
    end

    if type(getloadedmodules) == "function" then
        pcall(function()
            for _, mod in ipairs(getloadedmodules()) do add(mod) end
        end)
    end

    if type(getscripts) == "function" then
        pcall(function()
            for _, scr in ipairs(getscripts()) do add(scr) end
        end)
    end

    scriptCache.list = list
    scriptCache.at = os.clock()

    return list
end

local function looksLikeSource(text)
    if type(text) ~= "string" or #text == 0 then return false end
    local sample = math.min(#text, 200)
    local printable = 0
    for i = 1, sample do
        local b = text:byte(i)
        if b == 9 or b == 10 or b == 13 or (b >= 32 and b < 127) then
            printable = printable + 1
        end
    end
    return (printable / sample) > 0.9
end

-- fallback: read constants/upvalues/protos from the closure
local function pseudoDecompile(script)
    local closure

    if type(getscriptclosure) == "function" then
        local ok, c = pcall(getscriptclosure, script)
        if ok then closure = c end
    end
    if not closure and type(getscriptfunction) == "function" then
        local ok, c = pcall(getscriptfunction, script)
        if ok then closure = c end
    end
    if not closure then return nil end

    local lines = {}

    local function walk(fn, depth, label)
        if depth > 3 then return end
        local pad = string.rep("  ", depth)

        local consts = {}
        if type(debug.getconstants) == "function" then
            local ok, t = pcall(debug.getconstants, fn)
            if ok and type(t) == "table" then
                for _, c in ipairs(t) do
                    local ct = type(c)
                    if ct == "string" then
                        consts[#consts + 1] = string.format("%q", c)
                    elseif ct == "number" or ct == "boolean" then
                        consts[#consts + 1] = tostring(c)
                    end
                end
            end
        end

        local ups = {}
        if type(debug.getupvalues) == "function" then
            local ok, t = pcall(debug.getupvalues, fn)
            if ok and type(t) == "table" then
                for i, v in ipairs(t) do
                    local name = "up" .. i
                    if type(debug.getupvalue) == "function" then
                        local ok2, n = pcall(debug.getupvalue, fn, i)
                        if ok2 and type(n) == "string" then name = n end
                    end
                    ups[#ups + 1] = name .. ":" .. typeName(v)
                end
            end
        end

        local arity = "?"
        if type(debug.info) == "function" then
            local ok, a = pcall(debug.info, fn, "a")
            if ok then arity = tostring(a) end
        end

        lines[#lines + 1] = pad .. "-- " .. label .. " (params: " .. arity .. ")"
        if #consts > 0 then
            lines[#lines + 1] = pad .. "CONSTANTS: " .. table.concat(consts, ", ")
        end
        if #ups > 0 then
            lines[#lines + 1] = pad .. "UPVALUES: " .. table.concat(ups, ", ")
        end

        if type(debug.getprotos) == "function" then
            local ok, protos = pcall(debug.getprotos, fn)
            if ok and type(protos) == "table" then
                for i, p in ipairs(protos) do
                    walk(p, depth + 1, "proto#" .. i)
                end
            end
        end
    end

    walk(closure, 0, "main")
    return table.concat(lines, "\n")
end

function Decompiler.getSource(script)
    -- 1) decompile(script) directly
    if type(decompile) == "function" then
        local ok, src = pcall(decompile, script)
        if ok and type(src) == "string" and #src > 0 then
            return src, "decompile"
        end
        -- some executors accept a second argument; try it as fallback
        local ok2, src2 = pcall(decompile, script, false)
        if ok2 and type(src2) == "string" and #src2 > 0 then
            return src2, "decompile"
        end
    end

    -- 2) executor libs, only if present
    local libs = {}
    if type(syn) == "table" then libs[#libs + 1] = syn end
    if type(fluxus) == "table" then libs[#libs + 1] = fluxus end
    if type(scriptware) == "table" then libs[#libs + 1] = scriptware end
    if type(delta) == "table" then libs[#libs + 1] = delta end
    if type(krnl) == "table" then libs[#libs + 1] = krnl end

    for _, lib in ipairs(libs) do
        if type(lib.decompile) == "function" then
            local ok, src = pcall(lib.decompile, script)
            if ok and type(src) == "string" and #src > 0 then
                return src, "decompile"
            end
        end
    end

    -- 3) Source property
    local okSrc, srcProp = pcall(function() return script.Source end)
    if okSrc and type(srcProp) == "string" and #srcProp > 0 then
        return srcProp, "source"
    end

    -- 4) bytecode, if readable
    if type(getscriptbytecode) == "function" then
        local ok, bc = pcall(getscriptbytecode, script)
        if ok and looksLikeSource(bc) then
            return bc, "bytecode"
        end
    end

    -- 5) Pseudo-Decompile
    local pseudo = pseudoDecompile(script)
    if pseudo then
        return pseudo, "debug-constants"
    end

    return nil, "none"
end

-- normalize a fullName for comparisons:
--  * strips a leading "game."
--  * lowercases it
local function normalizeFullName(value)
    local s = tostring(value or "")
    s = s:gsub("^game%.", "", 1)
    return s:lower()
end

function Decompiler.resolve(query)
    query = query or {}

    local fullName = query.fullName or query.script
    local path = query.path
    local name = query.name

    if fullName ~= nil then
        fullName = tostring(fullName):gsub("^game%.", "", 1)
    end

    local scripts = Decompiler.collectScripts()

    -- 1) direct instance lookup in the game tree
    --    (also finds scripts the collectors might miss)
    if fullName and fullName ~= "" then
        local inst = resolveInstance(fullName)
        if inst and isScriptObject(inst) then
            return inst
        end
    end

    -- 2) exact fullName (case-insensitive)
    if fullName and fullName ~= "" then
        local want = fullName:lower()
        for _, s in ipairs(scripts) do
            if s:GetFullName():lower() == want then
                return s
            end
        end
    end

    -- 3) path walk from game root
    if path and #path > 0 then
        local current = game
        local ok = true
        for _, part in ipairs(path) do
            local child = current:FindFirstChild(part)
            if not child then
                ok = false
                break
            end
            current = child
        end
        if ok and isScriptObject(current) then return current end
    end

    -- 4) suffix match ("Events.CharacterReplication" matches
    --    "ReplicatedStorage.Events.CharacterReplication")
    if fullName and fullName ~= "" then
        local want = fullName:lower()
        local matches = {}
        for _, s in ipairs(scripts) do
            local full = s:GetFullName():lower()
            if #full >= #want and full:sub(-#want) == want then
                matches[#matches + 1] = s
            end
        end
        if #matches == 1 then
            return matches[1]
        elseif #matches > 1 then
            -- multiple hits -> ambiguous, but better than nothing for
            -- a sole distinctive ending; prefer the first (game.GetDescendants order)
            return matches[1]
        end
    end

    -- 5) name / last path segment match (only if unique)
    local simpleName = name
    if not simpleName and fullName and fullName ~= "" then
        local parts = splitPath(fullName)
        simpleName = parts[#parts]
    end

    if simpleName and simpleName ~= "" then
        simpleName = tostring(simpleName)
        local want = simpleName:lower()
        local matches = {}
        for _, s in ipairs(scripts) do
            if s.Name:lower() == want then
                matches[#matches + 1] = s
            end
        end
        if #matches >= 1 then
            return matches[1]
        end
    end

    -- 6) fullName as direct instance path once more (works for
    --    non-script objects too, handled by caller)
    if fullName and fullName ~= "" then
        local inst = resolveInstance(fullName)
        if inst then
            return inst, inst.ClassName
        end
    end

    return nil
end

function scriptRow(s)
    return {
        name = s.Name,
        className = s.ClassName,
        fullName = s:GetFullName(),
    }
end

function Decompiler.handle(query)
    query = query or {}
    local mode = query.mode or "source"

    -- ---------------- list ----------------
    if mode == "list" then
        local filter = query.filter and query.filter:lower() or nil
        local classFilter = query.className

        local rows = {}
        for _, s in ipairs(Decompiler.collectScripts()) do
            local full = s:GetFullName()
            local keep = true
            if filter and not full:lower():find(filter, 1, true) then keep = false end
            if classFilter and s.ClassName ~= classFilter then keep = false end
            if keep then rows[#rows + 1] = scriptRow(s) end
        end

        table.sort(rows, function(a, b) return a.fullName < b.fullName end)

        local offset = math.max(0, tonumber(query.offset) or 0)
        local limit  = math.clamp(tonumber(query.limit) or 40, 1, 200)

        local slice = {}
        for i = offset + 1, math.min(offset + limit, #rows) do
            slice[#slice + 1] = rows[i]
        end

        return {
            success = true,
            mode = "list",
            total = #rows,
            offset = offset,
            limit = limit,
            count = #slice,
            hasMore = (offset + limit) < #rows,
            scripts = slice,
        }
    end

    -- ---------------- source ----------------
    if mode == "source" then
        local script, extraClass = Decompiler.resolve(query)

        if not script then
            -- helpful suggestions when nothing matched
            local needle = tostring(query.fullName or query.script
                or query.name or ""):lower()
            needle = needle:gsub("^game%.", "", 1)

            local suggestions = {}
            if needle ~= "" then
                for _, s in ipairs(Decompiler.collectScripts()) do
                    local full = s:GetFullName()
                    if #full >= #needle and full:lower():sub(-#needle) == needle then
                        suggestions[#suggestions + 1] = full
                        if #suggestions >= 10 then break end
                    end
                end
                if #suggestions == 0 then
                    -- last resort: substring search
                    for _, s in ipairs(Decompiler.collectScripts()) do
                        if s:GetFullName():lower():find(needle, 1, true) then
                            suggestions[#suggestions + 1] = s:GetFullName()
                            if #suggestions >= 10 then break end
                        end
                    end
                end
            end

            return {
                success = false,
                mode = "source",
                error = "Script not found (check fullName/path/name).",
                query = query,
                suggestions = suggestions,
            }
        end

        -- target exists but is not a script (e.g. a RemoteEvent)
        if not isScriptObject(script) then
            local desc = script.ClassName
            local fullName = script:GetFullName()

            -- maybe a script with the same name exists nearby
            local suggestions = {}
            for _, s in ipairs(Decompiler.collectScripts()) do
                if s.Name == script.Name then
                    suggestions[#suggestions + 1] = s:GetFullName()
                    if #suggestions >= 10 then break end
                end
            end

            return {
                success = false,
                mode = "source",
                error = fullName .. " is a " .. desc
                    .. ", not a script (LuaSourceContainer) — cannot be decompiled.",
                script = fullName,
                className = desc,
                suggestions = suggestions,
            }
        end

        local source, method = Decompiler.getSource(script)
        if not source then
            return {
                success = false,
                mode = "source",
                script = script:GetFullName(),
                error = "No decompiler available (decompile/getscriptclosure missing).",
            }
        end

        local originalLength = #source
        local maxChars = math.clamp(tonumber(query.maxChars) or 20000, 500, 200000)
        local truncated = false
        if originalLength > maxChars then
            source = source:sub(1, maxChars)
            truncated = true
        end

        return {
            success = true,
            mode = "source",
            script = script:GetFullName(),
            className = script.ClassName,
            method = method,
            length = originalLength,
            truncated = truncated,
            source = source,
        }
    end

    -- ---------------- bundle ----------------
    if mode == "bundle" then
        local filter = query.filter and query.filter:lower() or nil
        local classFilter = query.className
        local maxScripts = math.clamp(tonumber(query.maxScripts) or 8, 1, 30)
        local perScript = math.clamp(tonumber(query.maxChars) or 6000, 500, 40000)
        local budget = math.clamp(tonumber(query.budget) or 40000, 2000, 200000)

        local out, used, skipped = {}, 0, 0

        for _, s in ipairs(Decompiler.collectScripts()) do
            local full = s:GetFullName()
            local keep = true
            if filter and not full:lower():find(filter, 1, true) then keep = false end
            if classFilter and s.ClassName ~= classFilter then keep = false end

            if keep then
                if #out >= maxScripts or used >= budget then
                    skipped = skipped + 1
                else
                    local src, method = Decompiler.getSource(s)
                    if src then
                        local truncated = false
                        local cap = math.min(perScript, budget - used)
                        if #src > cap then
                            src = src:sub(1, cap)
                            truncated = true
                        end
                        used = used + #src
                        out[#out + 1] = {
                            script = full,
                            className = s.ClassName,
                            method = method,
                            truncated = truncated,
                            source = src,
                        }
                    end
                end
            end
        end

        return {
            success = true,
            mode = "bundle",
            count = #out,
            skipped = skipped,
            chars = used,
            scripts = out,
        }
    end

    -- ---------------- info ----------------
    if mode == "info" then
        local script = Decompiler.resolve(query)
        if not script then
            return { success = false, mode = "info", error = "Script not found." }
        end

        local src, method = Decompiler.getSource(script)
        local lines = 0
        if src then
            for _ in src:gmatch("\n") do lines = lines + 1 end
        end

        return {
            success = true,
            mode = "info",
            script = script:GetFullName(),
            className = script.ClassName,
            method = method,
            length = src and #src or 0,
            lines = lines,
            preview = src and trim(src:gsub("^%s+", ""), 600) or nil,
        }
    end

    -- ---------------- search ----------------
    if mode == "search" then
        local pattern = tostring(query.pattern or query.filter or "")
        if pattern == "" then
            return { success = false, mode = "search", error = "pattern missing." }
        end

        local maxScripts = math.clamp(tonumber(query.maxScripts) or 40, 1, 120)
        local maxHits = math.clamp(tonumber(query.maxHits) or 20, 1, 100)
        local hits, scanned = {}, 0

        for _, s in ipairs(Decompiler.collectScripts()) do
            if scanned >= maxScripts or #hits >= maxHits then break end
            local src = Decompiler.getSource(s)
            if src then
                scanned = scanned + 1
                local lineNo = 0
                for line in src:gmatch("[^\r\n]*") do
                    lineNo = lineNo + 1
                    if line:find(pattern, 1, true) then
                        hits[#hits + 1] = {
                            script = s:GetFullName(),
                            line = lineNo,
                            text = trim(line:gsub("^%s+", ""), 200),
                        }
                        if #hits >= maxHits then break end
                    end
                end
            end
        end

        return {
            success = true,
            mode = "search",
            pattern = pattern,
            scannedScripts = scanned,
            count = #hits,
            hits = hits,
        }
    end

    return { success = false, error = "Unknown mode: " .. tostring(mode) }
end
