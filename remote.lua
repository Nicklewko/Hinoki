-- remote.lua: Observer, Remote, Analyze, GUI helpers, Control
local Players = game:GetService("Players")
local genv = (getgenv and getgenv()) or _G
local unpack = table.unpack or unpack

--  OBSERVER  (game reaction after firing a remote)
--=====================================================================

Observer = {}

function Observer.snapshotOne(path)
    local obj = resolveInstance(path)
    if not obj then return nil end

    local props = getProperties(obj)
    local out = {}

    for k, v in pairs(props) do
        out[k] = preview(v, 0, {})
    end

    return out
end

function Observer.snapshot(paths)
    local out = {}
    for _, p in ipairs(paths or {}) do
        local snap = Observer.snapshotOne(p)
        if snap then out[p] = snap end
    end
    return out
end

function Observer.begin()
    local rec = { added = {}, removed = {}, conns = {} }

    rec.conns[#rec.conns + 1] = game.DescendantAdded:Connect(function(obj)
        if #rec.added < 40 then
            rec.added[#rec.added + 1] = {
                name = obj.Name,
                className = obj.ClassName,
                fullName = obj:GetFullName(),
            }
        end
    end)

    rec.conns[#rec.conns + 1] = game.DescendantRemoving:Connect(function(obj)
        if #rec.removed < 40 then
            rec.removed[#rec.removed + 1] = {
                name = obj.Name,
                className = obj.ClassName,
            }
        end
    end)

    return rec
end

function Observer.stop(rec)
    for _, conn in ipairs(rec.conns or {}) do
        pcall(function() conn:Disconnect() end)
    end
end

function Observer.finish(rec, mark, waitTime, watchPaths, before)
    task.wait(waitTime)
    Observer.stop(rec)

    local changed = {}

    for path, oldProps in pairs(before or {}) do
        local nowProps = Observer.snapshotOne(path)

        if nowProps then
            for k, v in pairs(nowProps) do
                if oldProps[k] ~= v then
                    changed[#changed + 1] = {
                        path = path,
                        property = k,
                        before = oldProps[k],
                        after = v,
                    }
                end
            end
        else
            changed[#changed + 1] = {
                path = path,
                property = "instance",
                before = "exists",
                after = "gone",
            }
        end
    end

    return {
        duration = waitTime,
        added = rec.added,
        removed = rec.removed,
        changed = changed,
        events = Spy.since(mark, 25),
    }
end

--=====================================================================
--  REMOTE  (list, fire, invoke, observe)
--=====================================================================

Remote = {}

function Remote.resolve(query)
    local candidates = { query.remote, query.fullName }

    for _, path in ipairs(candidates) do
        if type(path) == "string" and path ~= "" then
            local obj = resolveInstance(path)
            if obj then return obj end
        end
    end

    if query.path and #query.path > 0 then
        local obj = resolveInstance(table.concat(query.path, "."))
        if obj then return obj end
    end

    if query.name then
        for _, obj in ipairs(game:GetDescendants()) do
            if obj.Name == query.name
                and (obj:IsA("RemoteEvent")
                    or obj:IsA("RemoteFunction")
                    or obj:IsA("UnreliableRemoteEvent")) then
                return obj
            end
        end
    end

    return nil
end

function Remote.handle(query)
    query = query or {}
    local op = query.operation or "list"

    if op == "list" then
        return Spy.handle({ operation = "remotes" })
    end

    local target = Remote.resolve(query)
    if not target then
        return {
            success = false,
            operation = op,
            error = "Remote not found: "
                .. tostring(query.remote or query.fullName or query.name),
        }
    end

    if op == "info" then
        local info = Spy.remoteIndex[target]
        local last = {}

        for i = #Spy.entries, 1, -1 do
            if Spy.entries[i].remote == target:GetFullName() then
                last[#last + 1] = spyRow(Spy.entries[i])
                if #last >= 10 then break end
            end
        end

        return {
            success = true,
            operation = op,
            remote = target:GetFullName(),
            className = target.ClassName,
            hooked = Spy.seen[target] == true,
            calls = info and info.calls or 0,
            lastEntries = last,
        }
    end

    if op == "fire" or op == "invoke" then
        local args = {}
        for i, v in ipairs(query.args or {}) do
            args[i] = fromJSON(v)
        end

        local watch = query.watch or {}
        local before = Observer.snapshot(watch)

        local rec = Observer.begin()
        local mark = os.clock()

        local ok, result

        if op == "invoke" then
            ok, result = pcall(function()
                return pack(target:InvokeServer(unpack(args, 1, #args)))
            end)
        else
            ok, result = pcall(function()
                target:FireServer(unpack(args, 1, #args))
                return pack(true)
            end)
        end

        local returns, returnTypes = {}, {}
        if ok and op == "invoke" then
            for i = 1, result.n do
                returns[i] = sanitize(result[i])
                returnTypes[i] = typeName(result[i])
            end
        end

        local observation
        if query.observe ~= false then
            observation = Observer.finish(
                rec,
                mark,
                tonumber(query.wait) or 0.5,
                watch,
                before
            )
        else
            Observer.stop(rec)
        end

        return {
            success = ok,
            operation = op,
            remote = target:GetFullName(),
            className = target.ClassName,
            sentArgs = query.args or {},
            returns = returns,
            returnTypes = returnTypes,
            error = (not ok) and tostring(result) or nil,
            observation = observation,
        }
    end

    return {
        success = false,
        operation = op,
        error = "Unknown operation: " .. tostring(op),
    }
end

--=====================================================================
--  ANALYZE  (game analysis for the AI)
--=====================================================================



Analyze = {}

local function countWorld()
    local remotes, scripts, parts, models = 0, 0, 0, 0

    pcall(function()
        for _, o in ipairs(game:GetDescendants()) do
            if o:IsA("RemoteEvent") or o:IsA("RemoteFunction")
                or o:IsA("UnreliableRemoteEvent") then
                remotes = remotes + 1
            elseif o:IsA("LuaSourceContainer") then
                scripts = scripts + 1
            elseif o:IsA("BasePart") then
                parts = parts + 1
            elseif o:IsA("Model") then
                models = models + 1
            end
        end
    end)

    return remotes, scripts, parts, models
end

local function playerInfo()
    local lp = Players.LocalPlayer
    if not lp then return nil end

    local char = lp.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local hrp = char and char:FindFirstChild("HumanoidRootPart")

    local stats = {}
    local leader = lp:FindFirstChild("leaderstats")
    if leader then
        for _, s in ipairs(leader:GetChildren()) do
            local ok, v = pcall(function() return s.Value end)
            if ok then stats[s.Name] = v end
        end
    end

    local tools = {}
    local backpack = lp:FindFirstChild("Backpack")
    if backpack then
        for _, t in ipairs(backpack:GetChildren()) do
            if t:IsA("Tool") then tools[#tools + 1] = t.Name end
        end
    end

    return {
        name = lp.Name,
        displayName = lp.DisplayName,
        userId = lp.UserId,
        team = lp.Team and lp.Team.Name or nil,
        character = char and char.Name or nil,
        health = hum and hum.Health or nil,
        maxHealth = hum and hum.MaxHealth or nil,
        walkSpeed = hum and hum.WalkSpeed or nil,
        position = hrp and { hrp.Position.X, hrp.Position.Y, hrp.Position.Z } or nil,
        leaderstats = stats,
        tools = tools,
    }
end

function Analyze.handle(query)
    query = query or {}
    local op = query.operation or "overview"

    if op == "overview" then
        local remotes, scripts, parts, models = countWorld()

        local serviceCounts = {}
        for name, svc in pairs(SERVICES) do
            local ok, n = pcall(function() return #svc:GetChildren() end)
            serviceCounts[name] = ok and n or nil
        end

        return {
            success = true,
            operation = op,
            game = {
                placeId = game.PlaceId,
                jobId = game.JobId,
                playerCount = #Players:GetPlayers(),
            },
            counts = {
                remotes = remotes,
                scripts = scripts,
                parts = parts,
                models = models,
            },
            player = playerInfo(),
            services = serviceCounts,
        }
    end

    if op == "player" then
        local info = playerInfo()
        if not info then
            return { success = false, operation = op, error = "no LocalPlayer" }
        end
        info.success = true
        info.operation = op
        return info
    end

    if op == "world" then
        local ws = SERVICES.Workspace
        local top = {}

        for i, o in ipairs(ws:GetChildren()) do
            if i > 80 then break end
            top[#top + 1] = {
                name = o.Name,
                className = o.ClassName,
                children = #o:GetChildren(),
            }
        end

        local lighting = {}
        pcall(function()
            lighting.clockTime = SERVICES.Lighting.ClockTime
            lighting.brightness = SERVICES.Lighting.Brightness
            lighting.ambient = preview(SERVICES.Lighting.Ambient, 0, {})
        end)

        return {
            success = true,
            operation = op,
            gravity = ws.Gravity,
            topLevel = top,
            lighting = lighting,
        }
    end

    if op == "tree" then
        local root = SERVICES.Workspace
        if query.path and #query.path > 0 then
            root = resolveInstance(table.concat(query.path, ".")) or root
        end

        local maxDepth = math.clamp(tonumber(query.depth) or 2, 1, 5)
        local rows = {}

        local function walk(obj, depth)
            if depth > maxDepth or #rows >= 200 then return end
            rows[#rows + 1] = {
                depth = depth,
                name = obj.Name,
                className = obj.ClassName,
            }
            for _, child in ipairs(obj:GetChildren()) do
                walk(child, depth + 1)
            end
        end

        walk(root, 0)

        return {
            success = true,
            operation = op,
            root = root:GetFullName(),
            count = #rows,
            nodes = rows,
        }
    end

    if op == "gui" then
        local lp = Players.LocalPlayer
        local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
        local screens = {}

        if pg then
            for _, g in ipairs(pg:GetChildren()) do
                screens[#screens + 1] = {
                    name = g.Name,
                    className = g.ClassName,
                    enabled = g.Enabled,
                    children = #g:GetChildren(),
                }
            end
        end

        local elements = listGuiElements(math.clamp(tonumber(query.limit) or 40, 1, 120))

        return {
            success = true,
            operation = op,
            screens = screens,
            count = #elements,
            elements = elements,
        }
    end

    if op == "nearby" then
        local lp = Players.LocalPlayer
        local char = lp and lp.Character
        local hrp = char and char:FindFirstChild("HumanoidRootPart")
        if not hrp then
            return { success = false, operation = op, error = "no HumanoidRootPart" }
        end

        local radius = math.clamp(tonumber(query.radius) or 60, 5, 500)
        local limit = math.clamp(tonumber(query.limit) or 25, 1, 100)
        local origin = hrp.Position
        local rows = {}

        pcall(function()
            for _, o in ipairs(SERVICES.Workspace:GetDescendants()) do
                if o:IsA("BasePart") then
                    local d = (o.Position - origin).Magnitude
                    if d <= radius then
                        rows[#rows + 1] = {
                            name = o.Name,
                            className = o.ClassName,
                            fullName = o:GetFullName(),
                            distance = math.floor(d * 10) / 10,
                        }
                    end
                end
            end
        end)

        table.sort(rows, function(a, b) return a.distance < b.distance end)

        local slice = {}
        for i = 1, math.min(limit, #rows) do
            slice[i] = rows[i]
        end

        return {
            success = true,
            operation = op,
            radius = radius,
            total = #rows,
            count = #slice,
            objects = slice,
        }
    end

    if op == "interactables" then
        local rows = {}

        pcall(function()
            for _, o in ipairs(game:GetDescendants()) do
                if #rows >= 120 then break end

                if o:IsA("ProximityPrompt") then
                    rows[#rows + 1] = {
                        kind = "ProximityPrompt",
                        name = o.Name,
                        fullName = o:GetFullName(),
                        actionText = o.ActionText,
                        objectText = o.ObjectText,
                        parent = o.Parent and o.Parent:GetFullName() or nil,
                    }
                elseif o:IsA("ClickDetector") then
                    rows[#rows + 1] = {
                        kind = "ClickDetector",
                        name = o.Name,
                        fullName = o:GetFullName(),
                        parent = o.Parent and o.Parent:GetFullName() or nil,
                    }
                elseif o:IsA("Tool") then
                    rows[#rows + 1] = {
                        kind = "Tool",
                        name = o.Name,
                        fullName = o:GetFullName(),
                    }
                end
            end
        end)

        return { success = true, operation = op, count = #rows, objects = rows }
    end

    if op == "remotes" then
        local result = Spy.handle({ operation = "remotes" })
        result.operation = op
        return result
    end

    if op == "scripts" then
        local limit = math.clamp(tonumber(query.limit) or 60, 1, 200)
        local rows = {}

        for _, s in ipairs(Decompiler.collectScripts()) do
            rows[#rows + 1] = scriptRow(s)
            if #rows >= limit then break end
        end

        return { success = true, operation = op, count = #rows, scripts = rows }
    end

    return {
        success = false,
        operation = op,
        error = "Unknown operation: " .. tostring(op),
    }
end

--=====================================================================
--  GUI HELPERS  (the AI can operate the interface)
--=====================================================================

local function guiRoot()
    local lp = Players.LocalPlayer
    if not lp then return nil end
    return lp:FindFirstChildOfClass("PlayerGui")
end

local function guiVisible(obj, root)
    local current = obj
    while current and current ~= root do
        if current:IsA("GuiObject") and current.Visible == false then
            return false
        end
        current = current.Parent
    end
    return true
end

listGuiElements = function(limit)
    local root = guiRoot()
    local rows = {}
    if not root then return rows end

    limit = math.clamp(tonumber(limit) or 80, 1, 200)

    pcall(function()
        for _, obj in ipairs(root:GetDescendants()) do
            if #rows >= limit then break end

            if obj:IsA("GuiButton") or obj:IsA("TextBox") then
                local text
                if obj:IsA("TextLabel") or obj:IsA("TextBox") or obj:IsA("TextButton") then
                    text = obj.Text
                end

                local own = false
                local parent = obj.Parent
                while parent do
                    if parent.Name:sub(1, 6) == "Hinoki" then own = true break end
                    parent = parent.Parent
                end

                rows[#rows + 1] = {
                    kind = obj.ClassName,
                    name = obj.Name,
                    text = text,
                    fullName = obj:GetFullName(),
                    visible = guiVisible(obj, root),
                    own = own,
                }
            end
        end
    end)

    return rows
end

function findGuiElement(q)
    local root = guiRoot()
    if not root then return nil end

    local path = q.path or q.fullName
    if path then
        local obj = resolveInstance(path)
        if obj then return obj end
    end

    local name = q.name
    local text = q.text and q.text:lower()

    local best
    for _, obj in ipairs(root:GetDescendants()) do
        if obj:IsA("GuiButton") or obj:IsA("TextBox") then
            local matchName = name and obj.Name == name
            local matchText = false

            if text and (obj:IsA("TextButton") or obj:IsA("TextBox") or obj:IsA("TextLabel")) then
                matchText = obj.Text:lower():find(text, 1, true) ~= nil
            end

            if matchName or matchText then
                if guiVisible(obj, root) then return obj end
                best = best or obj
            end
        end
    end

    return best
end

function fireGuiButton(button)
    local fired = 0

    if type(getconnections) == "function" then
        local ok, conns = pcall(getconnections, button.MouseButton1Click)
        if ok and conns then
            for _, conn in ipairs(conns) do
                local ok2, fn = pcall(function() return conn.Function end)
                if ok2 and type(fn) == "function" then
                    task.spawn(fn)
                    fired = fired + 1
                end
            end
        end
    end

    if fired == 0 then
        local vim = game:GetService("VirtualInputManager")
        local pos = button.AbsolutePosition + button.AbsoluteSize / 2
        vim:SendMouseButtonEvent(pos.X, pos.Y, 0, true, game, 1)
        task.wait(0.05)
        vim:SendMouseButtonEvent(pos.X, pos.Y, 0, false, game, 1)
        fired = 1
    end

    return fired
end

function fireFocusLost(box)
    if type(getconnections) ~= "function" then return 0 end

    local fired = 0
    local ok, conns = pcall(getconnections, box.FocusLost)
    if ok and conns then
        for _, conn in ipairs(conns) do
            local ok2, fn = pcall(function() return conn.Function end)
            if ok2 and type(fn) == "function" then
                task.spawn(fn, true)
                fired = fired + 1
            end
        end
    end
    return fired
end

--=====================================================================
--  CONTROL  (the AI takes over the game for N seconds)
--=====================================================================

Control = { running = false, stopFlag = false, startedAt = 0, output = {} }

function Control.run(code, seconds)
    -- expose ctx as a local variable (chunks only receive ...)
    local chunk, err = loadstring("local ctx = ...\n" .. code)
    if not chunk then
        return { success = false, operation = "control", error = "Load error: " .. tostring(err) }
    end

    Control.stopFlag = false
    Control.output = {}
    Control.startedAt = os.clock()
    Control.running = true

    local ctx = {
        seconds = seconds,
        stop = function() return Control.stopFlag end,
        log = function(...)
            local parts = {}
            for i = 1, select("#", ...) do
                parts[i] = tostring((select(i, ...)))
            end
            Control.output[#Control.output + 1] = table.concat(parts, " ")
        end,
    }

    local thread = coroutine.create(function()
        local ok, e = pcall(chunk, ctx)
        if not ok then
            Control.output[#Control.output + 1] = "ERROR: " .. tostring(e)
        end
    end)

    local previousCtx = rawget(genv, "ctx")
    genv.ctx = ctx

    local okResume, resumeErr = coroutine.resume(thread)
    if not okResume then
        Control.output[#Control.output + 1] = "ERROR: " .. tostring(resumeErr)
    end

    local deadline = os.clock() + seconds
    while coroutine.status(thread) ~= "dead" and os.clock() < deadline do
        task.wait(0.1)
    end

    genv.ctx = previousCtx

    Control.stopFlag = true
    Control.running = false

    local finished = coroutine.status(thread) == "dead"
    if not finished then
        pcall(function() coroutine.close(thread) end)
    end

    return {
        success = true,
        operation = "control",
        seconds = seconds,
        ranFor = math.floor((os.clock() - Control.startedAt) * 10) / 10,
        finished = finished,
        output = Control.output,
    }
end

--=====================================================================
--  CHAT
--=====================================================================

function sendChatMessage(message)
    local ok, err = pcall(function()
        local rs = game:GetService("ReplicatedStorage")
        local events = rs:FindFirstChild("DefaultChatSystemChatEvents")

        if events and events:FindFirstChild("SayMessageRequest") then
            events.SayMessageRequest:FireServer(message, "All")
        else
            local tcs = game:GetService("TextChatService")
            tcs.ChatInputBarConfiguration.TargetTextChannel:SendAsync(message)
        end
    end)

    return ok, err
end

--=====================================================================
