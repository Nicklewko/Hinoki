-- explorer.lua: instance explorer (tree, properties, context menu)
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local unpack = table.unpack or unpack
local http_request = http_request or request or (syn and syn.request) or (http and http.request)

--  EXPLORER  (virtualized tree + Roblox-style properties)
--=====================================================================

local EXPLORER_ROW = 18
local EXPLORER_INDENT = 12
local EXPLORER_MAX_ROWS = 80

ExplorerUI = {
    built = false,
    rows = {},
    rowName = {},
    rowCls = {},
    rowIcon = {},
    rowArrow = {},
    rowNode = {},
    menuButtons = {},
    menuActions = {},
    clip = nil,
    propRows = {},
    propSpec = {},
    nodes = {},
    expanded = setmetatable({}, { __mode = "k" }),
    selected = nil,
    filterName = "",
    filterClass = "",
    dirty = true,
    liveDirty = false,
    aiBusy = false,
    lastRender = 0,
    lastRebuild = 0,
    lastProps = 0,
    lastClick = { t = 0 },
}

-- property definitions: "Name:type"  (! = read only, enum.X = enum type)
local PROP_GROUPS_RAW = {
    { "Instance", { "Name:string", "ClassName:string!", "Parent:ref!", "Archivable:bool" } },
    { "BasePart", {
        "Position:Vector3", "Orientation:Vector3", "Size:Vector3", "CFrame:CFrame",
        "Anchored:bool", "CanCollide:bool", "CanTouch:bool", "CanQuery:bool",
        "CastShadow:bool", "Massless:bool", "Locked:bool",
        "Transparency:number", "Reflectance:number", "Color:Color3",
        "Material:enum.Material", "CollisionGroup:string",
        "AssemblyLinearVelocity:Vector3", "AssemblyAngularVelocity:Vector3", "Mass:number!",
    } },
    { "Part", { "Shape:enum.PartType" } },
    { "MeshPart", { "MeshId:string", "TextureID:string" } },
    { "SpecialMesh", { "MeshId:string", "TextureId:string", "Scale:Vector3", "Offset:Vector3" } },
    { "Model", { "PrimaryPart:ref!" } },
    { "Humanoid", {
        "Health:number", "MaxHealth:number", "WalkSpeed:number", "JumpPower:number",
        "JumpHeight:number", "HipHeight:number", "UseJumpPower:bool", "DisplayName:string",
        "AutoRotate:bool", "PlatformStand:bool", "Sit:bool", "RigType:enum.RigType!",
    } },
    { "BaseScript", { "Disabled:bool" } },
    { "Script", { "RunContext:enum.RunContext" } },
    { "StringValue", { "Value:string" } },
    { "NumberValue", { "Value:number" } },
    { "IntValue", { "Value:number" } },
    { "BoolValue", { "Value:bool" } },
    { "ObjectValue", { "Value:ref!" } },
    { "Color3Value", { "Value:Color3" } },
    { "Vector3Value", { "Value:Vector3" } },
    { "CFrameValue", { "Value:CFrame" } },
    { "GuiObject", {
        "Visible:bool", "Position:UDim2", "Size:UDim2", "AnchorPoint:Vector2", "Rotation:number",
        "BackgroundColor3:Color3", "BackgroundTransparency:number", "BorderSizePixel:number",
        "ZIndex:number", "LayoutOrder:number", "ClipsDescendants:bool", "Active:bool",
        "AbsolutePosition:Vector2!", "AbsoluteSize:Vector2!",
    } },
    { "TextLabel", {
        "Text:string", "TextColor3:Color3", "TextSize:number", "TextTransparency:number",
        "TextWrapped:bool", "RichText:bool", "Font:enum.Font",
        "TextXAlignment:enum.TextXAlignment", "TextYAlignment:enum.TextYAlignment",
    } },
    { "TextButton", {
        "Text:string", "TextColor3:Color3", "TextSize:number", "TextTransparency:number",
        "TextWrapped:bool", "RichText:bool", "Font:enum.Font",
        "TextXAlignment:enum.TextXAlignment", "TextYAlignment:enum.TextYAlignment",
    } },
    { "TextBox", {
        "Text:string", "PlaceholderText:string", "TextColor3:Color3", "TextSize:number",
        "TextTransparency:number", "TextWrapped:bool", "Font:enum.Font", "ClearTextOnFocus:bool",
        "MultiLine:bool", "TextEditable:bool",
    } },
    { "ImageLabel", { "Image:string", "ImageColor3:Color3", "ImageTransparency:number" } },
    { "ImageButton", { "Image:string", "ImageColor3:Color3", "ImageTransparency:number" } },
    { "LayerCollector", { "Enabled:bool", "DisplayOrder:number", "ResetOnSpawn:bool", "IgnoreGuiInset:bool" } },
    { "Sound", {
        "SoundId:string", "Volume:number", "Playing:bool", "Looped:bool",
        "PlaybackSpeed:number", "TimePosition:number", "TimeLength:number!",
    } },
    { "Light", { "Brightness:number", "Range:number", "Color:Color3", "Enabled:bool", "Shadows:bool" } },
    { "ParticleEmitter", { "Enabled:bool", "Rate:number", "Texture:string" } },
    { "Attachment", { "Position:Vector3", "Orientation:Vector3", "Visible:bool" } },
    { "Decal", { "Texture:string", "Transparency:number", "Color3:Color3" } },
    { "Highlight", {
        "Enabled:bool", "FillColor:Color3", "OutlineColor:Color3",
        "FillTransparency:number", "OutlineTransparency:number",
    } },
    { "ProximityPrompt", {
        "ActionText:string", "ObjectText:string", "HoldDuration:number",
        "MaxActivationDistance:number", "Enabled:bool", "RequiresLineOfSight:bool",
    } },
    { "ClickDetector", { "MaxActivationDistance:number" } },
    { "Tool", { "CanBeDropped:bool", "RequiresHandle:bool", "ToolTip:string", "Enabled:bool" } },
    { "Seat", { "Disabled:bool" } },
    { "Camera", {
        "CFrame:CFrame", "FieldOfView:number", "CameraType:enum.CameraType", "CameraSubject:ref!",
    } },
    { "Lighting", {
        "ClockTime:number", "Brightness:number", "Ambient:Color3", "OutdoorAmbient:Color3",
        "FogEnd:number", "FogStart:number", "FogColor:Color3", "GlobalShadows:bool", "TimeOfDay:string",
    } },
    { "Atmosphere", { "Density:number", "Offset:number", "Color:Color3", "Decay:Color3", "Glare:number", "Haze:number" } },
    { "Sky", {
        "SkyboxBk:string", "SkyboxDn:string", "SkyboxFt:string", "SkyboxLf:string", "SkyboxRt:string",
        "SkyboxUp:string", "CelestialBodiesShown:bool", "StarCount:number", "SunTextureId:string", "MoonTextureId:string",
    } },
    { "PostEffect", { "Enabled:bool" } },
    { "BloomEffect", { "Intensity:number", "Size:number", "Threshold:number" } },
    { "ColorCorrectionEffect", { "Brightness:number", "Contrast:number", "Saturation:number", "TintColor:Color3" } },
    { "BlurEffect", { "Size:number" } },
    { "SunRaysEffect", { "Intensity:number", "Spread:number" } },
    { "DepthOfFieldEffect", { "FarIntensity:number", "FocusDistance:number", "InFocusRadius:number", "NearIntensity:number" } },
    { "Workspace", { "Gravity:number" } },
    { "Player", { "DisplayName:string!", "UserId:number!", "Team:ref!", "AccountAge:number!" } },
}

local PROP_GROUPS = {}

for _, group in ipairs(PROP_GROUPS_RAW) do
    local list = {}

    for _, spec in ipairs(group[2]) do
        local name, ty = spec:match("^([%w_]+):(.+)$")
        local ro = false
        local enumName

        if ty:sub(-1) == "!" then
            ro = true
            ty = ty:sub(1, -2)
        end

        if ty:sub(1, 5) == "enum." then
            enumName = ty:sub(6)
            ty = "enum"
        end

        list[#list + 1] = { name = name, type = ty, ro = ro, enum = enumName }
    end

    PROP_GROUPS[#PROP_GROUPS + 1] = { class = group[1], props = list }
end

PROP_GROUPS_RAW = nil

local function fmtNum(n)
    if n ~= n then return "nan" end
    if n == math.huge then return "inf" end
    if n == -math.huge then return "-inf" end

    local s = string.format("%.4f", n)
    s = s:gsub("0+$", "")
    s = s:gsub("%.$", "")
    if s == "-0" or s == "" then s = "0" end
    return s
end

local function parseNums(text)
    local nums = {}
    for token in tostring(text):gmatch("[^,%s{}]+") do
        local n = tonumber(token)
        if n == nil then return nil, "number expected: " .. token end
        nums[#nums + 1] = n
    end
    return nums
end

local function parseCount(text, count)
    local nums, err = parseNums(text)
    if not nums then return nil, err end
    if #nums ~= count then return nil, count .. " values expected" end
    return nums
end

local PT = {
    string = {
        fmt = function(v) return tostring(v) end,
        parse = function(t) return t end,
    },
    number = {
        fmt = fmtNum,
        parse = function(t)
            local n = tonumber(t)
            if n == nil then return nil, "number expected" end
            return n
        end,
    },
    Vector3 = {
        fmt = function(v) return fmtNum(v.X) .. ", " .. fmtNum(v.Y) .. ", " .. fmtNum(v.Z) end,
        parse = function(t)
            local n, err = parseCount(t, 3)
            if not n then return nil, err end
            return Vector3.new(n[1], n[2], n[3])
        end,
    },
    Vector2 = {
        fmt = function(v) return fmtNum(v.X) .. ", " .. fmtNum(v.Y) end,
        parse = function(t)
            local n, err = parseCount(t, 2)
            if not n then return nil, err end
            return Vector2.new(n[1], n[2])
        end,
    },
    Color3 = {
        fmt = function(v)
            return math.floor(v.R * 255 + 0.5) .. ", " .. math.floor(v.G * 255 + 0.5)
                .. ", " .. math.floor(v.B * 255 + 0.5)
        end,
        parse = function(t)
            local n, err = parseCount(t, 3)
            if not n then return nil, err end
            return Color3.fromRGB(
                math.clamp(math.floor(n[1] + 0.5), 0, 255),
                math.clamp(math.floor(n[2] + 0.5), 0, 255),
                math.clamp(math.floor(n[3] + 0.5), 0, 255)
            )
        end,
    },
    UDim2 = {
        fmt = function(v)
            return fmtNum(v.X.Scale) .. ", " .. fmtNum(v.X.Offset) .. ", "
                .. fmtNum(v.Y.Scale) .. ", " .. fmtNum(v.Y.Offset)
        end,
        parse = function(t)
            local n, err = parseCount(t, 4)
            if not n then return nil, err end
            return UDim2.new(n[1], n[2], n[3], n[4])
        end,
    },
    UDim = {
        fmt = function(v) return fmtNum(v.Scale) .. ", " .. fmtNum(v.Offset) end,
        parse = function(t)
            local n, err = parseCount(t, 2)
            if not n then return nil, err end
            return UDim.new(n[1], n[2])
        end,
    },
    CFrame = {
        fmt = function(v)
            local parts = {}
            for i, c in ipairs({ v:GetComponents() }) do parts[i] = fmtNum(c) end
            return table.concat(parts, ", ")
        end,
        parse = function(t, current)
            local n, err = parseNums(t)
            if not n then return nil, err end
            if #n == 12 then return CFrame.new(unpack(n)) end
            if #n == 3 then
                local pos = CFrame.new(n[1], n[2], n[3])
                if typeName(current) == "CFrame" then
                    return pos * (current - current.Position)
                end
                return pos
            end
            return nil, "3 (position) or 12 values expected"
        end,
    },
}

PT.BrickColor = {
    fmt = function(v) return v.Name end,
    parse = function(t)
        local ok, color = pcall(BrickColor.new, tostring(t))
        if not ok then return nil, "unknown BrickColor" end
        return color
    end,
}

PT.NumberRange = {
    fmt = function(v) return fmtNum(v.Min) .. ", " .. fmtNum(v.Max) end,
    parse = function(t)
        local n, err = parseCount(t, 2)
        if not n then return nil, err end
        return NumberRange.new(n[1], n[2])
    end,
}

local function valueText(value)
    local tn = typeName(value)

    if tn == "Instance" then
        local ok, full = pcall(function() return value:GetFullName() end)
        return ok and full or value.Name
    end
    if tn == "EnumItem" then return tostring(value) end
    if tn == "table" then return preview(value, 0, {}) end
    if PT[tn] then
        local ok, s = pcall(PT[tn].fmt, value)
        if ok then return s end
    end

    return tostring(value)
end

local function parseEnum(enumName, text)
    local ok, enum = pcall(function() return Enum[enumName] end)
    if not ok or not enum then return nil, "unknown enum" end

    local name = tostring(text):match("([%w_]+)%s*$")
    if not name then return nil, "value expected" end

    for _, item in ipairs(enum:GetEnumItems()) do
        if item.Name:lower() == name:lower() or tostring(item.Value) == name then
            return item
        end
    end

    return nil, "unknown value: " .. name
end

local function readProp(inst, p)
    if p.attr then
        return true, inst:GetAttribute(p.name)
    end

    local ok, value = pcall(function() return inst[p.name] end)
    if ok then return true, value end

    if type(gethiddenproperty) == "function" then
        local ok2, value2 = pcall(gethiddenproperty, inst, p.name)
        if ok2 then return true, value2 end
    end

    return false
end

local ATTR_TYPES = {
    string = "string", number = "number", boolean = "bool",
    Vector3 = "Vector3", Vector2 = "Vector2", Color3 = "Color3",
    UDim2 = "UDim2", UDim = "UDim", CFrame = "CFrame",
}

local API_DUMP_URL = "https://raw.githubusercontent.com/MaximumADHD/Roblox-Client-Tracker/roblox/API-Dump.json"
local API_DUMP_FILE = "hinoki_apidump.txt"

local ApiDump = { classes = nil, loading = false, failed = false }

local function mapDumpType(valueType)
    local category, name = valueType.Category, valueType.Name

    if category == "Primitive" then
        if name == "string" or name == "Content" or name == "ContentId" then return "string" end
        if name == "bool" then return "bool" end
        if name == "int" or name == "float" or name == "double" or name == "int64" then return "number" end
    elseif category == "DataType" then
        if name == "Content" or name == "ContentId" then return "string" end
        if PT[name] then return name end
    elseif category == "Enum" then
        return "enum", name
    elseif category == "Class" then
        return "ref"
    end

    return "ro"
end

function ApiDump.compact(raw)
    local out = {}

    for _, class in ipairs(raw.Classes or {}) do
        local props = {}

        for _, member in ipairs(class.Members or {}) do
            if member.MemberType == "Property" and type(member.ValueType) == "table" then
                local skip, ro = false, false

                for _, tag in ipairs(member.Tags or {}) do
                    if tag == "NotScriptable" or tag == "Deprecated" or tag == "Hidden" then
                        skip = true
                    elseif tag == "ReadOnly" then
                        ro = true
                    end
                end

                if not skip then
                    local ty, enumName = mapDumpType(member.ValueType)
                    props[#props + 1] = { n = member.Name, t = ty, e = enumName, ro = ro }
                end
            end
        end

        out[class.Name] = { s = class.Superclass, p = props }
    end

    return out
end

function ApiDump.fetch()
    if type(isfile) == "function" and type(readfile) == "function" then
        local ok, data = pcall(function()
            if not isfile(API_DUMP_FILE) then return nil end
            return json_decode(readfile(API_DUMP_FILE))
        end)

        if ok and type(data) == "table" and type(data.Part) == "table" then
            ApiDump.classes = data
            return
        end
    end

    local response = http_request({ Url = API_DUMP_URL, Method = "GET" })
    if not response or not response.Success or not response.Body or response.Body == "" then
        error("download failed")
    end

    local raw = json_decode(response.Body)
    response = nil

    if type(raw) ~= "table" or type(raw.Classes) ~= "table" then
        error("invalid dump")
    end

    local compact = ApiDump.compact(raw)
    raw = nil
    ApiDump.classes = compact

    if type(writefile) == "function" then
        pcall(writefile, API_DUMP_FILE, json_encode(compact))
    end
end

function ApiDump.ensure()
    if ApiDump.classes or ApiDump.loading or ApiDump.failed then return end
    if not UI.settings.apiDump then return end

    ApiDump.loading = true
    ExplorerUI.setStatus("loading API dump ...", false)

    task.spawn(function()
        local ok = pcall(ApiDump.fetch)
        ApiDump.loading = false

        if ok and ApiDump.classes then
            ExplorerUI.setStatus("API dump loaded", false)
            ExplorerUI.refreshProperties()
        else
            ApiDump.failed = true
            ExplorerUI.setStatus("API dump unavailable, using built-in list", true)
        end
    end)
end

function ExplorerUI.buildSpec(inst)
    local out, seen = {}, {}

    local function add(p)
        if seen[p.name] then return end
        seen[p.name] = true

        local ok, value = readProp(inst, p)
        if ok then
            out[#out + 1] = { name = p.name, type = p.type, ro = p.ro, enum = p.enum, value = value }
        end
    end

    local chain = {}
    local dump = ApiDump.classes

    if dump then
        local okClass, className = pcall(function() return inst.ClassName end)
        local cur = okClass and className or nil

        while cur and dump[cur] do
            chain[#chain + 1] = dump[cur]
            cur = dump[cur].s
        end
    end

    if #chain > 0 then
        add({ name = "Name", type = "string" })
        add({ name = "ClassName", type = "string", ro = true })
        add({ name = "Parent", type = "ref", ro = true })

        for _, class in ipairs(chain) do
            for _, p in ipairs(class.p) do
                add({ name = p.n, type = p.t, ro = p.ro, enum = p.e })
            end
        end
    else
        for _, group in ipairs(PROP_GROUPS) do
            local okIs, isA = pcall(inst.IsA, inst, group.class)

            if okIs and isA then
                for _, p in ipairs(group.props) do
                    add(p)
                end
            end
        end
    end

    local okA, attrs = pcall(inst.GetAttributes, inst)
    if okA and type(attrs) == "table" then
        local names = {}
        for k in pairs(attrs) do names[#names + 1] = k end
        table.sort(names)

        for _, k in ipairs(names) do
            local v = attrs[k]
            local ty = ATTR_TYPES[typeName(v)]
            out[#out + 1] = {
                name = k, type = ty or "ro", ro = ty == nil,
                attr = true, value = v, label = "@" .. k,
            }
        end
    end

    return out
end

local function formatValue(p)
    local v = p.value

    if p.type == "enum" then
        if v == nil then return "nil" end
        local ok, name = pcall(function() return v.Name end)
        return ok and tostring(name) or tostring(v)
    end

    if p.type == "ref" or p.type == "ro" then
        if v == nil then return "nil" end
        return valueText(v)
    end

    if v == nil then return "nil" end

    local handler = PT[p.type]
    if handler then
        local ok, s = pcall(handler.fmt, v)
        if ok then return s end
    end

    return tostring(v)
end

function ExplorerUI.setStatus(text, isError)
    if not ExplorerUI.status then return end
    ExplorerUI.status.Text = tostring(text)
    ExplorerUI.status.TextColor3 = isError and COLOR_ERR or COLOR_OK
end

function ExplorerUI.commitValue(p, value)
    local inst = ExplorerUI.selected
    if not inst then return end

    local ok, err

    if p.attr then
        ok, err = pcall(function() inst:SetAttribute(p.name, value) end)
    else
        ok, err = pcall(function() inst[p.name] = value end)
        if not ok and type(sethiddenproperty) == "function" then
            ok, err = pcall(sethiddenproperty, inst, p.name, value)
        end
    end

    if ok then
        ExplorerUI.setStatus(p.name .. " set", false)
    else
        ExplorerUI.setStatus(p.name .. ": " .. trim(tostring(err), 80), true)
    end

    ExplorerUI.refreshProperties()

    if ok and p.name == "Name" then
        ExplorerUI.dirty = true
        ExplorerUI.tick()
    end
end

function ExplorerUI.commit(p, text)
    local value, err

    if p.type == "enum" then
        value, err = parseEnum(p.enum, text)
    else
        local handler = PT[p.type]
        if not handler then
            ExplorerUI.setStatus(p.name .. ": not editable", true)
            ExplorerUI.refreshProperties()
            return
        end
        value, err = handler.parse(text, p.value)
    end

    if value == nil then
        ExplorerUI.setStatus(p.name .. ": " .. tostring(err or "invalid"), true)
        ExplorerUI.refreshProperties()
        return
    end

    ExplorerUI.commitValue(p, value)
end

function ExplorerUI.ensurePropRows(count)
    for i = #ExplorerUI.propRows + 1, count do
        local frame = mk("Frame", {
            Size = UDim2.new(1, -4, 0, 20),
            BackgroundColor3 = Color3.fromRGB(24, 25, 30),
            BackgroundTransparency = 0.5,
            BorderSizePixel = 0,
            LayoutOrder = i,
            Visible = false,
        }, ExplorerUI.propScroll)

        local nameLabel = mk("TextLabel", {
            BackgroundTransparency = 1,
            Size = UDim2.new(0.42, -4, 1, 0),
            Position = UDim2.fromOffset(4, 0),
            Font = Enum.Font.Code,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextColor3 = Color3.fromRGB(205, 212, 225),
            Text = "",
        }, frame)

        local box = mk("TextBox", {
            Size = UDim2.new(0.58, -2, 1, -2),
            Position = UDim2.new(0.42, 0, 0, 1),
            BackgroundColor3 = Color3.fromRGB(38, 40, 50),
            BorderSizePixel = 0,
            Font = Enum.Font.Code,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextColor3 = Color3.fromRGB(225, 230, 240),
            ClearTextOnFocus = false,
            Text = "",
        }, frame)

        local btn = mk("TextButton", {
            Size = UDim2.new(0.58, -2, 1, -2),
            Position = UDim2.new(0.42, 0, 0, 1),
            BackgroundColor3 = Color3.fromRGB(38, 40, 50),
            BorderSizePixel = 0,
            Font = Enum.Font.Code,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextColor3 = Color3.fromRGB(225, 230, 240),
            Text = "",
            Visible = false,
        }, frame)

        local row = { frame = frame, name = nameLabel, box = box, btn = btn, shown = "" }
        local index = i

        box.FocusLost:Connect(function()
            local p = ExplorerUI.propSpec[index]
            if not p or p.ro then return end
            if box.Text == row.shown then return end
            ExplorerUI.commit(p, box.Text)
        end)

        btn.MouseButton1Click:Connect(function()
            local p = ExplorerUI.propSpec[index]
            if not p or p.ro then return end
            ExplorerUI.commitValue(p, not p.value)
        end)

        ExplorerUI.propRows[i] = row
    end
end

function ExplorerUI.refreshProperties()
    if not ExplorerUI.built then return end

    local inst = ExplorerUI.selected

    if not inst then
        ExplorerUI.propTitle.Text = "no selection"
        ExplorerUI.propPath.Text = ""
        ExplorerUI.propSpec = {}
        for _, row in ipairs(ExplorerUI.propRows) do row.frame.Visible = false end
        return
    end

    local okTitle, title = pcall(function() return inst.Name .. "  [" .. inst.ClassName .. "]" end)
    local okPath, path = pcall(function() return inst:GetFullName() end)

    ExplorerUI.propTitle.Text = okTitle and title or "(unavailable)"
    ExplorerUI.propPath.Text = okPath and path or ""

    ApiDump.ensure()

    local spec = ExplorerUI.buildSpec(inst)
    ExplorerUI.propSpec = spec
    ExplorerUI.ensurePropRows(#spec)

    for i = 1, #ExplorerUI.propRows do
        local row = ExplorerUI.propRows[i]
        local p = spec[i]

        if not p then
            row.frame.Visible = false
        else
            row.frame.Visible = true
            row.name.Text = p.label or p.name
            row.name.TextColor3 = p.ro and COLOR_DIM or Color3.fromRGB(205, 212, 225)

            if p.type == "bool" then
                row.box.Visible = false
                row.btn.Visible = true
                row.btn.Text = p.value and "[x] true" or "[ ] false"
                row.btn.TextColor3 = p.ro and COLOR_DIM or Color3.fromRGB(225, 230, 240)
            else
                row.btn.Visible = false
                row.box.Visible = true
                row.box.TextEditable = not p.ro
                row.box.TextColor3 = p.ro and COLOR_DIM or Color3.fromRGB(225, 230, 240)

                if not row.box:IsFocused() then
                    local text = formatValue(p)
                    row.box.Text = text
                    row.shown = text
                end
            end
        end
    end
end

local function classColorRaw(inst)
    if inst:IsA("LuaSourceContainer") then return Color3.fromRGB(255, 214, 130) end
    if inst:IsA("RemoteEvent") or inst:IsA("RemoteFunction") or inst:IsA("UnreliableRemoteEvent")
        or inst:IsA("BindableEvent") or inst:IsA("BindableFunction") then
        return Color3.fromRGB(255, 160, 160)
    end
    if inst:IsA("BasePart") then return Color3.fromRGB(205, 212, 225) end
    if inst:IsA("Model") then return Color3.fromRGB(165, 225, 170) end
    if inst:IsA("GuiObject") or inst:IsA("LayerCollector") then return Color3.fromRGB(195, 175, 245) end
    if inst:IsA("Folder") then return Color3.fromRGB(230, 205, 150) end
    if inst:IsA("ValueBase") then return Color3.fromRGB(150, 215, 235) end
    return Color3.fromRGB(190, 198, 210)
end

local function classColor(inst)
    local ok, color = pcall(classColorRaw, inst)
    return ok and color or Color3.fromRGB(190, 198, 210)
end

local ICON_COLOR = {
    script = Color3.fromRGB(255, 214, 130), remote = Color3.fromRGB(255, 160, 160),
    bindable = Color3.fromRGB(255, 190, 130), model = Color3.fromRGB(165, 225, 170),
    folder = Color3.fromRGB(230, 205, 150), part = Color3.fromRGB(205, 212, 225),
    gui = Color3.fromRGB(195, 175, 245), value = Color3.fromRGB(150, 215, 235),
    light = Color3.fromRGB(255, 240, 170), fx = Color3.fromRGB(240, 170, 220),
    service = Color3.fromRGB(140, 190, 255), actor = Color3.fromRGB(130, 220, 210),
    other = Color3.fromRGB(190, 198, 210),
}

local ICON_EXACT = {
    Script = { "S", "script" }, LocalScript = { "LS", "script" }, ModuleScript = { "MS", "script" },
    RemoteEvent = { "RE", "remote" }, RemoteFunction = { "RF", "remote" }, UnreliableRemoteEvent = { "UR", "remote" },
    BindableEvent = { "BE", "bindable" }, BindableFunction = { "BF", "bindable" },
    Model = { "M", "model" }, Folder = { "F", "folder" }, Configuration = { "CF", "folder" },
    Part = { "P", "part" }, MeshPart = { "MP", "part" }, UnionOperation = { "UN", "part" },
    SpawnLocation = { "SP", "part" }, Seat = { "ST", "part" }, Terrain = { "TR", "part" },
    Attachment = { "AT", "part" }, Decal = { "DC", "part" }, Texture = { "TX", "part" },
    Humanoid = { "H", "actor" }, Camera = { "C", "actor" }, Player = { "PL", "actor" },
    Team = { "TM", "actor" }, Tool = { "TL", "actor" }, Accessory = { "AC", "actor" },
    Sound = { "SN", "fx" }, Animation = { "AN", "fx" }, Animator = { "AN", "fx" },
    Atmosphere = { "AM", "fx" }, Sky = { "SK", "fx" }, Highlight = { "HL", "fx" },
    ParticleEmitter = { "PE", "fx" }, Beam = { "BM", "fx" }, Trail = { "TA", "fx" },
    ProximityPrompt = { "PP", "bindable" }, ClickDetector = { "CD", "bindable" },
    Frame = { "FR", "gui" }, TextLabel = { "T", "gui" }, TextButton = { "TB", "gui" }, TextBox = { "TI", "gui" },
    ImageLabel = { "I", "gui" }, ImageButton = { "IB", "gui" }, ScrollingFrame = { "SF", "gui" },
    ScreenGui = { "SG", "gui" }, BillboardGui = { "BG", "gui" }, SurfaceGui = { "SU", "gui" },
    ViewportFrame = { "VF", "gui" },
}

local ICON_BASES = {
    { "BaseScript", "S", "script" }, { "BasePart", "P", "part" }, { "Light", "LI", "light" },
    { "ValueBase", "V", "value" }, { "GuiObject", "G", "gui" }, { "LayerCollector", "SG", "gui" },
    { "Constraint", "CN", "part" }, { "JointInstance", "JN", "part" }, { "PostEffect", "FX", "fx" },
}

local iconCache = {}

local function iconFor(inst)
    local okParent, parent = pcall(function() return inst.Parent end)
    if okParent and parent == game then return "@", ICON_COLOR.service end

    local className = inst.ClassName
    local cached = iconCache[className]
    if cached then return cached[1], cached[2] end

    local letter, color
    local exact = ICON_EXACT[className]

    if exact then
        letter, color = exact[1], ICON_COLOR[exact[2]]
    else
        letter, color = className:sub(1, 1):upper(), ICON_COLOR.other

        for _, base in ipairs(ICON_BASES) do
            local ok, isA = pcall(inst.IsA, inst, base[1])
            if ok and isA then
                letter, color = base[2], ICON_COLOR[base[3]]
                break
            end
        end
    end

    iconCache[className] = { letter, color }
    return letter, color
end

local function kidsOf(inst)
    local ok, kids = pcall(inst.GetChildren, inst)
    return ok and kids or {}
end

function ExplorerUI.rebuild()
    local nodes = {}
    local maxNodes = 8000
    local maxKids = 500

    local function walk(inst, depth)
        if #nodes >= maxNodes then return end

        local kids = kidsOf(inst)
        local open = ExplorerUI.expanded[inst] == true

        nodes[#nodes + 1] = { inst = inst, depth = depth, childCount = #kids, expanded = open }

        if not open then return end

        for index, child in ipairs(kids) do
            if index > maxKids then
                nodes[#nodes + 1] = { pseudo = "(+" .. (#kids - maxKids) .. " more)", depth = depth + 1 }
                break
            end
            walk(child, depth + 1)
            if #nodes >= maxNodes then break end
        end
    end

    local services = kidsOf(game)
    table.sort(services, function(a, b) return a.Name:lower() < b.Name:lower() end)

    for _, service in ipairs(services) do
        walk(service, 0)
        if #nodes >= maxNodes then break end
    end

    ExplorerUI.nodes = nodes
end

function ExplorerUI.search()
    local needle = ExplorerUI.filterName
    local classNeedle = ExplorerUI.filterClass
    local nodes = {}

    local ok, all = pcall(game.GetDescendants, game)
    if ok then
        for _, inst in ipairs(all) do
            local okName = needle == "" or inst.Name:lower():find(needle, 1, true) ~= nil
            local okClass = classNeedle == "" or inst.ClassName:lower():find(classNeedle, 1, true) ~= nil

            if okName and okClass then
                nodes[#nodes + 1] = { inst = inst, depth = 0, childCount = 0, search = true }
                if #nodes >= 400 then break end
            end
        end
    end

    ExplorerUI.nodes = nodes
end

function ExplorerUI.ensureRows(count)
    for i = #ExplorerUI.rows + 1, math.min(count, EXPLORER_MAX_ROWS) do
        local row = mk("TextButton", {
            Name = "Node" .. i,
            Size = UDim2.new(1, 0, 0, EXPLORER_ROW),
            BackgroundColor3 = Color3.fromRGB(24, 25, 30),
            BackgroundTransparency = 0.65,
            BorderSizePixel = 0,
            AutoButtonColor = false,
            Text = "",
            Visible = false,
        }, ExplorerUI.scroll)

        ExplorerUI.rowArrow[i] = mk("TextLabel", {
            BackgroundTransparency = 1,
            Size = UDim2.fromOffset(12, EXPLORER_ROW),
            Font = Enum.Font.Code,
            TextSize = 11,
            TextColor3 = COLOR_DIM,
            Text = "",
        }, row)

        ExplorerUI.rowIcon[i] = mk("TextLabel", {
            Size = UDim2.fromOffset(18, 14),
            BorderSizePixel = 0,
            Font = Enum.Font.GothamBold,
            TextSize = 9,
            Text = "",
        }, row)

        ExplorerUI.rowName[i] = mk("TextLabel", {
            BackgroundTransparency = 1,
            Size = UDim2.new(1, -118, 1, 0),
            Position = UDim2.fromOffset(4, 0),
            Font = Enum.Font.Code,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextColor3 = Color3.fromRGB(200, 208, 220),
            Text = "",
        }, row)

        ExplorerUI.rowCls[i] = mk("TextLabel", {
            BackgroundTransparency = 1,
            Size = UDim2.new(0, 100, 1, 0),
            Position = UDim2.new(1, -102, 0, 0),
            Font = Enum.Font.Code,
            TextSize = 10,
            TextXAlignment = Enum.TextXAlignment.Right,
            TextTruncate = Enum.TextTruncate.AtEnd,
            TextColor3 = Color3.fromRGB(110, 118, 132),
            Text = "",
        }, row)

        local index = i
        row.InputBegan:Connect(function(input)
            if isPress(input) then
                ExplorerUI.onRow(index, input.Position.X - row.AbsolutePosition.X)
            elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
                ExplorerUI.onRowRight(index, input.Position.X - row.AbsolutePosition.X, row)
            end
        end)

        ExplorerUI.rows[i] = row
    end
end

function ExplorerUI.render()
    if not ExplorerUI.built then return end

    local nodes = ExplorerUI.nodes
    local scroll = ExplorerUI.scroll

    local needed = math.max(30, math.ceil(scroll.AbsoluteSize.Y / EXPLORER_ROW) + 2)
    ExplorerUI.ensureRows(needed)

    scroll.CanvasSize = UDim2.new(0, 0, 0, #nodes * EXPLORER_ROW)

    local first = math.floor(scroll.CanvasPosition.Y / EXPLORER_ROW) + 1

    for i = 1, #ExplorerUI.rows do
        local row = ExplorerUI.rows[i]
        local node = nodes[first + i - 1]
        ExplorerUI.rowNode[i] = node

        if not node then
            row.Visible = false
        else
            row.Visible = true
            row.Position = UDim2.fromOffset(0, (first + i - 2) * EXPLORER_ROW)

            local arrowLabel = ExplorerUI.rowArrow[i]
            local iconLabel = ExplorerUI.rowIcon[i]
            local nameLabel = ExplorerUI.rowName[i]
            local clsLabel = ExplorerUI.rowCls[i]

            local baseX = 2 + node.depth * EXPLORER_INDENT
            arrowLabel.Position = UDim2.fromOffset(baseX, 0)

            if node.pseudo then
                iconLabel.Visible = false
                arrowLabel.Text = ""
                nameLabel.Position = UDim2.fromOffset(baseX + 14, 0)
                nameLabel.Size = UDim2.new(1, -(baseX + 118), 1, 0)
                nameLabel.Text = node.pseudo
                nameLabel.TextColor3 = COLOR_DIM
                clsLabel.Text = ""
                row.BackgroundTransparency = 0.8
            else
                local inst = node.inst

                if node.search or node.childCount == 0 then
                    arrowLabel.Text = ""
                else
                    arrowLabel.Text = node.expanded and "v" or ">"
                end

                local letter, color = iconFor(inst)
                iconLabel.Visible = true
                iconLabel.Position = UDim2.fromOffset(baseX + 13, 2)
                iconLabel.Text = letter
                iconLabel.TextColor3 = color
                iconLabel.BackgroundColor3 = Color3.new(color.R * 0.3, color.G * 0.3, color.B * 0.3)

                nameLabel.Position = UDim2.fromOffset(baseX + 34, 0)
                nameLabel.Size = UDim2.new(1, -(baseX + 138), 1, 0)
                nameLabel.Text = inst.Name
                nameLabel.TextColor3 = classColor(inst)
                clsLabel.Text = inst.ClassName

                if inst == ExplorerUI.selected then
                    row.BackgroundColor3 = Color3.fromRGB(52, 60, 84)
                    row.BackgroundTransparency = 0
                else
                    row.BackgroundColor3 = Color3.fromRGB(24, 25, 30)
                    row.BackgroundTransparency = 0.65
                end
            end
        end
    end
end

function ExplorerUI.toggle(inst)
    ExplorerUI.expanded[inst] = not (ExplorerUI.expanded[inst] == true)
    ExplorerUI.dirty = true
    ExplorerUI.tick()
end

function ExplorerUI.select(inst)
    ExplorerUI.selected = inst
    ExplorerUI.setStatus("", false)
    ExplorerUI.refreshProperties()
    ExplorerUI.render()
end

function ExplorerUI.onRow(index, x)
    local node = ExplorerUI.rowNode[index]
    if not node or node.pseudo then return end

    local inst = node.inst
    local now = os.clock()
    local double = ExplorerUI.lastClick.inst == inst and (now - ExplorerUI.lastClick.t) < 0.4
    ExplorerUI.lastClick = { inst = inst, t = now }

    local arrowZone = 2 + node.depth * EXPLORER_INDENT + 14

    if not node.search and node.childCount > 0 and x <= arrowZone and not double then
        ExplorerUI.lastClick = { t = 0 }
        ExplorerUI.toggle(inst)
        return
    end

    ExplorerUI.select(inst)

    if double then
        ExplorerUI.lastClick = { t = 0 }

        local okScript, isScript = pcall(inst.IsA, inst, "LuaSourceContainer")
        if okScript and isScript then
            ScriptUI.open(inst)
        elseif not node.search and node.childCount > 0 then
            ExplorerUI.toggle(inst)
        end
    end
end

local function worldPosition(inst)
    local ok, pos = pcall(function()
        if inst:IsA("BasePart") then return inst.Position end
        if inst:IsA("Model") then return inst:GetPivot().Position end
        if inst:IsA("Attachment") then return inst.WorldPosition end
        return nil
    end)
    return ok and pos or nil
end

function ExplorerUI.hideMenu()
    if ExplorerUI.menu then ExplorerUI.menu.Visible = false end
end

function ExplorerUI.teleportTo(pos)
    local lp = Players.LocalPlayer
    local hrp = lp and lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")

    if not hrp then
        ExplorerUI.setStatus("no HumanoidRootPart", true)
        return
    end

    hrp.CFrame = CFrame.new(pos + Vector3.new(0, 5, 0))
    ExplorerUI.setStatus("teleported", false)
end

function ExplorerUI.openInSpy(inst)
    pcall(SpyUI.build)
    if not SpyUI.win then return end

    SpyUI.win.main.Visible = true
    SpyUI.win.front()

    local log = Spy.logs.out[inst] or Spy.logs["in"][inst]

    if log then
        SpyUI.dir = log.dir
        SpyUI.paintTabs()
        SpyUI.selectLog(log)
    else
        ExplorerUI.setStatus("no calls recorded for this remote yet", true)
    end
end

function ExplorerUI.saveInstance(inst)
    if type(saveinstance) ~= "function" then
        ExplorerUI.setStatus("saveinstance is not available in this executor", true)
        return
    end

    local safe = tostring(inst.Name):gsub("[^%w_%-]", "_")
    local file = "hinoki_" .. safe .. ".rbxlx"
    ExplorerUI.setStatus("saving " .. file .. " ...", false)

    task.spawn(function()
        local attempts = {
            function()
                return saveinstance({
                    Object = inst, ExtraInstances = { inst }, Mode = "invalid", mode = "invalid",
                    FilePath = file, FileName = file, DecompileTimeout = 10,
                })
            end,
            function() return saveinstance(inst, file) end,
            function() return saveinstance({ Object = inst, FileName = file }) end,
        }

        local ok, err
        for _, attempt in ipairs(attempts) do
            ok, err = pcall(attempt)
            if ok then break end
        end

        if ok then
            ExplorerUI.setStatus("saved " .. file, false)
        else
            ExplorerUI.setStatus("saveinstance failed: " .. trim(tostring(err), 70), true)
        end
    end)
end

function ExplorerUI.menuItems(inst, node)
    local items = {}

    local function add(label, fn)
        items[#items + 1] = { label = label, fn = fn }
    end

    local function isA(class)
        local ok, result = pcall(inst.IsA, inst, class)
        return ok and result
    end

    if not node.search and node.childCount > 0 then
        add(node.expanded and "Collapse" or "Expand", function() ExplorerUI.toggle(inst) end)
    end

    if isA("LuaSourceContainer") then
        add("View script", function() ScriptUI.open(inst) end)
    end

    if isA("RemoteEvent") or isA("RemoteFunction") or isA("UnreliableRemoteEvent") then
        add("Open in Spy", function() ExplorerUI.openInSpy(inst) end)
        add("Copy remote code", function()
            local call = isA("RemoteFunction") and "local result = remote:InvokeServer()" or "remote:FireServer()"
            local code = "local remote = " .. pathExpr(inst) .. "\n" .. call
            ExplorerUI.setStatus(copyText(code) and "code copied" or "setclipboard not available", false)
        end)
    end

    local pos = worldPosition(inst)
    if pos then
        add("Teleport to", function() ExplorerUI.teleportTo(pos) end)
    end

    add("Copy path", function()
        ExplorerUI.setStatus(copyText(inst:GetFullName()) and "path copied" or "setclipboard not available", false)
    end)

    add("Copy Lua path", function()
        ExplorerUI.setStatus(copyText(pathExpr(inst)) and "Lua path copied" or "setclipboard not available", false)
    end)

    add("Copy (clone)", function()
        local ok, clone = pcall(function() return inst:Clone() end)
        if ok and clone then
            if ExplorerUI.clip then ExplorerUI.clip:Destroy() end
            ExplorerUI.clip = clone
            ExplorerUI.setStatus("copied to clipboard", false)
        else
            ExplorerUI.setStatus("instance cannot be cloned", true)
        end
    end)

    if ExplorerUI.clip then
        add("Paste into", function()
            local clone = ExplorerUI.clip:Clone()
            clone.Parent = inst
            ExplorerUI.dirty = true
            ExplorerUI.setStatus("pasted", false)
        end)
    end

    add("Duplicate", function()
        local clone = inst:Clone()
        clone.Parent = inst.Parent
        ExplorerUI.dirty = true
        ExplorerUI.setStatus("duplicated", false)
    end)

    add("Group (Model)", function()
        local model = Instance.new("Model")
        model.Name = "Model"
        model.Parent = inst.Parent
        inst.Parent = model
        ExplorerUI.dirty = true
    end)

    if isA("Model") or isA("Folder") then
        add("Ungroup", function()
            local parent = inst.Parent
            for _, child in ipairs(inst:GetChildren()) do child.Parent = parent end
            inst:Destroy()
            ExplorerUI.selected = nil
            ExplorerUI.dirty = true
            ExplorerUI.refreshProperties()
        end)
    end

    add("Select parent", function()
        local parent = inst.Parent
        if parent and parent ~= game then ExplorerUI.reveal(parent) end
    end)

    add("Save instance", function() ExplorerUI.saveInstance(inst) end)

    add("Delete", function()
        inst:Destroy()
        ExplorerUI.selected = nil
        ExplorerUI.dirty = true
        ExplorerUI.setStatus("deleted (local)", false)
        ExplorerUI.refreshProperties()
        ExplorerUI.tick()
    end)

    return items
end

function ExplorerUI.showMenu(node, px, py)
    local items = ExplorerUI.menuItems(node.inst, node)
    local menu = ExplorerUI.menu
    local buttons = ExplorerUI.menuButtons

    for i = #buttons + 1, #items do
        local b = mk("TextButton", {
            Size = UDim2.new(1, 0, 0, 20),
            BackgroundColor3 = Color3.fromRGB(30, 32, 40),
            BorderSizePixel = 0,
            AutoButtonColor = true,
            Font = Enum.Font.Gotham,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextColor3 = Color3.fromRGB(225, 228, 238),
            Text = "",
            LayoutOrder = i,
            ZIndex = 41,
        }, menu)

        local index = i
        b.MouseButton1Click:Connect(function()
            local item = ExplorerUI.menuActions[index]
            ExplorerUI.hideMenu()

            if item then
                local ok, err = pcall(item.fn)
                if not ok then
                    ExplorerUI.setStatus(trim(tostring(err), 80), true)
                end
            end
        end)

        buttons[i] = b
    end

    ExplorerUI.menuActions = items

    for i, b in ipairs(buttons) do
        local item = items[i]
        b.Visible = item ~= nil
        if item then b.Text = "  " .. item.label end
    end

    local mainSize = ExplorerUI.win.main.AbsoluteSize
    local height = #items * 20 + 4

    menu.Size = UDim2.fromOffset(190, height)
    menu.Position = UDim2.fromOffset(
        math.clamp(px, 0, math.max(0, mainSize.X - 194)),
        math.clamp(py, 28, math.max(28, mainSize.Y - height - 4))
    )
    menu.Visible = true
end

function ExplorerUI.onRowRight(index, x, row)
    local node = ExplorerUI.rowNode[index]
    if not node or node.pseudo then return end

    ExplorerUI.select(node.inst)

    local main = ExplorerUI.win.main
    local px = row.AbsolutePosition.X - main.AbsolutePosition.X + x
    local py = row.AbsolutePosition.Y - main.AbsolutePosition.Y + EXPLORER_ROW

    ExplorerUI.showMenu(node, px, py)
end

function ExplorerUI.reveal(inst)
    pcall(ExplorerUI.build)
    if not ExplorerUI.built or not inst then return end

    ExplorerUI.win.main.Visible = true
    ExplorerUI.win.front()

    ExplorerUI.nameBox.Text = ""
    ExplorerUI.classBox.Text = ""
    ExplorerUI.filterName = ""
    ExplorerUI.filterClass = ""

    local cur = inst.Parent
    while cur and cur ~= game do
        ExplorerUI.expanded[cur] = true
        cur = cur.Parent
    end

    ExplorerUI.selected = inst
    ExplorerUI.dirty = false
    ExplorerUI.rebuild()
    ExplorerUI.render()

    for i, node in ipairs(ExplorerUI.nodes) do
        if node.inst == inst then
            ExplorerUI.scroll.CanvasPosition = Vector2.new(0, math.max(0, (i - 4) * EXPLORER_ROW))
            break
        end
    end

    ExplorerUI.render()
    ExplorerUI.refreshProperties()
end

function ExplorerUI.tick()
    if not ExplorerUI.built or not ExplorerUI.win.main.Visible then return end

    local searching = ExplorerUI.filterName ~= "" or ExplorerUI.filterClass ~= ""
    local now = os.clock()
    local need = false

    if ExplorerUI.dirty then
        need = true
    elseif ExplorerUI.liveDirty and not searching and (now - ExplorerUI.lastRebuild) > 0.8 then
        need = true
    end

    if not need then return end

    ExplorerUI.dirty = false
    ExplorerUI.liveDirty = false
    ExplorerUI.lastRebuild = now

    if searching then
        ExplorerUI.search()
    else
        ExplorerUI.rebuild()
    end

    ExplorerUI.render()
    ExplorerUI.lastRender = now
end

function ExplorerUI.askAI()
    local inst = ExplorerUI.selected
    if not inst then
        ExplorerUI.setStatus("nothing selected", true)
        return
    end

    if ExplorerUI.aiBusy then
        ExplorerUI.setStatus("AI request already running", true)
        return
    end

    ExplorerUI.aiBusy = true
    ExplorerUI.setStatus("asking AI ...", false)

    task.spawn(function()
        local ok, err = pcall(function()
            local okPath, path = pcall(function() return inst:GetFullName() end)
            path = okPath and path or tostring(inst)

            local okScript, isScript = pcall(inst.IsA, inst, "LuaSourceContainer")
            local prompt

            if okScript and isScript then
                local okSrc, src = pcall(Decompiler.getSource, inst)

                prompt = "Roblox script: " .. path .. " (" .. inst.ClassName .. ")\n"
                if okSrc and src then
                    prompt = prompt .. "Decompiled source:\n" .. trim(src, 12000)
                else
                    prompt = prompt .. "The source could not be decompiled."
                end
                prompt = prompt .. "\n\nQuestion: What does this script do? Summarize its purpose, main functions, and any remotes or services it uses."
            else
                local names = {}
                for index, child in ipairs(kidsOf(inst)) do
                    if index > 15 then break end
                    names[#names + 1] = child.Name .. " [" .. child.ClassName .. "]"
                end

                local props = {}
                for index, p in ipairs(ExplorerUI.buildSpec(inst)) do
                    if index > 20 then break end
                    props[#props + 1] = (p.label or p.name) .. " = " .. formatValue(p)
                end

                prompt = "Roblox instance: " .. path .. " (" .. inst.ClassName .. ")\n"
                    .. "Children: " .. (#names > 0 and table.concat(names, ", ") or "(none)") .. "\n"
                    .. "Properties:\n" .. table.concat(props, "\n")
                    .. "\n\nQuestion: What is this instance and what is it typically used for?"
            end

            local reply, reason = UI.askAI(prompt, UI.analysisSystem, {}, "explorer")

            if not reply then
                ExplorerUI.setStatus("AI: " .. tostring(reason), true)
                return
            end

            ExplorerUI.setStatus("AI answer ready", false)
            AIUI.show("AI: " .. inst.Name, wrapText(reply, 100))
        end)

        ExplorerUI.aiBusy = false
        if not ok then ExplorerUI.setStatus("AI error: " .. trim(tostring(err), 80), true) end
    end)
end

function ExplorerUI.build()
    if ExplorerUI.built then return end

    local win = makeWindow("HinokiExplorer", "HINOKI  •  Explorer", 780, 500, 120, 120, 600, 380)
    if not win then return end

    ExplorerUI.win = win
    local main = win.main

    local bar = mk("Frame", {
        Size = UDim2.new(1, 0, 0, 28),
        Position = UDim2.fromOffset(0, 26),
        BackgroundColor3 = Color3.fromRGB(28, 30, 36),
        BorderSizePixel = 0,
    }, main)

    ExplorerUI.nameBox = smallBox(bar, "Name", 6, 130)
    ExplorerUI.nameBox:GetPropertyChangedSignal("Text"):Connect(function()
        ExplorerUI.filterName = ExplorerUI.nameBox.Text:lower()
        ExplorerUI.dirty = true
    end)

    ExplorerUI.classBox = smallBox(bar, "ClassName", 142, 110)
    ExplorerUI.classBox:GetPropertyChangedSignal("Text"):Connect(function()
        ExplorerUI.filterClass = ExplorerUI.classBox.Text:lower()
        ExplorerUI.dirty = true
    end)

    toolButton(bar, "Refresh", 258, 56, function()
        ExplorerUI.dirty = true
        ExplorerUI.refreshProperties()
        ExplorerUI.tick()
    end)

    toolButton(bar, "Clear", 320, 46, function()
        ExplorerUI.nameBox.Text = ""
        ExplorerUI.classBox.Text = ""
        ExplorerUI.filterName = ""
        ExplorerUI.filterClass = ""
        ExplorerUI.dirty = true
        ExplorerUI.tick()
    end)

    toolButton(bar, "Path", 372, 46, function()
        local inst = ExplorerUI.selected
        if not inst then return end

        local ok, full = pcall(function() return inst:GetFullName() end)
        if ok and copyText(full) then
            ExplorerUI.setStatus("path copied", false)
        else
            ExplorerUI.setStatus(ok and full or "path not readable", not ok)
        end
    end)

    toolButton(bar, "Script", 424, 52, function()
        local inst = ExplorerUI.selected
        if not inst then
            ExplorerUI.setStatus("nothing selected", true)
            return
        end

        local ok, isScript = pcall(inst.IsA, inst, "LuaSourceContainer")
        if ok and isScript then
            ScriptUI.open(inst)
        else
            ExplorerUI.setStatus("selection is not a script", true)
        end
    end)

    toolButton(bar, "Delete", 482, 56, function()
        local inst = ExplorerUI.selected
        if not inst then return end

        local ok, err = pcall(function() inst:Destroy() end)
        if ok then
            ExplorerUI.selected = nil
            ExplorerUI.setStatus("deleted (local)", false)
            ExplorerUI.dirty = true
            ExplorerUI.refreshProperties()
            ExplorerUI.tick()
        else
            ExplorerUI.setStatus(trim(tostring(err), 80), true)
        end
    end)

    toolButton(bar, "AI", 544, 36, ExplorerUI.askAI)

    local treeFrame = mk("Frame", {
        Size = UDim2.new(0.54, -9, 1, -64),
        Position = UDim2.fromOffset(6, 58),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, main)

    ExplorerUI.scroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, -8, 1, -8),
        Position = UDim2.fromOffset(4, 4),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 6,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        ScrollingDirection = Enum.ScrollingDirection.Y,
    }, treeFrame)

    ExplorerUI.scroll:GetPropertyChangedSignal("CanvasPosition"):Connect(ExplorerUI.render)
    ExplorerUI.scroll:GetPropertyChangedSignal("AbsoluteSize"):Connect(ExplorerUI.render)

    local propFrame = mk("Frame", {
        Size = UDim2.new(0.46, -9, 1, -64),
        Position = UDim2.new(0.54, 3, 0, 58),
        BackgroundColor3 = Color3.fromRGB(18, 19, 23),
        BorderSizePixel = 0,
    }, main)

    ExplorerUI.propTitle = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 16),
        Position = UDim2.fromOffset(4, 2),
        Font = Enum.Font.GothamBold,
        TextSize = 11,
        TextColor3 = Color3.fromRGB(220, 225, 235),
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "no selection",
    }, propFrame)

    ExplorerUI.propPath = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 13),
        Position = UDim2.fromOffset(4, 18),
        Font = Enum.Font.Code,
        TextSize = 10,
        TextColor3 = COLOR_DIM,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "",
    }, propFrame)

    ExplorerUI.status = mk("TextLabel", {
        BackgroundTransparency = 1,
        Size = UDim2.new(1, -8, 0, 13),
        Position = UDim2.fromOffset(4, 31),
        Font = Enum.Font.Code,
        TextSize = 10,
        TextColor3 = COLOR_OK,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "",
    }, propFrame)

    ExplorerUI.propScroll = mk("ScrollingFrame", {
        Size = UDim2.new(1, -8, 1, -50),
        Position = UDim2.fromOffset(4, 46),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, propFrame)

    mk("UIListLayout", {
        Padding = UDim.new(0, 1),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, ExplorerUI.propScroll)

    -- live updates: only set a flag, the work happens in the timer
    track(game.DescendantAdded:Connect(function()
        ExplorerUI.liveDirty = true
    end))

    track(game.DescendantRemoving:Connect(function()
        ExplorerUI.liveDirty = true
    end))

    ExplorerUI.menu = mk("Frame", {
        Size = UDim2.fromOffset(190, 24),
        BackgroundColor3 = Color3.fromRGB(30, 32, 40),
        BorderSizePixel = 1,
        BorderColor3 = Color3.fromRGB(60, 64, 80),
        Active = true,
        Visible = false,
        ZIndex = 40,
    }, main)

    mk("UIListLayout", {
        Padding = UDim.new(0, 0),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, ExplorerUI.menu)

    mk("UIPadding", {
        PaddingTop = UDim.new(0, 2),
        PaddingBottom = UDim.new(0, 2),
    }, ExplorerUI.menu)

    -- global (not scoped to `main`), because a click that lands on a button
    -- or row elsewhere in the window would otherwise never reach `main`'s
    -- own InputBegan and the menu would stay open
    track(UserInputService.InputBegan:Connect(function(input)
        local menu = ExplorerUI.menu
        if not menu or not menu.Visible then return end

        local t = input.UserInputType
        if t ~= Enum.UserInputType.MouseButton1
            and t ~= Enum.UserInputType.MouseButton2
            and t ~= Enum.UserInputType.Touch then
            return
        end

        local m = UserInputService:GetMouseLocation()
        local ap, as = menu.AbsolutePosition, menu.AbsoluteSize
        local inside = m.X >= ap.X and m.X <= ap.X + as.X and m.Y >= ap.Y and m.Y <= ap.Y + as.Y

        if not inside then ExplorerUI.hideMenu() end
    end))

    Theme.remap(main)
    ExplorerUI.built = true
    ExplorerUI.dirty = true
end

--=====================================================================
