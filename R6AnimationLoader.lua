--[=[
    R6 GitHub Animation Library - executor-side loader

    Place this file at the root of your public GitHub repository.
    Edit GITHUB_USER, GITHUB_REPO, and GITHUB_BRANCH below.

    Load from your executor with:
      local R6 = loadstring(game:HttpGet("https://raw.githubusercontent.com/USER/REPO/main/R6AnimationLoader.lua"))()
      R6.Play("dance")

    This applies Motor6D.Transform locally. It does not replicate to other players.
]=]

-- EDIT THESE VALUES.
local GITHUB_USER = "YOUR_GITHUB_USERNAME"
local GITHUB_REPO = "YOUR_REPOSITORY"
local GITHUB_BRANCH = "main"

local ROOT_URL = string.format(
    "https://raw.githubusercontent.com/%s/%s/%s",
    GITHUB_USER,
    GITHUB_REPO,
    GITHUB_BRANCH
)
local ANIMATIONS_URL = ROOT_URL .. "/animations/"
local MANIFEST_URL = ROOT_URL .. "/manifest.json"

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local Player = {}
local activePlayback = nil
local MAX_ANIMATION_BYTES = 750000

local EASING_STYLES = {
    Linear = Enum.EasingStyle.Linear,
    Sine = Enum.EasingStyle.Sine,
    Back = Enum.EasingStyle.Back,
    Quad = Enum.EasingStyle.Quad,
    Quart = Enum.EasingStyle.Quart,
    Quint = Enum.EasingStyle.Quint,
    Bounce = Enum.EasingStyle.Bounce,
    Elastic = Enum.EasingStyle.Elastic,
    Exponential = Enum.EasingStyle.Exponential,
    Circular = Enum.EasingStyle.Circular,
    Cubic = Enum.EasingStyle.Cubic,
    CubicV2 = Enum.EasingStyle.Cubic,
}

local function httpGet(url)
    local ok, result = pcall(function()
        return game:HttpGet(url)
    end)
    if not ok then
        error("HTTP GET failed for " .. tostring(url) .. ": " .. tostring(result), 3)
    end
    if type(result) ~= "string" then
        error("HTTP GET returned a non-string response.", 3)
    end
    return result
end

local function validAnimationName(name)
    return type(name) == "string"
        and #name >= 1
        and #name <= 64
        and name:match("^[%w_%-]+$") ~= nil
end

local function decodeJSONResponse(raw, label)
    if type(raw) ~= "string" then
        error((label or "GitHub response") .. " was not text.", 3)
    end

    local trimmed = raw:match("^%s*(.-)%s*$") or raw
    if trimmed:sub(1, 1) == "<" then
        error((label or "GitHub response") .. " returned HTML instead of JSON. Check that the repository is public and the raw URL, branch, and filename are correct.", 3)
    end

    local ok, decoded = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not ok then
        local preview = raw:gsub("%s+", " "):sub(1, 180)
        error((label or "GitHub response") .. " is not valid JSON. Response begins: " .. preview, 3)
    end
    return decoded
end

local function stripJsonExtension(name)
    if type(name) == "string" and name:lower():sub(-5) == ".json" then
        return name:sub(1, -6)
    end
    return name
end

local function decodeCFrame(values)
    assert(type(values) == "table" and #values == 12, "Pose CFrame must contain 12 numbers")
    for i = 1, 12 do
        assert(type(values[i]) == "number", "Pose CFrame contains a non-number")
    end
    return CFrame.new(table.unpack(values))
end

local function flattenPoseTree(pose, parentPartName, poseMap)
    assert(type(pose) == "table" and type(pose.name) == "string", "Malformed pose entry")

    if parentPartName then
        local key = parentPartName .. "|" .. pose.name
        poseMap[key] = {
            cframe = decodeCFrame(pose.cframe),
            weight = math.clamp(tonumber(pose.weight) or 1, 0, 1),
            easingStyle = tostring(pose.easingStyle or "Linear"),
            easingDirection = tostring(pose.easingDirection or "Out"),
        }
    end

    for _, child in ipairs(pose.children or {}) do
        flattenPoseTree(child, pose.name, poseMap)
    end
end

local function decodeAnimation(raw)
    assert(#raw <= MAX_ANIMATION_BYTES, "Animation JSON exceeds the configured size limit")
    local data = decodeJSONResponse(raw, "Animation file")

    assert(type(data) == "table", "Animation JSON root must be an object")
    assert(data.format == "R6AnimationJSON" and data.version == 1, "Unsupported animation JSON format")
    assert(data.rig == "R6", "This library only supports R6 animations")
    assert(type(data.keyframes) == "table" and #data.keyframes > 0, "Animation contains no keyframes")

    local frames = {}
    for _, sourceFrame in ipairs(data.keyframes) do
        local frame = {
            time = math.max(0, tonumber(sourceFrame.time) or 0),
            poses = {},
        }

        for _, rootPose in ipairs(sourceFrame.poses or {}) do
            -- Expected R6 tree: HumanoidRootPart > Torso > Head/arms/legs.
            -- The parent/child names map directly to Motor6D Part0/Part1 names.
            flattenPoseTree(rootPose, nil, frame.poses)
        end

        table.insert(frames, frame)
    end

    table.sort(frames, function(a, b)
        return a.time < b.time
    end)

    local jointKeys, seen = {}, {}
    for _, frame in ipairs(frames) do
        for key in pairs(frame.poses) do
            if not seen[key] then
                seen[key] = true
                table.insert(jointKeys, key)
            end
        end
    end

    local tracks = {}
    for _, key in ipairs(jointKeys) do
        local samples = {}
        local previous = {
            cframe = CFrame.new(),
            weight = 1,
            easingStyle = "Linear",
            easingDirection = "Out",
        }

        for frameIndex, frame in ipairs(frames) do
            if frame.poses[key] then
                previous = frame.poses[key]
            end
            samples[frameIndex] = previous
        end
        tracks[key] = samples
    end

    local length = math.max(0, tonumber(data.length) or frames[#frames].time)
    if length <= 0 then
        length = frames[#frames].time
    end

    return {
        name = data.name or "Unnamed",
        looped = data.looped == true,
        priority = data.priority or "Action",
        length = length,
        frames = frames,
        tracks = tracks,
        jointKeys = jointKeys,
    }
end

local function getMotorMap(character)
    local motors = {}
    for _, descendant in ipairs(character:GetDescendants()) do
        if descendant:IsA("Motor6D") and descendant.Part0 and descendant.Part1 then
            motors[descendant.Part0.Name .. "|" .. descendant.Part1.Name] = descendant
        end
    end
    return motors
end

local function getEasedAlpha(alpha, styleName, directionName)
    if styleName == "Constant" then
        return 0
    end

    local style = EASING_STYLES[styleName] or Enum.EasingStyle.Linear
    local direction = Enum.EasingDirection[directionName] or Enum.EasingDirection.Out
    local ok, result = pcall(function()
        return TweenService:GetValue(math.clamp(alpha, 0, 1), style, direction)
    end)
    return ok and result or math.clamp(alpha, 0, 1)
end

local function stopInternal()
    if not activePlayback then
        return
    end

    if activePlayback.connection then
        activePlayback.connection:Disconnect()
    end
    if activePlayback.diedConnection then
        activePlayback.diedConnection:Disconnect()
    end

    for motor, originalTransform in pairs(activePlayback.originalTransforms) do
        if motor and motor.Parent then
            motor.Transform = originalTransform
        end
    end

    activePlayback = nil
end

function Player.Stop()
    stopInternal()
end

function Player.SetSpeed(speed)
    if activePlayback then
        activePlayback.speed = math.clamp(tonumber(speed) or 1, 0.05, 5)
    end
end

function Player.SetLooped(looped)
    if activePlayback then
        activePlayback.looped = looped == true
    end
end

function Player.GetCurrent()
    return activePlayback and activePlayback.animation.name or nil
end

function Player.List()
    local raw = httpGet(MANIFEST_URL)
    local manifest = decodeJSONResponse(raw, "manifest.json")
    assert(type(manifest) == "table" and type(manifest.animations) == "table", "Invalid manifest: expected an object with an 'animations' array")
    return manifest.animations
end

function Player.Play(animationName, speed, loopedOverride)
    stopInternal()
    animationName = stripJsonExtension(animationName)

    if not validAnimationName(animationName) then
        return false, "Animation names may contain only letters, numbers, underscores, and hyphens."
    end

    local requestOk, rawOrError = pcall(function()
        return httpGet(ANIMATIONS_URL .. animationName .. ".json")
    end)
    if not requestOk then
        return false, tostring(rawOrError)
    end

    local decodeOk, animationOrError = pcall(decodeAnimation, rawOrError)
    if not decodeOk then
        return false, tostring(animationOrError)
    end
    local animation = animationOrError

    local character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
    local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid")
    if humanoid.RigType ~= Enum.HumanoidRigType.R6 then
        return false, "Your current avatar is not R6. Switch to an R6 avatar and try again."
    end

    local motorMap = getMotorMap(character)
    local activeMotors, originalTransforms = {}, {}

    for _, key in ipairs(animation.jointKeys) do
        local motor = motorMap[key]
        if motor then
            activeMotors[key] = motor
            originalTransforms[motor] = motor.Transform
        end
    end

    if next(activeMotors) == nil then
        return false, "No matching R6 Motor6Ds were found. Check that the exported sequence uses the standard R6 pose hierarchy."
    end

    local playback = {
        animation = animation,
        motors = activeMotors,
        originalTransforms = originalTransforms,
        elapsed = 0,
        speed = math.clamp(tonumber(speed) or 1, 0.05, 5),
        looped = loopedOverride == nil and animation.looped or loopedOverride == true,
        connection = nil,
        diedConnection = nil,
    }
    activePlayback = playback

    local function applyAt(position)
        local frames = animation.frames
        local leftIndex = 1
        while leftIndex < #frames and position >= frames[leftIndex + 1].time do
            leftIndex += 1
        end

        local rightIndex = math.min(leftIndex + 1, #frames)
        local leftFrame = frames[leftIndex]
        local rightFrame = frames[rightIndex]
        local span = rightFrame.time - leftFrame.time
        local alpha = span > 0 and math.clamp((position - leftFrame.time) / span, 0, 1) or 1

        for key, motor in pairs(playback.motors) do
            local samples = animation.tracks[key]
            local fromPose = samples[leftIndex]
            local toPose = samples[rightIndex]
            local easedAlpha = getEasedAlpha(alpha, fromPose.easingStyle, fromPose.easingDirection)
            local poseCFrame = fromPose.cframe:Lerp(toPose.cframe, easedAlpha)
            local weight = fromPose.weight + (toPose.weight - fromPose.weight) * easedAlpha
            motor.Transform = CFrame.new():Lerp(poseCFrame, weight)
        end
    end

    applyAt(0)
    playback.diedConnection = humanoid.Died:Connect(stopInternal)

    playback.connection = RunService.PreSimulation:Connect(function(deltaTime)
        if activePlayback ~= playback then
            return
        end

        playback.elapsed += deltaTime * playback.speed
        local length = animation.length

        if playback.looped and length > 0 then
            applyAt(playback.elapsed % length)
        elseif playback.elapsed >= length then
            -- Keep applying the final pose each frame until Stop() or another Play().
            -- Otherwise the default Roblox Animator can overwrite it on the next frame.
            applyAt(length)
        else
            applyAt(playback.elapsed)
        end
    end)

    return true, animation.name
end

-- Executor UI ---------------------------------------------------------------
-- A compact toggle-style browser for the animation names in manifest.json.

local environment = _G
if type(getgenv) == "function" then
    local ok, result = pcall(getgenv)
    if ok and type(result) == "table" then
        environment = result
    end
end

-- Clean up a previous copy if the loader is executed again.
local previousUI = environment.R6AnimationLibraryUI
if type(previousUI) == "table" and type(previousUI.Destroy) == "function" then
    pcall(previousUI.Destroy)
end
local previousLibrary = environment.R6AnimationLibrary
if type(previousLibrary) == "table" and type(previousLibrary.Stop) == "function" then
    pcall(previousLibrary.Stop)
end

environment.R6AnimationLibrary = Player

local function createUI()
    local UserInputService = game:GetService("UserInputService")
    local CoreGui = game:GetService("CoreGui")

    local UI = {
        connections = {},
        cardConnections = {},
        cards = {},
        destroyed = false,
        speed = 1,
        loopMode = "AUTO", -- AUTO uses the animation's exported loop setting.
        names = {},
    }

    local COLORS = {
        background = Color3.fromRGB(15, 13, 25),
        panel = Color3.fromRGB(24, 21, 39),
        panelLight = Color3.fromRGB(34, 29, 54),
        card = Color3.fromRGB(30, 26, 47),
        cardHover = Color3.fromRGB(43, 35, 67),
        accent = Color3.fromRGB(166, 112, 255),
        accentDark = Color3.fromRGB(103, 70, 181),
        cyan = Color3.fromRGB(107, 222, 255),
        text = Color3.fromRGB(245, 241, 255),
        muted = Color3.fromRGB(157, 148, 181),
        success = Color3.fromRGB(117, 238, 190),
        danger = Color3.fromRGB(255, 112, 143),
    }

    local function make(className, properties, parent)
        local object = Instance.new(className)
        for property, value in pairs(properties or {}) do
            object[property] = value
        end
        object.Parent = parent
        return object
    end

    local function round(parent, radius)
        make("UICorner", { CornerRadius = UDim.new(0, radius or 10) }, parent)
    end

    local function stroke(parent, color, transparency, thickness)
        return make("UIStroke", {
            Color = color or COLORS.accent,
            Transparency = transparency or 0.55,
            Thickness = thickness or 1,
        }, parent)
    end

    local function bind(signal, callback, bucket)
        local connection = signal:Connect(callback)
        table.insert(bucket or UI.connections, connection)
        return connection
    end

    local function label(parent, text, position, size, textSize, color, font, align)
        return make("TextLabel", {
            BackgroundTransparency = 1,
            Position = position,
            Size = size,
            Text = text,
            TextColor3 = color or COLORS.text,
            TextSize = textSize or 13,
            Font = font or Enum.Font.Gotham,
            TextXAlignment = align or Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Center,
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, parent)
    end

    local function textButton(parent, text, position, size, bg, fg, textSize)
        local button = make("TextButton", {
            AutoButtonColor = false,
            BackgroundColor3 = bg or COLORS.panelLight,
            BorderSizePixel = 0,
            Position = position,
            Size = size,
            Text = text,
            TextColor3 = fg or COLORS.text,
            TextSize = textSize or 12,
            Font = Enum.Font.GothamSemibold,
        }, parent)
        round(button, 9)
        return button
    end

    local screenGui = make("ScreenGui", {
        Name = "R6AnimationLibraryUI",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        DisplayOrder = 99999,
    })
    UI.ScreenGui = screenGui

    local parented = false
    if type(gethui) == "function" then
        local ok, hiddenGui = pcall(gethui)
        if ok and hiddenGui then
            parented = pcall(function() screenGui.Parent = hiddenGui end)
        end
    end
    if not parented and type(get_hidden_gui) == "function" then
        local ok, hiddenGui = pcall(get_hidden_gui)
        if ok and hiddenGui then
            parented = pcall(function() screenGui.Parent = hiddenGui end)
        end
    end
    if not parented then
        parented = pcall(function() screenGui.Parent = CoreGui end)
    end
    if not parented then
        local playerGui = LocalPlayer:WaitForChild("PlayerGui")
        screenGui.Parent = playerGui
    end

    local main = make("Frame", {
        Name = "Main",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        Size = UDim2.fromOffset(430, 520),
        BackgroundColor3 = COLORS.background,
        BorderSizePixel = 0,
    }, screenGui)
    UI.Main = main
    round(main, 16)
    stroke(main, COLORS.accent, 0.35, 1.2)
    make("UIGradient", {
        Rotation = 115,
        Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, Color3.fromRGB(23, 18, 39)),
            ColorSequenceKeypoint.new(1, Color3.fromRGB(12, 12, 22)),
        }),
    }, main)

    local header = make("Frame", {
        Name = "Header",
        BackgroundTransparency = 1,
        Size = UDim2.new(1, 0, 0, 64),
    }, main)
    UI.Header = header

    local accentBar = make("Frame", {
        BackgroundColor3 = COLORS.accent,
        BorderSizePixel = 0,
        Position = UDim2.fromOffset(17, 17),
        Size = UDim2.fromOffset(4, 31),
    }, header)
    round(accentBar, 3)

    label(header, "R6 / MOTION LIBRARY", UDim2.fromOffset(31, 12), UDim2.fromOffset(270, 24), 17, COLORS.text, Enum.Font.GothamBold)
    label(header, "GITHUB SYNC  •  LOCAL PLAYBACK", UDim2.fromOffset(32, 36), UDim2.fromOffset(280, 15), 9, COLORS.muted, Enum.Font.GothamMedium)

    local minimizeButton = textButton(header, "—", UDim2.new(1, -74, 0, 15), UDim2.fromOffset(26, 26), COLORS.panelLight, COLORS.cyan, 15)
    local destroyButton = textButton(header, "×", UDim2.new(1, -40, 0, 15), UDim2.fromOffset(26, 26), Color3.fromRGB(63, 30, 48), COLORS.danger, 17)

    label(main, "SELECT AN ANIMATION", UDim2.fromOffset(18, 72), UDim2.fromOffset(240, 20), 10, COLORS.muted, Enum.Font.GothamBold)
    local countLabel = label(main, "0 AVAILABLE", UDim2.new(1, -130, 0, 72), UDim2.fromOffset(112, 20), 9, COLORS.muted, Enum.Font.GothamMedium, Enum.TextXAlignment.Right)

    local refreshButton = textButton(main, "↻   REFRESH", UDim2.fromOffset(18, 101), UDim2.fromOffset(190, 32), COLORS.panelLight, COLORS.cyan, 11)
    local stopButton = textButton(main, "■   STOP PLAYBACK", UDim2.fromOffset(218, 101), UDim2.fromOffset(194, 32), Color3.fromRGB(57, 30, 49), COLORS.danger, 11)

    local scroll = make("ScrollingFrame", {
        Name = "AnimationList",
        BackgroundColor3 = COLORS.panel,
        BorderSizePixel = 0,
        Position = UDim2.fromOffset(18, 145),
        Size = UDim2.new(1, -36, 0, 262),
        CanvasSize = UDim2.fromOffset(0, 0),
        ScrollBarThickness = 4,
        ScrollBarImageColor3 = COLORS.accent,
        AutomaticCanvasSize = Enum.AutomaticSize.None,
    }, main)
    round(scroll, 11)
    stroke(scroll, Color3.fromRGB(93, 75, 130), 0.78, 1)
    make("UIPadding", {
        PaddingTop = UDim.new(0, 9),
        PaddingBottom = UDim.new(0, 9),
        PaddingLeft = UDim.new(0, 9),
        PaddingRight = UDim.new(0, 9),
    }, scroll)

    local grid = make("UIGridLayout", {
        CellSize = UDim2.new(0.5, -13, 0, 58),
        CellPadding = UDim2.fromOffset(8, 8),
        FillDirection = Enum.FillDirection.Horizontal,
        FillDirectionMaxCells = 2,
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, scroll)

    local playbackPanel = make("Frame", {
        Name = "PlaybackControls",
        BackgroundColor3 = COLORS.panel,
        BorderSizePixel = 0,
        Position = UDim2.fromOffset(18, 418),
        Size = UDim2.new(1, -36, 0, 88),
    }, main)
    round(playbackPanel, 11)
    stroke(playbackPanel, Color3.fromRGB(93, 75, 130), 0.78, 1)

    label(playbackPanel, "SPEED", UDim2.fromOffset(12, 9), UDim2.fromOffset(55, 27), 9, COLORS.muted, Enum.Font.GothamBold)
    local speedMinus = textButton(playbackPanel, "−", UDim2.fromOffset(67, 8), UDim2.fromOffset(27, 28), COLORS.panelLight, COLORS.text, 17)
    local speedValue = label(playbackPanel, "1.00x", UDim2.fromOffset(99, 8), UDim2.fromOffset(49, 28), 12, COLORS.cyan, Enum.Font.GothamBold, Enum.TextXAlignment.Center)
    local speedPlus = textButton(playbackPanel, "+", UDim2.fromOffset(151, 8), UDim2.fromOffset(27, 28), COLORS.panelLight, COLORS.text, 16)
    local loopButton = textButton(playbackPanel, "LOOP: AUTO", UDim2.new(1, -132, 0, 8), UDim2.fromOffset(120, 28), COLORS.panelLight, COLORS.accent, 10)
    local statusLabel = label(playbackPanel, "READY  •  WAITING FOR ANIMATION LIST", UDim2.fromOffset(12, 47), UDim2.new(1, -24, 0, 25), 9, COLORS.muted, Enum.Font.GothamMedium)
    UI.StatusLabel = statusLabel

    local mini = textButton(screenGui, "R6   ▴", UDim2.new(1, -105, 1, -74), UDim2.fromOffset(86, 38), COLORS.panel, COLORS.cyan, 12)
    mini.Name = "MiniRestore"
    mini.Visible = false
    stroke(mini, COLORS.accent, 0.25, 1.2)
    UI.Mini = mini

    local function setStatus(text, color)
        if not UI.destroyed and statusLabel and statusLabel.Parent then
            statusLabel.Text = string.upper(tostring(text))
            statusLabel.TextColor3 = color or COLORS.muted
        end
    end

    local function currentLoopOverride()
        if UI.loopMode == "ON" then
            return true
        elseif UI.loopMode == "OFF" then
            return false
        end
        return nil
    end

    local function updateControls()
        speedValue.Text = string.format("%.2fx", UI.speed)
        loopButton.Text = "LOOP: " .. UI.loopMode
        loopButton.TextColor3 = UI.loopMode == "ON" and COLORS.success or (UI.loopMode == "OFF" and COLORS.danger or COLORS.accent)
    end

    local function updateCards()
        local current = Player.GetCurrent()
        for name, cardData in pairs(UI.cards) do
            local active = current == name
            cardData.button.BackgroundColor3 = active and Color3.fromRGB(53, 38, 79) or COLORS.card
            cardData.stroke.Color = active and COLORS.accent or Color3.fromRGB(86, 74, 113)
            cardData.stroke.Transparency = active and 0.12 or 0.75
            cardData.name.TextColor3 = active and COLORS.text or Color3.fromRGB(218, 211, 235)
            cardData.state.Text = active and "PLAYING" or "PLAY"
            cardData.state.TextColor3 = active and COLORS.success or COLORS.muted
            cardData.dot.BackgroundColor3 = active and COLORS.success or Color3.fromRGB(91, 82, 112)
        end
    end

    local function clearCards()
        for _, connection in ipairs(UI.cardConnections) do
            pcall(function() connection:Disconnect() end)
        end
        table.clear(UI.cardConnections)
        table.clear(UI.cards)
        for _, child in ipairs(scroll:GetChildren()) do
            if child:IsA("TextButton") then
                child:Destroy()
            end
        end
    end

    local function addCard(name, index)
        local card = make("TextButton", {
            Name = "Animation_" .. name,
            AutoButtonColor = false,
            BackgroundColor3 = COLORS.card,
            BorderSizePixel = 0,
            Text = "",
            LayoutOrder = index,
        }, scroll)
        round(card, 9)
        local cardStroke = stroke(card, Color3.fromRGB(86, 74, 113), 0.75, 1)
        local dot = make("Frame", {
            BackgroundColor3 = Color3.fromRGB(91, 82, 112),
            BorderSizePixel = 0,
            Position = UDim2.fromOffset(11, 23),
            Size = UDim2.fromOffset(7, 7),
        }, card)
        round(dot, 5)

        local displayName = name:gsub("_", " "):gsub("%-", " ")
        label(card, displayName, UDim2.fromOffset(25, 10), UDim2.new(1, -75, 0, 20), 11, COLORS.text, Enum.Font.GothamSemibold)
        local stateLabel = label(card, "PLAY", UDim2.new(1, -54, 0, 17), UDim2.fromOffset(45, 18), 8, COLORS.muted, Enum.Font.GothamBold, Enum.TextXAlignment.Right)
        local hint = label(card, "R6 ANIMATION", UDim2.fromOffset(25, 31), UDim2.new(1, -35, 0, 14), 8, COLORS.muted, Enum.Font.Gotham, Enum.TextXAlignment.Left)

        UI.cards[name] = {
            button = card,
            stroke = cardStroke,
            name = card:FindFirstChildOfClass("TextLabel"),
            state = stateLabel,
            dot = dot,
            hint = hint,
        }

        bind(card.MouseEnter, function()
            if Player.GetCurrent() ~= name then
                card.BackgroundColor3 = COLORS.cardHover
            end
        end, UI.cardConnections)
        bind(card.MouseLeave, function()
            if Player.GetCurrent() ~= name then
                card.BackgroundColor3 = COLORS.card
            end
        end, UI.cardConnections)
        bind(card.MouseButton1Click, function()
            if UI.destroyed then return end
            if Player.GetCurrent() == name then
                Player.Stop()
                setStatus("STOPPED  •  " .. name, COLORS.muted)
            else
                local ok, result = Player.Play(name, UI.speed, currentLoopOverride())
                if ok then
                    setStatus("PLAYING  •  " .. name, COLORS.success)
                else
                    setStatus("ERROR  •  " .. tostring(result), COLORS.danger)
                end
            end
            updateCards()
        end, UI.cardConnections)
    end

    local function normalizeNames(entries)
        local names, seen = {}, {}
        for _, entry in ipairs(entries or {}) do
            local name
            if type(entry) == "string" then
                name = entry
            elseif type(entry) == "table" then
                name = entry.name or entry.id
            end
            name = stripJsonExtension(name)
            if validAnimationName(name) and not seen[name] then
                seen[name] = true
                table.insert(names, name)
            end
        end
        table.sort(names, function(a, b) return a:lower() < b:lower() end)
        return names
    end

    local function refreshAnimations()
        if UI.destroyed then return end
        setStatus("SYNCING WITH GITHUB...", COLORS.cyan)
        refreshButton.Text = "↻   LOADING..."
        local ok, result = pcall(Player.List)
        refreshButton.Text = "↻   REFRESH"
        if not ok then
            setStatus("GITHUB ERROR  •  " .. tostring(result), COLORS.danger)
            return
        end

        local names = normalizeNames(result)
        UI.names = names
        clearCards()
        countLabel.Text = tostring(#names) .. " AVAILABLE"

        for index, name in ipairs(names) do
            addCard(name, index)
        end
        task.defer(function()
            if not UI.destroyed and scroll and scroll.Parent then
                scroll.CanvasSize = UDim2.fromOffset(0, grid.AbsoluteContentSize.Y + 18)
                updateCards()
            end
        end)

        if #names == 0 then
            setStatus("NO ANIMATIONS  •  CHECK MANIFEST.JSON", COLORS.danger)
        else
            setStatus("READY  •  " .. #names .. " ANIMATIONS LOADED", COLORS.success)
        end
    end

    bind(grid:GetPropertyChangedSignal("AbsoluteContentSize"), function()
        if not UI.destroyed then
            scroll.CanvasSize = UDim2.fromOffset(0, grid.AbsoluteContentSize.Y + 18)
        end
    end)

    bind(refreshButton.MouseButton1Click, refreshAnimations)
    bind(stopButton.MouseButton1Click, function()
        Player.Stop()
        updateCards()
        setStatus("PLAYBACK STOPPED", COLORS.muted)
    end)

    bind(speedMinus.MouseButton1Click, function()
        UI.speed = math.clamp(math.floor((UI.speed - 0.25) * 100 + 0.5) / 100, 0.25, 3)
        Player.SetSpeed(UI.speed)
        updateControls()
    end)
    bind(speedPlus.MouseButton1Click, function()
        UI.speed = math.clamp(math.floor((UI.speed + 0.25) * 100 + 0.5) / 100, 0.25, 3)
        Player.SetSpeed(UI.speed)
        updateControls()
    end)
    bind(loopButton.MouseButton1Click, function()
        if UI.loopMode == "AUTO" then
            UI.loopMode = "ON"
        elseif UI.loopMode == "ON" then
            UI.loopMode = "OFF"
        else
            UI.loopMode = "AUTO"
        end
        updateControls()
        local current = Player.GetCurrent()
        if current then
            -- Re-start the current track so the newly selected loop mode takes effect.
            local ok, result = Player.Play(current, UI.speed, currentLoopOverride())
            if not ok then
                setStatus("ERROR  •  " .. tostring(result), COLORS.danger)
            else
                setStatus("PLAYING  •  " .. current, COLORS.success)
            end
            updateCards()
        end
    end)

    bind(minimizeButton.MouseButton1Click, function()
        main.Visible = false
        mini.Visible = true
    end)
    bind(mini.MouseButton1Click, function()
        mini.Visible = false
        main.Visible = true
    end)

    function UI.Destroy()
        if UI.destroyed then return end
        UI.destroyed = true
        Player.Stop()
        for _, connection in ipairs(UI.cardConnections) do
            pcall(function() connection:Disconnect() end)
        end
        for _, connection in ipairs(UI.connections) do
            pcall(function() connection:Disconnect() end)
        end
        table.clear(UI.cardConnections)
        table.clear(UI.connections)
        if screenGui and screenGui.Parent then
            screenGui:Destroy()
        end
        if environment.R6AnimationLibraryUI == UI then
            environment.R6AnimationLibraryUI = nil
        end
        if environment.R6AnimationLibrary == Player then
            environment.R6AnimationLibrary = nil
        end
    end

    bind(destroyButton.MouseButton1Click, UI.Destroy)

    -- Drag the panel by its header. Touch input is supported too.
    local dragging = false
    local dragStart = nil
    local startPosition = nil
    bind(header.InputBegan, function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPosition = main.Position
            local endedConnection
            endedConnection = bind(input.Changed, function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                    if endedConnection then
                        endedConnection:Disconnect()
                    end
                end
            end)
        end
    end)
    bind(UserInputService.InputChanged, function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            main.Position = UDim2.new(
                startPosition.X.Scale,
                startPosition.X.Offset + delta.X,
                startPosition.Y.Scale,
                startPosition.Y.Offset + delta.Y
            )
        end
    end)

    updateControls()
    refreshAnimations()
    return UI
end

local uiOk, uiOrError = pcall(createUI)
if uiOk then
    environment.R6AnimationLibraryUI = uiOrError
else
    warn("R6 Animation Library UI failed to load: " .. tostring(uiOrError))
end

return Player
