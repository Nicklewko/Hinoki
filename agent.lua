-- agent.lua: Chat commands, action dispatcher, the !ai agent loop, startup
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local genv = (getgenv and getgenv()) or _G

--  CHAT  (polling: commands in, replies out)
--=====================================================================

Chat = {
    owners = {},
    log = {},
    recent = {},
    state = "ready",
}

function Chat.isOwner(name)
    return Chat.owners[name] == true
end

-- central command dispatcher, used both for game-chat commands and for
-- "!" prefixed text typed into the UI chat window. fromUI=true means it was
-- typed into the Chat tab, not sent through the real Roblox chat -- in that
-- case the reply stays local and is never echoed into the game chat.
function Chat.runCommand(message, sender, fromUI)
    local cmd, rest = message:match("^!(%a+)%s*(.*)$")
    if not cmd then return end

    cmd = string.lower(cmd)
    rest = rest or ""

    if cmd == "forget" then
        Memory.delete(sender)
        if not fromUI then Out.push("memory cleared for " .. sender, false) end
        UI.addMessage("sys", "memory cleared for " .. sender, Color3.fromRGB(200, 200, 210))
        return
    end

    if cmd == "mode" then
        if Modes.valid(rest) then
            local mode = Modes.alias(rest)
            Memory.setMode(sender, mode)
            if not fromUI then Out.push(sender .. ": mode set to " .. mode, false) end
            UI.addMessage("sys", sender .. ": mode set to " .. mode, Color3.fromRGB(200, 200, 210))
        else
            local text = "modes: " .. table.concat(Modes.names, ", ")
            if not fromUI then Out.push(text, false) end
            UI.addMessage("sys", text, Color3.fromRGB(200, 200, 210))
        end
        return
    end

    if cmd == "ai" and rest ~= "" then
        if Agent.busy then
            UI.addMessage("sys", "the agent is already running a request", Color3.fromRGB(255, 190, 150))
            return
        end

        UI.addMessage("cmd", "!ai -> " .. rest, Color3.fromRGB(200, 180, 255))
        local statusRow = UI.addMessage("ai", "starting ...", Color3.fromRGB(160, 230, 170))

        task.spawn(function()
            local answer = Agent.run(rest, sender, function(status)
                if Janitor.alive and statusRow and statusRow.Parent then
                    UI.setMessage(statusRow, "[ai] " .. status)
                end
            end)
            if not Janitor.alive then return end

            if statusRow and statusRow.Parent then statusRow:Destroy() end
            UI.renderAnswer(answer.full)

            if not fromUI then Out.push(answer.short, true) end
        end)

    elseif cmd == "chat" and rest ~= "" then
        task.spawn(function()
            local reply, reason = UI.engineerConverse(rest, sender, { history = UI.chatHistory })
            if not Janitor.alive then return end

            if reply then
                UI.renderAnswer(reply)
                if not fromUI then Out.push(reply, false) end
                UI.chatHistory[#UI.chatHistory + 1] = { role = "user", content = rest }
                UI.chatHistory[#UI.chatHistory + 1] = { role = "assistant", content = reply }
                while #UI.chatHistory > 12 do table.remove(UI.chatHistory, 1) end
            else
                UI.addMessage("sys", "chat error: " .. tostring(reason), Color3.fromRGB(255, 150, 150))
            end
        end)

    elseif cmd == "say" and rest ~= "" then
        Out.push(rest, false)

    elseif cmd == "spy" then
        local res = Spy.handle({ operation = "summary", limit = 5 })
        local parts = {}
        for _, g in ipairs(res.groups or {}) do
            parts[#parts + 1] = g.method .. " "
                .. tostring(g.remote):match("([^%.]+)$") .. " x" .. tostring(g.calls)
        end
        sendChatMessage("spy: " .. (table.concat(parts, ", ") ~= "" and table.concat(parts, ", ") or "empty"))

    elseif cmd == "stop" then
        Control.stopFlag = true
        Agent.stopFlag = true
        UI.settings.autoReply = false
        sendChatMessage("ok, stop")

    elseif cmd == "help" then
        sendChatMessage("!ai <text> | !chat <text> | !say <text> | !spy | !stop | !mode <name> | !forget")
    end
end

function Chat.handleMessage(player, message)
    Chat.log[#Chat.log + 1] = { author = player.Name, text = message, t = os.time() }
    while #Chat.log > 80 do table.remove(Chat.log, 1) end

    Chat.recent[#Chat.recent + 1] = { sender = player.Name, text = message:sub(1, 160) }
    while #Chat.recent > 12 do table.remove(Chat.recent, 1) end

    local cmd = message:match("^!(%a+)")
    if not cmd then return end
    cmd = cmd:lower()

    if cmd == "forget" or cmd == "mode" then
        Chat.runCommand(message, player.Name)
        return
    end

    if not Chat.isOwner(player.Name) then return end
    Chat.runCommand(message, player.Name)
end

function Chat.init()
    UI.applySettings()
    UI.log("Chat ready (commands: !ai / !chat / !say / !spy / !stop / !mode / !forget)")
end

--=====================================================================
--  ACTION
--=====================================================================

local function processAction(payload)
    local q = payload.query or {}
    local op = q.operation

    if op == "count_players" then
        local names = {}
        for _, p in ipairs(Players:GetPlayers()) do
            names[#names + 1] = p.Name
        end
        return { success = true, operation = op, count = #names, players = names }
    end

    if op == "test_return" then
        return { success = true, operation = op, value = q.value or "ok" }
    end

    if op == "set_property" then
        local obj = resolveInstance(q.path or q.fullName)
        if not obj then
            return { success = false, operation = op, error = "Object not found" }
        end
        if not q.property then
            return { success = false, operation = op, error = "property missing" }
        end

        local old
        pcall(function() old = obj[q.property] end)

        local ok, err = pcall(function()
            obj[q.property] = fromJSON(q.value)
        end)

        local new
        pcall(function() new = obj[q.property] end)

        return {
            success = ok,
            operation = op,
            fullName = obj:GetFullName(),
            property = q.property,
            before = sanitize(old),
            after = sanitize(new),
            error = (not ok) and tostring(err) or nil,
        }
    end

    if op == "get_property" then
        local obj = resolveInstance(q.path or q.fullName)
        if not obj then
            return { success = false, operation = op, error = "Object not found" }
        end
        local ok, value = pcall(function() return obj[q.property] end)
        return {
            success = ok,
            operation = op,
            fullName = obj:GetFullName(),
            property = q.property,
            value = ok and sanitize(value) or nil,
            error = (not ok) and tostring(value) or nil,
        }
    end

    if op == "teleport" then
        local lp = Players.LocalPlayer
        local char = lp and lp.Character
        local hrp = char and char:FindFirstChild("HumanoidRootPart")
        if not hrp then
            return { success = false, operation = op, error = "no HumanoidRootPart" }
        end

        local pos = fromJSON(q.position or q.value)
        local isVec = typeName(pos) == "Vector3"
            or (type(pos) == "table" and pos.X ~= nil and pos.Y ~= nil and pos.Z ~= nil)

        if not isVec then
            return { success = false, operation = op, error = "send position as Vector3" }
        end

        if typeName(pos) == "Vector3" then
            hrp.CFrame = CFrame.new(pos)
        else
            hrp.CFrame = CFrame.new(pos.X, pos.Y, pos.Z)
        end

        return { success = true, operation = op, position = { pos.X, pos.Y, pos.Z } }
    end

    if op == "set_walkspeed" then
        local lp = Players.LocalPlayer
        local char = lp and lp.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if not hum then
            return { success = false, operation = op, error = "no Humanoid" }
        end

        local old = hum.WalkSpeed
        hum.WalkSpeed = tonumber(q.value) or old
        return { success = true, operation = op, before = old, after = hum.WalkSpeed }
    end

    if op == "walk_to" then
        local lp = Players.LocalPlayer
        local char = lp and lp.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if not hum then
            return { success = false, operation = op, error = "no Humanoid" }
        end

        local pos = fromJSON(q.position or q.value)
        local isVec = typeName(pos) == "Vector3"
            or (type(pos) == "table" and pos.X ~= nil and pos.Y ~= nil and pos.Z ~= nil)
        if not isVec then
            return { success = false, operation = op, error = "send position as Vector3" }
        end

        local target = Vector3.new(pos.X, pos.Y, pos.Z)
        local timeout = math.clamp(tonumber(q.timeout) or 4, 0.5, 15)

        hum:MoveTo(target)

        local t0 = os.clock()
        local reached = false

        while os.clock() - t0 < timeout do
            local hrp = char:FindFirstChild("HumanoidRootPart")
            if hrp and (hrp.Position - target).Magnitude <= 3 then
                reached = true
                break
            end
            task.wait(0.1)
        end

        local hrp = char:FindFirstChild("HumanoidRootPart")
        return {
            success = true,
            operation = op,
            target = { target.X, target.Y, target.Z },
            reached = reached,
            position = hrp and { hrp.Position.X, hrp.Position.Y, hrp.Position.Z } or nil,
        }
    end

    if op == "equip_tool" then
        local lp = Players.LocalPlayer
        local char = lp and lp.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if not hum then
            return { success = false, operation = op, error = "no Humanoid" }
        end

        local wanted = q.name or q.tool
        local tool

        local backpack = lp:FindFirstChild("Backpack")
        if backpack then
            for _, t in ipairs(backpack:GetChildren()) do
                if t:IsA("Tool") and (not wanted or t.Name == wanted) then
                    tool = t
                    break
                end
            end
        end

        if not tool then
            return {
                success = false,
                operation = op,
                error = "Tool not in Backpack: " .. tostring(wanted),
            }
        end

        hum:EquipTool(tool)
        return { success = true, operation = op, tool = tool.Name }
    end

    if op == "trigger_prompt" then
        local obj = resolveInstance(q.path or q.fullName)
        if not obj then
            return { success = false, operation = op, error = "Object not found" }
        end

        local prompt = obj
        if not prompt:IsA("ProximityPrompt") then
            prompt = obj:FindFirstChildWhichIsA("ProximityPrompt", true)
        end
        if not prompt then
            return { success = false, operation = op, error = "no ProximityPrompt" }
        end

        local hold = math.clamp(tonumber(q.hold) or 0.2, 0.05, 3)
        pcall(function() prompt:InputHoldBegin() end)
        task.wait(hold)
        pcall(function() prompt:InputHoldEnd() end)

        return { success = true, operation = op, prompt = prompt:GetFullName() }
    end

    if op == "click" then
        local obj = resolveInstance(q.path or q.fullName)
        if not obj then
            return { success = false, operation = op, error = "Object not found" }
        end

        local detector = obj
        if not detector:IsA("ClickDetector") then
            detector = obj:FindFirstChildWhichIsA("ClickDetector", true)
        end
        if not detector then
            return { success = false, operation = op, error = "no ClickDetector" }
        end

        if type(fireclickdetector) ~= "function" then
            return { success = false, operation = op, error = "fireclickdetector missing (executor)" }
        end

        pcall(fireclickdetector, detector)
        return { success = true, operation = op, detector = detector:GetFullName() }
    end

    if op == "send_chat" then
        local message = tostring(q.message or q.value or "")
        if message == "" then
            return { success = false, operation = op, error = "message missing" }
        end

        local ok, err = sendChatMessage(message)

        return {
            success = ok,
            operation = op,
            message = message,
            error = (not ok) and tostring(err) or nil,
        }
    end

    if op == "jump" then
        local lp = Players.LocalPlayer
        local char = lp and lp.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if not hum then
            return { success = false, operation = op, error = "no Humanoid" }
        end
        hum.Jump = true
        return { success = true, operation = op }
    end

    if op == "gui_list" then
        local rows = listGuiElements(q.limit)
        return { success = true, operation = op, count = #rows, elements = rows }
    end

    if op == "gui_click" then
        local element = findGuiElement(q)
        if not element then
            return { success = false, operation = op, error = "GUI element not found" }
        end
        if not element:IsA("GuiButton") then
            return { success = false, operation = op, error = "not a GuiButton: " .. element.ClassName }
        end

        local clicked = fireGuiButton(element)
        return {
            success = true,
            operation = op,
            element = element:GetFullName(),
            text = element:IsA("TextButton") and element.Text or nil,
            clicked = clicked,
        }
    end

    if op == "gui_set_text" then
        local element = findGuiElement(q)
        if not element then
            return { success = false, operation = op, error = "GUI element not found" }
        end
        if not element:IsA("TextBox") then
            return { success = false, operation = op, error = "not a TextBox: " .. element.ClassName }
        end

        local value = tostring(q.value or q.text or "")
        element.Text = value
        local fired = fireFocusLost(element)

        return {
            success = true,
            operation = op,
            element = element:GetFullName(),
            text = value,
            focusLost = fired,
        }
    end

    if op == "control" then
        local seconds = math.clamp(tonumber(q.seconds) or 8, 1, 120)
        local code = tostring(q.code or "")

        if code == "" then
            return { success = false, operation = op, error = "code missing" }
        end

        if not UI.settings.allowCode then
            return { success = false, operation = op, error = "Code execution is disabled in the client settings" }
        end

        pcall(UI.addCode, "control code executed (" .. seconds .. "s):", code)

        local result = Control.run(code, seconds)
        result.operation = op
        return result
    end

    if op == "control_stop" then
        Control.stopFlag = true
        return { success = true, operation = op, stopped = true }
    end

    if op == "selftest"    then return Spy.selftest()                        end
    if op == "spy_start"   then return Spy.handle({ operation = "start" })   end
    if op == "spy_stop"    then return Spy.handle({ operation = "stop" })    end
    if op == "spy_clear"   then return Spy.handle({ operation = "clear" })   end
    if op == "spy_stats"   then return Spy.handle({ operation = "stats" })   end
    if op == "spy_remotes" then return Spy.handle({ operation = "remotes" }) end
    if op == "spy_export"  then return Spy.handle({ operation = "export", limit = q.limit }) end
    if op == "spy_summary" then
        return Spy.handle({ operation = "summary", limit = q.limit })
    end
    if op == "spy_log" then
        return Spy.handle({
            operation = "list",
            limit = q.limit,
            offset = q.offset,
            direction = q.direction,
            filter = q.filter,
            remote = q.remote,
        })
    end

    if op == "decompile" then
        return Decompiler.handle(q)
    end

    return { success = false, error = "Unsupported operation: " .. tostring(op) }
end

--=====================================================================
--  Task-Dispatch
--=====================================================================

local function processTask(payload)
    local taskType = payload.type

    if taskType == "inspect" then
        return inspectTarget(
            payload.target or "Workspace",
            payload.query or {},
            payload.method or "GetChildren"
        )
    end

    if taskType == "decompile" then
        return Decompiler.handle(payload.query or {})
    end

    if taskType == "remotespy" then
        return Spy.handle(payload.query or {})
    end

    if taskType == "remote" then
        return Remote.handle(payload.query or {})
    end

    if taskType == "analyze" then
        return Analyze.handle(payload.query or {})
    end

    if taskType == "action" then
        return processAction(payload)
    end

    if taskType == "code" then
        local source = payload.code or ""

        if not UI.settings.allowCode then
            return {
                success = false,
                status = "received",
                execution = "blocked",
                message = "Code execution is disabled in the client settings.",
            }
        end

        print("================================")
        print("GENERATED CODE")
        print("================================")
        print(source)
        print("================================")

        local chunk, loadErr = loadstring(source)
        if not chunk then
            return {
                success = false,
                status = "received",
                execution = "not_executed",
                message = "Load error: " .. tostring(loadErr),
            }
        end

        pcall(UI.addCode, "code executed:", source)

        local ok, value = pcall(chunk)
        if not ok then
            return {
                success = false,
                status = "received",
                execution = "executed",
                message = "Runtime error: " .. tostring(value),
            }
        end

        return {
            success = true,
            status = "received",
            execution = "executed",
            message = sanitize(value),
        }
    end

    return { success = false, error = "Unknown task type: " .. tostring(taskType) }
end

--=====================================================================
--  AGENT  (bounded tool-using loop, runs entirely client-side)
--  Reuses processTask/processAction directly -- no HTTP round trip needed,
--  since the "agent" and the "client" are now the same Lua runtime.
--=====================================================================

local AGENT_ALLOWED_OPERATIONS = {
    count_players = true, test_return = true, selftest = true,
    spy_start = true, spy_stop = true, spy_clear = true, spy_stats = true,
    spy_remotes = true, spy_summary = true, spy_log = true, spy_export = true,
    set_property = true, get_property = true, teleport = true, set_walkspeed = true,
    walk_to = true, equip_tool = true, trigger_prompt = true, click = true,
    send_chat = true, jump = true, gui_list = true, gui_click = true, gui_set_text = true,
    control = true, control_stop = true, decompile = true,
}

local AGENT_PLANNER_PROMPT = [=[
You are the planning step of Hinoki, a Roblox client-side reverse-engineering
and automation agent. You are injected directly into the client: you can read
AND change the running game yourself, right now, with the tools below -- you
are not describing what someone else should do.

YOUR JOB is not to answer a trivia question. It is to actually investigate
the running game -- its remotes, its scripts, its data structures -- deeply
enough to deliver a concrete, working PRODUCT at the end (most often a
ready-to-run Luau script that automates, exploits, or interacts with
whatever the goal describes). Treat the goal as "figure out how this part of
the game really works, end to end, and hand me something I can run."

You get: the goal, the steps taken so far, facts accumulated so far, and the
previous result. Decide EXACTLY ONE next step and give a short reason.

Tools:

analyze   operation: overview | player | world | tree | gui | remotes | scripts
                    | nearby | interactables
          {"operation":"nearby","radius":60,"limit":25}
          {"operation":"tree","path":["Workspace","House"],"depth":3}

decompile mode: list | source | bundle | search | info
          {"mode":"source","fullName":"ReplicatedStorage.Shop"}
          {"mode":"search","pattern":"FireServer"}

remotespy operation: summary | log | remotes | stats | clear | export
          {"operation":"summary"}

remote    operation: list | info | fire | invoke
          {"operation":"fire","remote":"ReplicatedStorage.Shop.Buy",
           "args":[{"__type":"string","value":"sword"}],"wait":0.6,
           "watch":["Players.LocalPlayer.leaderstats.Coins"]}
          -> returns + observation {added, removed, changed, events}

inspect   method: GetChildren | GetDescendants | Properties | Search

action    count_players | selftest | set_property | get_property | teleport
          | set_walkspeed | walk_to | equip_tool | trigger_prompt | click
          | send_chat | jump | spy_* | gui_list | gui_click | gui_set_text
          | control | control_stop
          {"operation":"walk_to","position":{"__type":"Vector3","value":[10,5,0]},"timeout":4}
          {"operation":"control","seconds":10,
           "code_request":"click the Buy button every second, log Coins"}

Typed values: {"__type":"Vector3","value":[x,y,z]}  {"__type":"Instance","path":"Workspace.Door"}
              {"__type":"Color3","value":[r,g,b]}   {"__type":"EnumItem","value":"Enum.KeyCode.E"}
              numbers/strings/booleans directly.

How to investigate thoroughly:
- Start broad: analyze overview, then analyze remotes and/or remotespy summary,
  to see the shape of the game's systems before narrowing in.
- For any remote relevant to the goal, decompile the script(s) that call it
  AND, if different, the one that handles it server-side's client-visible
  counterpart -- remotespy's "caller"/"handler" fields tell you which scripts
  to read. Reading the actual Luau is how you learn argument meaning, not
  guessing from the remote's name.
- If a finding's arguments or returns contain buffer bytes (hex, tagged
  __type=buffer), you MUST decompile the script(s) around that remote and use
  their buffer.readXX/writeXX or string.pack/unpack calls to work out the
  buffer's field layout, then decode what that specific instance of the
  buffer means. Never leave a buffer as unexplained raw hex in your findings.
- Then test with remote fire/invoke using a real value and read the
  observation (added/removed/changed/events) to confirm your understanding.
- Cross-reference: the goal is answered by combining several findings (the
  script's logic + the remote's observed behavior + any relevant game data),
  not by any single tool call in isolation.
- Don't repeat a step with identical parameters.
- Only answer "done" once you could actually hand over a working deliverable
  from what you found -- not merely "I looked at something." But the reverse
  matters just as much: once you genuinely have enough to deliver that
  answer, say "done" right away. Do not keep investigating out of caution or
  to "use up" available steps -- a simple goal answered correctly in 2 steps
  is better than the same answer padded out over 6.

Answer ONLY with JSON:
{"thought":"why this step, 1-2 sentences","action":"analyze|decompile|remotespy|remote|inspect|action|code|chat|done",
 "query":{},"operation":"only for action","target":"","method":"","code_request":"","reply":""}
]=]

local AGENT_SYNTH_PROMPT = [=[
Write the final deliverable for the user. Use the language the goal was
written in. You get the goal, every step taken, and every finding
(decompiled code, remote logs, observations, buffer hex). Do not invent
anything -- only use what is in the findings, but DO connect findings
together: a script's source plus a remote's observed behavior plus any
buffer bytes should be read as one coherent picture, not separate facts.

Structure:
## What the game does
Only include this section if the goal actually asks to understand or explain
something, or if it is genuinely needed context for the deliverable below.
If the goal is a narrow, concrete request (e.g. "fire this remote with X",
"give me a script that does Y") and you already have everything needed to
satisfy it, skip this section entirely and go straight to the deliverable --
do not pad the answer with unrequested explanation. When you do include it,
keep it to 3-6 sentences, backed by the scripts you actually read, naming
concrete functions, remote names, and values. If you have relevant project
memory (earlier findings for this same game), build on it instead of
repeating work.

## Relevant remotes
Remote | direction | arguments | observed effect (only if you actually tested
one). If any argument or return value was a buffer, explain its decoded
layout and meaning here, derived from the scripts that read/write it --
never show raw hex without decoding it when a script to decode it from was
available.

## Deliverable
A complete, executor-ready Luau script in a single fenced ```lua code block
that actually does what the goal asked for (automation, a usable exploit,
a tool, whatever fits), using exactly the arguments and remote paths that
worked during investigation. This is the main point of the answer -- make it
runnable, not a sketch: pcall around remote calls, WaitForChild with a
timeout, guard against nil, and a short comment block at the top explaining
what it does and any keybind/config. If the goal was a pure question with
nothing to automate, you may omit this section, but default to including it
whenever there is anything to script.

## Usage
1-3 lines: what to run and what happens.

Rules: never answer with just "done."; if something stayed unclear, say so in
one sentence and still give your best, most complete answer.
]=]

local AGENT_CONTROL_PROMPT = [=[
Write Luau that runs continuously on the Roblox client for a few seconds.
`ctx` is already declared: ctx.stop() -> boolean, ctx.log(...), ctx.seconds.
Loop like: while not ctx.stop() do ... task.wait(0.1) end
Guard nil (character, humanoid, remote, gui element) with `if not x then return end`.
Return raw Luau only, no Markdown fences, no explanation.
]=]

local AGENT_CODE_PROMPT = [=[
Write Luau source that an executor runs immediately on the Roblox client.
Only Roblox APIs plus usual executor globals (game, task, Instance). The
chunk's return value is sent back, so `return <table>` hands data back.
Guard against nil (WaitForChild with timeout, pcall around risky calls).
Return raw Luau source only: no Markdown fences, no explanation, no quotes.
]=]

Agent = { busy = false, stopFlag = false }

--=====================================================================
--  AGENT MEMORY  (separate from the per-player chat Memory module: this is
--  about the GAME/PROJECT, not about what any one player said in chat, so
--  !ai builds on earlier !ai findings regardless of who is asking)
--=====================================================================

local AGENT_MEM_FILE = "hinoki_agent_memory.txt"
local AGENT_MEM_LIMITS = { facts = 40, remotes = 60, scripts = 60 }

AgentMemory = { data = {}, dirty = false }

local function agentMemKey()
    local ok, id = pcall(function() return game.PlaceId end)
    return "place_" .. tostring(ok and id or "unknown")
end

function AgentMemory.load()
    AgentMemory.data = {}

    if type(isfile) == "function" and type(readfile) == "function" then
        local ok, parsed = pcall(function()
            if not isfile(AGENT_MEM_FILE) then return nil end
            return json_decode(readfile(AGENT_MEM_FILE))
        end)
        if ok and type(parsed) == "table" then AgentMemory.data = parsed end
    end
end

function AgentMemory.save(force)
    if not AgentMemory.dirty and not force then return end
    AgentMemory.dirty = false
    if type(writefile) ~= "function" then return end
    pcall(writefile, AGENT_MEM_FILE, json_encode(AgentMemory.data))
end

function AgentMemory.get()
    local key = agentMemKey()
    local entry = AgentMemory.data[key]
    if not entry then
        entry = { facts = {}, remotes = {}, scripts = {}, updated = 0 }
        AgentMemory.data[key] = entry
    end
    return entry
end

function AgentMemory.record(state)
    local entry = AgentMemory.get()

    for _, name in ipairs(state.remotes) do
        if not table.find(entry.remotes, name) then
            table.insert(entry.remotes, name)
        end
    end
    while #entry.remotes > AGENT_MEM_LIMITS.remotes do table.remove(entry.remotes, 1) end

    for _, name in ipairs(state.scripts) do
        if not table.find(entry.scripts, name) then
            table.insert(entry.scripts, name)
        end
    end
    while #entry.scripts > AGENT_MEM_LIMITS.scripts do table.remove(entry.scripts, 1) end

    entry.updated = os.time()
    AgentMemory.dirty = true
end

function AgentMemory.addFact(fact)
    fact = tostring(fact or ""):gsub("%s+", " ")
    if fact == "" then return end
    fact = fact:sub(1, 280)

    local entry = AgentMemory.get()
    for _, f in ipairs(entry.facts) do
        if f == fact then return end
    end

    table.insert(entry.facts, fact)
    while #entry.facts > AGENT_MEM_LIMITS.facts do table.remove(entry.facts, 1) end
    AgentMemory.dirty = true
end

function AgentMemory.clear()
    AgentMemory.data[agentMemKey()] = nil
    AgentMemory.dirty = true
    AgentMemory.save(true)
end

function AgentMemory.context()
    local entry = AgentMemory.get()
    if #entry.facts == 0 and #entry.remotes == 0 then return "" end

    local lines = { "PROJECT MEMORY for this game, from earlier !ai runs (independent of chat memory):" }

    if #entry.facts > 0 then
        local facts = {}
        for i = math.max(1, #entry.facts - 10), #entry.facts do facts[#facts + 1] = entry.facts[i] end
        lines[#lines + 1] = "- Earlier findings/deliverables:\n  * " .. table.concat(facts, "\n  * ")
    end

    if #entry.remotes > 0 then
        lines[#lines + 1] = "- Remotes already seen: " .. trim(table.concat(entry.remotes, ", "), 500)
    end

    return table.concat(lines, "\n")
end

local function agentExtractJSON(text)
    local cleaned = tostring(text or ""):gsub("^%s*```%a*%s*", ""):gsub("%s*```%s*$", "")

    local a = cleaned:find("{")
    local b = cleaned:find("}[^{}]*$")
    if not a or not b or b < a then return nil end

    local ok, value = pcall(json_decode, cleaned:sub(a, b))
    if ok and type(value) == "table" then return value end
    return nil
end

local function agentSummarize(action, result)
    if type(result) ~= "table" then return trim(tostring(result), 160) end
    if result.success == false then return "ERROR: " .. trim(tostring(result.error), 160) end

    local op = result.operation or result.mode or ""
    local hasBuffer = false
    do
        local ok, encoded = pcall(json_encode, result)
        hasBuffer = ok and encoded:find('"__type":"buffer"', 1, true) ~= nil
    end
    local bufNote = hasBuffer and "  [contains a buffer - decompile the related script to decode it]" or ""

    if action == "remote" and result.observation then
        local obs = result.observation
        return string.format("%s -> added=%d changed=%d events=%d%s", tostring(result.remote),
            #(obs.added or {}), #(obs.changed or {}), #(obs.events or {}), bufNote)
    end

    if action == "decompile" and op == "source" then
        return tostring(result.script) .. " (" .. tostring(result.length) .. " chars)"
    end

    return (op ~= "" and op or action) .. " ok" .. bufNote
end

local function agentDigest(state)
    local lines = {
        "GOAL: " .. state.goal,
        "STEP: " .. state.step .. "/" .. UI.settings.agentMaxSteps,
        "",
        "SO FAR:",
    }

    if #state.history == 0 then lines[#lines + 1] = "  (nothing yet)" end
    for i, h in ipairs(state.history) do
        lines[#lines + 1] = string.format("  %d. %s -> %s", i, h.action, h.summary)
    end

    lines[#lines + 1] = ""
    lines[#lines + 1] = "Remotes seen: " .. (table.concat(state.remotes, ", "):sub(1, 400))
    lines[#lines + 1] = "Scripts read: " .. (table.concat(state.scripts, ", "):sub(1, 400))

    if state.memory and state.memory ~= "" then
        lines[#lines + 1] = ""
        lines[#lines + 1] = state.memory
    end

    return table.concat(lines, "\n")
end

local function agentRemember(state, action, ok, result)
    local summary = agentSummarize(action, result)
    state.findings[#state.findings + 1] = { action = action, ok = ok, data = result }
    while #state.findings > 10 do table.remove(state.findings, 1) end

    state.history[#state.history + 1] = { action = action, summary = summary }
    while #state.history > 12 do table.remove(state.history, 1) end

    if not ok or type(result) ~= "table" then return end

    if action == "analyze" and result.operation == "remotes" then
        for _, row in ipairs(result.remotes or {}) do
            if row.fullName and #state.remotes < 16 and not table.find(state.remotes, row.fullName) then
                state.remotes[#state.remotes + 1] = row.fullName
            end
        end
    end

    if action == "remotespy" then
        for _, g in ipairs(result.groups or result.entries or {}) do
            if g.remote and #state.remotes < 16 and not table.find(state.remotes, g.remote) then
                state.remotes[#state.remotes + 1] = g.remote
            end
        end
    end

    if action == "decompile" and result.script and #state.scripts < 10
        and not table.find(state.scripts, result.script) then
        state.scripts[#state.scripts + 1] = result.script
    end
end

local function agentFindingsText(state)
    local parts = {}
    for i, f in ipairs(state.findings) do
        local body = json_encode(f.data)
        if #body > 2500 then body = body:sub(1, 2500) .. " ..." end
        parts[#parts + 1] = "### " .. i .. ". " .. f.action .. " (" .. (f.ok and "ok" or "ERROR") .. ")\n" .. body
    end
    return trim(table.concat(parts, "\n\n"), 12000)
end

local function agentShortReply(text)
    text = tostring(text or "")
    text = text:gsub("```.-```", " ")
    text = text:gsub("#+%s*", "")
    text = text:gsub("[*_`]", "")
    text = text:gsub("%s+", " ")
    text = trim(text, 200)
    return text ~= "" and text or "done."
end

-- goal: what to investigate/build. sender: who asked (used only for logging,
-- NOT for memory -- the agent's memory is per-game project memory, kept
-- deliberately separate from any player's chat memory). onProgress(status),
-- if given, is called after every step with a short live-status string, the
-- closest thing to streaming the HTTP providers here actually allow (they
-- only return a complete response, not incremental tokens).
function Agent.run(goal, sender, onProgress)
    if Agent.busy then return { short = "agent busy", full = "agent busy" } end
    Agent.busy = true
    Agent.stopFlag = false

    local function progress(text)
        if onProgress then pcall(onProgress, text) end
    end

    local state = {
        goal = goal, step = 0, history = {}, findings = {}, remotes = {}, scripts = {},
        memory = AgentMemory.context(),
    }
    local maxSteps = math.clamp(tonumber(UI.settings.agentMaxSteps) or 6, 2, 15)

    progress("investigating ...")

    for step = 1, maxSteps do
        if Agent.stopFlag or not Janitor.alive then break end
        state.step = step

        local decision = agentExtractJSON(select(1, AI.chat("planner",
            { { role = "system", content = AGENT_PLANNER_PROMPT },
              { role = "user", content = agentDigest(state) } }, 0.2)))

        if not decision then
            agentRemember(state, "planner", false, { success = false, error = "planner returned no JSON" })
            break
        end

        progress(string.format("step %d/%d: %s", step, maxSteps,
            trim(tostring(decision.thought or decision.action or "..."), 90)))

        local action = tostring(decision.action or "chat")

        local minSteps = math.clamp(tonumber(UI.settings.agentMinSteps) or 2, 1, maxSteps)

        if action == "done" then
            if step >= minSteps or #state.findings > 0 then break end
            action = "chat"
        end

        if action == "chat" then
            agentRemember(state, "chat", true, { success = true, operation = "chat" })
            if step >= minSteps then break end
        elseif action == "code" then
            if not UI.settings.allowCode then
                agentRemember(state, "code", false, { success = false, error = "code execution disabled in settings" })
            else
                local luau, err = AI.chat("coder",
                    { { role = "system", content = AGENT_CODE_PROMPT },
                      { role = "user", content = tostring(decision.code_request or goal) } }, 0.2)
                if luau then
                    local ok, result = pcall(processTask, { type = "code", code = luau })
                    agentRemember(state, "code", ok and result and result.success, result or { success = false, error = "no result" })
                else
                    agentRemember(state, "code", false, { success = false, error = err })
                end
            end
        else
            local query = type(decision.query) == "table" and decision.query or {}

            if action == "action" then
                local operation = tostring(decision.operation or query.operation or "")
                if not AGENT_ALLOWED_OPERATIONS[operation] then
                    agentRemember(state, "action", false, { success = false, error = "operation not allowed: " .. operation })
                    operation = nil
                else
                    query.operation = operation
                    if operation == "control" and not query.code then
                        local code = AI.chat("coder",
                            { { role = "system", content = AGENT_CONTROL_PROMPT },
                              { role = "user", content = tostring(decision.code_request or decision.thought or goal) } }, 0.2)
                        query.code = code or ""
                    end
                end

                if operation then
                    local ok, result = pcall(processTask, { type = "action", query = query })
                    agentRemember(state, "action", ok and result and result.success, result or { success = false, error = "no result" })
                end
            elseif action == "analyze" or action == "decompile" or action == "remotespy"
                or action == "remote" or action == "inspect" then
                local ok, result = pcall(processTask, {
                    type = action, target = decision.target, method = decision.method, query = query,
                })
                agentRemember(state, action, ok and result and result.success ~= false, result or { success = false, error = "no result" })
            else
                agentRemember(state, "chat", true, { success = true })
            end
        end

        task.wait()
    end

    progress("writing the final answer ...")

    local synthPrompt = AGENT_SYNTH_PROMPT
    if not UI.settings.explainGame then
        synthPrompt = synthPrompt
            .. "\n\nThe user has turned off game explanations for this client: never include a "
            .. "'What the game does' section, no matter what the goal is. Answer with only the "
            .. "relevant remotes (if any) and the deliverable."
    end

    local synth = AI.chat("coder",
        { { role = "system", content = synthPrompt },
          { role = "user", content = "Goal: " .. goal .. "\n\nSteps:\n" .. agentDigest(state)
              .. "\n\nFINDINGS:\n" .. agentFindingsText(state) } }, 0.3)

    Agent.busy = false

    local full = synth or agentDigest(state)

    AgentMemory.record(state)
    AgentMemory.addFact(trim(goal, 160) .. " -> " .. agentShortReply(full))
    AgentMemory.save()

    return { short = agentShortReply(full), full = full }
end

--=====================================================================
--  START / SHUTDOWN
--=====================================================================

local function shutdown()
    Janitor.alive = false
    Spy.enabled = false
    Control.stopFlag = true
    UI.built = false

    for conn in pairs(Janitor.conns) do
        pcall(function() conn:Disconnect() end)
    end
    Janitor.conns = {}

    for _, conn in pairs(Spy.connections) do
        pcall(function() conn:Disconnect() end)
    end
    Spy.connections = {}
    Spy.blockedObj = setmetatable({}, { __mode = "k" })

    for _, gui in ipairs(Janitor.guis) do
        pcall(function() gui:Destroy() end)
    end
    Janitor.guis = {}

    Memory.save(true)
    AI.save()
    AgentMemory.save(true)
end

print("[HINOKI] Roblox Client v4 started.")

UI.loadSettings()
Memory.load()
AI.load()
AgentMemory.load()
UI.applySettings()

local spyOk = Spy.install()
local remoteCount = Spy.scan()
print("[SPY] Hook:", spyOk, "| Remotes found:", remoteCount)

task.spawn(function()
    while Janitor.alive do
        task.wait(10)
        Memory.save()
        AgentMemory.save()
    end
end)

genv.Hinoki = {
    Spy = Spy,
    Decompiler = Decompiler,
    Remote = Remote,
    Analyze = Analyze,
    Observer = Observer,
    Control = Control,
    UI = UI,
    Chat = Chat,
    Out = Out,
    SpyUI = SpyUI,
    ExplorerUI = ExplorerUI,
    ScriptUI = ScriptUI,
    AIUI = AIUI,
    Memory = Memory,
    Modes = Modes,
    Agent = Agent,
    AgentMemory = AgentMemory,
    AI = AI,
    Theme = Theme,
    Shutdown = shutdown,
    Client = true,
}

pcall(UI.build)
pcall(Chat.init)
pcall(SpyUI.build)
pcall(ExplorerUI.build)

-- window timer: the work is skipped while a window is hidden
task.spawn(function()
    while Janitor.alive do
        pcall(SpyUI.refresh)
        pcall(ExplorerUI.tick)

        local now = os.clock()
        local explorerOpen = ExplorerUI.built and ExplorerUI.win.main.Visible

        if explorerOpen and ExplorerUI.selected and (now - ExplorerUI.lastProps) > 1.5 then
            ExplorerUI.lastProps = now
            pcall(ExplorerUI.refreshProperties)
        end

        task.wait(0.4)
    end
end)

track(UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end

    if input.KeyCode == Enum.KeyCode.RightShift then
        toggleWindow(UI.win)
    elseif input.KeyCode == Enum.KeyCode.RightControl then
        if SpyUI.built then
            toggleWindow(SpyUI.win)
            SpyUI.version = -1
        end
    elseif input.KeyCode == Enum.KeyCode.RightAlt then
        if ExplorerUI.built then
            toggleWindow(ExplorerUI.win)
            ExplorerUI.dirty = true
        end
    end
end))

print("[HINOKI] Ready.")
