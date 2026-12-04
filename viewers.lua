-- viewers.lua: ScriptUI (decompiler viewer) + AIUI (AI answer window)

--  SCRIPT WINDOW  (decompile view, line numbers, search)
--=====================================================================

ScriptUI = {
    built = false,
    labels = {},
    lines = {},
    source = "",
    target = nil,
    token = 0,
    findFrom = 0,
}

local SCRIPT_CHUNK = 100

function ScriptUI.setInfo(text)
    if ScriptUI.info then ScriptUI.info.Text = tostring(text) end
end

function ScriptUI.build()
    if ScriptUI.built then return end

    local win = makeWindow("HinokiScript", "HINOKI  •  Script", 700, 500, 240, 90, 420, 240)
    if not win then return end

    ScriptUI.win = win
    local main = win.main

    local bar = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 28),
        Position = UDim2.fromOffset(0, 26),
        BackgroundColor3 = Color3.fromRGB(28, 30, 36),
        BorderSizePixel = 0,
    }, main)

    toolButton(bar, "Copy", 6, 56, function() ScriptUI.copy() end)
    toolButton(bar, "Reload", 68, 60, function() ScriptUI.reload() end)

    ScriptUI.findBox = smallBox(bar, "search (Enter)", 134, 130)
    ScriptUI.findBox.FocusLost:Connect(function(enter)
        if enter then ScriptUI.find(ScriptUI.findBox.Text) end
    end)

    ScriptUI.info = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -278, 1, 0),
        Position = UDim2.fromOffset(272, 0),
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(150, 158, 170),
        TextXAlignment = Enum.TextXAlignment.Right,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "",
    }, bar)

    local frame = mk("Frame", {
        Size = UDim2.new(1, -12, 1, -64),
        Position = UDim2.fromOffset(6, 58),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, main)

    ScriptUI.scroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, -8, 1, -8),
        Position = UDim2.fromOffset(4, 4),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 6,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.XY,
    }, frame)

    mk("UIListLayout", {
        Padding = UDim.new(0, 0),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, ScriptUI.scroll)

    Theme.remap(main)
    ScriptUI.built = true
end

function ScriptUI.render(text)
    for _, label in ipairs(ScriptUI.labels) do
        label:Destroy()
    end
    ScriptUI.labels = {}
    ScriptUI.lines = {}
    ScriptUI.findFrom = 0
    ScriptUI.scroll.CanvasPosition = Vector2.new(0, 0)

    local lines = ScriptUI.lines
    local count = 0

    for line in (tostring(text) .. "\n"):gmatch("(.-)\r?\n") do
        count = count + 1
        lines[count] = line
        if count >= 12000 then break end
    end

    ScriptUI.token = ScriptUI.token + 1
    local token = ScriptUI.token

    local first, chunkIndex = 1, 0

    while first <= #lines do
        if ScriptUI.token ~= token or not Janitor.alive then return end

        local last = math.min(first + SCRIPT_CHUNK - 1, #lines)
        local buf = {}

        for n = first, last do
            local clean = lines[n]:gsub("\t", "    ")
            clean = clean:gsub("%c", " ")
            buf[#buf + 1] = string.format("%5d  %s", n, clean)
        end

        chunkIndex = chunkIndex + 1

        ScriptUI.labels[chunkIndex] = mk("TextLabel", {
            BackgroundTransparency = 1,
            Size = UDim2.new(0, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.XY,
            LayoutOrder = chunkIndex,
            Font = Enum.Font.Code,
            TextSize = 12,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Top,
            TextWrapped = false,
            TextColor3 = Color3.fromRGB(205, 212, 225),
            Text = table.concat(buf, "\n"),
        }, ScriptUI.scroll)

        if chunkIndex % 8 == 0 then task.wait() end
        first = last + 1
    end
end

function ScriptUI.scrollToLine(index)
    local chunk = math.floor((index - 1) / SCRIPT_CHUNK) + 1
    local label = ScriptUI.labels[chunk]
    if not label then return end

    local inChunk = math.min(SCRIPT_CHUNK, #ScriptUI.lines - (chunk - 1) * SCRIPT_CHUNK)
    local lineHeight = label.AbsoluteSize.Y / math.max(inChunk, 1)
    local y = label.AbsolutePosition.Y - ScriptUI.scroll.AbsolutePosition.Y
        + ScriptUI.scroll.CanvasPosition.Y + ((index - 1) % SCRIPT_CHUNK) * lineHeight

    ScriptUI.scroll.CanvasPosition = Vector2.new(0, math.max(0, y - 20))
end

function ScriptUI.find(term)
    term = tostring(term or ""):lower()
    if term == "" then return end

    local lines = ScriptUI.lines
    local start = ScriptUI.findFrom + 1

    for _ = 1, 2 do
        for i = start, #lines do
            if lines[i]:lower():find(term, 1, true) then
                ScriptUI.findFrom = i
                ScriptUI.scrollToLine(i)
                ScriptUI.setInfo("line " .. i .. " / " .. #lines)
                return
            end
        end
        start = 1
    end

    ScriptUI.findFrom = 0
    ScriptUI.setInfo("no match")
end

function ScriptUI.copy()
    if ScriptUI.source == "" then return end

    if copyText(ScriptUI.source) then
        ScriptUI.setInfo("copied (" .. #ScriptUI.source .. " chars)")
    else
        ScriptUI.setInfo("setclipboard not available in this executor")
    end
end

function ScriptUI.reload()
    local inst = ScriptUI.target
    if not inst then return end

    local okName, full = pcall(function() return inst:GetFullName() end)
    full = okName and full or tostring(inst)

    ScriptUI.source = ""
    ScriptUI.setInfo("decompiling " .. full .. " ...")
    ScriptUI.render("-- decompiling ...")

    task.spawn(function()
        local ok, src, method = pcall(Decompiler.getSource, inst)

        if ScriptUI.target ~= inst then return end

        if not ok or not src then
            ScriptUI.render("-- No decompiler available or script not readable.")
            ScriptUI.setInfo(full)
            return
        end

        if #src > 300000 then
            src = src:sub(1, 300000) .. "\n-- [truncated]"
        end

        ScriptUI.source = src
        ScriptUI.setInfo(string.format("%s  [%s]  %d chars", full, tostring(method), #src))
        ScriptUI.render(src)
    end)
end

function ScriptUI.open(inst)
    pcall(ScriptUI.build)
    if not ScriptUI.win then return end

    ScriptUI.target = inst
    ScriptUI.win.main.Visible = true
    ScriptUI.win.front()
    ScriptUI.reload()
end

function ScriptUI.showText(title, text)
    pcall(ScriptUI.build)
    if not ScriptUI.win then return end

    ScriptUI.target = nil
    ScriptUI.source = tostring(text)
    ScriptUI.win.main.Visible = true
    ScriptUI.win.front()
    ScriptUI.setInfo(title)
    ScriptUI.render(text)
end

--=====================================================================
--  AI ANSWER WINDOW  (separate from the decompiler/script window)
--=====================================================================

AIUI = { built = false, lastText = "" }

function AIUI.build()
    if AIUI.built then return end

    local win = makeWindow("HinokiAI", "HINOKI  •  AI Answer", 620, 440, 300, 110, 380, 240)
    if not win then return end

    AIUI.win = win
    local main = win.main

    local bar = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 28),
        Position = UDim2.fromOffset(0, 26),
        BackgroundColor3 = Color3.fromRGB(28, 30, 36),
        BorderSizePixel = 0,
    }, main)

    toolButton(bar, "Copy", 6, 56, function()
        if AIUI.lastText == "" then return end
        AIUI.status.Text = copyText(AIUI.lastText) and "copied" or "setclipboard not available"
    end)

    AIUI.titleLabel = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -236, 1, 0),
        Position = UDim2.fromOffset(68, 0),
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(190, 200, 212),
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "",
    }, bar)

    AIUI.status = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(0, 160, 1, 0),
        Position = UDim2.new(1, -164, 0, 0),
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = COLOR_DIM,
        TextXAlignment = Enum.TextXAlignment.Right,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "",
    }, bar)

    local frame = mk("Frame", {
        Size = UDim2.new(1, -12, 1, -64),
        Position = UDim2.fromOffset(6, 58),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, main)

    AIUI.holder = UI.makeScrollText(frame, Color3.fromRGB(210, 216, 228))
    AIUI.body = AIUI.holder.label

    Theme.remap(main)
    AIUI.built = true
end

function AIUI.show(title, text)
    pcall(AIUI.build)
    if not AIUI.win then return end

    AIUI.lastText = tostring(text)
    AIUI.titleLabel.Text = tostring(title)
    AIUI.status.Text = ""
    AIUI.win.main.Visible = true
    AIUI.win.front()
    AIUI.holder.setText(AIUI.lastText)
end

--=====================================================================