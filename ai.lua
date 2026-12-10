-- ai.lua: AI providers (Groq/Ollama/Custom) + Theme


--=====================================================================
--  AI PROVIDERS  (Groq / Ollama / Custom OpenAI-compatible)
--  Fully client-side: no bridge, no external agent process required.
--=====================================================================

local AI_CONFIG_FILE = "hinoki_ai_config.json"

AI = {
    components = { "main_chat", "player_chat", "memory", "spy", "explorer", "planner", "coder" },
    labels = {
        main_chat = "Chat tab / !chat assistant", player_chat = "Player auto-reply",
        memory = "Memory fact-learning (background)",
        spy = "Spy AI button", explorer = "Explorer AI button",
        planner = "!ai agent planner", coder = "!ai agent coder / synthesis",
    },
    providerNames = { "groq", "ollama", "custom" },
    config = nil,
    dirty = false,
}

local DEFAULT_AI_CONFIG = {
    providers = {
        main_chat = "groq", player_chat = "groq", memory = "groq",
        spy = "groq", explorer = "groq", planner = "groq", coder = "groq",
    },
    models = {
        main_chat = "openai/gpt-oss-20b", player_chat = "openai/gpt-oss-20b",
        memory = "openai/gpt-oss-20b", spy = "openai/gpt-oss-20b",
        explorer = "openai/gpt-oss-20b", planner = "openai/gpt-oss-120b", coder = "openai/gpt-oss-120b",
    },
    fallback = true, -- on Groq failure, retry main_chat/player_chat on Ollama
    groq = { base = "https://api.groq.com/openai/v1", key = "", model = "openai/gpt-oss-20b" },
    ollama = { base = "http://127.0.0.1:11434", model = "llama3.1" },
    custom = { base = "", key = "", model = "" },
}

local FALLBACK_COMPONENTS = { main_chat = true, player_chat = true }

local function deepCopy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = deepCopy(v) end
    return out
end

function AI.load()
    AI.config = deepCopy(DEFAULT_AI_CONFIG)

    if type(isfile) ~= "function" or type(readfile) ~= "function" then return end

    local ok, data = pcall(function()
        if not isfile(AI_CONFIG_FILE) then return nil end
        return json_decode(readfile(AI_CONFIG_FILE))
    end)

    if not ok or type(data) ~= "table" then return end

    for section, defaults in pairs(DEFAULT_AI_CONFIG) do
        local loaded = data[section]
        if type(defaults) == "table" and type(loaded) == "table" then
            for key in pairs(defaults) do
                if loaded[key] ~= nil and type(loaded[key]) == type(defaults[key]) then
                    AI.config[section][key] = loaded[key]
                end
            end
        elseif loaded ~= nil and type(loaded) == type(defaults) then
            AI.config[section] = loaded
        end
    end
end

function AI.save()
    AI.dirty = false
    if type(writefile) ~= "function" or not AI.config then return end
    pcall(writefile, AI_CONFIG_FILE, json_encode(AI.config))
end

function AI.markDirty()
    AI.dirty = true
    AI.save()
end

function AI.providerFor(component)
    return (AI.config.providers[component]) or "groq"
end

function AI.modelFor(component, provider)
    provider = provider or AI.providerFor(component)
    local override = AI.config.models[component]
    if override and override ~= "" then return override end
    return AI.config[provider] and AI.config[provider].model or ""
end

-- ---- shared OpenAI-compatible transport (Groq, Custom) -----------------

local function openAICompatChat(base, key, model, messages, temperature)
    base = tostring(base or ""):gsub("/+$", "")
    if base == "" then return nil, "base URL is empty" end
    if model == "" then return nil, "model is empty" end

    local headers = { ["Content-Type"] = "application/json" }
    if key and key ~= "" then headers["Authorization"] = "Bearer " .. key end

    local timeout = (UI and UI.settings and UI.settings.httpTimeout) or 90

    local response = httpCall("POST", base .. "/chat/completions", {
        model = model,
        messages = messages,
        temperature = temperature,
    }, headers, timeout)

    if not response then return nil, "no response from " .. base end

    if response.error then
        local e = response.error
        return nil, tostring(type(e) == "table" and (e.message or e.type) or e)
    end

    local choice = response.choices and response.choices[1]
    local content = choice and choice.message and choice.message.content

    if type(content) == "table" then
        local parts = {}
        for _, block in ipairs(content) do
            if type(block) == "table" and block.text then parts[#parts + 1] = block.text end
        end
        content = table.concat(parts, "\n")
    end

    content = tostring(content or "")
    content = content:gsub("^%s+", ""):gsub("%s+$", "")

    if content == "" then return nil, "empty reply from " .. base end
    return content
end

local function ollamaChat(base, model, messages, temperature)
    base = tostring(base or ""):gsub("/+$", "")
    if base == "" then base = "http://127.0.0.1:11434" end
    if model == "" then return nil, "no Ollama model configured" end

    local timeout = (UI and UI.settings and UI.settings.httpTimeout) or 90

    local response = httpCall("POST", base .. "/api/chat", {
        model = model,
        messages = messages,
        stream = false,
        options = { temperature = temperature },
    }, nil, timeout)

    if not response then
        return nil, "Ollama unreachable at " .. base .. " (is `ollama serve` running?)"
    end

    if response.error then return nil, tostring(response.error) end

    local content = response.message and response.message.content
    content = tostring(content or ""):gsub("^%s+", ""):gsub("%s+$", "")

    if content == "" then return nil, "Ollama returned an empty reply" end
    return content
end

AI.registry = {
    groq = function(messages, temperature)
        local cfg = AI.config.groq
        return openAICompatChat(cfg.base, cfg.key, cfg.model, messages, temperature)
    end,
    ollama = function(messages, temperature, model)
        local cfg = AI.config.ollama
        return ollamaChat(cfg.base, model ~= "" and model or cfg.model, messages, temperature)
    end,
    custom = function(messages, temperature)
        local cfg = AI.config.custom
        return openAICompatChat(cfg.base, cfg.key, cfg.model, messages, temperature)
    end,
}

-- model override is only meaningful for groq/custom (same endpoint, many models);
-- Ollama resolves its own model name via AI.modelFor as a models.<component> override too.
local function callProvider(provider, component, messages, temperature)
    local model = AI.modelFor(component, provider)

    if provider == "groq" or provider == "custom" then
        local cfg = AI.config[provider]
        local previous = cfg.model
        if model ~= "" then cfg.model = model end
        local text, err = AI.registry[provider](messages, temperature)
        cfg.model = previous
        return text, err
    end

    return AI.registry.ollama(messages, temperature, model)
end

-- returns reply, error, meta={provider=..., model=..., fallback=bool}
function AI.chat(component, messages, temperature)
    if not AI.config then AI.load() end
    component = component or "main_chat"
    temperature = temperature or 0.7

    local provider = AI.providerFor(component)
    local text, err = callProvider(provider, component, messages, temperature)

    if text then
        return text, nil, { provider = provider, model = AI.modelFor(component, provider), fallback = false }
    end

    if provider ~= "ollama" and AI.config.fallback and FALLBACK_COMPONENTS[component] then
        local text2, err2 = callProvider("ollama", component, messages, temperature)
        if text2 then
            return text2, nil, { provider = "ollama", model = AI.modelFor(component, "ollama"), fallback = true }
        end
        return nil, (err or "?") .. "  |  fallback: " .. (err2 or "?"), { provider = provider }
    end

    return nil, err, { provider = provider }
end

--=====================================================================
--  THEMES  (UI color palettes)
--  Implemented as a background-color remap over a small, closed set of
--  literal colors used throughout the client's UI factories, so changing
--  the theme does not require touching every individual UI element.
--=====================================================================

Theme = {
    names = { "dark", "midnight", "forest", "crimson", "solarized" },
    windows = setmetatable({}, { __mode = "k" }),
}

Theme.palettes = {
    dark     = { bg = Color3.fromRGB(22, 23, 28),  panel = Color3.fromRGB(18, 19, 23),  bar = Color3.fromRGB(28, 30, 36),  button = Color3.fromRGB(48, 50, 62),  field = Color3.fromRGB(38, 40, 50),  row = Color3.fromRGB(24, 25, 30),  selected = Color3.fromRGB(52, 60, 84),  active = Color3.fromRGB(58, 62, 78),  accent = Color3.fromRGB(58, 92, 140) },
    midnight = { bg = Color3.fromRGB(14, 18, 30),  panel = Color3.fromRGB(11, 14, 24),  bar = Color3.fromRGB(18, 23, 38),  button = Color3.fromRGB(32, 40, 62),  field = Color3.fromRGB(24, 30, 48),  row = Color3.fromRGB(16, 20, 32),  selected = Color3.fromRGB(38, 56, 92),  active = Color3.fromRGB(42, 62, 100), accent = Color3.fromRGB(52, 110, 180) },
    forest   = { bg = Color3.fromRGB(18, 24, 20),  panel = Color3.fromRGB(14, 19, 16),  bar = Color3.fromRGB(23, 31, 25),  button = Color3.fromRGB(38, 54, 42),  field = Color3.fromRGB(28, 40, 32),  row = Color3.fromRGB(20, 27, 22),  selected = Color3.fromRGB(46, 78, 54),  active = Color3.fromRGB(52, 88, 60),  accent = Color3.fromRGB(70, 130, 80) },
    crimson  = { bg = Color3.fromRGB(26, 18, 20),  panel = Color3.fromRGB(21, 14, 16),  bar = Color3.fromRGB(33, 22, 25),  button = Color3.fromRGB(62, 38, 44),  field = Color3.fromRGB(46, 28, 32),  row = Color3.fromRGB(28, 19, 21),  selected = Color3.fromRGB(94, 46, 54),  active = Color3.fromRGB(108, 52, 60), accent = Color3.fromRGB(170, 70, 80) },
    solarized = { bg = Color3.fromRGB(20, 26, 28), panel = Color3.fromRGB(16, 21, 23),  bar = Color3.fromRGB(25, 33, 35),  button = Color3.fromRGB(42, 58, 60),  field = Color3.fromRGB(32, 44, 46),  row = Color3.fromRGB(22, 29, 31),  selected = Color3.fromRGB(42, 94, 90),  active = Color3.fromRGB(46, 108, 102), accent = Color3.fromRGB(60, 150, 130) },
}

-- literal color -> role. Built from EVERY palette's colors (not just dark),
-- because an element's current BackgroundColor3 may already be whichever
-- theme was applied last -- matching only against "dark" meant switching
-- themes a second time silently did nothing, since nothing still had a
-- "dark" color left to match.
local PALETTE_BUCKETS = {}

for _, palette in pairs(Theme.palettes) do
    for role, color in pairs(palette) do
        PALETTE_BUCKETS[#PALETTE_BUCKETS + 1] = { color, role }
    end
end

-- a few extra one-off literals used in the UI that don't exactly match a
-- named palette role (close variants of "bar"/"button")
for _, extra in ipairs({
    { Color3.fromRGB(33, 35, 43), "bar" },
    { Color3.fromRGB(30, 32, 40), "bar" },
    { Color3.fromRGB(52, 54, 64), "button" },
}) do
    PALETTE_BUCKETS[#PALETTE_BUCKETS + 1] = extra
end

function Theme.current()
    local name = UI and UI.settings and UI.settings.theme
    return Theme.palettes[name] or Theme.palettes.dark
end

function Theme.remap(root)
    local c = Theme.current()

    local function paint(inst)
        if not inst:IsA("GuiObject") then return end
        local bg = inst.BackgroundColor3
        for _, bucket in ipairs(PALETTE_BUCKETS) do
            if bg == bucket[1] then
                inst.BackgroundColor3 = c[bucket[2]]
                return
            end
        end
    end

    paint(root)
    for _, inst in ipairs(root:GetDescendants()) do
        paint(inst)
    end
end

function Theme.track(mainFrame)
    Theme.windows[mainFrame] = true
    Theme.remap(mainFrame)
    return mainFrame
end

function Theme.applyAll()
    for main in pairs(Theme.windows) do
        if main.Parent then Theme.remap(main) end
    end
end

--=====================================================================
