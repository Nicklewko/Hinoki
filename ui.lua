-- ui.lua: main UI window (status/chat/settings/providers/help/memory tabs)
local Players = game:GetService("Players")

--  UI CORE
--=====================================================================

local UserInputService = game:GetService("UserInputService")



COLOR_OK  = Color3.fromRGB(140, 210, 150)
COLOR_ERR = Color3.fromRGB(255, 150, 150)
COLOR_DIM = Color3.fromRGB(140, 146, 158)

local SETTINGS_FILE = "hinoki_settings.json"

local SETTING_DEFAULTS = {
    autoReply = false,
    delay = 1.5,
    maxLen = 90,
    debounce = 4,
    distance = 30,
    allowCode = true,
    showCode = true,
    spyHideInternal = true,
    spyLogExecutor = true,
    spyAutoIgnore = false,
    spySampleInterval = 0.25,
    spyMaxCalls = 40,
    memoryEnabled = true,
    memoryLearn = true,
    chatContext = true,
    defaultMode = "skibidi",
    apiDump = true,
    theme = "dark",
    agentMaxSteps = 6,
    agentMinSteps = 2,
    httpTimeout = 90,
    chatMaxRows = 60,
    outputMaxRows = 80,
    memoryLearnCooldown = 20,
    memoryLearnMinChars = 15,
    explainGame = true,
    owner = "",
    ignoreList = "",
    personality = "You are a casual Roblox player. Reply short and friendly in the language of the message, without quotation marks.",
}

UI = {
    built = false,
    chatHistory = {},
    chatConns = {},
    painters = {},
    logLabels = {},
    lastReply = 0,
    settings = {},
    analysisSystem = "You are an expert Roblox/Luau reverse engineering assistant. Answer in plain text without markdown, concisely (about 200 words at most).",
}

for key, value in pairs(SETTING_DEFAULTS) do
    UI.settings[key] = value
end
UI.settings.ignore = {}

function mk(class, props, parent)
    local inst = Instance.new(class)
    for k, v in pairs(props or {}) do
        inst[k] = v
    end
    if parent then inst.Parent = parent end
    return inst
end

function copyText(text)
    local fn = setclipboard or toclipboard or (syn and syn.write_clipboard)
    if type(fn) ~= "function" then return false end
    return (pcall(fn, tostring(text)))
end

function shortName(full)
    return tostring(full):match("([^%.]+)$") or tostring(full)
end

function wrapText(text, width)
    width = width or 100
    local out = {}

    for paragraph in (tostring(text) .. "\n"):gmatch("(.-)\r?\n") do
        if #paragraph <= width then
            out[#out + 1] = paragraph
        else
            local line = ""
            for word in paragraph:gmatch("%S+") do
                if #line + #word + 1 > width and line ~= "" then
                    out[#out + 1] = line
                    line = word
                else
                    line = (line == "") and word or (line .. " " .. word)
                end
            end
            if line ~= "" then out[#out + 1] = line end
        end
    end

    return table.concat(out, "\n")
end

--=====================================================================
--  SETTINGS  (persisted via writefile when available)
--=====================================================================

function UI.loadSettings()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then return end

    local ok, data = pcall(function()
        if not isfile(SETTINGS_FILE) then return nil end
        return json_decode(readfile(SETTINGS_FILE))
    end)

    if not ok or type(data) ~= "table" then return end

    for key, default in pairs(SETTING_DEFAULTS) do
        local value = data[key]
        if value ~= nil and type(value) == type(default) then
            UI.settings[key] = value
        end
    end
end

function UI.saveSettings()
    if type(writefile) ~= "function" then return end

    local out = {}
    for key in pairs(SETTING_DEFAULTS) do
        out[key] = UI.settings[key]
    end

    pcall(writefile, SETTINGS_FILE, json_encode(out))
end

function UI.applySettings()
    local s = UI.settings

    Spy.sampleInterval = s.spySampleInterval
    Spy.maxCalls = s.spyMaxCalls
    Spy.logExecutor = s.spyLogExecutor
    Spy.autoIgnoreSpam = s.spyAutoIgnore

    s.ignore = {}
    for name in tostring(s.ignoreList):gmatch("[^,%s]+") do
        s.ignore[name] = true
    end

    if Chat then
        Chat.owners = {}
        for name in tostring(s.owner):gmatch("[^,%s]+") do
            Chat.owners[name] = true
        end

        local lp = Players.LocalPlayer
        if next(Chat.owners) == nil and lp then
            Chat.owners[lp.Name] = true
        end
    end

    if SpyUI then SpyUI.version = -1 end
end

function UI.settingChanged(key)
    UI.applySettings()
    UI.saveSettings()

    if key == "theme" then Theme.applyAll() end

    local painter = key and UI.painters[key]
    if painter then painter() end
end

--=====================================================================
--  WINDOWS  (drag by title bar, resize at the sides)
--=====================================================================

local topOrder = 10000
local Drag = { active = nil }

function isPress(input)
    return input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch
end

track(UserInputService.InputChanged:Connect(function(input)
    local d = Drag.active
    if not d then return end

    if input.UserInputType ~= Enum.UserInputType.MouseMovement
        and input.UserInputType ~= Enum.UserInputType.Touch then
        return
    end

    local dx = input.Position.X - d.startX
    local dy = input.Position.Y - d.startY
    local main = d.main

    if not main.Parent then
        Drag.active = nil
        return
    end

    if d.kind == "move" then
        main.Position = UDim2.fromOffset(d.posX + dx, d.posY + dy)
        return
    end

    local x, y, w, h = d.posX, d.posY, d.sizeX, d.sizeY
    local e = d.edge

    if e.right then w = d.sizeX + dx end
    if e.bottom then h = d.sizeY + dy end
    if e.left then
        w = d.sizeX - dx
        x = d.posX + dx
    end

    if w < d.minW then
        if e.left then x = d.posX + d.sizeX - d.minW end
        w = d.minW
    end
    if h < d.minH then h = d.minH end

    main.Position = UDim2.fromOffset(x, y)
    main.Size = UDim2.fromOffset(w, h)
end))

track(UserInputService.InputEnded:Connect(function(input)
    if isPress(input) then Drag.active = nil end
end))

function makeWindow(name, title, width, height, x, y, minW, minH)
    local lp = Players.LocalPlayer
    if not lp then return nil end

    minW = minW or 380
    minH = minH or 260

    local parent = (gethui and gethui()) or lp:FindFirstChildOfClass("PlayerGui") or lp

    local gui = trackGui(mk("ScreenGui", {
        Name = name,
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        DisplayOrder = 9998,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, parent))

    local main = mk("Frame", {
        Name = "Main",
        Size = UDim2.fromOffset(width, height),
        Position = UDim2.fromOffset(x, y),
        BackgroundColor3 = Color3.fromRGB(22, 23, 28),
        BorderSizePixel = 0,
        Active = true,
        ClipsDescendants = true,
        Visible = false,
    }, gui)

    local function front()
        topOrder = topOrder + 1
        gui.DisplayOrder = topOrder
    end

    main.InputBegan:Connect(function(input)
        if isPress(input) then front() end
    end)

    local titleBar = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 26),
        BackgroundColor3 = Color3.fromRGB(33, 35, 43),
        BorderSizePixel = 0,
    }, main)

    titleBar.InputBegan:Connect(function(input)
        if not isPress(input) then return end
        Drag.active = {
            kind = "move", main = main,
            startX = input.Position.X, startY = input.Position.Y,
            posX = main.Position.X.Offset, posY = main.Position.Y.Offset,
        }
    end)

    mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -60, 1, 0),
        Position = UDim2.fromOffset(10, 0),
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        TextColor3 = Color3.fromRGB(235, 235, 240),
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = title,
    }, titleBar)

    local close = mk("TextButton", {
        Size = UDim2.fromOffset(22, 18),
        Position = UDim2.new(1, -28, 0, 4),
        BackgroundColor3 = Color3.fromRGB(52, 54, 64),
        Font = Enum.Font.GothamBold,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(230, 230, 235),
        Text = "x",
    }, titleBar)

    close.MouseButton1Click:Connect(function()
        main.Visible = false
    end)

    local function handle(edge, pos, size)
        local h = mk("Frame", {
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            Active = true,
            ZIndex = 20,
            Position = pos,
            Size = size,
        }, main)

        h.InputBegan:Connect(function(input)
            if not isPress(input) then return end
            Drag.active = {
                kind = "resize", main = main, edge = edge,
                startX = input.Position.X, startY = input.Position.Y,
                posX = main.Position.X.Offset, posY = main.Position.Y.Offset,
                sizeX = main.Size.X.Offset, sizeY = main.Size.Y.Offset,
                minW = minW, minH = minH,
            }
        end)

        return h
    end

    handle({ right = true }, UDim2.new(1, -5, 0, 26), UDim2.new(0, 5, 1, -36))
    handle({ left = true }, UDim2.new(0, 0, 0, 26), UDim2.new(0, 5, 1, -36))
    handle({ bottom = true }, UDim2.new(0, 10, 1, -5), UDim2.new(1, -20, 0, 5))
    handle({ bottom = true, right = true }, UDim2.new(1, -12, 1, -12), UDim2.fromOffset(12, 12))
    handle({ bottom = true, left = true }, UDim2.new(0, 0, 1, -12), UDim2.fromOffset(12, 12))

    mk("Frame", {
        BackgroundColor3 = Color3.fromRGB(70, 74, 90),
        BorderSizePixel = 0,
        Position = UDim2.new(1, -9, 1, -3),
        Size = UDim2.fromOffset(8, 2),
        ZIndex = 21,
    }, main)

    Theme.track(main)

    return { gui = gui, main = main, titleBar = titleBar, front = front }
end

function toolButton(parent, text, x, width, callback)
    local b = mk("TextButton", {
        Size = UDim2.fromOffset(width or 64, 20),
        Position = UDim2.fromOffset(x, 4),
        BackgroundColor3 = Color3.fromRGB(48, 50, 62),
        BorderSizePixel = 0,
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(225, 225, 235),
        Text = text,
    }, parent)

    b.MouseButton1Click:Connect(callback)
    return b
end

function smallBox(parent, placeholder, x, width)
    return mk("TextBox", {
        Size = UDim2.fromOffset(width or 160, 20),
        Position = UDim2.fromOffset(x, 4),
        BackgroundColor3 = Color3.fromRGB(38, 40, 50),
        BorderSizePixel = 0,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(225, 230, 240),
        PlaceholderText = placeholder,
        PlaceholderColor3 = Color3.fromRGB(120, 126, 138),
        Text = "",
        ClearTextOnFocus = false,
    }, parent)
end

function toggleWindow(win)
    if not win then return end
    win.main.Visible = not win.main.Visible
    if win.main.Visible then win.front() end
end

--=====================================================================
--  SCROLLABLE TEXT  (AI answers, Help page, Memory detail - anything that is
--  a single block of prose that can get longer than the window)
--=====================================================================

local TextService = game:GetService("TextService")

-- a ScrollingFrame with one word-wrapped TextLabel, where the canvas size is
-- computed explicitly from the measured text height. AutomaticCanvasSize
-- alone is unreliable here once the window itself can be resized (the text
-- needs to re-wrap and the canvas needs to grow/shrink with it).
function UI.makeScrollText(parent, textColor)
    local scroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, -8, 1, -8),
        Position = UDim2.fromOffset(4, 4),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 6,
        CanvasSize = UDim2.new(0, 0, 0, 0),
    }, parent)

    local label = mk("TextLabel", {
        BackgroundTransparency = 1,
        Position = UDim2.fromOffset(4, 4),
        Size = UDim2.new(1, -8, 0, 0),
        Font = Enum.Font.Code,
        TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextWrapped = true,
        TextColor3 = textColor or Color3.fromRGB(205, 212, 225),
        Text = "",
    }, scroll)

    local holder = { scroll = scroll, label = label }

    function holder.resize()
        local width = math.max(scroll.AbsoluteSize.X - 10, 60)

        local ok, size = pcall(function()
            return TextService:GetTextSize(label.Text, label.TextSize, label.Font, Vector2.new(width, 1000000))
        end)

        local height = (ok and size and size.Y or 20) + 14
        label.Size = UDim2.new(1, -10, 0, height)
        scroll.CanvasSize = UDim2.new(0, 0, 0, height + 8)

        -- dragging the window smaller can leave the view scrolled past the
        -- new (shorter) canvas, hiding the bottom of the text until the next
        -- manual scroll -- clamp it back into range right away
        local maxY = math.max(0, (height + 8) - scroll.AbsoluteSize.Y)
        if scroll.CanvasPosition.Y > maxY then
            scroll.CanvasPosition = Vector2.new(scroll.CanvasPosition.X, maxY)
        end
    end

    function holder.setText(text)
        label.Text = tostring(text)
        holder.resize()
    end

    -- TextService:GetTextSize is rate-limited; a window-resize drag can fire
    -- AbsoluteSize changes many times per second, and without this throttle
    -- that can start silently failing mid-drag, which briefly computes the
    -- wrong (too small) height -- exactly the "bottom of the text missing
    -- after resizing" symptom. Collapse bursts into at most ~6 recomputes/s,
    -- with one trailing call once the resizing has actually stopped.
    local lastResize, pending = 0, false

    local function throttledResize()
        local now = os.clock()
        if now - lastResize < 0.15 then
            if not pending then
                pending = true
                task.delay(0.15, function()
                    pending = false
                    lastResize = os.clock()
                    holder.resize()
                end)
            end
            return
        end
        lastResize = now
        holder.resize()
    end

    track(scroll:GetPropertyChangedSignal("AbsoluteSize"):Connect(throttledResize))

    return holder
end

--=====================================================================
--  LOG / CHAT ROWS
--=====================================================================

function UI.log(text)
    if not UI.built or not UI.outputList then return end

    local line = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 13),
        Font = Enum.Font.Code,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextColor3 = Color3.fromRGB(175, 185, 195),
        Text = os.date("%H:%M:%S") .. "  " .. tostring(text),
        LayoutOrder = (UI.logSeq or 0) + 1,
    }, UI.outputList)

    UI.logSeq = (UI.logSeq or 0) + 1

    local labels = UI.logLabels
    labels[#labels + 1] = line
    while #labels > (tonumber(UI.settings.outputMaxRows) or 80) do
        local old = table.remove(labels, 1)
        if old then old:Destroy() end
    end
end

function UI.trimChat()
    local rows = {}
    for _, child in ipairs(UI.chatList:GetChildren()) do
        if child:IsA("GuiObject") then rows[#rows + 1] = child end
    end

    table.sort(rows, function(a, b) return a.LayoutOrder < b.LayoutOrder end)

    while #rows > (tonumber(UI.settings.chatMaxRows) or 60) do
        local old = table.remove(rows, 1)
        old:Destroy()
    end
end

function UI.scrollChat()
    task.defer(function()
        local s = UI.chatScroll
        if s and s.Parent then
            s.CanvasPosition = Vector2.new(0, math.max(0, s.AbsoluteCanvasSize.Y - s.AbsoluteSize.Y))
        end
    end)
end

function UI.nextChatOrder()
    UI.chatSeq = (UI.chatSeq or 0) + 1
    return UI.chatSeq
end

-- CHAT FILTER: lets the person hide a category of rows (e.g. other players'
-- messages, or everything the bot said into the game chat) without losing them
UI.chatFilter = { you = true, ai = true, player = true, out = true, cmd = true, sys = true }
UI.chatRowCategory = setmetatable({}, { __mode = "k" })

local function chatCategory(author)
    if author == "you" or author == "ai" or author == "out" or author == "cmd" or author == "sys" then
        return author
    end
    return "player"
end

function UI.applyChatFilter()
    if not UI.chatList then return end
    for _, row in ipairs(UI.chatList:GetChildren()) do
        local category = UI.chatRowCategory[row]
        if category then
            row.Visible = UI.chatFilter[category] ~= false
        end
    end
end

function UI.addMessage(author, text, color, category, richText)
    if not UI.built or not UI.chatList then return end

    category = category or chatCategory(author)

    local row = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        Font = Enum.Font.Gotham,
        TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextWrapped = true,
        RichText = richText == true,
        TextColor3 = color or Color3.fromRGB(220, 225, 235),
        Text = "[" .. author .. "] " .. tostring(text),
        LayoutOrder = UI.nextChatOrder(),
        Visible = UI.chatFilter[category] ~= false,
    }, UI.chatList)

    UI.chatRowCategory[row] = category

    UI.trimChat()
    UI.scrollChat()

    return row
end

local function richEscape(text)
    text = tostring(text or "")
    text = text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
    return text
end

-- turns common markdown into Roblox RichText tags and tidies up bullets and
-- headings, so an AI answer reads like a chat message instead of raw
-- "## Heading" / "**bold**" markdown syntax
function UI.formatProse(text)
    text = richEscape(text)

    text = text:gsub("%*%*(.-)%*%*", "<b>%1</b>")
    text = text:gsub("__(.-)__", "<b>%1</b>")
    text = text:gsub("(%s)%*([^%s*][^*]-)%*", "%1<i>%2</i>")
    text = text:gsub("`([^`]+)`", '<font color="rgb(150,230,170)">%1</font>')

    local out = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        local heading = line:match("^#+%s+(.+)$")
        local bullet = (not heading) and line:match("^%s*[%-%*]%s+(.+)$")

        if heading then
            out[#out + 1] = '<b><font color="rgb(225,230,240)" size="16">' .. heading .. "</font></b>"
        elseif bullet then
            out[#out + 1] = "    •  " .. bullet
        else
            out[#out + 1] = line
        end
    end

    -- collapse 3+ blank lines (common after stripping headings) down to one
    local joined = table.concat(out, "\n")
    joined = joined:gsub("\n\n\n+", "\n\n")
    return joined:gsub("^%s+", ""):gsub("%s+$", "")
end

function UI.addRichMessage(text, color)
    local formatted = UI.formatProse(text)
    if formatted == "" then return end
    return UI.addMessage("ai", formatted, color or Color3.fromRGB(160, 230, 170), "ai", true)
end

function UI.addCode(header, code)
    if not UI.built or not UI.chatList or not UI.settings.showCode then return end

    code = tostring(code)

    local lines = 1
    for _ in code:gmatch("\n") do lines = lines + 1 end

    local shown = code
    if #shown > 15000 then
        shown = shown:sub(1, 15000) .. "\n-- [truncated]"
    end

    local holder = mk("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        LayoutOrder = UI.nextChatOrder(),
        Visible = UI.chatFilter.ai ~= false,
    }, UI.chatList)

    UI.chatRowCategory[holder] = "ai"

    mk("UIListLayout", {
        Padding = UDim.new(0, 2),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, holder)

    local function title(open)
        return "[ai] " .. header .. "  " .. (open and "[-] " or "[+] ") .. lines .. " lines"
    end

    local headRow = mk("Frame", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 16),
        LayoutOrder = 1,
    }, holder)

    local head = mk("TextButton", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -54, 1, 0),
        Font = Enum.Font.Gotham,
        TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextColor3 = Color3.fromRGB(160, 230, 170),
        AutoButtonColor = false,
        Text = title(false),
    }, headRow)

    local copyBtn = mk("TextButton", {
        Size = UDim2.fromOffset(50, 16),
        Position = UDim2.new(1, -50, 0, 0),
        BackgroundColor3 = Color3.fromRGB(48, 50, 62),
        BorderSizePixel = 0,
        Font = Enum.Font.Gotham,
        TextSize = 10,
        TextColor3 = Color3.fromRGB(230, 230, 235),
        Text = "Copy",
    }, headRow)

    copyBtn.MouseButton1Click:Connect(function()
        copyBtn.Text = copyText(code) and "Copied" or "No clip"
        task.delay(1.2, function()
            if copyBtn.Parent then copyBtn.Text = "Copy" end
        end)
    end)

    local body = mk("TextLabel", {
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextWrapped = true,
        TextColor3 = Color3.fromRGB(205, 212, 225),
        Text = shown,
        Visible = false,
        LayoutOrder = 2,
    }, holder)

    head.MouseButton1Click:Connect(function()
        body.Visible = not body.Visible
        head.Text = title(body.Visible)
    end)

    UI.trimChat()
    UI.scrollChat()

    return holder
end

function UI.setMessage(row, text)
    if row and row.Parent then
        row.Text = tostring(text)
    end
end

--=====================================================================
--  OUT  (game chat output: split, spacing, priority, de-duplication)
--=====================================================================

Out = {
    queue = {},
    running = false,
    gap = 1.2,
    maxLen = 180,
    recent = {},
}

local function normalizeKey(text)
    local key = tostring(text):gsub("[%*_`#]", "")
    key = key:gsub("%s+", " ")
    return key:lower()
end

function Out.split(text, maxLen)
    local parts = {}
    text = tostring(text):gsub("\r", " "):gsub("\n", " ")
    text = text:gsub("%s+", " "):gsub("^%s+", "")

    while #text > maxLen do
        local cut = text:sub(1, maxLen)
        local space = cut:match("^.*()%s")
        if space and space > math.floor(maxLen * 0.5) then
            cut = cut:sub(1, space - 1)
        end
        parts[#parts + 1] = cut:gsub("%s+$", "")
        text = text:sub(#cut + 1):gsub("^%s+", "")
    end

    if #text > 0 then
        parts[#parts + 1] = text
    end

    return parts
end

function Out.start()
    if Out.running then return end
    Out.running = true

    task.spawn(function()
        while #Out.queue > 0 and Janitor.alive do
            local message = table.remove(Out.queue, 1)
            if message and message ~= "" then
                sendChatMessage(message)
                UI.addMessage("out", message, Color3.fromRGB(140, 200, 255))
            end
            task.wait(Out.gap)
        end
        Out.running = false
    end)
end

function Out.push(text, priority)
    local now = os.clock()
    local key = normalizeKey(text)

    for k, t in pairs(Out.recent) do
        if now - t > 30 then Out.recent[k] = nil end
    end

    if Out.recent[key] and now - Out.recent[key] < 8 then return end
    Out.recent[key] = now

    local parts = Out.split(text, Out.maxLen)

    if priority then
        for i = #parts, 1, -1 do
            table.insert(Out.queue, 1, parts[i])
        end
    else
        for _, part in ipairs(parts) do
            Out.queue[#Out.queue + 1] = part
        end
    end

    Out.start()
end

--=====================================================================
--  AI / CHAT HANDLING
--=====================================================================

function UI.askAI(text, system, history, component, temperature)
    local messages = {}

    if system and system ~= "" then
        messages[#messages + 1] = { role = "system", content = system }
    end

    for _, turn in ipairs(history or {}) do
        if turn.role == "user" or turn.role == "assistant" then
            messages[#messages + 1] = { role = turn.role, content = turn.content }
        end
    end

    messages[#messages + 1] = { role = "user", content = text }

    local reply, err, meta = AI.chat(component or "main_chat", messages, temperature)
    return reply, err, meta
end

-- chat with mode presets + per-player memory (all handled client side, no bridge)
-- short "what we already know about this player" blurb, shared by the
-- conversational chat modes, the engineer chat persona, and the !ai agent
function UI.memoryBlurb(sender)
    if not UI.settings.memoryEnabled or not sender or sender == "" then return "" end

    local entry = Memory.get(sender)
    if entry.summary == "" and #entry.facts == 0 then return "" end

    local lines = { "KNOWN ABOUT " .. sender .. " (from earlier memory, optional context):" }
    if entry.summary ~= "" then lines[#lines + 1] = "- Summary: " .. entry.summary end

    if #entry.facts > 0 then
        local facts = {}
        for i = math.max(1, #entry.facts - 7), #entry.facts do facts[#facts + 1] = entry.facts[i] end
        lines[#lines + 1] = "- Facts:\n  * " .. table.concat(facts, "\n  * ")
    end

    return table.concat(lines, "\n")
end

function UI.converse(message, player, opts)
    opts = opts or {}

    local mode, text, explicit = Modes.extract(message, Memory.preferredMode(player))
    if explicit then Memory.setMode(player, mode) end

    local system = Memory.buildSystem(player, mode, opts.custom or "", UI.settings.chatContext)

    local reply, reason, meta = UI.askAI(
        text, system, opts.history or {}, opts.component or "main_chat",
        Modes.list[mode].temperature
    )

    if reply then
        Memory.add(player, nil, {
            { role = "user", content = text },
            { role = "assistant", content = reply:sub(1, 400) },
        })
        Memory.learnAsync(player, text, opts.component)
    end

    return reply, reason, meta, mode
end

-- persona for the Chat tab and "!chat": a direct, professional engineer /
-- offensive-security assistant, NOT one of the playful Modes personas.
-- It still has the same tools as "!ai" available, but is told to only reach
-- for them when the message actually needs game data or a change in-game.
UI.ENGINEER_SYSTEM_PROMPT = table.concat({
"You are a professional software engineer and offensive-security assistant",
"embedded in a Roblox client tool. You are precise, direct and technical --",
"not playful, not roleplaying a character, no jokes or slang.",
"",
"You have tools that can read and modify the currently running Roblox game:",
"analyze (read game/player/world state), decompile (read scripts), remotespy",
"(watch remote traffic), remote (fire/invoke remotes), inspect (read the",
"instance tree), action/control (move, click, set properties, run Luau).",
"",
"Only reach for a tool when the user's message genuinely requires reading",
"from, or changing, the running game (e.g. \"what does this remote do\",",
"\"decompile X\", \"show me the loot table\", \"set my walkspeed to 50\"). For",
"general questions, explanations, code help, or casual conversation, just",
"answer directly from your own knowledge -- do not use a tool you do not need.",
"",
"If, and only if, this specific message needs a tool, reply with EXACTLY this",
"JSON and nothing else (no prose, no code fence):",
'{"use_tools": true, "request": "<a precise restatement of what to look up or do>"}',
"",
"Otherwise just answer the message directly, in plain prose, in the language",
"it was written in. Be concise and technically accurate.",
}, "\n")

-- used by the Chat tab's plain text box and by "!chat" (NOT by the public
-- auto-reply to other players, which keeps its Modes-based personality)
function UI.engineerConverse(message, player, opts)
    opts = opts or {}

    local system = UI.ENGINEER_SYSTEM_PROMPT
    local memory = UI.memoryBlurb(player)
    if memory ~= "" then system = system .. "\n\n" .. memory end
    if opts.custom and opts.custom ~= "" then system = system .. "\n\n" .. opts.custom end

    local reply, reason = UI.askAI(message, system, opts.history or {}, "main_chat", 0.25)
    if not reply then return nil, reason end

    local answer = reply
    local trimmed = reply:gsub("^%s+", ""):gsub("%s+$", "")

    if trimmed:sub(1, 1) == "{" then
        local ok, data = pcall(json_decode, trimmed)
        if ok and type(data) == "table" and data.use_tools then
            local result = Agent.run(tostring(data.request or message), player)
            answer = result.full
        end
    end

    Memory.add(player, nil, {
        { role = "user", content = message },
        { role = "assistant", content = answer:sub(1, 400) },
    })
    Memory.learnAsync(player, message, "main_chat")

    return answer, nil
end

-- splits AI prose on ```lang\n...\n``` fences so each code block can be shown
-- as its own copyable block, the way ChatGPT renders a fenced code block
function UI.splitCodeBlocks(text)
    text = tostring(text or "")
    local parts = {}
    local pos = 1

    while true do
        local s, e, lang, code = text:find("```(%a*)\n(.-)\n```", pos)
        if not s then
            if pos <= #text then parts[#parts + 1] = { kind = "text", text = text:sub(pos) } end
            break
        end
        if s > pos then parts[#parts + 1] = { kind = "text", text = text:sub(pos, s - 1) } end
        parts[#parts + 1] = { kind = "code", lang = lang, text = code }
        pos = e + 1
    end

    return parts
end

-- renders an AI answer into the chat tab: plain prose as normal messages,
-- each fenced code block as its own copyable UI.addCode block
function UI.renderAnswer(text)
    for _, part in ipairs(UI.splitCodeBlocks(text)) do
        if part.kind == "code" then
            UI.addCode((part.lang ~= "" and part.lang or "code") .. " script", part.text)
        else
            local trimmed = part.text:gsub("^%s+", ""):gsub("%s+$", "")
            if trimmed ~= "" then
                UI.addRichMessage(trimmed)
            end
        end
    end
end

function UI.sendFromBox()
    if not UI.chatBox then return end

    local text = UI.chatBox.Text
    if text == "" then return end
    UI.chatBox.Text = ""

    UI.addMessage("you", text, Color3.fromRGB(140, 200, 255))

    local lp = Players.LocalPlayer
    local ownerName = lp and lp.Name or "owner"

    if text:sub(1, 1) == "!" then
        Chat.runCommand(text, ownerName, true)
        return
    end

    task.spawn(function()
        local reply, reason = UI.engineerConverse(text, ownerName, { history = UI.chatHistory })
        if not Janitor.alive then return end

        if reply then
            UI.renderAnswer(reply)
            UI.chatHistory[#UI.chatHistory + 1] = { role = "user", content = text }
            UI.chatHistory[#UI.chatHistory + 1] = { role = "assistant", content = reply }
            while #UI.chatHistory > 12 do table.remove(UI.chatHistory, 1) end
        else
            UI.addMessage("sys", "chat error: " .. tostring(reason), Color3.fromRGB(255, 150, 150))
        end
    end)
end

function UI.withinDistance(player, studs)
    local lp = Players.LocalPlayer
    local myRoot = lp and lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
    local theirRoot = player.Character and player.Character:FindFirstChild("HumanoidRootPart")

    if not myRoot or not theirRoot then return false end
    return (myRoot.Position - theirRoot.Position).Magnitude <= studs
end

function UI.onPlayerChat(player, message)
    if Chat then Chat.handleMessage(player, message) end

    if player == Players.LocalPlayer then return end

    -- commands never get an automatic reply (prevents double answers)
    if message:sub(1, 1) == "!" then return end

    local s = UI.settings

    if not s.autoReply then return end
    if s.ignore[player.Name] then return end
    if #message > 140 then return end
    if s.distance > 0 and not UI.withinDistance(player, s.distance) then return end

    local now = os.clock()
    if now - UI.lastReply < s.debounce then return end
    UI.lastReply = now

    UI.addMessage(player.Name, message, Color3.fromRGB(230, 210, 150))

    task.spawn(function()
        task.wait(s.delay)
        if not Janitor.alive then return end

        local custom = s.personality
            .. "\nThe current player is " .. player.Name
            .. ". Reply in ONE line, without quotation marks, at most " .. s.maxLen .. " characters."

        local reply, reason = UI.converse(message, player.Name, {
            custom = custom,
            component = "player_chat",
        })

        if not reply then
            UI.log("auto-reply: " .. tostring(reason))
            return
        end

        reply = reply:gsub("[\r\n]+", " ")
        if #reply > s.maxLen then
            reply = reply:sub(1, s.maxLen)
        end

        UI.addMessage("ai", reply, Color3.fromRGB(160, 230, 170))
        Out.push(reply, false)
    end)
end

function UI.watchChat()
    if UI.watchingChat then return end
    UI.watchingChat = true

    local function hook(player)
        if UI.chatConns[player] then return end
        UI.chatConns[player] = track(player.Chatted:Connect(function(message)
            UI.onPlayerChat(player, message)
        end))
    end

    for _, player in ipairs(Players:GetPlayers()) do hook(player) end

    track(Players.PlayerAdded:Connect(hook))
    track(Players.PlayerRemoving:Connect(function(player)
        local conn = UI.chatConns[player]
        if conn then
            untrack(conn)
            conn:Disconnect()
            UI.chatConns[player] = nil
        end
    end))
end

--=====================================================================
--  MAIN WINDOW
--=====================================================================

function UI.refresh()
    if not UI.built or not UI.win.main.Visible then return end

    local remotes = 0
    for _ in pairs(Spy.remoteIndex) do remotes = remotes + 1 end

    UI.statusLabel.Text = table.concat({
        "Mode        : fully client-side (no bridge)",
        "Spy         : " .. (Spy.enabled and "ON" or "OFF")
            .. (Spy.installed and " (hook ok)" or " (no hook)"),
        "Entries     : " .. #Spy.entries .. " / " .. Spy.maxEntries,
        "Remotes     : " .. remotes,
        "Players     : " .. #Players:GetPlayers(),
        "Auto-reply  : " .. (UI.settings.autoReply and "ON" or "OFF"),
        "Code exec   : " .. (UI.settings.allowCode and "allowed" or "BLOCKED"),
        "Chat        : " .. tostring(Chat.state or "?"),
        "",
        "RShift = this window   RCtrl = Spy   RAlt = Explorer",
    }, "\n")

    if UI.spyLabel and UI.spyPage.Visible then
        Spy.flush()

        local lines = {}
        for i = #Spy.entries, math.max(1, #Spy.entries - 24), -1 do
            local e = Spy.entries[i]
            lines[#lines + 1] = string.format(
                "%s %s %s(%s) x%d",
                e.dir == "out" and "->" or "<-",
                shortName(e.remote),
                e.method,
                table.concat(e.argTypes or {}, ","),
                e.count
            )
        end

        UI.spyLabel.Text = #lines > 0 and table.concat(lines, "\n") or "(no entries yet)"
    end
end

local function settingRow(parent, order, label)
    local row = mk("Frame", {
        Size = UDim2.new(1, -8, 0, 22),
        BackgroundTransparency = 1,
        LayoutOrder = order,
    }, parent)

    mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(0.55, 0, 1, 0),
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        TextColor3 = Color3.fromRGB(205, 212, 225),
        Text = label,
    }, row)

    return row
end

function UI.buildSettingsPage(page)
    local scroll = mk("ScrollingFrame", {
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, page)

    mk("UIListLayout", {
        Padding = UDim.new(0, 2),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, scroll)

    local order = 0
    local function nextOrder()
        order = order + 1
        return order
    end

    local function section(text)
        mk("TextLabel", {
            BackgroundTransparency = 1,
            Size = UDim2.new(1, -8, 0, 18),
            Font = Enum.Font.GothamBold,
            TextSize = 10,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextColor3 = Color3.fromRGB(120, 130, 145),
            Text = text,
            LayoutOrder = nextOrder(),
        }, scroll)
    end

    local function toggle(key, label)
        local row = settingRow(scroll, nextOrder(), label)

        local btn = mk("TextButton", {
            Size = UDim2.new(0.45, -4, 1, -4),
            Position = UDim2.new(0.55, 0, 0, 2),
            BorderSizePixel = 0,
            Font = Enum.Font.GothamBold,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(235, 235, 240),
            Text = "",
        }, row)

        local function paint()
            local on = UI.settings[key]
            btn.Text = on and "ON" or "OFF"
            btn.BackgroundColor3 = on and Color3.fromRGB(52, 110, 70) or Color3.fromRGB(70, 54, 58)
        end

        btn.MouseButton1Click:Connect(function()
            UI.settings[key] = not UI.settings[key]
            UI.settingChanged(key)
        end)

        UI.painters[key] = paint
        paint()
    end

    local function number(key, label, min, max)
        local row = settingRow(scroll, nextOrder(), label)

        local box = mk("TextBox", {
            Size = UDim2.new(0.45, -4, 1, -4),
            Position = UDim2.new(0.55, 0, 0, 2),
            BackgroundColor3 = Color3.fromRGB(38, 40, 50),
            BorderSizePixel = 0,
            Font = Enum.Font.Code,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(225, 230, 240),
            ClearTextOnFocus = false,
            Text = "",
        }, row)

        local function paint()
            box.Text = tostring(UI.settings[key])
        end

        box.FocusLost:Connect(function()
            local value = tonumber(box.Text)
            if value then
                UI.settings[key] = math.clamp(value, min, max)
                UI.settingChanged(key)
            end
            paint()
        end)

        UI.painters[key] = paint
        paint()
    end

    local function text(key, label)
        local row = settingRow(scroll, nextOrder(), label)

        local box = mk("TextBox", {
            Size = UDim2.new(0.45, -4, 1, -4),
            Position = UDim2.new(0.55, 0, 0, 2),
            BackgroundColor3 = Color3.fromRGB(38, 40, 50),
            BorderSizePixel = 0,
            Font = Enum.Font.Code,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(225, 230, 240),
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextXAlignment = Enum.TextXAlignment.Left,
            ClearTextOnFocus = false,
            Text = "",
        }, row)

        local function paint()
            box.Text = tostring(UI.settings[key])
        end

        box.FocusLost:Connect(function()
            UI.settings[key] = box.Text
            UI.settingChanged(key)
        end)

        UI.painters[key] = paint
        paint()
    end

    local function cycle(key, label, options)
        local row = settingRow(scroll, nextOrder(), label)

        local btn = mk("TextButton", {
            Size = UDim2.new(0.45, -4, 1, -4),
            Position = UDim2.new(0.55, 0, 0, 2),
            BackgroundColor3 = Color3.fromRGB(48, 50, 62),
            BorderSizePixel = 0,
            Font = Enum.Font.GothamBold,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(235, 235, 240),
            Text = "",
        }, row)

        local function paint()
            btn.Text = tostring(UI.settings[key])
        end

        btn.MouseButton1Click:Connect(function()
            local index = 1
            for i, option in ipairs(options) do
                if option == UI.settings[key] then index = i end
            end
            UI.settings[key] = options[index % #options + 1]
            UI.settingChanged(key)
        end)

        UI.painters[key] = paint
        paint()
    end

    section("AUTO REPLY")
    toggle("autoReply", "Auto reply to chat")
    cycle("defaultMode", "Default mode", Modes.names)
    number("distance", "Reply distance (studs, 0 = unlimited)", 0, 1000)
    number("maxLen", "Max reply length (chars)", 20, 180)
    number("delay", "Reply delay (seconds)", 0, 10)
    number("debounce", "Debounce between replies (seconds)", 0, 120)
    text("ignoreList", "Ignored players (comma separated)")
    text("owner", "Owners for ! commands (empty = you)")
    text("personality", "Personality prompt")

    section("CODE EXECUTION")
    toggle("allowCode", "Allow code execution (loadstring)")
    toggle("showCode", "Show executed code in chat")

    section("MEMORY")
    toggle("memoryEnabled", "Use player memory")
    toggle("memoryLearn", "Learn facts from messages (extra AI call)")
    toggle("chatContext", "Include recent game chat in prompt")
    number("memoryLearnCooldown", "Fact-learning: min seconds between calls", 0, 300)
    number("memoryLearnMinChars", "Fact-learning: min message length", 1, 200)

    section("NETWORK")
    number("httpTimeout", "AI request timeout (seconds)", 10, 300)

    section("!AI AGENT")
    number("agentMaxSteps", "!ai agent: max steps", 2, 15)
    number("agentMinSteps", "!ai agent: min steps before it may stop", 1, 10)
    toggle("explainGame", "!ai: always include a \"what the game does\" section")

    section("CHAT WINDOW")
    number("chatMaxRows", "Chat tab: rows kept", 10, 300)
    number("outputMaxRows", "Output log: rows kept", 10, 300)

    section("APPEARANCE")
    cycle("theme", "Color theme", Theme.names)

    section("EXPLORER")
    toggle("apiDump", "Use Roblox API dump for properties")

    section("SPY")
    toggle("spyHideInternal", "Hide internal Roblox remotes")
    toggle("spyLogExecutor", "Log executor calls")
    toggle("spyAutoIgnore", "Auto-ignore spammy remotes")
    number("spySampleInterval", "Sample interval per signature (s)", 0, 5)
    number("spyMaxCalls", "Max calls kept per remote", 5, 200)
end

--=====================================================================
--  PROVIDERS PAGE  (Groq / Ollama / Custom, per-task model assignment)
--=====================================================================

local function genericField(parent, order, label, getFn, setFn)
    local row = settingRow(parent, order, label)

    local box = mk("TextBox", {
        Size = UDim2.new(0.45, -4, 1, -4),
        Position = UDim2.new(0.55, 0, 0, 2),
        BackgroundColor3 = Color3.fromRGB(38, 40, 50),
        BorderSizePixel = 0,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(225, 230, 240),
        TextTruncate = Enum.TextTruncate.AtEnd,
        TextXAlignment = Enum.TextXAlignment.Left,
        ClearTextOnFocus = false,
        Text = tostring(getFn()),
    }, row)

    box.FocusLost:Connect(function()
        setFn(box.Text)
        AI.markDirty()
    end)

    return box
end

local function genericToggle(parent, order, label, getFn, setFn)
    local row = settingRow(parent, order, label)

    local btn = mk("TextButton", {
        Size = UDim2.new(0.45, -4, 1, -4),
        Position = UDim2.new(0.55, 0, 0, 2),
        BorderSizePixel = 0,
        Font = Enum.Font.GothamBold,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(235, 235, 240),
        Text = "",
    }, row)

    local function paint()
        local on = getFn()
        btn.Text = on and "ON" or "OFF"
        btn.BackgroundColor3 = on and Color3.fromRGB(52, 110, 70) or Color3.fromRGB(70, 54, 58)
    end

    btn.MouseButton1Click:Connect(function()
        setFn(not getFn())
        AI.markDirty()
        paint()
    end)

    paint()
end

function UI.buildProvidersPage(page)
    local scroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, -4, 1, -34),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, page)

    mk("UIListLayout", {
        Padding = UDim.new(0, 2),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, scroll)

    local order = 0
    local function nextOrder() order = order + 1 return order end

    local function section(text)
        mk("TextLabel", {
            BackgroundTransparency = 1,
            Size = UDim2.new(1, -8, 0, 18),
            Font = Enum.Font.GothamBold,
            TextSize = 10,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextColor3 = Color3.fromRGB(120, 130, 145),
            Text = text,
            LayoutOrder = nextOrder(),
        }, scroll)
    end

    local function providerRow(component)
        local row = settingRow(scroll, nextOrder(), AI.labels[component])

        local btn = mk("TextButton", {
            Size = UDim2.new(0.18, -4, 1, -4),
            Position = UDim2.new(0.55, 0, 0, 2),
            BorderSizePixel = 0,
            Font = Enum.Font.GothamBold,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(235, 235, 240),
            BackgroundColor3 = Color3.fromRGB(48, 50, 62),
            Text = AI.config.providers[component],
        }, row)

        local modelBox = mk("TextBox", {
            Size = UDim2.new(0.27, -4, 1, -4),
            Position = UDim2.new(0.73, 0, 0, 2),
            BackgroundColor3 = Color3.fromRGB(38, 40, 50),
            BorderSizePixel = 0,
            Font = Enum.Font.Code,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(225, 230, 240),
            TextTruncate = Enum.TextTruncate.AtEnd,
            PlaceholderText = "model (empty = provider default)",
            PlaceholderColor3 = Color3.fromRGB(120, 126, 138),
            ClearTextOnFocus = false,
            Text = AI.config.models[component] or "",
        }, row)

        btn.MouseButton1Click:Connect(function()
            local names = AI.providerNames
            local index = 1
            for i, name in ipairs(names) do
                if name == AI.config.providers[component] then index = i end
            end
            AI.config.providers[component] = names[index % #names + 1]
            AI.markDirty()
            btn.Text = AI.config.providers[component]
        end)

        modelBox.FocusLost:Connect(function()
            AI.config.models[component] = modelBox.Text
            AI.markDirty()
        end)
    end

    section("PER-TASK PROVIDER + MODEL")
    for _, component in ipairs(AI.components) do
        providerRow(component)
    end

    section("GROQ  (console.groq.com)")
    genericField(scroll, nextOrder(), "API key",
        function() return AI.config.groq.key end,
        function(v) AI.config.groq.key = v end)
    genericField(scroll, nextOrder(), "Base URL",
        function() return AI.config.groq.base end,
        function(v) AI.config.groq.base = v end)
    genericField(scroll, nextOrder(), "Default model",
        function() return AI.config.groq.model end,
        function(v) AI.config.groq.model = v end)

    section("OLLAMA  (local, see Help tab)")
    genericField(scroll, nextOrder(), "Base URL",
        function() return AI.config.ollama.base end,
        function(v) AI.config.ollama.base = v end)
    genericField(scroll, nextOrder(), "Default model",
        function() return AI.config.ollama.model end,
        function(v) AI.config.ollama.model = v end)

    section("CUSTOM  (any OpenAI-compatible endpoint)")
    genericField(scroll, nextOrder(), "Base URL",
        function() return AI.config.custom.base end,
        function(v) AI.config.custom.base = v end)
    genericField(scroll, nextOrder(), "API key",
        function() return AI.config.custom.key end,
        function(v) AI.config.custom.key = v end)
    genericField(scroll, nextOrder(), "Default model",
        function() return AI.config.custom.model end,
        function(v) AI.config.custom.model = v end)

    section("FALLBACK")
    genericToggle(scroll, nextOrder(), "On Groq failure, retry main chat / player chat / !ai on Ollama",
        function() return AI.config.fallback end,
        function(v) AI.config.fallback = v end)

    local testRow = mk("Frame", {
        Size = UDim2.new(1, -8, 0, 22),
        BackgroundTransparency = 1,
        LayoutOrder = nextOrder(),
    }, scroll)

    local testLabel = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -92, 1, 0),
        Font = Enum.Font.Code,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextColor3 = COLOR_DIM,
        Text = "",
    }, testRow)

    local testBtn = mk("TextButton", {
        Size = UDim2.fromOffset(84, 20),
        Position = UDim2.new(1, -84, 0, 1),
        BackgroundColor3 = Color3.fromRGB(48, 50, 62),
        BorderSizePixel = 0,
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(230, 230, 235),
        Text = "Test main chat",
    }, testRow)

    testBtn.MouseButton1Click:Connect(function()
        testLabel.Text = "testing ..."
        testLabel.TextColor3 = COLOR_DIM
        task.spawn(function()
            local reply, err, meta = UI.askAI("Say OK in one word.", "", {}, "main_chat", 0)
            if not Janitor.alive then return end
            if reply then
                testLabel.TextColor3 = COLOR_OK
                testLabel.Text = string.format("OK via %s (%s)%s", meta.provider, meta.model,
                    meta.fallback and " [fallback]" or "")
            else
                testLabel.TextColor3 = COLOR_ERR
                testLabel.Text = tostring(err)
            end
        end)
    end)
end

--=====================================================================
--  HELP PAGE
--=====================================================================

local HELP_TEXT = table.concat({
"HINOKI ROBLOX CLIENT - QUICK HELP",
"",
"Everything (chat AI, the !ai agent, the explorer and spy AI buttons) runs",
"fully in this client script. There is no server/bridge component anymore.",
"",
"HOTKEYS",
"  Right Shift   toggle this window",
"  Right Ctrl    toggle the Spy window",
"  Right Alt     toggle the Explorer window",
"",
"CHAT COMMANDS (type in the game chat; most require you to be an owner,",
"configured in Settings > Owners, default = you)",
"  !ai <text>        run the tool-using agent: it investigates the game",
"                     (remotes, decompiled scripts, data, buffers) and",
"                     delivers a result, usually a ready-to-run script. Shows",
"                     live step-by-step progress in the Chat tab while it",
"                     works, and renders any code block as its own copyable",
"                     block. Typed in the Chat tab, the result stays local",
"                     and is never echoed into the real game chat; typed in",
"                     the game chat, a short summary is echoed back there too.",
"  !chat <text>       talk to a professional engineer/security assistant",
"                     persona (not the fun Modes below), with the same tools",
"                     as !ai available but only used when actually needed.",
"                     Same local-vs-game-chat behavior as !ai.",
"  !mode <name>       set your preferred personality for normal conversation",
"                     (default/roast/furry/coach/hacker/nerd/rizz/skibidi) -",
"                     anyone can use this; !ai/!chat ignore it on purpose.",
"  !forget             anyone can clear their own memory",
"  !say <text>        make the AI repeat text in chat",
"  !spy / !stop / !help",
"",
"The Chat tab's textbox accepts the same '!' commands, and plain text (no",
"'!') talks to the same professional assistant as '!chat'.",
"",
"PROVIDERS",
"Set up Groq or Ollama (or any OpenAI-compatible API) in the Providers tab.",
"Each task (main chat, the !ai agent's planner/coder, spy/explorer AI",
"buttons, ...) can use a different provider and a different model.",
"",
"GROQ SETUP",
"  1. Create a free account at console.groq.com",
"  2. Create an API key there",
"  3. Paste it into Providers > GROQ > API key",
"  4. Pick a model, e.g. openai/gpt-oss-20b (fast) or openai/gpt-oss-120b",
"     (smarter, slower) for individual tasks",
"",
"OLLAMA SETUP (runs fully on your own PC, no API key, no internet needed)",
"  1. Install Ollama from ollama.com",
"  2. Open a terminal and run:  ollama pull llama3.1",
"  3. Ollama starts a local server automatically on 127.0.0.1:11434",
"     (or run 'ollama serve' if it is not already running)",
"  4. In Providers > OLLAMA, the base URL 127.0.0.1:11434 already matches",
"  5. Set a task's provider to 'ollama' (click the provider button to cycle)",
"  6. Fallback: if enabled, main chat / player chat / !ai fall back to",
"     Ollama automatically when Groq fails (e.g. no credits, rate limit)",
"",
"ADDING ANOTHER PROVIDER",
"Use the 'custom' provider slot: it works with any OpenAI-compatible",
"/chat/completions endpoint (OpenRouter, Together, a local llama.cpp",
"server, ...) - just fill in its base URL, key and model in Providers.",
"",
"MEMORY",
"Memory is stored per player name in hinoki_memory.txt on your PC. Use",
"the Memory tab to inspect or delete a player's memory, or your own.",
"",
"!ai keeps its OWN, separate project memory (hinoki_agent_memory.txt), about",
"this game's remotes/scripts/deliverables, not about any player's chat. It is",
"shared by every !ai run regardless of who asks, and has its own 'Clear !ai",
"memory' button on the Memory tab.",
"",
"SPY WINDOW",
"Pick Outgoing/Incoming, select a remote on the left, a call on the right.",
"Fire replays it with edited arguments, Block stops it from firing at all,",
"Ignore removes it from the list, AI explains the call, and if an argument",
"is a buffer, a Decode buffer button appears that asks the AI to reverse",
"engineer its layout using the decompiled sender/handler scripts.",
"",
"EXPLORER WINDOW",
"Right-click any object for a context menu (teleport to, copy, duplicate,",
"group, save instance, ...). Double-click a script to decompile it.",
"",
"THEMES",
"Pick a color theme in Settings > Appearance.",
}, "\n")

function UI.buildHelpPage(page)
    UI.helpHolder = UI.makeScrollText(page, Color3.fromRGB(200, 208, 220))
    UI.helpHolder.label.TextSize = 11
    UI.helpHolder.setText(HELP_TEXT)
end

function UI.refreshMemory()
    if not UI.memList then return end

    local list = Memory.list()

    if UI.memFilter and UI.memFilter ~= "" then
        local filtered, needle = {}, UI.memFilter:lower()
        for _, item in ipairs(list) do
            if item.name:lower():find(needle, 1, true) then
                filtered[#filtered + 1] = item
            end
        end
        list = filtered
    end

    local names = {}

    for i = #UI.memRows + 1, math.min(#list, 60) do
        local row = mk("TextButton", {
            Size = UDim2.new(1, -6, 0, 18),
            BackgroundColor3 = Color3.fromRGB(24, 25, 30),
            BackgroundTransparency = 0.35,
            BorderSizePixel = 0,
            Font = Enum.Font.Code,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextColor3 = Color3.fromRGB(200, 208, 220),
            Text = "",
            Visible = false,
            LayoutOrder = i,
        }, UI.memList)

        local index = i
        row.MouseButton1Click:Connect(function()
            UI.memSelected = UI.memNames[index]
            UI.refreshMemory()
        end)

        UI.memRows[i] = row
    end

    for i, row in ipairs(UI.memRows) do
        local item = list[i]

        if item then
            names[i] = item.name
            row.Visible = true
            row.Text = string.format("%s  (%d facts)", item.name == Memory.world and "(world)" or item.name, item.facts)
            row.BackgroundColor3 = item.name == UI.memSelected and Color3.fromRGB(52, 60, 84) or Color3.fromRGB(24, 25, 30)
        else
            row.Visible = false
        end
    end

    UI.memNames = names

    local entry = UI.memSelected and Memory.data[UI.memSelected]

    if not entry then
        UI.memDetailHolder.setText("Select a player on the left.\n\nMemory is stored per player name in hinoki_memory.txt.")
        return
    end

    local lines = {
        "player: " .. UI.memSelected,
        "mode: " .. (entry.preferred_mode ~= "" and entry.preferred_mode or "(default)"),
        "last seen: " .. os.date("%Y-%m-%d %H:%M", entry.last_seen or 0),
        "turns kept: " .. #entry.turns .. "   interactions: " .. tostring(entry.count),
    }

    if entry.summary ~= "" then lines[#lines + 1] = "summary: " .. entry.summary end

    lines[#lines + 1] = "facts:"
    for _, fact in ipairs(entry.facts) do
        lines[#lines + 1] = "  - " .. fact
    end

    UI.memDetailHolder.setText(table.concat(lines, "\n"):sub(1, 3000))
end

function UI.buildMemoryPage(page)
    UI.memRows = {}
    UI.memNames = {}
    UI.memFilter = ""

    local listFrame = mk("Frame", {
        Size = UDim2.new(0.42, -4, 1, -52),
        Position = UDim2.fromOffset(0, 24),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, page)

    local searchBox = mk("TextBox", {
        Size = UDim2.new(0.42, -4, 0, 20),
        BackgroundColor3 = Color3.fromRGB(38, 40, 50),
        BorderSizePixel = 0,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(225, 230, 240),
        TextXAlignment = Enum.TextXAlignment.Left,
        PlaceholderText = "search player ...",
        PlaceholderColor3 = Color3.fromRGB(120, 126, 138),
        ClearTextOnFocus = false,
        Text = "",
    }, page)

    searchBox:GetPropertyChangedSignal("Text"):Connect(function()
        UI.memFilter = searchBox.Text
        UI.refreshMemory()
    end)

    UI.memList = mk("ScrollingFrame", {
        Size = UDim2.new(1, -6, 1, -6),
        Position = UDim2.fromOffset(3, 3),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, listFrame)

    mk("UIListLayout", {
        Padding = UDim.new(0, 1),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, UI.memList)

    local detailFrame = mk("Frame", {
        Size = UDim2.new(0.58, -4, 1, -28),
        Position = UDim2.new(0.42, 4, 0, 0),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, page)

    UI.memDetailHolder = UI.makeScrollText(detailFrame, Color3.fromRGB(190, 200, 212))
    UI.memDetailHolder.label.TextSize = 11
    UI.memDetail = UI.memDetailHolder.label

    local function button(text, x, width, callback)
        local b = mk("TextButton", {
            Size = UDim2.fromOffset(width, 22),
            Position = UDim2.new(0, x, 1, -24),
            BackgroundColor3 = Color3.fromRGB(48, 50, 62),
            BorderSizePixel = 0,
            Font = Enum.Font.Gotham,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(230, 230, 235),
            Text = text,
        }, page)
        b.MouseButton1Click:Connect(callback)
    end

    button("Delete selected", 0, 100, function()
        local name = UI.memSelected
        if not name then return end
        Memory.delete(name)
        UI.memSelected = nil
        UI.log("memory deleted: " .. name)
        UI.refreshMemory()
    end)

    button("Delete mine", 106, 84, function()
        local lp = Players.LocalPlayer
        if not lp then return end
        Memory.delete(lp.Name)
        if UI.memSelected == lp.Name then UI.memSelected = nil end
        UI.log("memory deleted: " .. lp.Name)
        UI.refreshMemory()
    end)

    button("Delete all", 196, 76, function()
        Memory.clearAll()
        UI.memSelected = nil
        UI.log("all memory deleted")
        UI.refreshMemory()
    end)

    button("Refresh", 278, 64, UI.refreshMemory)

    button("Clear !ai memory", 346, 110, function()
        AgentMemory.clear()
        UI.log("!ai project memory cleared (separate from chat memory)")
    end)

    UI.refreshMemory()
end

function UI.build()
    if UI.built then return end

    local win = makeWindow("HinokiUI", "HINOKI  •  Roblox Client", 560, 420, 60, 80, 440, 320)
    if not win then return end

    UI.win = win
    local main = win.main
    main.Visible = true

    local tabBar = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 22),
        Position = UDim2.fromOffset(0, 26),
        BackgroundColor3 = Color3.fromRGB(28, 30, 36),
        BorderSizePixel = 0,
    }, main)

    local content = mk("Frame", {
        Size = UDim2.new(1, -12, 1, -164),
        Position = UDim2.fromOffset(6, 52),
        BackgroundTransparency = 1,
    }, main)

    local pages = {}
    local tabButtons = {}
    UI.tabHooks = {}

    local function makeTab(name, index)
        local page = mk("Frame", {
            Name = name,
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            Visible = index == 1,
        }, content)

        pages[name] = page

        local button = mk("TextButton", {
            Size = UDim2.fromOffset(70, 22),
            Position = UDim2.fromOffset(6 + (index - 1) * 74, 0),
            BackgroundColor3 = index == 1 and Color3.fromRGB(58, 62, 78) or Color3.fromRGB(38, 40, 50),
            BorderSizePixel = 0,
            Font = Enum.Font.Gotham,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(215, 220, 230),
            Text = name,
        }, tabBar)

        button.MouseButton1Click:Connect(function()
            for pageName, p in pairs(pages) do
                p.Visible = pageName == name
            end
            for _, b in ipairs(tabButtons) do
                b.BackgroundColor3 = Color3.fromRGB(38, 40, 50)
            end
            button.BackgroundColor3 = Color3.fromRGB(58, 62, 78)
            local hook = UI.tabHooks[name]
            if hook then hook() end
        end)

        tabButtons[#tabButtons + 1] = button
        return page
    end

    local statusPage = makeTab("Status", 1)
    local spyPage = makeTab("Spy", 2)
    local chatPage = makeTab("Chat", 3)
    local memoryPage = makeTab("Memory", 4)
    local settingsPage = makeTab("Settings", 5)
    local providersPage = makeTab("Providers", 6)
    local helpPage = makeTab("Help", 7)

    UI.spyPage = spyPage
    UI.chatPage = chatPage

    UI.statusLabel = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 1, -56),
        Font = Enum.Font.Code,
        TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextColor3 = Color3.fromRGB(200, 205, 215),
        Text = "",
    }, statusPage)

    local function statusButton(text, x, yOffset, callback)
        local b = mk("TextButton", {
            Size = UDim2.fromOffset(104, 22),
            Position = UDim2.new(0, x, 1, yOffset),
            BackgroundColor3 = Color3.fromRGB(48, 50, 62),
            BorderSizePixel = 0,
            Font = Enum.Font.Gotham,
            TextSize = 11,
            TextColor3 = Color3.fromRGB(230, 230, 235),
            Text = text,
        }, statusPage)
        b.MouseButton1Click:Connect(callback)
        return b
    end

    statusButton("Spy on/off", 0, -24, function()
        Spy.handle({ operation = Spy.enabled and "stop" or "start" })
        UI.refresh()
    end)

    statusButton("Clear", 110, -24, function()
        Spy.handle({ operation = "clear" })
        UI.refresh()
    end)

    statusButton("Rescan", 220, -24, function()
        Spy.scan()
        UI.refresh()
    end)

    statusButton("Selftest", 330, -24, function()
        local r = Spy.selftest()
        UI.log("Selftest: installed=" .. tostring(r.checks.installed)
            .. " remotes=" .. tostring(r.remotes))
    end)

    statusButton("Spy window", 0, -50, function()
        pcall(SpyUI.build)
        if not SpyUI.win then return end
        SpyUI.win.main.Visible = true
        SpyUI.win.front()
        SpyUI.version = -1
        SpyUI.refresh()
    end)

    statusButton("Explorer", 110, -50, function()
        pcall(ExplorerUI.build)
        if not ExplorerUI.win then return end
        ExplorerUI.win.main.Visible = true
        ExplorerUI.win.front()
        ExplorerUI.dirty = true
        ExplorerUI.tick()
    end)

    local spyScroll = mk("ScrollingFrame", {
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, spyPage)

    UI.spyLabel = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextColor3 = Color3.fromRGB(190, 200, 210),
        Text = "(no entries yet)",
    }, spyScroll)

    local filterBar = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 20),
        BackgroundTransparency = 1,
    }, chatPage)

    local FILTER_CATEGORIES = {
        { key = "you", label = "You" }, { key = "ai", label = "AI" },
        { key = "player", label = "Players" }, { key = "out", label = "Out" },
        { key = "cmd", label = "Cmd" }, { key = "sys", label = "Sys" },
    }

    for i, cat in ipairs(FILTER_CATEGORIES) do
        local btn = mk("TextButton", {
            Size = UDim2.fromOffset(56, 18),
            Position = UDim2.fromOffset((i - 1) * 60, 0),
            BorderSizePixel = 0,
            Font = Enum.Font.Gotham,
            TextSize = 10,
            TextColor3 = Color3.fromRGB(225, 225, 235),
            Text = cat.label,
        }, filterBar)

        local function paint()
            btn.BackgroundColor3 = UI.chatFilter[cat.key] ~= false
                and Color3.fromRGB(52, 70, 92) or Color3.fromRGB(42, 44, 54)
        end

        btn.MouseButton1Click:Connect(function()
            UI.chatFilter[cat.key] = not (UI.chatFilter[cat.key] ~= false)
            paint()
            UI.applyChatFilter()
        end)

        paint()
    end

    UI.chatScroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, 0, 1, -52),
        Position = UDim2.fromOffset(0, 22),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, chatPage)

    UI.chatList = mk("Frame", {
        Size = UDim2.new(1, -8, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundTransparency = 1,
    }, UI.chatScroll)

    mk("UIListLayout", {
        Padding = UDim.new(0, 2),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, UI.chatList)

    UI.chatBox = mk("TextBox", {
        Size = UDim2.new(1, -80, 0, 24),
        Position = UDim2.new(0, 0, 1, -26),
        BackgroundColor3 = Color3.fromRGB(38, 40, 50),
        BorderSizePixel = 0,
        Font = Enum.Font.Gotham,
        TextSize = 12,
        TextColor3 = Color3.fromRGB(235, 235, 240),
        PlaceholderText = "Message the AI ...",
        PlaceholderColor3 = Color3.fromRGB(130, 135, 145),
        Text = "",
        ClearTextOnFocus = false,
    }, chatPage)

    local sendBtn = mk("TextButton", {
        Size = UDim2.fromOffset(72, 24),
        Position = UDim2.new(1, -76, 1, -26),
        BackgroundColor3 = Color3.fromRGB(58, 92, 140),
        BorderSizePixel = 0,
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        TextColor3 = Color3.fromRGB(240, 245, 255),
        Text = "Send",
    }, chatPage)

    sendBtn.MouseButton1Click:Connect(UI.sendFromBox)
    UI.chatBox.FocusLost:Connect(function(enter)
        if enter then UI.sendFromBox() end
    end)

    UI.buildSettingsPage(settingsPage)
    UI.buildMemoryPage(memoryPage)
    UI.buildProvidersPage(providersPage)
    UI.buildHelpPage(helpPage)
    UI.tabHooks.Memory = UI.refreshMemory
    UI.tabHooks.Help = function() UI.helpHolder.resize() end

    local outFrame = mk("Frame", {
        Size = UDim2.new(1, -12, 0, 100),
        Position = UDim2.new(0, 6, 1, -108),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, main)

    mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 14),
        Position = UDim2.fromOffset(6, 2),
        Font = Enum.Font.GothamBold,
        TextSize = 10,
        TextColor3 = Color3.fromRGB(120, 130, 145),
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "OUTPUT",
    }, outFrame)

    local outScroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, -8, 1, -20),
        Position = UDim2.fromOffset(4, 16),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, outFrame)

    UI.outputList = mk("Frame", {
        Size = UDim2.new(1, -4, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundTransparency = 1,
    }, outScroll)

    mk("UIListLayout", {
        Padding = UDim.new(0, 1),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, UI.outputList)

    Theme.remap(main)
    UI.built = true

    UI.watchChat()

    task.spawn(function()
        while UI.built and Janitor.alive do
            pcall(UI.refresh)
            task.wait(0.5)
        end
    end)

    UI.log("UI ready. Right Shift toggles this window.")
end
