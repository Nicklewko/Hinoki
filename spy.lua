-- spy.lua: remote spy engine + Spy window
local genv = (getgenv and getgenv()) or _G
local unpack = table.unpack or unpack

--  REMOTE SPY v4
--  The hook does almost nothing: pack the arguments, push them to the queue,
--  call the original. Processing runs on Heartbeat (Spy.flush).
--  No pcall, no GetFullName, no debug.info in the hook -> a spy error
--  can no longer disturb a remote call of the game.
--=====================================================================

local RunService = game:GetService("RunService")

local function debugFrame(level)
    if type(debug.info) == "function" then
        local src, line, name = debug.info(level + 1, "sln")
        return src, line, name
    end
    if type(debug.getinfo) == "function" then
        local info = debug.getinfo(level + 1, "Sln")
        if not info then return nil end
        return info.source, info.currentline, info.name
    end
    return nil
end

local SELF_SOURCE = debugFrame(1)

local function getCaller(skip)
    skip = skip or 2

    for level = skip, skip + 14 do
        local src, line, name = debugFrame(level)
        if not src then break end

        if src ~= "[C]" and src ~= SELF_SOURCE then
            local label = trim(src, 80) .. ":" .. tostring(line)
            if name and name ~= "" then
                label = label .. " (" .. name .. ")"
            end
            return label
        end
    end

    return "unknown"
end

local function getStack(skip, depth)
    local out = {}

    for level = skip, skip + (depth or 3) do
        local src, line, name = debugFrame(level)
        if not src then break end

        if src ~= SELF_SOURCE and src ~= "[C]" then
            local label = trim(src, 70) .. ":" .. tostring(line)
            if name and name ~= "" then
                label = label .. " (" .. name .. ")"
            end
            out[#out + 1] = label
            if #out >= 4 then break end
        end
    end

    if #out == 0 then
        local fallback = getCaller(skip)
        if fallback ~= "unknown" then out[1] = fallback end
    end

    return out
end

-- caller origin for the hook: cheap, no namecall
local function callerHint()
    if type(getcallingscript) == "function" then
        local ok, script = pcall(getcallingscript)
        if ok and script then return script end
    end

    for level = 2, 7 do
        local src, line = debugFrame(level)
        if not src then break end
        if src ~= "[C]" and src ~= SELF_SOURCE then
            return trim(src, 80) .. ":" .. tostring(line)
        end
    end

    return "unknown"
end

local function callerName(value)
    if type(value) == "string" then return value end

    if typeof and typeof(value) == "Instance" then
        local ok, name = pcall(function() return value:GetFullName() end)
        if ok and name then return name end
    end

    return "unknown"
end

function pathExpr(inst)
    local chain, cur = {}, inst
    while cur and cur ~= game do
        table.insert(chain, 1, cur)
        local ok, parent = pcall(function() return cur.Parent end)
        cur = ok and parent or nil
    end
    if cur ~= game or #chain == 0 then return "nil" end

    local expr = "game"
    for i, o in ipairs(chain) do
        if i == 1 then
            local ok, svc = pcall(function() return game:GetService(o.ClassName) end)
            if ok and svc == o then
                expr = expr .. ":GetService(" .. string.format("%q", o.ClassName) .. ")"
            else
                expr = expr .. ":FindFirstChild(" .. string.format("%q", o.Name) .. ")"
            end
        else
            expr = expr .. ":WaitForChild(" .. string.format("%q", o.Name) .. ")"
        end
    end
    return expr
end

local function toCode(v, depth, seen)
    depth = depth or 0
    seen  = seen or {}

    if v == nil then return "nil" end

    local t = typeName(v)

    if t == "boolean" then return tostring(v) end
    if t == "number" then
        if v ~= v then return "0/0" end
        if v == math.huge then return "math.huge" end
        if v == -math.huge then return "-math.huge" end
        return tostring(v)
    end
    if t == "string" then return string.format("%q", v) end
    if t == "Vector3" then return "Vector3.new(" .. v.X .. ", " .. v.Y .. ", " .. v.Z .. ")" end
    if t == "Vector2" then return "Vector2.new(" .. v.X .. ", " .. v.Y .. ")" end
    if t == "Color3" then return "Color3.new(" .. v.R .. ", " .. v.G .. ", " .. v.B .. ")" end
    if t == "UDim2" then
        return "UDim2.new(" .. v.X.Scale .. ", " .. v.X.Offset .. ", " .. v.Y.Scale .. ", " .. v.Y.Offset .. ")"
    end
    if t == "UDim" then return "UDim.new(" .. v.Scale .. ", " .. v.Offset .. ")" end
    if t == "CFrame" then
        local parts = { v:GetComponents() }
        return "CFrame.new(" .. table.concat(parts, ", ") .. ")"
    end
    if t == "EnumItem" then return tostring(v) end
    if t == "BrickColor" then return "BrickColor.new(" .. string.format("%q", v.Name) .. ")" end
    if t == "Instance" then return pathExpr(v) end

    if t == "table" then
        if seen[v] then return "nil --[[cycle]]" end
        if depth >= 6 then return "{}" end
        seen[v] = true

        local parts, arrayLen = {}, 0
        for i, item in ipairs(v) do
            parts[#parts + 1] = toCode(item, depth + 1, seen)
            arrayLen = i
        end

        for k, item in pairs(v) do
            local isArrayKey = type(k) == "number" and k >= 1 and k <= arrayLen and k == math.floor(k)
            if not isArrayKey then
                local key
                if type(k) == "string" and k:match("^[%a_][%w_]*$") then
                    key = k
                else
                    key = "[" .. toCode(k, depth + 1, seen) .. "]"
                end
                parts[#parts + 1] = key .. " = " .. toCode(item, depth + 1, seen)
            end
        end

        seen[v] = nil
        return "{" .. table.concat(parts, ", ") .. "}"
    end

    return "nil --[[" .. t .. "]]"
end

Spy = {
    entries     = {},        -- small ring of samples (max 120)
    maxEntries  = 120,
    agg         = {},        -- signature -> aggregate (calls, rate, samples)
    aggOrder    = {},
    maxAgg      = 250,
    sampleInterval = 0.5,    -- max 1 sample per signature per interval
    maxSamples  = 3,         -- the first 3 samples are always kept
    enabled     = true,
    installed   = false,
    nextId      = 1,
    counts      = {},
    queue       = {},
    names       = setmetatable({}, { __mode = "k" }),
    remoteIndex = setmetatable({}, { __mode = "k" }),
    seen        = setmetatable({}, { __mode = "k" }),
    wrapped     = setmetatable({}, { __mode = "k" }),
    signalOwner = setmetatable({}, { __mode = "k" }),
    handlers    = setmetatable({}, { __mode = "k" }),
    connections = {},
    logs        = { out = {}, ["in"] = {} },
    logOrder    = {},
    maxLogs     = 250,
    maxCalls    = 40,
    totalCalls  = 0,
    logExecutor = true,
    autoIgnoreSpam = false,
    ignore      = {},
    watching    = false,
    flushing    = false,
    inAttach    = false,
    bypass      = false,
    blockedObj  = setmetatable({}, { __mode = "k" }),
    internalPatterns = {
        "^CoreGui",
        "^RobloxReplicatedStorage",
        "DefaultChatSystemChatEvents",
        "^TextChatService",
        "^Chat%.",
    },
    startedAt   = os.clock(),
}

local function registerRemote(obj)
    local info = Spy.remoteIndex[obj]
    if not info then
        local ok, name = pcall(function() return obj:GetFullName() end)
        info = { obj = obj, className = obj.ClassName, name = ok and name or "?", calls = 0 }
        Spy.remoteIndex[obj] = info
    end
    return info
end

function spyRow(e)
    return {
        id          = e.id,
        dir         = e.dir,
        remote      = e.remote,
        className   = e.className,
        method      = e.method,
        args        = e.args,
        argTypes    = e.argTypes,
        returns     = e.returns,
        returnTypes = e.returnTypes,
        caller      = e.caller,
        handler     = e.handler,
        stack       = e.stack,
        time        = e.rel,
        wall        = e.wall,
        count       = e.count,
    }
end

function Spy.isInternal(fullName)
    for _, pattern in ipairs(Spy.internalPatterns) do
        if tostring(fullName):find(pattern) then return true end
    end
    return false
end

function Spy.argsCode(raw)
    local parts = {}
    local n = raw and (raw.n or #raw) or 0
    for i = 1, n do
        parts[i] = toCode(raw[i])
    end
    return table.concat(parts, ", ")
end

function Spy.compileArgs(text)
    local chunk, err = loadstring("return " .. tostring(text or ""))
    if not chunk then return nil, tostring(err) end

    local res = pack(pcall(chunk))
    if not res[1] then return nil, tostring(res[2]) end

    return { n = res.n - 1, unpack(res, 2, res.n) }
end

function Spy.scriptFor(entry, argsText)
    local remote = pathExpr(entry.obj)
    local args = argsText or Spy.argsCode(entry.raw)
    local method = entry.method

    if method == "FireServer" then
        return "local remote = " .. remote .. "\nremote:FireServer(" .. args .. ")"
    end
    if method == "InvokeServer" then
        return "local remote = " .. remote .. "\nlocal result = remote:InvokeServer(" .. args .. ")"
    end
    if method == "OnClientEvent" then
        return "local remote = " .. remote .. "\nfiresignal(remote.OnClientEvent, " .. args .. ")"
    end

    return "-- " .. tostring(method) .. " cannot be represented"
end

function Spy.fire(obj, method, args)
    Spy.bypass = true

    local ok, res = pcall(function()
        if method == "FireServer" then
            obj:FireServer(unpack(args, 1, args.n))
            return nil
        elseif method == "InvokeServer" then
            return pack(obj:InvokeServer(unpack(args, 1, args.n)))
        elseif method == "OnClientEvent" then
            if type(firesignal) ~= "function" then
                error("firesignal missing (executor)")
            end
            firesignal(obj.OnClientEvent, unpack(args, 1, args.n))
            return nil
        end
        error("unsupported: " .. tostring(method))
    end)

    Spy.bypass = false
    return ok, res
end

function Spy.setBlocked(obj, state)
    Spy.blockedObj[obj] = state and true or nil
end

-- queue entry: { dir, remote, method, args, caller, returns, t, exec }
function Spy.push(direction, remote, method, args, caller, returns, exec)
    local q = Spy.queue
    local n = #q + 1

    q[n] = { direction, remote, method, args, caller, returns, os.clock(), exec }

    if n > 400 then
        table.remove(q, 1)
    end
end

-- processing (runs on Heartbeat, not in the hook)
function Spy.store(item)
    local direction = item[1]
    local remote    = item[2]
    local method    = item[3]
    local args      = item[4]
    local caller    = item[5]
    local returns   = item[6]
    local now       = item[7]
    local exec      = item[8]

    local fullName = Spy.names[remote]
    if not fullName then
        local ok, name = pcall(function() return remote:GetFullName() end)
        fullName = ok and name or "?"
        Spy.names[remote] = fullName
    end

    if Spy.ignore[fullName] then return end

    local log = Spy.logFor(direction, remote, fullName)
    log.total = log.total + 1
    log.last = now
    Spy.totalCalls = Spy.totalCalls + 1

    if Spy.autoIgnoreSpam then
        if now - log.spamStart > 1 then
            log.spamStart = now
            log.spamCount = 0
        end
        log.spamCount = log.spamCount + 1
        if log.spamCount > 15 then
            Spy.ignore[fullName] = true
            return
        end
    end

    local n = args and (args.n or #args) or 0
    local types = {}
    for i = 1, math.min(n, 6) do
        types[i] = typeName(args[i])
    end

    local sig = fullName .. "|" .. method .. "|" .. table.concat(types, ",")

    -- aggregate: one row per signature, no matter how often it fires
    local a = Spy.agg[sig]
    if not a then
        a = {
            sig = sig,
            remote = fullName,
            className = remote.ClassName,
            method = method,
            dir = direction,
            argTypes = types,
            calls = 0,
            rate = 0,
            windowStart = now,
            windowCalls = 0,
            samples = 0,
            lastSample = 0,
            first = now,
            last = now,
            caller = callerName(caller),
            handler = (direction == "in") and Spy.handlers[remote] or nil,
            internal = Spy.isInternal(fullName),
        }
        Spy.agg[sig] = a
        Spy.aggOrder[#Spy.aggOrder + 1] = a

        if #Spy.aggOrder > Spy.maxAgg then
            local dropped = table.remove(Spy.aggOrder, 1)
            if dropped then Spy.agg[dropped.sig] = nil end
        end
    end

    a.calls = a.calls + 1
    a.last = now
    a.windowCalls = a.windowCalls + 1

    if now - a.windowStart >= 1 then
        a.rate = a.windowCalls
        a.windowCalls = 0
        a.windowStart = now
    end

    -- sampling: new signature or interval reached
    if a.samples >= Spy.maxSamples and (now - a.lastSample) < Spy.sampleInterval then
        return
    end

    a.samples = a.samples + 1
    a.lastSample = now
    a.caller = callerName(caller)

    local strArgs = {}
    for i = 1, math.min(n, 8) do
        strArgs[i] = preview(args[i], 0, {})
    end
    a.lastArgs = strArgs

    local retStr, retTypes
    local rn = returns and (returns.n or #returns) or 0
    if rn > 0 then
        retStr, retTypes = {}, {}
        for i = 1, math.min(rn, 4) do
            retStr[i] = preview(returns[i], 0, {})
            retTypes[i] = typeName(returns[i])
        end
        a.lastReturns = retStr
    end

    local entry = {
        id          = Spy.nextId,
        sig         = sig,
        dir         = direction,
        remote      = fullName,
        className   = a.className,
        method      = method,
        args        = strArgs,
        argTypes    = types,
        returns     = retStr,
        returnTypes = retTypes,
        caller      = a.caller,
        handler     = a.handler,
        stack       = getStack(2, 8),
        t           = now,
        rel         = now - Spy.startedAt,
        wall        = os.time(),
        count       = a.calls,
        internal    = a.internal,
        obj         = remote,
        raw         = args,
        exec        = exec and true or false,
        order       = log.total,
        callerObj   = (typeof and typeof(caller) == "Instance") and caller or nil,
    }

    Spy.nextId = Spy.nextId + 1
    Spy.entries[#Spy.entries + 1] = entry

    while #Spy.entries > Spy.maxEntries do
        table.remove(Spy.entries, 1)
    end

    local calls = log.calls
    calls[#calls + 1] = entry
    while #calls > Spy.maxCalls do
        table.remove(calls, 1)
    end

    local info = registerRemote(remote)
    info.calls = info.calls + 1
end

function Spy.flush()
    if #Spy.queue == 0 then return end

    local batch = Spy.queue
    Spy.queue = {}

    for _, item in ipairs(batch) do
        pcall(Spy.store, item)
    end
end

-- direct entry (incoming handler, outside the hook)
function Spy.log(direction, remote, method, args, returns)
    if not Spy.enabled then return end
    Spy.push(direction, remote, method, args, callerHint(), returns)
end

function Spy.logFor(direction, remote, fullName)
    local bucket = Spy.logs[direction]
    local log = bucket[remote]

    if not log then
        log = {
            obj = remote,
            remote = fullName,
            className = remote.ClassName,
            dir = direction,
            calls = {},
            total = 0,
            last = 0,
            spamStart = 0,
            spamCount = 0,
            internal = Spy.isInternal(fullName),
        }
        bucket[remote] = log
        Spy.logOrder[#Spy.logOrder + 1] = log

        if #Spy.logOrder > Spy.maxLogs then
            local dropped = table.remove(Spy.logOrder, 1)
            Spy.logs[dropped.dir][dropped.obj] = nil
        end
    end

    return log
end

function Spy.forget(obj)
    local conn = Spy.connections[obj]
    if conn then
        pcall(function() conn:Disconnect() end)
        Spy.connections[obj] = nil
    end

    Spy.remoteIndex[obj] = nil
    Spy.seen[obj] = nil
    Spy.names[obj] = nil
    Spy.handlers[obj] = nil
    Spy.blockedObj[obj] = nil
end

function Spy.since(mark, limit)
    Spy.flush()

    local out = {}
    limit = limit or 30

    for i = #Spy.entries, 1, -1 do
        local e = Spy.entries[i]
        if e.t >= mark then
            out[#out + 1] = spyRow(e)
        end
        if #out >= limit then break end
    end

    return out
end

function Spy.attachIncoming(remote)
    if Spy.seen[remote] then return end
    Spy.seen[remote] = true

    local ok = pcall(function()
        local signal = remote.OnClientEvent
        if not signal then return end

        Spy.inAttach = true
        local conn = signal:Connect(function(...)
            if Spy.enabled then
                Spy.push("in", remote, "OnClientEvent", pack(...), callerHint())
            end
        end)
        Spy.inAttach = false

        if conn then
            Spy.connections[remote] = conn
        end
    end)

    if not ok then
        Spy.inAttach = false
    end
end

function Spy.wrapInvoke(remote)
    Spy.seen[remote] = true

    local ok, fn = pcall(function() return remote.OnClientInvoke end)
    if not ok or type(fn) ~= "function" then return end
    if Spy.wrapped[fn] then return end

    pcall(function() remote.OnClientInvoke = fn end)
end

function Spy.scan()
    local found = 0

    pcall(function()
        for _, obj in ipairs(game:GetDescendants()) do
            if obj:IsA("RemoteEvent") or obj:IsA("UnreliableRemoteEvent") then
                registerRemote(obj)
                Spy.attachIncoming(obj)
                found = found + 1
            elseif obj:IsA("RemoteFunction") then
                registerRemote(obj)
                Spy.wrapInvoke(obj)
                found = found + 1
            end
        end
    end)

    if not Spy.watching then
        Spy.watching = true
        track(game.DescendantAdded:Connect(function(obj)
            if obj:IsA("RemoteEvent") or obj:IsA("UnreliableRemoteEvent") then
                registerRemote(obj)
                Spy.attachIncoming(obj)
            elseif obj:IsA("RemoteFunction") then
                registerRemote(obj)
                Spy.wrapInvoke(obj)
            end
        end))

        track(game.DescendantRemoving:Connect(function(obj)
            if Spy.remoteIndex[obj] then
                Spy.forget(obj)
            end
        end))
    end

    return found
end

local function isRemoteClass(className)
    return className == "RemoteEvent"
        or className == "RemoteFunction"
        or className == "UnreliableRemoteEvent"
end

local function buildHooks(orig)
    local nc = newcclosure or function(f) return f end

    local namecall = nc(function(self, ...)
        local method = getnamecallmethod and getnamecallmethod() or nil

        if (method == "FireServer" or method == "InvokeServer")
            and Spy.blockedObj[self] and not Spy.bypass then
            return
        end

        if Spy.enabled and method then
            if method == "FireServer" or method == "InvokeServer" then
                local className = self.ClassName

                if isRemoteClass(className) then
                    local exec = checkcaller and checkcaller() or false

                    if Spy.logExecutor or not exec then
                        local args = pack(...)

                        -- RemoteFunction: keep the return values, then pass the original result through unchanged.
                        if method == "InvokeServer" and orig.namecall then
                            local ret = pack(orig.namecall(self, ...))
                            Spy.push("out", self, method, args, callerHint(), ret, exec)
                            return unpack(ret, 1, ret.n)
                        end

                        Spy.push("out", self, method, args, callerHint(), nil, exec)
                    end
                end
            elseif method == "Connect" and not Spy.inAttach then
                local owner = Spy.signalOwner[self]
                if owner then
                    Spy.handlers[owner] = callerHint()
                end
            end
        end

        if orig.namecall then
            return orig.namecall(self, ...)
        end
    end)

    local index = nc(function(self, key)
        local value
        if orig.index then
            value = orig.index(self, key)
        end

        if key == "OnClientEvent" and Spy.enabled then
            local className = self.ClassName
            if className == "RemoteEvent" or className == "UnreliableRemoteEvent" then
                if value then
                    Spy.signalOwner[value] = self
                end
                Spy.attachIncoming(self)
            end
        end

        return value
    end)

    local newindex = nc(function(self, key, value)
        if key == "OnClientInvoke"
            and type(value) == "function"
            and not Spy.wrapped[value]
            and self.ClassName == "RemoteFunction" then

            local original = value
            local wrapped = function(...)
                local args = pack(...)
                local ret = pack(original(...))
                if Spy.enabled then
                    Spy.push("in", self, "OnClientInvoke", args, callerHint(), ret)
                end
                return unpack(ret, 1, ret.n)
            end

            Spy.handlers[self] = callerHint()
            Spy.wrapped[original] = true
            Spy.wrapped[wrapped]  = true
            Spy.seen[self] = true
            value = wrapped
        end

        if orig.newindex then
            return orig.newindex(self, key, value)
        end
    end)

    return namecall, index, newindex
end

function Spy.install()
    if Spy.installed then return true end

    genv.__HINOKI_ORIG = genv.__HINOKI_ORIG or {}
    local orig = genv.__HINOKI_ORIG

    local mt
    if type(getrawmetatable) == "function" then
        local ok, m = pcall(getrawmetatable, game)
        if ok then mt = m end
    end

    if mt and type(setreadonly) == "function" then
        orig.namecall = orig.namecall or mt.__namecall
        orig.index    = orig.index    or mt.__index
        orig.newindex = orig.newindex or mt.__newindex

        local namecall, index, newindex = buildHooks(orig)

        local wasReadonly = true
        if type(isreadonly) == "function" then
            local ok, ro = pcall(isreadonly, mt)
            if ok then wasReadonly = ro end
        end

        setreadonly(mt, false)
        mt.__namecall = namecall
        mt.__index    = index
        mt.__newindex = newindex
        setreadonly(mt, wasReadonly)

        Spy.installed = true
    elseif type(hookmetamethod) == "function" then
        -- fallback: hookmetamethod (executor has no getrawmetatable)
        local ok1, o1 = pcall(hookmetamethod, game, "__namecall", function() end)
        if ok1 and o1 then orig.namecall = orig.namecall or o1 end

        local namecall, index, newindex = buildHooks(orig)

        pcall(hookmetamethod, game, "__namecall", namecall)
        pcall(hookmetamethod, game, "__index", index)
        pcall(hookmetamethod, game, "__newindex", newindex)

        Spy.installed = true
    else
        warn("[SPY] Neither getrawmetatable nor hookmetamethod is available.")
        return false
    end

    if not Spy.flushing then
        Spy.flushing = true
        pcall(function()
            Spy.heartbeat = track(RunService.Heartbeat:Connect(function()
                Spy.flush()
            end))
        end)
    end

    return true
end

function Spy.selftest()
    local remotes, handlers = 0, 0
    for _ in pairs(Spy.remoteIndex) do remotes = remotes + 1 end
    for _ in pairs(Spy.handlers) do handlers = handlers + 1 end

    Spy.flush()

    return {
        success = true,
        operation = "selftest",
        checks = {
            getrawmetatable   = type(getrawmetatable) == "function",
            hookmetamethod    = type(hookmetamethod) == "function",
            setreadonly       = type(setreadonly) == "function",
            newcclosure       = type(newcclosure) == "function",
            getnamecallmethod = type(getnamecallmethod) == "function",
            getcallingscript  = type(getcallingscript) == "function",
            debugInfo         = type(debug.info) == "function",
            decompile         = type(decompile) == "function",
            getscriptclosure  = type(getscriptclosure) == "function",
            installed         = Spy.installed,
            enabled           = Spy.enabled,
        },
        remotes = remotes,
        handlers = handlers,
        queued = #Spy.queue,
        entries = #Spy.entries,
    }
end

function Spy.handle(query)
    query = query or {}
    local op = query.operation or "list"

    Spy.flush()

    if op == "start" then
        Spy.enabled = true
        local ok = Spy.install()
        local found = Spy.scan()
        return {
            success = true,
            operation = op,
            enabled = true,
            hooked = ok,
            remotesFound = found,
            entries = #Spy.entries,
        }
    end

    if op == "stop" then
        Spy.enabled = false
        return { success = true, operation = op, enabled = false, kept = #Spy.entries }
    end

    if op == "clear" then
        Spy.entries = {}
        Spy.agg = {}
        Spy.aggOrder = {}
        Spy.counts = {}
        Spy.queue = {}
        Spy.nextId = 1
        Spy.logs = { out = {}, ["in"] = {} }
        Spy.logOrder = {}
        Spy.totalCalls = 0
        return { success = true, operation = op, cleared = true }
    end

    if op == "block" or op == "unblock" then
        local obj = resolveInstance(tostring(query.remote or ""))
        if not obj then
            return { success = false, operation = op, error = "Remote not found" }
        end
        Spy.setBlocked(obj, op == "block")
        return { success = true, operation = op, remote = obj:GetFullName(), blocked = op == "block" }
    end

    if op == "blocked" then
        local rows = {}
        for obj in pairs(Spy.blockedObj) do
            local ok, name = pcall(function() return obj:GetFullName() end)
            rows[#rows + 1] = ok and name or "?"
        end
        table.sort(rows)
        return { success = true, operation = op, count = #rows, remotes = rows }
    end

    if op == "ignore" then
        local name = tostring(query.remote or "")
        if name == "" then
            return { success = false, operation = op, error = "remote missing" }
        end
        Spy.ignore[name] = query.value ~= false
        return { success = true, operation = op, remote = name, ignored = Spy.ignore[name] }
    end

    if op == "stats" then
        local unique = 0
        for _ in pairs(Spy.counts) do unique = unique + 1 end

        return {
            success = true,
            operation = op,
            enabled = Spy.enabled,
            installed = Spy.installed,
            entries = #Spy.entries,
            maxEntries = Spy.maxEntries,
            signatures = #Spy.aggOrder,
            maxSignatures = Spy.maxAgg,
            uniqueSignatures = unique,
            queued = #Spy.queue,
            uptime = os.clock() - Spy.startedAt,
        }
    end

    if op == "remotes" then
        local rows = {}
        for _, info in pairs(Spy.remoteIndex) do
            rows[#rows + 1] = {
                fullName = info.name,
                className = info.className,
                calls = info.calls,
                hooked = Spy.seen[info.obj] == true,
            }
        end
        table.sort(rows, function(a, b) return a.calls > b.calls end)
        return { success = true, operation = op, count = #rows, remotes = rows }
    end

    if op == "summary" then
        local limit = math.clamp(tonumber(query.limit) or 40, 1, 200)
        local minCalls = tonumber(query.minCalls) or 0
        local direction = query.direction

        local rows = {}
        for _, a in ipairs(Spy.aggOrder) do
            local keep = a.calls >= minCalls
            if direction and a.dir ~= direction then keep = false end
            if query.hideInternal and a.internal then keep = false end

            if keep then
                rows[#rows + 1] = {
                    remote = a.remote,
                    method = a.method,
                    dir = a.dir,
                    argTypes = a.argTypes,
                    calls = a.calls,
                    rate = a.rate,
                    samples = a.samples,
                    lastArgs = a.lastArgs,
                    lastReturns = a.lastReturns,
                    caller = a.caller,
                    handler = a.handler,
                }
            end
        end

        table.sort(rows, function(x, y) return x.calls > y.calls end)

        local slice = {}
        for i = 1, math.min(limit, #rows) do
            slice[i] = rows[i]
        end

        return {
            success = true,
            operation = op,
            unique = #rows,
            count = #slice,
            groups = slice,
        }
    end

    if op == "export" then
        local limit = math.clamp(tonumber(query.limit) or 300, 1, 300)
        local out = {}
        for i = 1, math.min(limit, #Spy.entries) do
            out[#out + 1] = spyRow(Spy.entries[i])
        end
        return { success = true, operation = op, count = #out, entries = out }
    end

    local limit = math.clamp(tonumber(query.limit) or 40, 1, 200)
    local offset = math.max(0, tonumber(query.offset) or 0)
    local direction = query.direction
    local filter = query.filter and query.filter:lower() or nil
    local remoteFilter = query.remote and query.remote:lower() or nil

    local filtered = {}
    for i = #Spy.entries, 1, -1 do
        local e = Spy.entries[i]
        local keep = true

        if direction and e.dir ~= direction then keep = false end
        if query.hideInternal and e.internal then keep = false end
        if keep and filter then
            local hay = (e.remote .. " " .. e.method):lower()
            if not hay:find(filter, 1, true) then keep = false end
        end
        if keep and remoteFilter then
            if not e.remote:lower():find(remoteFilter, 1, true) then keep = false end
        end

        if keep then filtered[#filtered + 1] = e end
    end

    local slice = {}
    for i = offset + 1, math.min(offset + limit, #filtered) do
        slice[#slice + 1] = spyRow(filtered[i])
    end

    return {
        success = true,
        operation = "list",
        total = #filtered,
        offset = offset,
        limit = limit,
        count = #slice,
        hasMore = (offset + limit) < #filtered,
        entries = slice,
    }
end

--=====================================================================

--  SPY WINDOW  (remote list left, calls + details right)
--=====================================================================

local SPY_ICON = { RemoteEvent = "E", RemoteFunction = "F", UnreliableRemoteEvent = "U" }
local SPY_MAX_LOG_ROWS = 150

SpyUI = {
    built = false,
    dir = "out",
    filter = "",
    version = -1,
    paused = false,
    aiBusy = false,
    selLog = nil,
    selCall = nil,
    visibleLogs = {},
    visibleCalls = {},
    logRows = {},
    callRows = {},
}

function SpyUI.setResult(text, isError)
    if not SpyUI.result then return end
    SpyUI.result.Text = tostring(text)
    SpyUI.result.TextColor3 = isError and COLOR_ERR or COLOR_OK
end

function SpyUI.logRowText(log)
    local flags = ""
    if Spy.ignore[log.remote] then flags = flags .. "[I]" end
    if Spy.blockedObj[log.obj] then flags = flags .. "[B]" end

    return string.format(
        "%s %s%-22s x%d",
        SPY_ICON[log.className] or "?",
        flags ~= "" and (flags .. " ") or "",
        shortName(log.remote),
        log.total
    )
end

function SpyUI.callRowText(e)
    return trim(string.format(
        "#%d %s%s(%s)",
        e.order or 0,
        e.exec and "[exec] " or "",
        e.method,
        table.concat(e.args or {}, ", ")
    ), 120)
end

function SpyUI.updateInfo()
    if not SpyUI.info then return end

    local log, e = SpyUI.selLog, SpyUI.selCall

    if not log then
        SpyUI.info.Text = "Select a remote on the left, then a call."
        SpyUI.blockButton.Text = "Block"
        SpyUI.ignoreButton.Text = "Ignore"
        return
    end

    local blocked = Spy.blockedObj[log.obj]
    local ignored = Spy.ignore[log.remote]

    local lines = {
        (log.dir == "out" and "-> " or "<- ") .. log.remote .. "   [" .. log.className .. "]"
            .. (blocked and "   BLOCKED" or "")
            .. (ignored and "   IGNORED" or "")
            .. (log.internal and "   (internal)" or ""),
        "total calls: " .. log.total .. "   kept: " .. #log.calls,
    }

    if e then
        lines[#lines + 1] = tostring(e.method) .. "  (" .. table.concat(e.argTypes or {}, ", ")
            .. ")   call #" .. tostring(e.order) .. "   " .. string.format("%.1fs ago", os.clock() - (e.t or 0))
            .. (e.exec and "   [executor]" or "")
        lines[#lines + 1] = "caller: " .. tostring(e.caller or "?")
        if e.handler then lines[#lines + 1] = "handler: " .. callerName(e.handler) end
        if e.stack and #e.stack > 0 then lines[#lines + 1] = "stack: " .. table.concat(e.stack, " | ") end
        if e.returns and #e.returns > 0 then lines[#lines + 1] = "returns: " .. table.concat(e.returns, ", ") end
    end

    SpyUI.info.Text = table.concat(lines, "\n")
    SpyUI.blockButton.Text = blocked and "Unblock" or "Block"
    SpyUI.ignoreButton.Text = ignored and "Unignore" or "Ignore"
end

function SpyUI.selectCall(entry)
    SpyUI.selCall = entry
    SpyUI.argsBox.Text = entry and Spy.argsCode(entry.raw) or ""
    SpyUI.updateInfo()
    SpyUI.version = -1
    SpyUI.refresh()
end

function SpyUI.selectLog(log)
    SpyUI.selLog = log
    SpyUI.selCall = nil
    SpyUI.argsBox.Text = ""
    SpyUI.version = -1
    SpyUI.refresh()
end

function SpyUI.ensureLogRows(count)
    for i = #SpyUI.logRows + 1, math.min(count, SPY_MAX_LOG_ROWS) do
        local row = mk("TextButton", {
            Size = UDim2.new(1, -6, 0, 18),
            BackgroundColor3 = Color3.fromRGB(24, 25, 30),
            BackgroundTransparency = 0.35,
            BorderSizePixel = 0,
            AutoButtonColor = true,
            Font = Enum.Font.Code,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextColor3 = Color3.fromRGB(200, 208, 220),
            Text = "",
            Visible = false,
            LayoutOrder = i,
        }, SpyUI.logScroll)

        local index = i
        row.MouseButton1Click:Connect(function()
            local log = SpyUI.visibleLogs[index]
            if log then SpyUI.selectLog(log) end
        end)

        SpyUI.logRows[i] = row
    end
end

function SpyUI.ensureCallRows(count)
    for i = #SpyUI.callRows + 1, count do
        local row = mk("TextButton", {
            Size = UDim2.new(1, -6, 0, 18),
            BackgroundColor3 = Color3.fromRGB(24, 25, 30),
            BackgroundTransparency = 0.35,
            BorderSizePixel = 0,
            AutoButtonColor = true,
            Font = Enum.Font.Code,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextColor3 = Color3.fromRGB(190, 200, 212),
            Text = "",
            Visible = false,
            LayoutOrder = i,
        }, SpyUI.callScroll)

        local index = i
        row.MouseButton1Click:Connect(function()
            local entry = SpyUI.visibleCalls[index]
            if entry then SpyUI.selectCall(entry) end
        end)

        SpyUI.callRows[i] = row
    end
end

function SpyUI.refresh()
    if not SpyUI.built or not SpyUI.win.main.Visible then return end

    Spy.flush()

    local version = Spy.totalCalls * 7 + #Spy.logOrder
    if SpyUI.selLog then version = version + SpyUI.selLog.total end
    if version == SpyUI.version then return end
    SpyUI.version = version

    local list = {}
    local needle = SpyUI.filter
    local hide = UI.settings.spyHideInternal

    for i = #Spy.logOrder, 1, -1 do
        local log = Spy.logOrder[i]

        if log.dir == SpyUI.dir and not (hide and log.internal) then
            if needle == "" or log.remote:lower():find(needle, 1, true) then
                list[#list + 1] = log
                if #list >= SPY_MAX_LOG_ROWS then break end
            end
        end
    end

    SpyUI.visibleLogs = list
    SpyUI.ensureLogRows(#list)

    for i = 1, #SpyUI.logRows do
        local row = SpyUI.logRows[i]
        local log = list[i]

        if log then
            row.Visible = true
            row.Text = SpyUI.logRowText(log)

            if Spy.blockedObj[log.obj] then
                row.TextColor3 = Color3.fromRGB(255, 150, 150)
            elseif Spy.ignore[log.remote] then
                row.TextColor3 = COLOR_DIM
            elseif log.dir == "out" then
                row.TextColor3 = Color3.fromRGB(150, 200, 255)
            else
                row.TextColor3 = Color3.fromRGB(160, 230, 170)
            end

            if log == SpyUI.selLog then
                row.BackgroundColor3 = Color3.fromRGB(52, 60, 84)
                row.BackgroundTransparency = 0
            else
                row.BackgroundColor3 = Color3.fromRGB(24, 25, 30)
                row.BackgroundTransparency = 0.35
            end
        else
            row.Visible = false
        end
    end

    local calls = {}
    local selLog = SpyUI.selLog

    if selLog then
        for i = #selLog.calls, 1, -1 do
            calls[#calls + 1] = selLog.calls[i]
        end
    end

    SpyUI.visibleCalls = calls
    SpyUI.ensureCallRows(#calls)

    for i = 1, #SpyUI.callRows do
        local row = SpyUI.callRows[i]
        local e = calls[i]

        if e then
            row.Visible = true
            row.Text = SpyUI.callRowText(e)

            if e == SpyUI.selCall then
                row.BackgroundColor3 = Color3.fromRGB(52, 60, 84)
                row.BackgroundTransparency = 0
            else
                row.BackgroundColor3 = Color3.fromRGB(24, 25, 30)
                row.BackgroundTransparency = 0.35
            end
        else
            row.Visible = false
        end
    end

    if selLog and not SpyUI.selCall and calls[1] then
        SpyUI.selCall = calls[1]
        SpyUI.argsBox.Text = Spy.argsCode(calls[1].raw)
        SpyUI.callRows[1].BackgroundColor3 = Color3.fromRGB(52, 60, 84)
        SpyUI.callRows[1].BackgroundTransparency = 0
    end

    SpyUI.updateInfo()
end

function SpyUI.paintTabs()
    local active = Color3.fromRGB(58, 62, 78)
    local idle = Color3.fromRGB(48, 50, 62)
    SpyUI.outTab.BackgroundColor3 = SpyUI.dir == "out" and active or idle
    SpyUI.inTab.BackgroundColor3 = SpyUI.dir == "in" and active or idle
end

function SpyUI.fire()
    local log, e = SpyUI.selLog, SpyUI.selCall
    if not log or not e then
        SpyUI.setResult("select a call first", true)
        return
    end

    local args, err = Spy.compileArgs(SpyUI.argsBox.Text)
    if not args then
        SpyUI.setResult("arguments: " .. trim(err, 120), true)
        return
    end

    local times = math.clamp(math.floor(tonumber(SpyUI.countBox.Text) or 1), 1, 200)

    task.spawn(function()
        local last

        for i = 1, times do
            local ok, res = Spy.fire(log.obj, e.method, args)
            if not ok then
                SpyUI.setResult("error: " .. trim(tostring(res), 120), true)
                return
            end
            last = res
            if times > 1 then task.wait() end
        end

        local msg = "OK  x" .. times

        if type(last) == "table" and last.n and last.n > 0 then
            local parts = {}
            for i = 1, math.min(last.n, 6) do
                parts[i] = preview(last[i], 0, {})
            end
            msg = msg .. "   returns: " .. table.concat(parts, ", ")
        end

        SpyUI.setResult(msg, false)
    end)
end

function SpyUI.copyCode()
    local log, e = SpyUI.selLog, SpyUI.selCall
    if not log or not e then
        SpyUI.setResult("select a call first", true)
        return
    end

    local code = Spy.scriptFor(e, SpyUI.argsBox.Text)

    if copyText(code) then
        SpyUI.setResult("code copied", false)
    else
        ScriptUI.showText("Spy code: " .. shortName(log.remote), code)
        SpyUI.setResult("no setclipboard - code shown in the script window", false)
    end
end

function SpyUI.copyPath()
    local log = SpyUI.selLog
    if not log then
        SpyUI.setResult("select a remote first", true)
        return
    end

    if copyText(log.remote) then
        SpyUI.setResult("path copied", false)
    else
        SpyUI.setResult(log.remote, false)
    end
end

function SpyUI.openCaller()
    local e = SpyUI.selCall
    if not e then
        SpyUI.setResult("select a call first", true)
        return
    end

    if e.callerObj then
        ScriptUI.open(e.callerObj)
    elseif typeof(e.handler) == "Instance" then
        ScriptUI.open(e.handler)
    else
        SpyUI.setResult("no calling script known: " .. tostring(e.caller), true)
    end
end

function SpyUI.revealRemote()
    local log = SpyUI.selLog
    if not log then
        SpyUI.setResult("select a remote first", true)
        return
    end

    ExplorerUI.reveal(log.obj)
end

function SpyUI.toggleBlock()
    local log = SpyUI.selLog
    if not log then
        SpyUI.setResult("select a remote first", true)
        return
    end

    if log.dir ~= "out" then
        SpyUI.setResult("blocking only works for outgoing calls", true)
        return
    end

    local state = not Spy.blockedObj[log.obj]
    Spy.setBlocked(log.obj, state)
    SpyUI.setResult(state and "remote blocked" or "block removed", false)
    SpyUI.version = -1
    SpyUI.refresh()
end

function SpyUI.toggleIgnore()
    local log = SpyUI.selLog
    if not log then
        SpyUI.setResult("select a remote first", true)
        return
    end

    if Spy.ignore[log.remote] then
        Spy.ignore[log.remote] = nil
    else
        Spy.ignore[log.remote] = true
    end

    SpyUI.setResult(Spy.ignore[log.remote] and "remote ignored" or "remote tracked again", false)
    SpyUI.version = -1
    SpyUI.refresh()
end

function SpyUI.clearLog()
    local log = SpyUI.selLog
    if not log then return end

    log.calls = {}
    log.total = 0
    SpyUI.selCall = nil
    SpyUI.argsBox.Text = ""
    SpyUI.version = -1
    SpyUI.refresh()
end

local function bufferHex(buf, maxBytes)
    maxBytes = maxBytes or 4096

    local okLen, len = pcall(buffer.len, buf)
    if not okLen then return nil end

    local n = math.min(len, maxBytes)
    local parts = {}

    for i = 0, n - 1 do
        local okB, b = pcall(buffer.readu8, buf, i)
        parts[#parts + 1] = okB and string.format("%02X", b) or "??"
    end

    return table.concat(parts), len
end

local function firstBufferArg(raw)
    local n = raw and (raw.n or #raw) or 0

    for i = 1, n do
        if typeName(raw[i]) == "buffer" then return raw[i], i end

        if type(raw[i]) == "table" then
            for _, v in pairs(raw[i]) do
                if typeName(v) == "buffer" then return v, i end
            end
        end
    end

    return nil
end

function SpyUI.buildPrompt(e, log)
    local parts = {
        "A Roblox remote call was captured by a remote spy.",
        "Remote: " .. log.remote .. " (" .. log.className .. ")",
        "Direction: " .. (log.dir == "out" and "client -> server" or "server -> client")
            .. ", method: " .. tostring(e.method),
        "Arguments (Luau): " .. trim(Spy.argsCode(e.raw), 2500),
    }

    if e.returns and #e.returns > 0 then
        parts[#parts + 1] = "Return values: " .. trim(table.concat(e.returns, ", "), 800)
    end

    parts[#parts + 1] = "Calling script: " .. tostring(e.caller)

    if e.handler then parts[#parts + 1] = "Handler: " .. callerName(e.handler) end
    if e.stack and #e.stack > 0 then parts[#parts + 1] = "Stack: " .. table.concat(e.stack, " | ") end

    local function addScript(label, inst)
        if typeof(inst) ~= "Instance" then return end

        local ok, src = pcall(Decompiler.getSource, inst)
        if ok and src then
            parts[#parts + 1] = label .. " source (decompiled):\n" .. trim(src, 9000)
        else
            parts[#parts + 1] = label .. " source could not be decompiled."
        end
    end

    addScript("Calling script", e.callerObj)
    if typeof(e.handler) == "Instance" and e.handler ~= e.callerObj then
        addScript("Handler script", e.handler)
    end

    parts[#parts + 1] = "\nQuestion: What does this remote call do? Explain the arguments, what the calling function in the script does, and what the receiving side most likely does with it."

    return table.concat(parts, "\n")
end

function SpyUI.askAI()
    local log, e = SpyUI.selLog, SpyUI.selCall
    if not log or not e then
        SpyUI.setResult("select a call first", true)
        return
    end

    if SpyUI.aiBusy then
        SpyUI.setResult("AI request already running", true)
        return
    end

    SpyUI.aiBusy = true
    SpyUI.setResult("asking AI ...", false)

    task.spawn(function()
        local ok, err = pcall(function()
            local prompt = SpyUI.buildPrompt(e, log)
            local reply, reason = UI.askAI(prompt, UI.analysisSystem, {}, "spy")

            if not reply then
                SpyUI.setResult("AI: " .. tostring(reason), true)
                return
            end

            SpyUI.setResult("AI answer ready", false)
            AIUI.show("AI: " .. shortName(log.remote), wrapText(reply, 100))
        end)

        SpyUI.aiBusy = false
        if not ok then SpyUI.setResult("AI error: " .. trim(tostring(err), 100), true) end
    end)
end

function SpyUI.decodeBuffer()
    local log, e = SpyUI.selLog, SpyUI.selCall
    if not log or not e then
        SpyUI.setResult("select a call first", true)
        return
    end

    local buf = firstBufferArg(e.raw)
    if not buf then
        SpyUI.setResult("no buffer argument in this call", true)
        return
    end

    if SpyUI.aiBusy then
        SpyUI.setResult("AI request already running", true)
        return
    end

    SpyUI.aiBusy = true
    SpyUI.setResult("decoding buffer ...", false)

    task.spawn(function()
        local ok, err = pcall(function()
            local hex, len = bufferHex(buf, 4096)
            if not hex then
                SpyUI.setResult("could not read the buffer", true)
                return
            end

            local parts = {
                "A Roblox remote call transmitted a binary buffer (the Luau `buffer` type).",
                "Remote: " .. log.remote .. " (" .. log.className .. "), method: " .. tostring(e.method),
                "Buffer length: " .. len .. " bytes" .. (len > 4096 and " (showing first 4096)" or ""),
                "Buffer bytes (hex, one byte per 2 chars, in order):\n" .. hex,
            }

            local function addScript(label, inst)
                if typeof(inst) ~= "Instance" then return end
                local okSrc, src = pcall(Decompiler.getSource, inst)
                if okSrc and src then
                    parts[#parts + 1] = label .. " source (decompiled):\n" .. trim(src, 9000)
                end
            end

            addScript("Calling script", e.callerObj)
            if typeof(e.handler) == "Instance" and e.handler ~= e.callerObj then
                addScript("Handler script", e.handler)
            end

            parts[#parts + 1] = "\nQuestion: Reverse engineer this buffer's layout (field types, sizes, "
                .. "byte offsets, endianness) using the decompiled script(s) above as a guide to how the "
                .. "buffer is written/read (look for buffer.writeXX/readXX, string.pack/unpack, or manual "
                .. "byte math). Then decode what the actual values in this specific buffer most likely mean."

            local reply, reason = UI.askAI(table.concat(parts, "\n"), UI.analysisSystem, {}, "spy")

            if not reply then
                SpyUI.setResult("AI: " .. tostring(reason), true)
                return
            end

            SpyUI.setResult("buffer decoded", false)
            AIUI.show("Buffer: " .. shortName(log.remote), wrapText(reply, 100))
        end)

        SpyUI.aiBusy = false
        if not ok then SpyUI.setResult("AI error: " .. trim(tostring(err), 100), true) end
    end)
end

function SpyUI.build()
    if SpyUI.built then return end

    local win = makeWindow("HinokiSpy", "HINOKI  •  Remote Spy", 760, 520, 620, 70, 580, 420)
    if not win then return end

    SpyUI.win = win
    local main = win.main

    local bar = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 28),
        Position = UDim2.fromOffset(0, 26),
        BackgroundColor3 = Color3.fromRGB(28, 30, 36),
        BorderSizePixel = 0,
    }, main)

    SpyUI.outTab = toolButton(bar, "Outgoing", 6, 68, function()
        SpyUI.dir = "out"
        SpyUI.selLog, SpyUI.selCall = nil, nil
        SpyUI.paintTabs()
        SpyUI.version = -1
        SpyUI.refresh()
    end)

    SpyUI.inTab = toolButton(bar, "Incoming", 78, 68, function()
        SpyUI.dir = "in"
        SpyUI.selLog, SpyUI.selCall = nil, nil
        SpyUI.paintTabs()
        SpyUI.version = -1
        SpyUI.refresh()
    end)

    SpyUI.filterBox = smallBox(bar, "filter remote", 150, 130)
    SpyUI.filterBox:GetPropertyChangedSignal("Text"):Connect(function()
        SpyUI.filter = SpyUI.filterBox.Text:lower()
        SpyUI.version = -1
    end)

    SpyUI.internButton = toolButton(bar, "Internal: hidden", 286, 100, function()
        UI.settings.spyHideInternal = not UI.settings.spyHideInternal
        UI.settingChanged("spyHideInternal")
    end)

    UI.painters.spyHideInternal = (function(previous)
        return function()
            if previous then previous() end
            SpyUI.internButton.Text = UI.settings.spyHideInternal and "Internal: hidden" or "Internal: shown"
        end
    end)(UI.painters.spyHideInternal)
    UI.painters.spyHideInternal()

    toolButton(bar, "Clear all", 392, 58, function()
        Spy.handle({ operation = "clear" })
        SpyUI.selLog, SpyUI.selCall = nil, nil
        SpyUI.argsBox.Text = ""
        SpyUI.version = -1
        SpyUI.refresh()
    end)

    SpyUI.pauseButton = toolButton(bar, "Pause", 456, 54, function()
        SpyUI.paused = not SpyUI.paused
        SpyUI.pauseButton.Text = SpyUI.paused and "Resume" or "Pause"
        Spy.handle({ operation = SpyUI.paused and "stop" or "start" })
    end)

    toolButton(bar, "Unignore all", 516, 78, function()
        Spy.ignore = {}
        SpyUI.setResult("ignore list cleared", false)
        SpyUI.version = -1
    end)

    -- left pane: remote list
    local leftFrame = mk("Frame", {
        Size = UDim2.new(0.36, -9, 1, -64),
        Position = UDim2.fromOffset(6, 58),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, main)

    SpyUI.logScroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, -8, 1, -8),
        Position = UDim2.fromOffset(4, 4),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, leftFrame)

    mk("UIListLayout", {
        Padding = UDim.new(0, 1),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, SpyUI.logScroll)

    -- right pane
    local right = mk("Frame", {
        Size = UDim2.new(0.64, -9, 1, -64),
        Position = UDim2.new(0.36, 3, 0, 58),
        BackgroundTransparency = 1,
    }, main)

    local callsFrame = mk("Frame", {
        Size = UDim2.new(1, 0, 0.28, 0),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, right)

    SpyUI.callScroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, -8, 1, -8),
        Position = UDim2.fromOffset(4, 4),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, callsFrame)

    mk("UIListLayout", {
        Padding = UDim.new(0, 1),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, SpyUI.callScroll)

    local infoFrame = mk("Frame", {
        Size = UDim2.new(1, 0, 0.28, -4),
        Position = UDim2.new(0, 0, 0.28, 4),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, right)

    SpyUI.info = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -10, 1, -8),
        Position = UDim2.fromOffset(5, 4),
        Font = Enum.Font.Code,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextWrapped = true,
        TextColor3 = Color3.fromRGB(190, 200, 212),
        Text = "",
    }, infoFrame)

    mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 14),
        Position = UDim2.new(0, 4, 0.56, 6),
        Font = Enum.Font.GothamBold,
        TextSize = 10,
        TextColor3 = Color3.fromRGB(120, 130, 145),
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "ARGUMENTS  (Luau expression, e.g.  \"text\", 5, Vector3.new(1,2,3))",
    }, right)

    SpyUI.argsBox = mk("TextBox", {
        Size = UDim2.new(1, 0, 0.44, -126),
        Position = UDim2.new(0, 0, 0.56, 22),
        BackgroundColor3 = Color3.fromRGB(38, 40, 50),
        BorderSizePixel = 0,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(225, 230, 240),
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextWrapped = true,
        MultiLine = true,
        ClearTextOnFocus = false,
        Text = "",
    }, right)

    local row1 = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 26),
        Position = UDim2.new(0, 0, 1, -100),
        BackgroundTransparency = 1,
    }, right)

    toolButton(row1, "Fire", 0, 50, SpyUI.fire)

    SpyUI.countBox = mk("TextBox", {
        Size = UDim2.fromOffset(34, 20),
        Position = UDim2.fromOffset(56, 4),
        BackgroundColor3 = Color3.fromRGB(38, 40, 50),
        BorderSizePixel = 0,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(225, 230, 240),
        Text = "1",
        ClearTextOnFocus = false,
    }, row1)

    toolButton(row1, "Code", 96, 50, SpyUI.copyCode)
    toolButton(row1, "Path", 152, 46, SpyUI.copyPath)
    toolButton(row1, "Reset args", 204, 72, function()
        local e = SpyUI.selCall
        if e then SpyUI.argsBox.Text = Spy.argsCode(e.raw) end
    end)
    toolButton(row1, "AI", 282, 36, SpyUI.askAI)
    toolButton(row1, "Decode buffer", 322, 96, SpyUI.decodeBuffer)

    local row2 = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 26),
        Position = UDim2.new(0, 0, 1, -74),
        BackgroundTransparency = 1,
    }, right)

    toolButton(row2, "Caller", 0, 56, SpyUI.openCaller)
    toolButton(row2, "Explorer", 62, 64, SpyUI.revealRemote)
    SpyUI.blockButton = toolButton(row2, "Block", 132, 66, SpyUI.toggleBlock)
    SpyUI.ignoreButton = toolButton(row2, "Ignore", 204, 70, SpyUI.toggleIgnore)
    toolButton(row2, "Clear log", 280, 70, SpyUI.clearLog)

    SpyUI.result = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -4, 0, 44),
        Position = UDim2.new(0, 4, 1, -46),
        Font = Enum.Font.Code,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextWrapped = true,
        TextColor3 = COLOR_OK,
        Text = "",
    }, right)

    Theme.remap(main)
    SpyUI.built = true
    SpyUI.paintTabs()
    SpyUI.updateInfo()
end

--=====================================================================
