--[[
	AgentPicker: the Tools Agent's settings, in the palette's status bar.

	The status bar shows what the agent currently is, e.g. "ClaudeCode Opus5.5
	High". Clicking it opens a popup above the bar to pick the coding agent,
	its model and its thinking level. The server holds the settings and the
	choices (GET/POST /agent, see server/chat.js); this only displays them. A
	change applies from the agent's next turn.

	The button lives in host.statusSlot, which older loader plugins don't have;
	without it there's no picker (and one warning).
]]

local TextService = game:GetService("TextService")

local SDK = require(script.Parent.Parent.SDK)
local ServerApi = require(script.Parent.ServerApi)
local Theme = require(script.Parent.Theme)

local RETRY_DELAY = 3 -- seconds between tries while the server can't be reached
local RECHECK_DELAY = 3 -- after switching agents, when the server knows whether the new one can run
local BAR_TEXT_SIZE = 14
local BAR_RESERVED = 130 -- status bar width left for the connection status and the gear
local POPUP_WIDTH = 240
local POPUP_PADDING = 8
local OPTION_HEIGHT = 22
local OPTION_GAP = 4
local UNAVAILABLE_TEXT = "This agent can't be run. Details are in the server log."

local AgentPicker = {}
AgentPicker.__index = AgentPicker

local function create(className: string, props: { [string]: any }, children: { Instance }?): any
	local instance = Instance.new(className)
	for key, value in props do
		if key ~= "Parent" then
			(instance :: any)[key] = value
		end
	end
	if children then
		for _, child in children do
			child.Parent = instance
		end
	end
	if props.Parent then
		instance.Parent = props.Parent
	end
	return instance
end

local function isSettings(data: any): boolean
	return type(data) == "table" and type(data.agents) == "table" and type(data.efforts) == "table"
end

function AgentPicker.new(host: any)
	local self = setmetatable({}, AgentPicker)
	self.host = host
	self._maid = SDK.Maid.new()
	self._alive = true
	-- The server's last answer; kept across hot reloads so the label shows at once.
	self._data = host.persist.agentSettings
	self._busy = false -- a change is being sent
	self._error = nil :: string? -- why the last change failed
	self._hovered = false
	self._popup = nil :: TextButton?

	local slot = host.statusSlot
	if not slot then
		if not host.persist.agentPickerWarned then
			host.persist.agentPickerWarned = true
			warn("[StudioTools] The agent picker needs the current loader plugin: run `npm run install-plugin` and restart Studio.")
		end
		return self
	end

	local button = self._maid:add(create("TextButton", {
		Name = "Agent",
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Font = Theme.FONT,
		TextSize = BAR_TEXT_SIZE,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = "",
		Parent = slot,
	}))
	self.button = button
	button.MouseEnter:Connect(function()
		self._hovered = true
		self:_refreshButton()
	end)
	button.MouseLeave:Connect(function()
		self._hovered = false
		self:_refreshButton()
	end)
	button.Activated:Connect(function()
		if self._popup then
			self:_closePopup()
		else
			self:_openPopup()
		end
	end)

	self._maid:add(slot.Parent:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		self:_refreshButton()
	end))
	self._maid:add(host.container:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		self:_closePopup()
	end))
	self._maid:add(Theme.onChanged(function()
		self:_refreshButton()
		self:_renderPopup()
	end))

	self:_refreshButton()
	task.spawn(function()
		while self._alive and not self:_fetch() do
			task.wait(RETRY_DELAY)
		end
	end)
	return self
end

-- The status bar button: the current settings, as wide as its text unless
-- the bar is too narrow for it.
function AgentPicker:_refreshButton()
	local button: TextButton = self.button
	local data = self._data
	local text = if isSettings(data) and type(data.label) == "string" then data.label else "Agent…"
	button.Text = text
	button.TextColor3 = Theme.color(if self._hovered or self._popup then "MainText" else "DimmedText")
	local bar: GuiObject = self.host.statusSlot.Parent
	local wanted = math.ceil(TextService:GetTextSize(text, BAR_TEXT_SIZE, Theme.FONT, Vector2.new(2000, 100)).X) + 4
	local room = math.max(30, bar.AbsoluteSize.X - BAR_RESERVED)
	button.Size = UDim2.new(0, math.min(wanted, room), 1, 0)
end

function AgentPicker:_setData(data: any)
	self._data = data
	self.host.persist.agentSettings = data
	self:_refreshButton()
	self:_renderPopup()
end

-- Asks the server for the settings. Yields; returns whether it answered.
function AgentPicker:_fetch(): boolean
	local ok, data = ServerApi.request(self.host.serverUrl, "GET", "/agent")
	if not self._alive then
		return false
	end
	if ok and isSettings(data) then
		self:_setData(data)
		return true
	end
	return false
end

-- Sends a change ({ agent?, model?, effort? }) and shows the server's answer.
function AgentPicker:_set(change: { [string]: string })
	if self._busy then
		return
	end
	self._busy = true
	local switching = isSettings(self._data) and change.agent ~= self._data.agent
	task.spawn(function()
		local ok, data = ServerApi.request(self.host.serverUrl, "POST", "/agent", change)
		self._busy = false
		if not self._alive then
			return
		end
		if ok and isSettings(data) then
			self._error = nil
			self:_setData(data)
			if switching then
				-- The server checks whether the new agent can run; show the outcome.
				task.delay(RECHECK_DELAY, function()
					if self._alive and self._popup then
						self:_fetch()
					end
				end)
			end
		else
			self._error = if type(data) == "string" then data else "The setting couldn't be changed."
			self:_renderPopup()
		end
	end)
end

-- Popup -----------------------------------------------------------------------
-- A panel at the bottom-right of the palette, growing upwards from the status
-- bar, in a layer over the palette: clicking outside the panel closes it.

function AgentPicker:_openPopup()
	self:_closePopup()
	local layer = create("TextButton", {
		Name = "AgentPicker",
		Text = "",
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 40, -- over the palette's own popups
		Parent = self.host.container,
	})
	layer.Activated:Connect(function()
		self:_closePopup()
	end)
	self._popup = layer
	self._error = nil
	self:_renderPopup()
	self:_refreshButton()
	task.spawn(function()
		self:_fetch() -- the settings may have changed elsewhere
	end)
end

function AgentPicker:_closePopup()
	local layer = self._popup
	if not layer then
		return
	end
	self._popup = nil
	layer:Destroy()
	if self._alive then
		self:_refreshButton()
	end
end

-- (Re)builds the open popup's panel from the current settings.
function AgentPicker:_renderPopup()
	local layer = self._popup
	if not layer then
		return
	end
	local old = layer:FindFirstChild("Panel")
	if old then
		old:Destroy()
	end

	local container: GuiObject = self.host.container
	local panel = create("Frame", {
		Name = "Panel",
		Active = true, -- clicks on the panel don't reach the layer (which closes it)
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -4, 1, -3),
		Size = UDim2.fromOffset(math.min(POPUP_WIDTH, math.max(1, container.AbsoluteSize.X - 8)), 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = Theme.color("MainBackground"),
		BorderSizePixel = 1,
		BorderColor3 = Theme.color("Border"),
		Parent = layer,
	}, {
		create("UIPadding", {
			PaddingLeft = UDim.new(0, POPUP_PADDING),
			PaddingRight = UDim.new(0, POPUP_PADDING),
			PaddingTop = UDim.new(0, POPUP_PADDING - 2),
			PaddingBottom = UDim.new(0, POPUP_PADDING),
		}),
		create("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 3) }),
	})

	local order = 0
	local function add(instance: GuiObject)
		order += 1
		instance.LayoutOrder = order
		instance.Parent = panel
	end
	local function text(value: string, props: { [string]: any }?)
		local base = {
			BackgroundTransparency = 1,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			Font = Theme.FONT,
			TextSize = BAR_TEXT_SIZE,
			TextColor3 = Theme.color("DimmedText"),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextWrapped = true,
			Text = value,
		}
		if props then
			for key, propValue in props do
				base[key] = propValue
			end
		end
		add(create("TextLabel", base))
	end
	-- A row of equally wide buttons, one per item ({ id, name }); the picked one is filled.
	local function options(items: { any }, pickedId: string, onPick: (string) -> ())
		local row = create("Frame", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, OPTION_HEIGHT),
		}, {
			create("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal,
				SortOrder = Enum.SortOrder.LayoutOrder,
				Padding = UDim.new(0, OPTION_GAP),
			}),
		})
		local count = math.max(1, #items)
		for index, item in items do
			local picked = item.id == pickedId
			local fill = if picked then Theme.ACCENT else Theme.buttonFill()
			local option = create("TextButton", {
				Name = tostring(item.id),
				LayoutOrder = index,
				AutoButtonColor = false,
				BorderSizePixel = 0,
				BackgroundColor3 = fill,
				Size = UDim2.new(1 / count, -math.ceil(OPTION_GAP * (count - 1) / count), 1, 0),
				Font = if picked then Theme.FONT_BOLD else Theme.FONT,
				TextSize = BAR_TEXT_SIZE,
				TextColor3 = if picked then Color3.new(1, 1, 1) else Theme.color("ButtonText"),
				TextTruncate = Enum.TextTruncate.AtEnd,
				Text = tostring(item.name),
				Parent = row,
			}, { create("UICorner", { CornerRadius = UDim.new(0, 4) }) })
			option.MouseEnter:Connect(function()
				option.BackgroundColor3 = Theme.shade(fill, 0.1)
			end)
			option.MouseLeave:Connect(function()
				option.BackgroundColor3 = fill
			end)
			option.Activated:Connect(function()
				if not picked then
					onPick(item.id)
				end
			end)
		end
		add(row)
	end

	local data = self._data
	local current = nil
	if isSettings(data) then
		for _, entry in data.agents do
			if entry.id == data.agent then
				current = entry
			end
		end
	end
	if not current then
		text("The tool server hasn't answered yet. Is `npm start` running?")
		return
	end

	text("AGENT", { Font = Theme.FONT_BOLD, TextSize = BAR_TEXT_SIZE - 2 })
	options(data.agents, data.agent, function(id)
		self:_set({ agent = id })
	end)
	text("MODEL", { Font = Theme.FONT_BOLD, TextSize = BAR_TEXT_SIZE - 2 })
	options(current.models, current.model, function(id)
		self:_set({ agent = current.id, model = id })
	end)
	text("THINKING", { Font = Theme.FONT_BOLD, TextSize = BAR_TEXT_SIZE - 2 })
	options(data.efforts, current.effort, function(id)
		self:_set({ agent = current.id, effort = id })
	end)

	if self._error then
		text(self._error, { TextColor3 = Theme.color("ErrorText") })
	elseif data.available == false then
		text(UNAVAILABLE_TEXT, { TextColor3 = Theme.color("ErrorText") })
	end
end

function AgentPicker:destroy()
	self._alive = false
	self:_closePopup()
	self._maid:clean()
end

return AgentPicker
