--=====================================================================
--  Hinoki Roblox Client v4  (executor side)
--=====================================================================

local HttpService = game:GetService("HttpService")
local Players     = game:GetService("Players")

local http_request = http_request
    or request
    or (syn and syn.request)
    or (http and http.request)

local genv = (getgenv and getgenv()) or _G

--=====================================================================
--  EARLY GLOBAL REGISTRATION
--  Läuft BEVOR irgendeine pcall/debug-Logik fehlschlagen kann.
--  ─────
--  Danach existieren Decompilers / Hinoki.Decompilers / genv.Decompilers
--  garantiert als Tabellen, egal ob die Datei später crasht.
--  Das ist der Grund, warum externe Skripte vorher "nil.handle" bekamen.
--=====================================================================

Decompilers = Decompilers or {}
genv.Decompilers = Decompilers
_G.Decompilers = Decompilers

Hinoki = Hinoki or {}
Hinoki.Decompilers = Decompilers
genv.Hinoki = genv.Hinoki or Hinoki
genv.Hinoki.Decompilers = Decompilers

-- handle ist von Anfang an CALLABLE — dispatcht auf die echte
-- Implementation, sobald sie existiert. Verhindert "attempt to call
-- nil (field 'handle')" und "attempt to index nil with 'handle'" an
-- JEDER Aufrufstelle, egal in welcher Reihenfolge geladen wird.
function Decompilers.handle(query)
    local impl = rawget(Decompilers, "_handle")
    if type(impl) ~= "function" then
        return {
            success = false,
            mode    = (type(query) == "table" and query.mode) or "source",
            error   = "decompiler is still loading — try again in one frame",
        }
    end
    local ok, res = pcall(impl, query)
    if ok then
        return res
    end
    return {
        success = false,
        mode    = (type(query) == "table" and query.mode) or "source",
        error   = "handle threw: " .. tostring(res),
    }
end

-- convenience alias (falls dein Bridge das nutzt)
Decompilers.Decompile = Decompilers.handle

--=====================================================================
--  HTTP-Check (bleibt original)
--=====================================================================

if not http_request then
    warn("[HINOKI] HTTP requests are not supported by this executor.")
    return
end

local unpack = table.unpack or unpack

if type(genv.Hinoki) == "table" and type(genv.Hinoki.Shutdown) == "function" then
    pcall(genv.Hinoki.Shutdown)
end

Janitor = { conns = {}, guis = {}, alive = true }

function track(conn) Janitor.conns[conn] = true; return conn end
function untrack(conn) Janitor.conns[conn] = nil end
function trackGui(gui) Janitor.guis[#Janitor.guis + 1] = gui; return gui end

--=====================================================================
--  Helfer
--=====================================================================

function scriptRow(s)
    return {
        name      = s.Name,
        className = s.ClassName,
        fullName  = s:GetFullName(),
    }
end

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

local function isInstanceValue(value)
    if type(typeof) == "function" then
        local ok, t = pcall(typeof, value)
        if ok and t == "Instance" then return true end
    end
    return false
end

local function getFullNameSafe(obj)
    if not obj then return nil end
    local ok, full = pcall(function() return obj:GetFullName() end)
    if ok and type(full) == "string" then return full end
    return nil
end

local function stripGamePrefix(path)
    path = tostring(path)
    path = path:gsub("^%s+", ""):gsub("%s+$", "")
    if path:lower() == "game" then return "" end
    if path:sub(1, 5):lower() == "game." then path = path:sub(6) end
    return path
end

function resolveInstance(path)
    if isInstanceValue(path) then return path end

    if type(path) == "table" then
        local current = game
        for _, part in ipairs(path) do
            if isInstanceValue(part) then
                current = part
            else
                local name = tostring(part)
                if name == "" or name:lower() == "game" then
                    current = game
                else
                    local child
                    if current == game then
                        local ok, svc = pcall(function() return game:GetService(name) end)
                        if ok then child = svc end
                        if not child then
                            local ok2, c = pcall(function() return game:FindFirstChild(name) end)
                            if ok2 then child = c end
                        end
                    else
                        local ok2, c = pcall(function() return current:FindFirstChild(name) end)
                        if ok2 then child = c end
                    end
                    if not child then return nil end
                    current = child
                end
            end
        end
        return current
    end

    if type(path) ~= "string" then return nil end

    local original = path
    path = stripGamePrefix(path)
    if path == "" or path:lower() == "game" then return game end

    local current = game
    for _, part in ipairs(splitPath(path)) do
        local child
        if current == game then
            local ok, svc = pcall(function() return game:GetService(part) end)
            if ok then child = svc end
            if not child then
                local ok2, c = pcall(function() return game:FindFirstChild(part) end)
                if ok2 then child = c end
            end
        else
            local ok, c = pcall(function() return current:FindFirstChild(part) end)
            if ok then child = c end
        end
        if not child then
            local wanted = stripGamePrefix(original)
            local okDesc, desc = pcall(function() return game:GetDescendants() end)
            if okDesc and type(desc) == "table" then
                for _, obj in ipairs(desc) do
                    local full = getFullNameSafe(obj)
                    if full and (full == wanted or ("game." .. full) == original) then
                        return obj
                    end
                end
            end
            return nil
        end
        current = child
    end
    return current
end

--=====================================================================
--  JSON
--=====================================================================

function json_decode(text)
    if HttpService then
        local ok, res = pcall(function() return HttpService:JSONDecode(text) end)
        if ok and res ~= nil then return res end
    end
    if type(text) ~= "string" then return nil end
    local pos = 1
    local function skip()
        while pos <= #text and text:sub(pos, pos):match("%s") do pos = pos + 1 end
    end
    local parseValue
    local function parseString()
        pos = pos + 1
        local out = {}
        while true do
            local c = text:sub(pos, pos)
            if c == "" then error("json: unterminated string") end
            if c == '"' then pos = pos + 1; break end
            if c == "\\" then
                local n = text:sub(pos + 1, pos + 1); pos = pos + 2
                if n == "n" then out[#out + 1] = "\n"
                elseif n == "t" then out[#out + 1] = "\t"
                elseif n == "r" then out[#out + 1] = "\r"
                elseif n == "u" then
                    local hex = text:sub(pos, pos + 3); pos = pos + 4
                    local code = tonumber(hex, 16)
                    out[#out + 1] = code and string.char(code % 256) or "?"
                else out[#out + 1] = n end
            else
                out[#out + 1] = c; pos = pos + 1
            end
        end
        return table.concat(out)
    end
    parseValue = function()
        skip()
        local c = text:sub(pos, pos)
        if c == "" then return nil end
        if c == "{" then
            pos = pos + 1; local obj = {}; skip()
            if text:sub(pos, pos) == "}" then pos = pos + 1; return obj end
            while true do
                skip(); local key = parseString(); skip(); pos = pos + 1
                obj[key] = parseValue(); skip()
                local sep = text:sub(pos, pos); pos = pos + 1
                if sep == "}" then break end
            end
            return obj
        end
        if c == "[" then
            pos = pos + 1; local arr = {}; skip()
            if text:sub(pos, pos) == "]" then pos = pos + 1; return arr end
            while true do
                arr[#arr + 1] = parseValue(); skip()
                local sep = text:sub(pos, pos); pos = pos + 1
                if sep == "]" then break end
            end
            return arr
        end
        if c == '"' then return parseString() end
        if text:sub(pos, pos + 3) == "true"  then pos = pos + 4; return true  end
        if text:sub(pos, pos + 4) == "false" then pos = pos + 5; return false end
        if text:sub(pos, pos + 3) == "null"  then pos = pos + 4; return nil   end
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
        local ok, out = pcall(function() return HttpService:JSONEncode(value) end)
        if ok and out then return out end
    end
    local function escape(str)
        str = tostring(str)
        str = str:gsub("\\", "\\\\"):gsub('"', '\\"')
        str = str:gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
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
                for _, item in ipairs(v) do parts[#parts + 1] = encodeValue(item, depth + 1) end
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
--  Typed values
--=====================================================================

function typeName(value)
    if typeof then
        local ok, t = pcall(typeof, value)
        if ok then return t end
    end
    return type(value)
end

function fromJSON(v)
    if type(v) ~= "table" then return v end
    local tag = v.__type
    if tag == "Vector3" then
        local p = v.value or {}; return Vector3.new(p[1] or 0, p[2] or 0, p[3] or 0)
    end
    if tag == "Vector2" then
        local p = v.value or {}; return Vector2.new(p[1] or 0, p[2] or 0)
    end
    if tag == "CFrame" then
        local p = v.value or {}; return CFrame.new(p[1] or 0, p[2] or 0, p[3] or 0)
    end
    if tag == "Color3" then
        local p = v.value or {}; return Color3.new(p[1] or 0, p[2] or 0, p[3] or 0)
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
    for k, val in pairs(v) do out[k] = fromJSON(val) end
    return out
end

function sanitize(value, depth, seen)
    depth = depth or 0
    seen  = seen or {}
    local t = type(value)
    if t == "nil" or t == "boolean" or t == "number" then return value end
    if t == "string" then return trim(value, 8000) end
    if t == "table" then
        if seen[value] then return "<cycle>" end
        if depth > 5 then return "<deep>" end
        seen[value] = true
        local out, count = {}, 0
        for k, v in pairs(value) do
            count = count + 1
            if count > 150 then out["__truncated"] = true; break end
            local key = k
            if type(key) ~= "string" and type(key) ~= "number" then key = tostring(key) end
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
                return { __type = "Instance", className = value.ClassName, fullName = ok2 and full or value.Name }
            end
            if tn == "Vector3" then return { __type = "Vector3", value = { value.X, value.Y, value.Z } } end
            if tn == "Vector2" then return { __type = "Vector2", value = { value.X, value.Y } } end
            if tn == "CFrame" then
                local p = value.Position
                return { __type = "CFrame", value = { p.X, p.Y, p.Z } }
            end
            if tn == "Color3" then return { __type = "Color3", value = { value.R, value.G, value.B } } end
            if tn == "UDim2" then
                return { __type = "UDim2",
                         value = { value.X.Scale, value.X.Offset, value.Y.Scale, value.Y.Offset } }
            end
            if tn == "EnumItem" then return { __type = "EnumItem", value = tostring(value) } end
            if tn == "buffer" then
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
            if n > 8 then parts[#parts + 1] = "..."; break end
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
--  HTTP
--=====================================================================

function httpCall(method, url, body, headers)
    local options = {
        Url = url, Method = method,
        Headers = headers or { ["Content-Type"] = "application/json" },
    }
    if body then options.Body = json_encode(body) end
    local success, response = pcall(function() return http_request(options) end)
    if not success or not response then
        warn("[HINOKI] HTTP error:", response); return nil
    end
    local decoded
    if response.Body and response.Body ~= "" then
        local ok, value = pcall(json_decode, response.Body)
        if ok then decoded = value end
    end
    if not response.Success then
        if decoded then decoded.__status = response.StatusCode; return decoded end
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
    ReplicatedFirst     = game:GetService("ReplicatedFirst"),
}

function getProperties(object)
    local properties = {}
    if object:IsA("BasePart") then
        properties.position     = { object.Position.X, object.Position.Y, object.Position.Z }
        properties.size         = { object.Size.X, object.Size.Y, object.Size.Z }
        properties.anchored     = object.Anchored
        properties.transparency = object.Transparency
        properties.canCollide   = object.CanCollide
        properties.material     = tostring(object.Material)
    elseif object:IsA("Model") then
        properties.primaryPart = object.PrimaryPart and object.PrimaryPart.Name or nil
        properties.childCount  = #object:GetChildren()
    elseif object:IsA("Humanoid") then
        properties.health    = object.Health
        properties.maxHealth = object.MaxHealth
        properties.walkSpeed = object.WalkSpeed
        properties.jumpPower = object.JumpPower
    elseif object:IsA("ValueBase") then
        properties.value = object.Value
    elseif object:IsA("Script") or object:IsA("LocalScript") or object:IsA("ModuleScript") then
        properties.disabled     = object.Disabled
        properties.sourceLength = #tostring(object.Source or "")
    elseif object:IsA("RemoteEvent") or object:IsA("RemoteFunction")
        or object:IsA("UnreliableRemoteEvent") then
        properties.isRemote = true
    end
    properties.name      = object.Name
    properties.className = object.ClassName
    properties.fullName  = object:GetFullName()
    return properties
end

local function _resolvePath(serviceName, path)
    local current = SERVICES[serviceName]
    if not current then return nil, "Unknown target: " .. tostring(serviceName) end
    for _, name in ipairs(path or {}) do
        local child = current:FindFirstChild(name)
        if not child then return nil, "Path not found: " .. tostring(name) end
        current = child
    end
    return current
end

function inspectTarget(target, query, method)
    query  = query or {}
    method = method or "GetChildren"
    local current, err = _resolvePath(target, query.path)
    if not current then return { success = false, error = err } end
    if method == "Properties" then
        return {
            success = true, method = method,
            fullName = current:GetFullName(), className = current.ClassName,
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
            local nameOk  = (needle == "") or (obj.Name:lower():find(needle, 1, true) ~= nil)
            local classOk = (classFilter == nil) or (obj.ClassName == classFilter)
            if nameOk and classOk then pool[#pool + 1] = obj end
        end
    else
        method = "GetChildren"
        pool = current:GetChildren()
    end
    local offset = math.max(0, tonumber(query.offset) or 0)
    local limit  = math.clamp(tonumber(query.limit) or 40, 1, 80)
    local withProps = query.withProperties == true
    local output = {
        success = true, target = target, path = query.path or {},
        method = method, objects = {}, count = 0, total = #pool,
        offset = offset, limit = limit,
    }
    local lastIndex = math.min(offset + limit, #pool)
    for index = offset + 1, lastIndex do
        local object = pool[index]
        local row = {
            name = object.Name, className = object.ClassName,
            fullName = object:GetFullName(),
        }
        if withProps then row.properties = getProperties(object) end
        table.insert(output.objects, row)
    end
    output.count = #output.objects
    output.nextOffset = lastIndex
    output.hasMore = lastIndex < #pool
    return output
end

--=====================================================================
--  DECOMPILER  (Implementation)
--  Schreibt in die BEREITS existierende Decompilers-Tabelle (siehe oben).
--=====================================================================

local function isScriptObject(obj)
    if not obj then return false end
    local ok, res = pcall(function() return obj:IsA("LuaSourceContainer") end)
    if ok and res then return true end
    for _, cn in ipairs({ "Script", "LocalScript", "ModuleScript" }) do
        local ok2, res2 = pcall(function() return obj:IsA(cn) end)
        if ok2 and res2 then return true end
    end
    return false
end

function Decompilers.collectScripts()
    local list, seen = {}, {}
    local function add(obj)
        if obj and not seen[obj] and isScriptObject(obj) then
            seen[obj] = true
            list[#list + 1] = obj
        end
    end
    pcall(function() for _, obj in ipairs(game:GetDescendants()) do add(obj) end end)
    if type(getnilinstances)  == "function" then
        pcall(function() for _, obj in ipairs(getnilinstances())  do add(obj) end end)
    end
    if type(getloadedmodules) == "function" then
        pcall(function() for _, mod in ipairs(getloadedmodules()) do add(mod) end end)
    end
    if type(getscripts)       == "function" then
        pcall(function() for _, scr in ipairs(getscripts())       do add(scr) end end)
    end
    return list
end

local function looksLikeSource(text)
    if type(text) ~= "string" or #text == 0 then return false end
    local sample    = math.min(#text, 200)
    local printable = 0
    for i = 1, sample do
        local b = text:byte(i)
        if b == 9 or b == 10 or b == 13 or (b >= 32 and b < 127) then printable = printable + 1 end
    end
    return (printable / sample) > 0.9
end

local function pseudoDecompile(scriptObj)
    local closure
    if type(getscriptclosure) == "function" then
        local ok, c = pcall(getscriptclosure, scriptObj)
        if ok then closure = c end
    end
    if not closure and type(getscriptfunction) == "function" then
        local ok, c = pcall(getscriptfunction, scriptObj)
        if ok then closure = c end
    end
    if not closure then return nil end

    -- Jeder debug-Zugriff über pcall — verhindert den line-503-Crash
    local dbg = debug
    local function dbgFn(name)
        if type(dbg) ~= "table" then return nil end
        local ok, fn = pcall(function() return dbg[name] end)
        if ok and type(fn) == "function" then return fn end
        return nil
    end
    local dGetConstants = dbgFn("getconstants")
    local dGetUpvalues  = dbgFn("getupvalues")
    local dGetUpvalue   = dbgFn("getupvalue")
    local dGetProtos    = dbgFn("getprotos")
    local dGetInfo      = dbgFn("info")

    local lines = {}
    local function walk(fn, depth, label)
        if depth > 3 then return end
        local pad = string.rep("  ", depth)
        local consts = {}
        if dGetConstants then
            local ok, t = pcall(dGetConstants, fn)
            if ok and type(t) == "table" then
                for _, c in ipairs(t) do
                    local ct = type(c)
                    if ct == "string" then consts[#consts + 1] = string.format("%q", c)
                    elseif ct == "number" or ct == "boolean" then consts[#consts + 1] = tostring(c) end
                end
            end
        end
        local ups = {}
        if dGetUpvalues then
            local ok, t = pcall(dGetUpvalues, fn)
            if ok and type(t) == "table" then
                for i, v in ipairs(t) do
                    local name = "up" .. i
                    if dGetUpvalue then
                        local ok2, n = pcall(dGetUpvalue, fn, i)
                        if ok2 and type(n) == "string" then name = n end
                    end
                    ups[#ups + 1] = name .. ":" .. typeName(v)
                end
            end
        end
        local arity = "?"
        if dGetInfo then
            local ok, a = pcall(dGetInfo, fn, "a")
            if ok then arity = tostring(a) end
        end
        lines[#lines + 1] = pad .. "-- " .. label .. " (params: " .. arity .. ")"
        if #consts > 0 then lines[#lines + 1] = pad .. "CONSTANTS: " .. table.concat(consts, ", ") end
        if #ups    > 0 then lines[#lines + 1] = pad .. "UPVALUES: "  .. table.concat(ups,    ", ") end
        if dGetProtos then
            local ok, protos = pcall(dGetProtos, fn)
            if ok and type(protos) == "table" then
                for i, p in ipairs(protos) do walk(p, depth + 1, "proto#" .. i) end
            end
        end
    end
    walk(closure, 0, "main")
    return table.concat(lines, "\n")
end

function Decompilers.getSource(scriptObj)
    if not scriptObj then return nil, "nil" end
    if not isScriptObject(scriptObj) then
        local resolved = Decompilers.resolve(scriptObj)
        if resolved then scriptObj = resolved end
    end
    if not isScriptObject(scriptObj) then return nil, "not a LuaSourceContainer" end

    local function good(src) return type(src) == "string" and #src > 0 end

    if type(decompile) == "function" then
        local ok, src = pcall(decompile, scriptObj)
        if ok and good(src) then return src, "decompile" end
    end
    for _, libName in ipairs({ "syn", "fluxus", "scriptware", "delta", "krnl" }) do
        local lib
        if type(genv[libName]) == "table" then lib = genv[libName] end
        if not lib and type(_G[libName]) == "table" then lib = _G[libName] end
        if lib and type(lib.decompile) == "function" then
            local ok, src = pcall(lib.decompile, scriptObj)
            if ok and good(src) then return src, "decompile-lib" end
        end
    end
    local okSrc, srcProp = pcall(function() return scriptObj.Source end)
    if okSrc and good(srcProp) then return srcProp, "source" end
    if type(getscriptbytecode) == "function" then
        local ok, bc = pcall(getscriptbytecode, scriptObj)
        if ok and type(bc) == "string" and #bc > 0 then
            if looksLikeSource(bc) then return bc, "bytecode" end
            if type(decompile) == "function" then
                local ok2, src = pcall(decompile, bc)
                if ok2 and good(src) then return src, "bytecode-decompile" end
            end
        end
    end
    local okP, pseudo = pcall(pseudoDecompile, scriptObj)
    if okP and type(pseudo) == "string" and #pseudo > 0 then
        return pseudo, "debug-constants"
    end
    return nil, "no decompiler produced source"
end

local function normalizeFullName(name)
    if type(name) ~= "string" then return nil end
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    if name:lower() == "game" then return "" end
    if name:sub(1, 5):lower() == "game." then name = name:sub(6) end
    return name
end

function Decompilers.resolve(query)
    if query == nil then return nil, "No script query provided." end
    if isInstanceValue(query) then
        if isScriptObject(query) then return query end
        return nil, ("Supplied Instance is a %s, not a LuaSourceContainer"):format(query.ClassName)
    end

    local candidates = {}
    local wantedName, wantedClass
    local function push(v)
        if type(v) == "string" and v ~= "" then candidates[#candidates + 1] = v end
    end

    if type(query) == "string" then
        push(query)
    elseif type(query) == "table" then
        for _, k in ipairs({ "instance", "object", "script", "value", "scriptInstance" }) do
            local v = query[k]
            if isInstanceValue(v) then
                if isScriptObject(v) then return v end
                return nil, ("Query.%s is a %s, not a LuaSourceContainer"):format(k, v.ClassName)
            end
        end
        push(query.fullName); push(query.fullname); push(query.full_name)
        if type(query.path) == "table" then
            local obj = resolveInstance(query.path)
            if isScriptObject(obj) then return obj end
            local pieces = {}
            for _, p in ipairs(query.path) do pieces[#pieces + 1] = tostring(p) end
            if #pieces > 0 then push(table.concat(pieces, ".")) end
        elseif type(query.path) == "string" then
            push(query.path)
        end
        if type(query.script) == "string" then push(query.script) end
        if type(query.name)  == "string" then
            wantedName = query.name; push(query.name)
        end
        if type(query.className) == "string" then wantedClass = query.className end
    end

    for _, cand in ipairs(candidates) do
        local obj = resolveInstance(cand)
        if isScriptObject(obj) then
            if not wantedClass or obj.ClassName == wantedClass then return obj end
        end
    end

    local scripts = Decompilers.collectScripts()

    for _, cand in ipairs(candidates) do
        local norm = normalizeFullName(cand)
        if norm and norm ~= "" then
            for _, s in ipairs(scripts) do
                local full = getFullNameSafe(s)
                if full and normalizeFullName(full) == norm then
                    if not wantedClass or s.ClassName == wantedClass then return s end
                end
            end
        end
    end

    for _, cand in ipairs(candidates) do
        local norm = normalizeFullName(cand)
        local tail = norm and norm:match("([^%.]+)$")
        if tail then
            for _, s in ipairs(scripts) do
                local full = getFullNameSafe(s)
                if full and #full > #tail and full:sub(-#tail - 1) == "." .. tail then
                    if not wantedClass or s.ClassName == wantedClass then return s end
                end
            end
        end
    end

    if not wantedName then
        for _, cand in ipairs(candidates) do
            local tail = (normalizeFullName(cand) or ""):match("([^%.]+)$")
            if tail and tail ~= "" then wantedName = tail; break end
        end
    end
    if wantedName then
        for _, s in ipairs(scripts) do
            if s.Name == wantedName then
                if not wantedClass or s.ClassName == wantedClass then return s end
            end
        end
    end

    for _, cand in ipairs(candidates) do
        local obj = resolveInstance(cand)
        if obj then
            return nil, ("Path resolves to %s (%s), not a LuaSourceContainer"):format(
                obj.ClassName, getFullNameSafe(obj) or obj.Name)
        end
    end
    return nil, "Script not found (checked tree, loaded modules, and name match)."
end

-- Die ECHTE handle-Implementierung. Der frühe Proxy (ganz oben)
-- dispatcht hierauf sobald _handle existiert.
Decompilers._handle = function(query)
    query = query or {}
    local mode = query.mode or "source"

    if mode == "list" then
        local filter      = query.filter and tostring(query.filter):lower() or nil
        local classFilter = query.className
        local rows = {}
        for _, s in ipairs(Decompilers.collectScripts()) do
            local full = getFullNameSafe(s) or s.Name
            local keep = true
            if filter      and not full:lower():find(filter, 1, true) then keep = false end
            if classFilter and s.ClassName ~= classFilter              then keep = false end
            if keep then rows[#rows + 1] = scriptRow(s) end
        end
        table.sort(rows, function(a, b) return a.fullName < b.fullName end)
        local offset = math.max(0, tonumber(query.offset) or 0)
        local limit  = math.clamp(tonumber(query.limit) or 40, 1, 200)
        local slice  = {}
        for i = offset + 1, math.min(offset + limit, #rows) do
            slice[#slice + 1] = rows[i]
        end
        return {
            success = true, mode = "list",
            total = #rows, offset = offset, limit = limit,
            count = #slice, hasMore = (offset + limit) < #rows,
            scripts = slice,
        }
    end

    if mode == "source" then
        local scriptObj, err = Decompilers.resolve(query)
        if not scriptObj then
            return { success = false, mode = "source", error = err or "Script not found." }
        end
        local source, method = Decompilers.getSource(scriptObj)
        if not source then
            return {
                success = false, mode = "source",
                script = getFullNameSafe(scriptObj) or scriptObj.Name,
                className = scriptObj.ClassName,
                error = "No decompiler available (" .. tostring(method or "?") .. ").",
            }
        end
        local originalLength = #source
        local maxChars  = math.clamp(tonumber(query.maxChars) or 1000000, 500, 5000000)
        local truncated = false
        if originalLength > maxChars then source = source:sub(1, maxChars); truncated = true end
        return {
            success = true, mode = "source",
            script    = getFullNameSafe(scriptObj) or scriptObj.Name,
            className = scriptObj.ClassName,
            method    = method,
            length    = originalLength,
            truncated = truncated,
            source    = source,
        }
    end

    if mode == "bundle" then
        local filter      = query.filter and tostring(query.filter):lower() or nil
        local classFilter = query.className
        local maxScripts  = math.clamp(tonumber(query.maxScripts) or 8,     1, 30)
        local perScript   = math.clamp(tonumber(query.maxChars)   or 6000, 500, 40000)
        local budget      = math.clamp(tonumber(query.budget)     or 40000, 2000, 200000)
        local out, used, skipped = {}, 0, 0
        for _, s in ipairs(Decompilers.collectScripts()) do
            local full = getFullNameSafe(s) or s.Name
            local keep = true
            if filter      and not full:lower():find(filter, 1, true) then keep = false end
            if classFilter and s.ClassName ~= classFilter              then keep = false end
            if keep then
                if #out >= maxScripts or used >= budget then
                    skipped = skipped + 1
                else
                    local src, method = Decompilers.getSource(s)
                    if src then
                        local truncated = false
                        local cap = math.min(perScript, budget - used)
                        if #src > cap then src = src:sub(1, cap); truncated = true end
                        used = used + #src
                        out[#out + 1] = {
                            script = full, className = s.ClassName,
                            method = method, truncated = truncated, source = src,
                        }
                    end
                end
            end
        end
        return {
            success = true, mode = "bundle",
            count = #out, skipped = skipped, chars = used, scripts = out,
        }
    end

    if mode == "info" then
        local scriptObj, err = Decompilers.resolve(query)
        if not scriptObj then
            return { success = false, mode = "info", error = err or "Script not found." }
        end
        local src, method = Decompilers.getSource(scriptObj)
        local lines = 0
        if src then for _ in src:gmatch("\n") do lines = lines + 1 end end
        return {
            success = true, mode = "info",
            script    = getFullNameSafe(scriptObj) or scriptObj.Name,
            className = scriptObj.ClassName,
            method    = method, length = src and #src or 0, lines = lines,
            preview   = src and trim(src:gsub("^%s+", ""), 600) or nil,
        }
    end

    if mode == "search" then
        local pattern = tostring(query.pattern or query.filter or "")
        if pattern == "" then
            return { success = false, mode = "search", error = "pattern missing." }
        end
        local maxScripts = math.clamp(tonumber(query.maxScripts) or 40, 1, 120)
        local maxHits    = math.clamp(tonumber(query.maxHits)    or 20, 1, 100)
        local hits, scanned = {}, 0
        for _, s in ipairs(Decompilers.collectScripts()) do
            if scanned >= maxScripts or #hits >= maxHits then break end
            local src = Decompilers.getSource(s)
            if src then
                scanned = scanned + 1
                local lineNo = 0
                for line in src:gmatch("[^\r\n]*") do
                    lineNo = lineNo + 1
                    if line:find(pattern, 1, true) then
                        hits[#hits + 1] = {
                            script = getFullNameSafe(s) or s.Name,
                            line   = lineNo,
                            text   = trim(line:gsub("^%s+", ""), 200),
                        }
                        if #hits >= maxHits then break end
                    end
                end
            end
        end
        return {
            success = true, mode = "search",
            pattern = pattern, scannedScripts = scanned,
            count = #hits, hits = hits,
        }
    end

    return { success = false, error = "Unknown mode: " .. tostring(mode) }
end

--=====================================================================
--  Final wiring — alle Aliase zeigen auf dieselbe Tabelle
--=====================================================================

genv.Decompilers              = Decompilers
_G.Decompilers                = Decompilers
Hinoki.Decompilers            = Decompilers
genv.Hinoki                   = genv.Hinoki or {}
genv.Hinoki.Decompilers       = Decompilers

genv.Hinoki.Inspect     = inspectTarget
genv.Hinoki.Services    = SERVICES
genv.Hinoki.Utils = {
    json_encode = json_encode, json_decode = json_decode,
    sanitize    = sanitize,    preview     = preview,
    trim        = trim,        resolveInstance = resolveInstance,
}

function genv.Hinoki.Shutdown()
    if Janitor then
        Janitor.alive = false
        for conn in pairs(Janitor.conns or {}) do
            pcall(function() conn:Disconnect() end)
        end
        Janitor.conns = {}
        for _, gui in ipairs(Janitor.guis or {}) do
            pcall(function() gui:Destroy() end)
        end
        Janitor.guis = {}
    end
end

--=====================================================================
--  So rufst du sie aus (egal ob gleicher Script oder andere Injection)
--=====================================================================
--
--   -- Direkt (gleicher Script / gemeinsame _G):
--   local res = Decompilers.handle({ fullName = "...", mode = "source" })
--
--   -- Aus einem ANDEREN Injection-Script (robust, immer):
--   local Decompilers = getgenv().Decompilers
--   local res = Decompilers.handle({ fullName = "...", mode = "source" })
--
--   -- Oder über Hinoki:
--   local res = getgenv().Hinoki.Decompilers.handle({ ... })
--
--   -- Und noch kürzer:
--   local res = getgenv().Decompilers.handle({ fullName = "...", mode = "source" })
--
-- Smoke test (auskommentiert):
-- print(json_encode(Decompilers.handle({
--     fullName = "ReplicatedStorage.Events.CharacterReplication",
--     mode     = "source",
-- })))
