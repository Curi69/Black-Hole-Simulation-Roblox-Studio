--!native
--!strict

-- Put this LocalScript in StarterPlayerScripts.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local BlackHoleRenderer = require(
	ReplicatedStorage:WaitForChild("BlackHoleRenderer")
)

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
while Workspace.CurrentCamera == nil do
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Wait()
end
local camera = Workspace.CurrentCamera :: Camera

local existingGui = playerGui:FindFirstChild("BlackHoleGui")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "BlackHoleGui"
screenGui.IgnoreGuiInset = true
screenGui.ResetOnSpawn = false
screenGui.DisplayOrder = 100
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = playerGui

local imageLabel = Instance.new("ImageLabel")
imageLabel.Name = "BlackHoleImage"
imageLabel.Size = UDim2.fromScale(1, 1)
imageLabel.Position = UDim2.fromScale(0, 0)
imageLabel.BackgroundColor3 = Color3.new(0, 0, 0)
imageLabel.BorderSizePixel = 0
imageLabel.ScaleType = Enum.ScaleType.Stretch
imageLabel.ResampleMode = Enum.ResamplerMode.Default
imageLabel.Active = true
imageLabel.Parent = screenGui

local controlsLabel = Instance.new("TextLabel")
controlsLabel.Name = "Controls"
controlsLabel.AnchorPoint = Vector2.new(0, 1)
controlsLabel.Position = UDim2.new(0, 14, 1, -14)
controlsLabel.Size = UDim2.fromOffset(560, 48)
controlsLabel.BackgroundTransparency = 1
controlsLabel.TextXAlignment = Enum.TextXAlignment.Left
controlsLabel.TextYAlignment = Enum.TextYAlignment.Bottom
controlsLabel.Font = Enum.Font.Code
controlsLabel.TextSize = 15
controlsLabel.TextColor3 = Color3.new(1, 1, 1)
controlsLabel.TextStrokeTransparency = 0.35
controlsLabel.Text = "Drag: orbit  |  Wheel: zoom  |  R: reset"
controlsLabel.ZIndex = 2
controlsLabel.Parent = screenGui

local statusLabel = Instance.new("TextLabel")
statusLabel.Name = "RenderStatus"
statusLabel.AnchorPoint = Vector2.new(1, 0)
statusLabel.Position = UDim2.new(1, -14, 0, 14)
statusLabel.Size = UDim2.fromOffset(440, 44)
statusLabel.BackgroundTransparency = 1
statusLabel.TextXAlignment = Enum.TextXAlignment.Right
statusLabel.TextYAlignment = Enum.TextYAlignment.Top
statusLabel.Font = Enum.Font.Code
statusLabel.TextSize = 14
statusLabel.TextColor3 = Color3.fromRGB(190, 235, 255)
statusLabel.TextStrokeTransparency = 0.35
statusLabel.ZIndex = 2
statusLabel.Parent = screenGui

-- Use a fast preview while moving.
local PREVIEW_HEIGHT = 72
local HIGH_QUALITY_HEIGHT = 180
local PREVIEW_STEPS = 60
local HIGH_QUALITY_STEPS = 160
local PREVIEW_ROWS_PER_FRAME = 18
local HIGH_QUALITY_ROWS_PER_FRAME = 3
local HIGH_QUALITY_DELAY = 0.18

local viewportSize = camera.ViewportSize
local aspectRatio = viewportSize.X / math.max(viewportSize.Y, 1)
local previewWidth = math.max(96, math.min(192, math.floor(PREVIEW_HEIGHT * aspectRatio + 0.5)))
local highQualityWidth = math.max(240, math.min(384, math.floor(HIGH_QUALITY_HEIGHT * aspectRatio + 0.5)))

local previewRenderer = BlackHoleRenderer.new(previewWidth, PREVIEW_HEIGHT)
local highQualityRenderer = BlackHoleRenderer.new(highQualityWidth, HIGH_QUALITY_HEIGHT)
local settings = BlackHoleRenderer.DefaultSettings()

settings.mass = 1
settings.spin = 0.88
settings.zoom = 30
settings.cameraOrbitX = 0.5
settings.cameraOrbitY = 0.5
settings.diskDensity = 3.2
settings.diskTemperature = 14000
settings.diskSize = 50
settings.diskScaleHeight = 0.12
settings.lensingStrength = 0.82
settings.frameDraggingStrength = 1.15
settings.enableLensing = true
settings.enableDisk = true
settings.enableDoppler = true
settings.enableStars = true
settings.enablePhotonGlow = true
settings.enableJets = true
settings.enableRedshift = true
settings.showRedshift = false
settings.showKerrShadow = false
settings.lowQuality = false

local activeRenderer = highQualityRenderer
local activeWidth = highQualityWidth
local activeHeight = HIGH_QUALITY_HEIGHT
local activeRowsPerFrame = HIGH_QUALITY_ROWS_PER_FRAME
local renderMode = "HIGH QUALITY"
local currentRow = 0
local renderTime = os.clock()
local dragging = false
local lastMousePosition = Vector2.zero
local highQualityRenderTime = 0.0
local isDestroyed = false

local function showRenderer(renderer: any)
	imageLabel.ImageContent = Content.fromObject(renderer.Image)
end

local function beginRender(usePreview: boolean)
	if usePreview then
		activeRenderer = previewRenderer
		activeWidth = previewWidth
		activeHeight = PREVIEW_HEIGHT
		activeRowsPerFrame = PREVIEW_ROWS_PER_FRAME
		settings.maxRaySteps = PREVIEW_STEPS
		renderMode = "PREVIEW"
	else
		activeRenderer = highQualityRenderer
		activeWidth = highQualityWidth
		activeHeight = HIGH_QUALITY_HEIGHT
		activeRowsPerFrame = HIGH_QUALITY_ROWS_PER_FRAME
		settings.maxRaySteps = HIGH_QUALITY_STEPS
		renderMode = "HIGH QUALITY"
	end

	currentRow = 0
	renderTime = os.clock()
	showRenderer(activeRenderer)
end

local function scheduleHighQualityRender()
	highQualityRenderTime = os.clock() + HIGH_QUALITY_DELAY
end

local function updateOrbit(delta: Vector2)
	local size = imageLabel.AbsoluteSize
	local width = math.max(size.X, 1)
	local height = math.max(size.Y, 1)

	settings.cameraOrbitX = (settings.cameraOrbitX + delta.X / width) % 1
	settings.cameraOrbitY = math.clamp(settings.cameraOrbitY - delta.Y / height, 0.015, 0.985)
	beginRender(true)
end

imageLabel.InputBegan:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		dragging = true
		lastMousePosition = UserInputService:GetMouseLocation()
		highQualityRenderTime = 0
		beginRender(true)
	end
end)

UserInputService.InputChanged:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.MouseMovement and dragging then
		local position = UserInputService:GetMouseLocation()
		local delta = position - lastMousePosition
		lastMousePosition = position
		if delta.Magnitude > 0 then
			updateOrbit(delta)
		end
	elseif input.UserInputType == Enum.UserInputType.MouseWheel then
		settings.zoom = math.clamp(
			settings.zoom * math.exp(-input.Position.Z * 0.12),
			3,
			100
		)
		beginRender(true)
		scheduleHighQualityRender()
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.MouseButton1 and dragging then
		dragging = false
		scheduleHighQualityRender()
	end
end)

UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if processed then
		return
	end
	if input.KeyCode == Enum.KeyCode.R then
		settings.cameraOrbitX = 0.5
		settings.cameraOrbitY = 0.5
		settings.zoom = 30
		beginRender(false)
	end
end)

beginRender(false)

local renderConnection = RunService.Heartbeat:Connect(function()
	if isDestroyed then
		return
	end

	if not dragging and highQualityRenderTime > 0 and os.clock() >= highQualityRenderTime then
		highQualityRenderTime = 0
		beginRender(false)
	end

	if currentRow >= activeHeight then
		statusLabel.Text = string.format(
			"%s COMPLETE  |  %dx%d  |  %d steps  |  zoom %.1f",
			renderMode,
			activeWidth,
			activeHeight,
			settings.maxRaySteps,
			settings.zoom
		)
		return
	end

	local endRow = math.min(currentRow + activeRowsPerFrame, activeHeight)
	activeRenderer:RenderTile(
		0,
		currentRow,
		activeWidth,
		endRow,
		renderTime,
		settings
	)
	currentRow = endRow

	-- Update the image as rows finish.
	if renderMode == "PREVIEW" or currentRow >= activeHeight or currentRow % 12 == 0 then
		activeRenderer:Upload()
	end

	local progressPercent = math.floor(currentRow / activeHeight * 100 + 0.5)
	statusLabel.Text = string.format(
		"%s RENDERING %d%%  |  %dx%d  |  %d steps  |  zoom %.1f",
		renderMode,
		progressPercent,
		activeWidth,
		activeHeight,
		settings.maxRaySteps,
		settings.zoom
	)
end)

script.Destroying:Connect(function()
	isDestroyed = true
	renderConnection:Disconnect()
	previewRenderer:Destroy()
	highQualityRenderer:Destroy()
	screenGui:Destroy()
end)
