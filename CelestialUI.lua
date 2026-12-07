--!strict
--[[
	╔══════════════════════════════════════════════════════════════════════════╗
	║  CelestialUI — UI-библиотека для Roblox (Luau), клиентская часть         ║
	╚══════════════════════════════════════════════════════════════════════════╝

	ГДЕ ЗАПУСКАТЬ
	  LocalScript в StarterPlayer > StarterPlayerScripts (или StarterGui).
	  Чтобы использовать как библиотеку: вставьте в ModuleScript, поставьте
	  RUN_DEMO = false и сделайте  local UI = require(module).

	ВАЖНО
	  • Это чисто клиентский интерфейс: состояние функций существует только на
	    клиенте и ничего не отправляет на сервер. Если функции позже начнут влиять
	    на геймплей (здоровье, валюта, позиция, кулдауны) — проверяйте всё на сервере.
	  • Все картинки/логотипы берутся из таблицы Assets ниже. Пока там "rbxassetid://0",
	    логотип и иконки рисуются процедурно (приближение оригинала) — подставьте свои ID.

	БЫСТРЫЙ СТАРТ (API)
	  local UI = require(module)            -- при RUN_DEMO = false
	  local window = UI.new({ Name = "Celestial", UID = "1", ToggleKey = Enum.KeyCode.RightShift })
	  local combat = window:AddColumn("Combat")
	  local aura = combat:AddFunction({ Name = "Attack Aura", Callback = function(enabled) end })
	  aura:AddToggle({ Name = "Players", Default = true })
	  aura:AddSlider({ Name = "Range", Min = 1, Max = 6, Default = 3, Step = 0.1, Suffix = " st" })
	  aura:AddMode({ Name = "Mode", Options = { "Single", "Multi" } })
	  -- Bind у каждой функции есть всегда (строка внизу Dropdown); aura:SetBind({ Key = Enum.KeyCode.R })
	  window:AddConfigsColumn()             -- колонка Configs (сохранить/загрузить состояние)
	  UI.Features.HUD(window, someColumn)   -- HUD; UI.Features.Trails(window, someColumn) — Trails
	  window:Destroy()                      -- полная очистка (GUI, подписки, Tween, Highlight)

	УПРАВЛЕНИЕ
	  RightShift — показать/скрыть окно.
	  ЛКМ по функции — включить/выключить.   ПКМ — открыть/закрыть Dropdown настроек
	  (на сенсоре — долгое нажатие).   В Dropdown у каждой функции есть строка Bind:
	  ЛКМ — назначить (нажмите клавишу), ПКМ / Esc / Backspace — очистить.
]]

local RUN_DEMO = false -- false → только библиотека (return Library), без демо-окна

--------------------------------------------------------------------------------
-- ASSETS — единственное место, где задаются ID ресурсов. Подставьте свои.
--------------------------------------------------------------------------------
local Assets = {
	-- Логотип в Watermark (круг слева от "Celestial / UID") — HUD → Watermark.
	Logo = "rbxassetid://126946433097009",

	Icons = {
		-- Скрещённые мечи в панели Kill Feed — HUD → Kill Feed.
		KillFeed = "rbxassetid://87153383617295",
		-- Маленький треугольник ▾ справа на кнопке функции, у которой есть настройки.
		Arrow = "rbxassetid://107466177907852",
	},
}

--------------------------------------------------------------------------------
-- Сервисы
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local TextService = game:GetService("TextService")
local HttpService = game:GetService("HttpService")
local Workspace = game:GetService("Workspace")

--------------------------------------------------------------------------------
-- Публичные типы
--------------------------------------------------------------------------------
export type Connection = { Connected: boolean, Disconnect: (self: Connection) -> () }

export type Signal<T...> = {
	Connect: (self: Signal<T...>, handler: (T...) -> ()) -> Connection,
	Fire: (self: Signal<T...>, T...) -> (),
	Destroy: (self: Signal<T...>) -> (),
}

-- Бинд: либо клавиша клавиатуры, либо средняя кнопка мыши.
export type BindValue = { Key: Enum.KeyCode?, Mouse: Enum.UserInputType? }

--------------------------------------------------------------------------------
-- Утилиты: Maid (очистка), Signal, конструкторы Instance, мелкие помощники
--------------------------------------------------------------------------------
local TAG = "[CelestialUI] "

local function warnf(message: string, ...: any)
	warn(TAG .. string.format(message, ...))
end

-- Проверка аргументов публичного API (типы Luau стираются в рантайме!).
local function expect(condition: boolean, message: string)
	if not condition then
		error(TAG .. message, 3)
	end
end

------------------------------------ Maid ---------------------------------------
type CleanItem = RBXScriptConnection | Instance | (() -> ()) | { Destroy: (any) -> () } | { Disconnect: (any) -> () }

export type Maid = {
	Give: (self: Maid, item: CleanItem) -> CleanItem,
	Clean: (self: Maid) -> (),
	_items: { CleanItem },
}

local MaidImpl = {}
MaidImpl.__index = MaidImpl

local function cleanItem(item: any)
	local kind = typeof(item)
	if kind == "RBXScriptConnection" then
		item:Disconnect()
	elseif kind == "Instance" then
		item:Destroy()
	elseif kind == "function" then
		item()
	elseif kind == "table" then
		if type(item.Destroy) == "function" then
			item:Destroy()
		elseif type(item.Disconnect) == "function" then
			item:Disconnect()
		end
	end
end

function MaidImpl.new(): Maid
	return setmetatable({ _items = {} }, MaidImpl) :: any
end

function MaidImpl.Give(self: Maid, item: CleanItem): CleanItem
	table.insert(self._items, item)
	return item
end

-- Очищает в обратном порядке. Ошибка одного элемента не прерывает остальные:
-- task.spawn печатает её в Output (не глотаем), цикл продолжается.
function MaidImpl.Clean(self: Maid)
	local items = self._items
	self._items = {}
	for i = #items, 1, -1 do
		task.spawn(cleanItem, items[i])
	end
end

----------------------------------- Signal --------------------------------------
local SignalImpl = {}
SignalImpl.__index = SignalImpl
local ConnectionImpl = {}
ConnectionImpl.__index = ConnectionImpl

function SignalImpl.new(): any
	return setmetatable({ _handlers = {} }, SignalImpl)
end

function SignalImpl.Connect(self: any, handler: (...any) -> ()): Connection
	expect(type(handler) == "function", "Signal:Connect ожидает функцию")
	local connection = setmetatable({ Connected = true, _signal = self, _handler = handler }, ConnectionImpl)
	table.insert(self._handlers, connection)
	return connection :: any
end

function ConnectionImpl.Disconnect(self: any)
	if not self.Connected then
		return
	end
	self.Connected = false
	local list = self._signal._handlers
	local index = table.find(list, self)
	if index then
		table.remove(list, index)
	end
end

-- Обработчики запускаются через task.spawn: ошибка в одном не ломает остальные и вызывающий код.
function SignalImpl.Fire(self: any, ...: any)
	local handlers: { any } = table.clone(self._handlers)
	for _, connection in handlers do
		if connection.Connected then
			task.spawn(connection._handler, ...)
		end
	end
end

function SignalImpl.Destroy(self: any)
	for _, connection in self._handlers do
		connection.Connected = false
	end
	table.clear(self._handlers)
end

------------------------------ Конструкторы GUI ---------------------------------
-- make: применяет свойства; Parent ставится последним (меньше перерасчётов лейаута).
local function make<T>(instance: T, props: { [string]: any }?): T
	if props then
		local parent: any = nil
		for key, value in props do
			if key == "Parent" then
				parent = value
			else
				(instance :: any)[key] = value
			end
		end
		if parent ~= nil then
			(instance :: any).Parent = parent
		end
	end
	return instance
end

local function rgb(r: number, g: number, b: number): Color3
	return Color3.fromRGB(r, g, b)
end

local function newFrame(props: { [string]: any }?): Frame
	local frame = Instance.new("Frame")
	frame.BorderSizePixel = 0
	frame.BackgroundColor3 = Color3.new(1, 1, 1)
	return make(frame, props)
end

local function newLabel(props: { [string]: any }?): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.AutoLocalize = false
	label.Text = ""
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextSize = 10
	return make(label, props)
end

local function newButton(props: { [string]: any }?): TextButton
	local button = Instance.new("TextButton")
	button.BackgroundTransparency = 1
	button.BorderSizePixel = 0
	button.AutoButtonColor = false
	button.AutoLocalize = false
	button.Selectable = false
	button.Text = ""
	button.TextSize = 10
	return make(button, props)
end

local function newImage(props: { [string]: any }?): ImageLabel
	local image = Instance.new("ImageLabel")
	image.BackgroundTransparency = 1
	image.BorderSizePixel = 0
	image.ScaleType = Enum.ScaleType.Fit
	return make(image, props)
end

local function addCorner(parent: Instance, radius: number): UICorner
	return make(Instance.new("UICorner"), { CornerRadius = UDim.new(0, radius), Parent = parent })
end

local function addStroke(
	parent: Instance,
	color: Color3,
	thickness: number,
	transparency: number?,
	mode: Enum.ApplyStrokeMode?
): UIStroke
	return make(Instance.new("UIStroke"), {
		ApplyStrokeMode = mode or Enum.ApplyStrokeMode.Border,
		Color = color,
		Thickness = thickness,
		Transparency = transparency or 0,
		Parent = parent,
	})
end

local function addPadding(parent: Instance, left: number, right: number, top: number, bottom: number): UIPadding
	return make(Instance.new("UIPadding"), {
		PaddingLeft = UDim.new(0, left),
		PaddingRight = UDim.new(0, right),
		PaddingTop = UDim.new(0, top),
		PaddingBottom = UDim.new(0, bottom),
		Parent = parent,
	})
end

local function addList(parent: Instance, direction: Enum.FillDirection, gap: number): UIListLayout
	return make(Instance.new("UIListLayout"), {
		FillDirection = direction,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, gap),
		Parent = parent,
	})
end

-- ColorSequence из списка цветов (равномерно) или с явными позициями.
local function colorSeq(colors: { Color3 }, times: { number }?): ColorSequence
	local count = #colors
	if count == 1 then
		return ColorSequence.new(colors[1], colors[1])
	end
	local keypoints: { ColorSequenceKeypoint } = {}
	for index, color in colors do
		local position = if times then times[index] else (index - 1) / (count - 1)
		table.insert(keypoints, ColorSequenceKeypoint.new(position, color))
	end
	return ColorSequence.new(keypoints)
end

local function addGradient(parent: Instance, colors: { Color3 }, rotation: number?, times: { number }?): UIGradient
	return make(Instance.new("UIGradient"), {
		Color = colorSeq(colors, times),
		Rotation = rotation or 0,
		Parent = parent,
	})
end

local function clamp01(x: number): number
	return math.clamp(x, 0, 1)
end

-- Округление до шага (step > 0).
local function snap(value: number, step: number): number
	if step <= 0 then
		return value
	end
	return math.floor(value / step + 0.5) * step
end

local function formatNumber(value: number, decimals: number): string
	return string.format("%." .. tostring(math.max(0, decimals)) .. "f", value)
end

-- Ширина текста без привязки к GuiObject. Метод асинхронный (может yield) —
-- вызывайте из task.spawn. При ошибке — грубая оценка, чтобы UI не ломался.
local function measureText(text: string, size: number, font: Font): number
	local params = Instance.new("GetTextBoundsParams")
	params.Text = text
	params.Font = font
	params.Size = size
	params.Width = 10000
	local ok, result = pcall(function()
		return TextService:GetTextBoundsAsync(params)
	end)
	params:Destroy()
	if ok then
		return (result :: Vector2).X
	end
	warnf("GetTextBoundsAsync не удался (%s) — используется оценка ширины", tostring(result))
	return #text * size * 0.62
end

--------------------------------------------------------------------------------
-- Тема. Все значения сняты с референс-скриншотов (единицы = пиксели оригинала
-- 1280x675; библиотека сама масштабирует их через UIScale). Меняйте до CreateWindow.
--------------------------------------------------------------------------------
local Theme = {
	-- Montserrat в Roblox: rbxasset://fonts/families/Montserrat.json (веса задаются Enum.FontWeight)
	FontFamily = "rbxasset://fonts/families/Montserrat.json",

	-- Градиент включённых кнопок: слева голубой → справа фиолетовый (сэмплирован с «Shield Breaker»)
	GradLeft = rgb(61, 163, 207),
	GradRight = rgb(80, 35, 170),
	-- Шапка колонки: тот же градиент, но с наклоном ≈20° и чуть более «пыльными» тонами
	HeaderStops = { rgb(75, 141, 218), rgb(74, 96, 189), rgb(71, 55, 170) },
	HeaderRotation = 20,

	Panel = rgb(225, 226, 230), -- фон тела колонки (рамка вокруг строк)
	PanelLine = rgb(230, 235, 255), -- светлая линия между шапкой и телом
	Row = rgb(255, 255, 255),
	RowShadow = rgb(181, 181, 181), -- серая «подложка» под строкой (тень 2px)
	RowRim = rgb(196, 176, 238), -- лавандовый ореол вокруг включённой строки (виден в рамке панели)
	RowText = rgb(14, 14, 16),
	RowTextOn = rgb(255, 255, 255),
	HeaderText = rgb(255, 255, 255),

	-- Dropdown настроек и его элементы
	DropBackground = rgb(246, 247, 250),
	SettingText = rgb(36, 37, 44),
	SettingMuted = rgb(112, 114, 124),
	Accent = rgb(74, 92, 192),
	Track = rgb(205, 208, 218),
	CheckBorder = rgb(170, 172, 182),

	-- Configs
	ConfigButton = rgb(181, 181, 181),
	ConfigButtonText = rgb(255, 255, 255),
	ConfigTextMuted = rgb(128, 130, 140),

	-- Стрелка ▾ на кнопке: оригинал показывает её только у функций с настройками.
	-- true → показывать у всех (ПКМ открывает Dropdown с Bind у любой функции в любом случае).
	ArrowAlways = false,

	Shimmer = {
		Amplitude = 0.38, -- насколько «ходит» градиент (доля ширины, 0..1)
		Period = 3.4, -- секунд в одну сторону (туда-обратно = 2×)
		Headers = true, -- переливать и шапки колонок
	},
}

local Metrics = {
	DesignHeight = 675, -- высота референсного скриншота; база авто-масштаба
	ColumnWidth = 135,
	ColumnGap = 11.75,
	TopMargin = 9.5,
	HeaderHeight = 21,
	HeaderCorner = 5,
	PanelCorner = 5,
	PadTop = 7.5,
	PadSide = 2.5,
	PadBottom = 3.2,
	RowHeight = 23,
	RowGap = 2.4,
	RowCorner = 3,
	RowTextSize = 10,
	HeaderTextSize = 13,
	-- Dropdown
	DropPadV = 3,
	DropPadLeft = 9,
	DropPadRight = 6,
	DropRowGap = 2,
	SettingHeight = 19,
	SliderHeight = 27,
	SettingTextSize = 9,
	AccentBarWidth = 2,
}

local function fontFace(weight: Enum.FontWeight): Font
	return Font.new(Theme.FontFamily, weight, Enum.FontStyle.Normal)
end

--------------------------------------------------------------------------------
-- Анимации
--------------------------------------------------------------------------------
local Anim = {}

function Anim.tween(
	instance: Instance,
	duration: number,
	goal: { [string]: any },
	style: Enum.EasingStyle?,
	direction: Enum.EasingDirection?
): Tween
	local info = TweenInfo.new(duration, style or Enum.EasingStyle.Quad, direction or Enum.EasingDirection.Out)
	local tween = TweenService:Create(instance, info, goal)
	tween:Play()
	return tween
end

-- Мгновенно (duration <= 0) или плавно применяет свойства.
function Anim.apply(instance: Instance, duration: number, goal: { [string]: any })
	if duration <= 0 then
		for key, value in goal do
			(instance :: any)[key] = value
		end
	else
		Anim.tween(instance, duration, goal)
	end
end

-- «Переливание»: UIGradient.Offset плавно ходит туда-обратно (Sine InOut, без скачков).
-- Цвета не меняются — палитра остаётся исходной, двигается только граница перехода.
-- Одна бесконечная Tween на градиент (без Lua-циклов); ставится на паузу, когда
-- кнопка выключена, Dropdown закрыт или окно скрыто.
export type ShimmerHandle = {
	SetWanted: (self: ShimmerHandle, wanted: boolean) -> (),
	Destroy: (self: ShimmerHandle) -> (),
}

export type ShimmerOptions = { Amplitude: number?, Period: number?, Wanted: boolean? }

local ShimmerHandleImpl = {}
ShimmerHandleImpl.__index = ShimmerHandleImpl
local ShimmerGroupImpl = {}
ShimmerGroupImpl.__index = ShimmerGroupImpl
local shimmerRandom = Random.new()

function ShimmerHandleImpl._apply(self: any, groupActive: boolean)
	local shouldPlay = groupActive and self._wanted
	if shouldPlay == self._playing then
		return
	end
	self._playing = shouldPlay
	if shouldPlay then
		self._tween:Play()
	else
		self._tween:Pause()
	end
end

function ShimmerHandleImpl.SetWanted(self: any, wanted: boolean)
	self._wanted = wanted
	self:_apply(self._group:IsActive())
end

function ShimmerHandleImpl.Destroy(self: any)
	if self._dead then
		return
	end
	self._dead = true
	self._tween:Cancel()
	self._tween:Destroy()
	local list = self._group._handles
	local index = table.find(list, self)
	if index then
		table.remove(list, index)
	end
end

function ShimmerGroupImpl.new(parent: any?, enabled: boolean): any
	local group = setmetatable({ _enabled = enabled, _parent = parent, _handles = {}, _children = {}, _dead = false }, ShimmerGroupImpl)
	if parent then
		table.insert(parent._children, group)
	end
	return group
end

function ShimmerGroupImpl.IsActive(self: any): boolean
	if self._dead or not self._enabled then
		return false
	end
	if self._parent then
		return self._parent:IsActive()
	end
	return true
end

function ShimmerGroupImpl._refresh(self: any)
	local active = self:IsActive()
	for _, handle in self._handles do
		handle:_apply(active)
	end
	for _, child in self._children do
		child:_refresh()
	end
end

function ShimmerGroupImpl.SetEnabled(self: any, enabled: boolean)
	if self._enabled == enabled then
		return
	end
	self._enabled = enabled
	self:_refresh()
end

function ShimmerGroupImpl.CreateChild(self: any, enabled: boolean): any
	return ShimmerGroupImpl.new(self, enabled)
end

function ShimmerGroupImpl.Add(self: any, gradient: UIGradient, options: ShimmerOptions?): ShimmerHandle
	local amplitude = (options and options.Amplitude) or Theme.Shimmer.Amplitude
	local period = (options and options.Period) or Theme.Shimmer.Period
	period += shimmerRandom:NextNumber(0, 1.2) -- разные периоды: кнопки не двигаются «строем»
	gradient.Offset = Vector2.new(-amplitude, 0)
	local info = TweenInfo.new(period, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
	local tween = TweenService:Create(gradient, info, { Offset = Vector2.new(amplitude, 0) })
	local handle = setmetatable({
		_group = self,
		_tween = tween,
		_wanted = not (options and options.Wanted == false),
		_playing = false,
		_dead = false,
	}, ShimmerHandleImpl)
	table.insert(self._handles, handle)
	handle:_apply(self:IsActive())
	return handle :: any
end

function ShimmerGroupImpl.Destroy(self: any)
	self._dead = true
	local handles: { any } = table.clone(self._handles)
	for _, handle in handles do
		handle:Destroy()
	end
	local children: { any } = table.clone(self._children)
	for _, child in children do
		child:Destroy()
	end
	if self._parent then
		local list = self._parent._children
		local index = table.find(list, self)
		if index then
			table.remove(list, index)
		end
	end
end

--------------------------------------------------------------------------------
-- Бинды: подписи, сравнение, (де)сериализация
--------------------------------------------------------------------------------
local KEY_LABELS: { [string]: string } = {
	LeftShift = "LShift", RightShift = "RShift", LeftControl = "LCtrl", RightControl = "RCtrl",
	LeftAlt = "LAlt", RightAlt = "RAlt", Return = "Enter", Backspace = "Bksp", CapsLock = "Caps",
	Zero = "0", One = "1", Two = "2", Three = "3", Four = "4", Five = "5", Six = "6", Seven = "7", Eight = "8", Nine = "9",
	KeypadZero = "Num0", KeypadOne = "Num1", KeypadTwo = "Num2", KeypadThree = "Num3", KeypadFour = "Num4",
	KeypadFive = "Num5", KeypadSix = "Num6", KeypadSeven = "Num7", KeypadEight = "Num8", KeypadNine = "Num9",
	KeypadPeriod = "Num.", KeypadPlus = "Num+", KeypadMinus = "Num-", KeypadMultiply = "Num*", KeypadDivide = "Num/",
	Backquote = "`", Minus = "-", Equals = "=", LeftBracket = "[", RightBracket = "]", BackSlash = "\\",
	Semicolon = ";", Quote = "'", Comma = ",", Period = ".", Slash = "/",
	PageUp = "PgUp", PageDown = "PgDn", Insert = "Ins", Delete = "Del", Escape = "Esc",
}

-- Эти клавиши при «захвате» очищают бинд, а не назначаются.
local CLEAR_KEYS: { Enum.KeyCode } = { Enum.KeyCode.Escape, Enum.KeyCode.Backspace, Enum.KeyCode.Delete }

local function bindLabel(bind: BindValue?): string
	if bind == nil then
		return "None"
	end
	if bind.Key then
		return KEY_LABELS[bind.Key.Name] or bind.Key.Name
	end
	if bind.Mouse then
		return "MB3"
	end
	return "None"
end

local function bindEquals(a: BindValue?, b: BindValue?): boolean
	if a == nil or b == nil then
		return a == b
	end
	return a.Key == b.Key and a.Mouse == b.Mouse
end

local function bindMatches(bind: BindValue, input: InputObject): boolean
	if bind.Key ~= nil then
		return input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == bind.Key
	end
	if bind.Mouse ~= nil then
		return input.UserInputType == bind.Mouse
	end
	return false
end

-- Что можно назначить на бинд: клавиатура и средняя кнопка мыши (ЛКМ/ПКМ заняты интерфейсом).
local function bindFromInput(input: InputObject): BindValue?
	-- Enum.KeyCode.Unknown в дампе API отсутствует как константа, поэтому сравниваем по имени
	if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode.Name ~= "Unknown" then
		return { Key = input.KeyCode }
	end
	if input.UserInputType == Enum.UserInputType.MouseButton3 then
		return { Mouse = Enum.UserInputType.MouseButton3 }
	end
	return nil
end

local function isClearKey(input: InputObject): boolean
	return input.UserInputType == Enum.UserInputType.Keyboard and table.find(CLEAR_KEYS, input.KeyCode) ~= nil
end

local function bindSerialize(bind: BindValue?): string?
	if bind == nil then
		return nil
	end
	if bind.Key then
		return "Key:" .. bind.Key.Name
	end
	if bind.Mouse then
		return "Mouse:" .. bind.Mouse.Name
	end
	return nil
end

local function bindParse(text: any): BindValue?
	if type(text) ~= "string" then
		return nil
	end
	local kind, name = string.match(text, "^(%a+):(%w+)$")
	if kind == "Key" and name then
		local item = Enum.KeyCode:FromName(name)
		if item then
			return { Key = item :: Enum.KeyCode }
		end
	elseif kind == "Mouse" and name == "MouseButton3" then
		return { Mouse = Enum.UserInputType.MouseButton3 }
	end
	return nil
end

--------------------------------------------------------------------------------
-- Типы объектов библиотеки
--------------------------------------------------------------------------------
export type ToggleOptions = { Name: string, Default: boolean?, Flag: string?, Callback: ((value: boolean) -> ())? }
export type SliderOptions = {
	Name: string,
	Min: number,
	Max: number,
	Default: number?,
	Step: number?,
	Decimals: number?,
	Suffix: string?,
	Flag: string?,
	Callback: ((value: number) -> ())?,
}
export type ModeOptions = { Name: string, Options: { string }, Default: string?, Flag: string?, Callback: ((value: string) -> ())? }
export type FunctionOptions = {
	Name: string,
	Flag: string?,
	Default: boolean?,
	Bind: BindValue?,
	Callback: ((enabled: boolean) -> ())?,
}

export type Setting = {
	Name: string,
	Flag: string,
	Kind: string,
	Height: number,
	Root: Frame,
	Changed: Signal<any>,
	Get: (self: Setting) -> any,
	Set: (self: Setting, value: any) -> (),
	Destroy: (self: Setting) -> (),
}

export type Fn = {
	Name: string,
	Flag: string,
	Enabled: boolean,
	Bind: BindValue?,
	Open: boolean,
	Settings: { Setting },
	Toggled: Signal<boolean>,
	BindChanged: Signal<BindValue?>,
	Column: Column,
	SetEnabled: (self: Fn, value: boolean) -> (),
	Toggle: (self: Fn) -> (),
	SetBind: (self: Fn, bind: BindValue?) -> (),
	SetOpen: (self: Fn, open: boolean) -> (),
	AddToggle: (self: Fn, options: ToggleOptions) -> Setting,
	AddSlider: (self: Fn, options: SliderOptions) -> Setting,
	AddMode: (self: Fn, options: ModeOptions) -> Setting,
	GetSetting: (self: Fn, flag: string) -> Setting?,
	Destroy: (self: Fn) -> (),
	-- внутреннее
	_window: Window,
	_maid: Maid,
	_item: Frame,
	_row: Frame,
	_button: TextButton,
	_fill: Frame,
	_rim: UIStroke,
	_label: TextLabel,
	_hover: Frame,
	_arrow: ArrowHandle,
	_dropClip: Frame,
	_dropPanel: Frame,
	_dropList: Frame,
	_bindText: TextLabel,
	_callback: ((enabled: boolean) -> ())?,
	_settingsHeight: number,
	_dropTween: Tween?,
	_shimmers: any,
	_rowShimmer: ShimmerHandle,
	_dead: boolean,
	_refreshOverlay: (() -> ())?,
	_stopBindCapture: (() -> ())?,
	_applyVisual: (self: Fn, animate: boolean) -> (),
	_refreshBindText: (self: Fn) -> (),
	_relayoutDrop: (self: Fn, animate: boolean) -> (),
	_addSetting: (self: Fn, setting: Setting) -> Setting,
}

export type ColumnOptions = { Title: string, Custom: boolean? }

export type Column = {
	Title: string,
	Window: Window,
	Functions: { Fn },
	Holder: Frame,
	Body: ScrollingFrame, -- сюда кладётся содержимое
	AddFunction: (self: Column, options: FunctionOptions) -> Fn,
	Destroy: (self: Column) -> (),
	-- внутреннее
	_maid: Maid,
	_bodyHolder: Frame,
	_bodyBackground: Frame,
	_header: Frame,
	_contentHeight: number,
	_fixedHeight: number?,
	_items: { Frame },
	_relayout: (self: Column) -> (),
	_registerItem: (self: Column, item: Frame) -> (),
}

export type ConfigAdapter = {
	List: () -> { string },
	Read: (name: string) -> string?,
	Write: (name: string, json: string) -> (),
	Delete: (name: string) -> (),
	Files: (() -> ())?,
}

export type WindowOptions = {
	Name: string?,
	UID: string?,
	ToggleKey: Enum.KeyCode?,
	Scale: number?, -- nil = автоматически от высоты экрана
	Visible: boolean?,
	ConfigAdapter: ConfigAdapter?,
}

export type Capture = { onInput: (input: InputObject) -> (), onCancel: () -> () }

export type Window = {
	Name: string,
	UID: string,
	ToggleKey: Enum.KeyCode,
	Columns: { Column },
	Functions: { Fn },
	FunctionAdded: Signal<Fn>,
	FunctionRemoved: Signal<Fn>,
	FunctionToggled: Signal<Fn, boolean>,
	BindChanged: Signal<Fn>,
	VisibilityChanged: Signal<boolean>,
	ConfigsChanged: Signal<>,
	Destroying: Signal<>,
	Maid: Maid, -- сюда фичи регистрируют свою очистку
	Gui: ScreenGui,
	AddColumn: (self: Window, title: string) -> Column,
	AddConfigsColumn: (self: Window, title: string?) -> Column,
	SetVisible: (self: Window, visible: boolean) -> (),
	Toggle: (self: Window) -> (),
	IsVisible: (self: Window) -> boolean,
	GetFunction: (self: Window, flag: string) -> Fn?,
	SetScale: (self: Window, scale: number?) -> (),
	GetScale: (self: Window) -> number,
	ExportConfig: (self: Window) -> { [string]: any },
	ImportConfig: (self: Window, data: any) -> (),
	SaveConfig: (self: Window, name: string) -> boolean,
	LoadConfig: (self: Window, name: string) -> boolean,
	DeleteConfig: (self: Window, name: string) -> (),
	ListConfigs: (self: Window) -> { string },
	Destroy: (self: Window) -> (),
	-- внутреннее
	_root: Frame,
	_uiScale: UIScale,
	_columnsFrame: Frame,
	_shimmers: any,
	_visible: boolean,
	_destroyed: boolean,
	_scaleOverride: number?,
	_capture: Capture?,
	_adapter: ConfigAdapter,
	_selectedConfig: string,
	_closeTween: Tween?,
	_relayoutScale: (self: Window) -> (),
	_maxBodyHeight: (self: Window) -> number,
	_autoScale: (self: Window) -> number,
	_beginCapture: (self: Window, onInput: (input: InputObject) -> (), onCancel: () -> ()) -> (() -> ()),
	_cancelCapture: (self: Window) -> (),
}

--------------------------------------------------------------------------------
-- Ресурсы: проверка Asset ID и процедурные заменители иконок
--------------------------------------------------------------------------------
local function hasAsset(id: string?): boolean
	return id ~= nil and id ~= "" and id ~= "rbxassetid://0" and id ~= "rbxassetid://"
end

-- Стрелка ▾. Если в Assets.Icons.Arrow есть ID — это ImageLabel. Иначе рисуем треугольник
-- двумя половинками: у каждой UIGradient с «жёстким» порогом прозрачности режет прямоугольник
-- по диагонали (получается равнобедренный треугольник нужных пропорций, как ▾ в оригинале).
-- Поворот корня на 180° (открытый Dropdown) переворачивает обе половинки вместе.
export type ArrowHandle = {
	Root: GuiObject,
	SetColor: (color: Color3, animate: boolean) -> (),
	SetOpen: (open: boolean) -> (),
}

local ARROW_WIDTH, ARROW_HEIGHT = 5.5, 4
local ARROW_INSET = 5.5 -- расстояние от правого края строки до края стрелки

local function createArrow(parent: Instance, color: Color3): ArrowHandle
	if hasAsset(Assets.Icons.Arrow) then
		local image = newImage({
			Name = "Arrow",
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -3, 0.5, 0),
			Size = UDim2.fromOffset(9, 9),
			Image = Assets.Icons.Arrow,
			ImageColor3 = color,
			ZIndex = 5,
			Parent = parent,
		})
		return {
			Root = image,
			SetColor = function(newColor: Color3, animate: boolean)
				Anim.apply(image, if animate then 0.18 else 0, { ImageColor3 = newColor })
			end,
			SetOpen = function(open: boolean)
				Anim.tween(image, 0.2, { Rotation = if open then 180 else 0 })
			end,
		}
	end
	local root = newFrame({
		Name = "Arrow",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -ARROW_INSET, 0.5, 0),
		Size = UDim2.fromOffset(ARROW_WIDTH, ARROW_HEIGHT),
		ZIndex = 5,
		Parent = parent,
	})
	local halfWidth = ARROW_WIDTH / 2
	-- Левая половина: непрозрачна выше диагонали «верх-лево → низ-право», правая — зеркально.
	local rightAngle = math.deg(math.atan2(halfWidth, ARROW_HEIGHT))
	local cut = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.499, 0),
		NumberSequenceKeypoint.new(0.5, 1),
		NumberSequenceKeypoint.new(1, 1),
	})
	local halves: { Frame } = {}
	for _, spec in { { 0, 180 - rightAngle }, { halfWidth, rightAngle } } do
		local half = newFrame({
			Name = "Half",
			BackgroundColor3 = color,
			Position = UDim2.fromOffset(spec[1], 0),
			Size = UDim2.fromOffset(halfWidth, ARROW_HEIGHT),
			ZIndex = 5,
			Parent = root,
		})
		make(Instance.new("UIGradient"), { Transparency = cut, Rotation = spec[2], Parent = half })
		table.insert(halves, half)
	end
	return {
		Root = root,
		SetColor = function(newColor: Color3, animate: boolean)
			for _, half in halves do
				Anim.apply(half, if animate then 0.18 else 0, { BackgroundColor3 = newColor })
			end
		end,
		SetOpen = function(open: boolean)
			Anim.tween(root, 0.2, { Rotation = if open then 180 else 0 })
		end,
	}
end

--------------------------------------------------------------------------------
-- Функция (строка в колонке) + Dropdown настроек + Bind
--------------------------------------------------------------------------------
local FnImpl = {}
FnImpl.__index = FnImpl

local LONG_PRESS_SECONDS = 0.45 -- сенсор: долгое нажатие = «ПКМ»
local BIND_ORDER = 1000 -- строка Bind всегда последняя в Dropdown

local function cleanFloat(value: number): number
	return math.floor(value * 1e6 + 0.5) / 1e6
end

local function dropdownHeight(self: Fn): number
	local total = Metrics.SettingHeight -- строка Bind
	local rows = 1
	for _, setting in self.Settings do
		total += setting.Height
		rows += 1
	end
	return total + (rows - 1) * Metrics.DropRowGap + Metrics.DropPadV * 2
end

local function syncItemSize(self: Fn)
	local height = Metrics.RowHeight
	if self._dropClip.Visible then
		height += Metrics.RowGap + self._dropClip.Size.Y.Offset
	end
	self._item.Size = UDim2.new(1, 0, 0, height)
	self.Column:_relayout()
end

-- Строка «Bind»: ЛКМ — ждать клавишу, ПКМ — очистить. Работает для любой функции,
-- независимо от того, делает ли она что-нибудь.
local function buildBindRow(self: Fn)
	local row = newFrame({
		Name = "Bind",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, Metrics.SettingHeight),
		LayoutOrder = BIND_ORDER,
		Parent = self._dropList,
	})
	newLabel({
		Name = "Label",
		Text = "Bind",
		FontFace = fontFace(Enum.FontWeight.Medium),
		TextSize = Metrics.SettingTextSize,
		TextColor3 = Theme.SettingText,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(0.5, 0, 1, 0),
		Parent = row,
	})
	local button = newButton({
		Name = "Hit",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.fromScale(1, 0.5),
		Size = UDim2.new(0.5, 0, 1, 0),
		ZIndex = 2,
		Parent = row,
	})
	self._bindText = newLabel({
		Name = "Value",
		FontFace = fontFace(Enum.FontWeight.SemiBold),
		TextSize = Metrics.SettingTextSize,
		TextXAlignment = Enum.TextXAlignment.Right,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 3,
		Parent = button,
	})

	local listening = false
	local cancelSilently: (() -> ())? = nil

	local function showIdle()
		listening = false
		cancelSilently = nil
		self:_refreshBindText()
	end

	self._maid:Give(button.MouseButton1Click:Connect(function()
		if listening then
			if cancelSilently then
				cancelSilently()
			end
			showIdle()
			return
		end
		listening = true
		self._bindText.Text = "[...]"
		self._bindText.TextColor3 = Theme.Accent
		cancelSilently = self._window:_beginCapture(function(input: InputObject)
			showIdle()
			if isClearKey(input) then
				self:SetBind(nil)
				return
			end
			local bind = bindFromInput(input)
			if bind then
				self:SetBind(bind)
			end
		end, showIdle)
	end))
	self._maid:Give(button.MouseButton2Click:Connect(function()
		if cancelSilently then
			cancelSilently()
		end
		showIdle()
		self:SetBind(nil)
	end))
	-- закрыли Dropdown (или удалили функцию) во время захвата — отменяем захват
	local function stopCapture()
		if listening then
			if cancelSilently then
				cancelSilently()
			end
			showIdle()
		end
	end
	self._stopBindCapture = stopCapture
	self._maid:Give(stopCapture)
	self:_refreshBindText()
end

function FnImpl.new(column: Column, options: FunctionOptions): Fn
	expect(type(options) == "table", "AddFunction: ожидается таблица параметров")
	expect(type(options.Name) == "string" and options.Name ~= "", "AddFunction: Name должен быть непустой строкой")
	expect(options.Callback == nil or type(options.Callback) == "function", "AddFunction: Callback должен быть функцией")
	expect(
		options.Bind == nil or (type(options.Bind) == "table" and (options.Bind.Key ~= nil or options.Bind.Mouse ~= nil)),
		"AddFunction: Bind должен быть { Key = Enum.KeyCode } или { Mouse = Enum.UserInputType.MouseButton3 }"
	)
	local window = column.Window
	local flag = options.Flag or (column.Title .. "." .. options.Name)
	expect(window:GetFunction(flag) == nil, "AddFunction: Flag '" .. flag .. "' уже используется")

	local maid = MaidImpl.new()
	local shimmers = window._shimmers:CreateChild(false) -- переливание внутри Dropdown живёт только пока он открыт

	-- ── строка ──
	local item = newFrame({
		Name = "Fn_" .. options.Name,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, Metrics.RowHeight),
		LayoutOrder = #column.Functions + 1,
	})
	local row = newFrame({ Name = "Row", BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, Metrics.RowHeight), Parent = item })
	local shadow = newFrame({
		Name = "Shadow",
		BackgroundColor3 = Theme.RowShadow,
		Position = UDim2.fromOffset(0, 2.2),
		Size = UDim2.fromScale(1, 1),
		ZIndex = 1,
		Parent = row,
	})
	addCorner(shadow, Metrics.RowCorner)
	local button = newButton({
		Name = "Button",
		BackgroundTransparency = 0,
		BackgroundColor3 = Theme.Row,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 2,
		Parent = row,
	})
	addCorner(button, Metrics.RowCorner)
	local fill = newFrame({
		Name = "Fill",
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 3,
		Parent = button,
	})
	addCorner(fill, Metrics.RowCorner)
	local gradient = addGradient(fill, { Theme.GradLeft, Theme.GradRight }, 0)
	local rim = addStroke(fill, Theme.RowRim, 2, 1)
	local hover = newFrame({
		Name = "Hover",
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		ZIndex = 4,
		Parent = button,
	})
	addCorner(hover, Metrics.RowCorner)
	local label = newLabel({
		Name = "Label",
		Text = options.Name,
		FontFace = fontFace(Enum.FontWeight.Bold),
		TextSize = Metrics.RowTextSize,
		TextColor3 = Theme.RowText,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(12, 0),
		Size = UDim2.new(1, -24, 1, 0),
		ZIndex = 5,
		Parent = button,
	})
	local arrow = createArrow(button, Theme.RowText)

	-- ── Dropdown ──
	local dropClip = newFrame({
		Name = "Dropdown",
		BackgroundTransparency = 1,
		ClipsDescendants = true,
		Visible = false,
		Position = UDim2.fromOffset(0, Metrics.RowHeight + Metrics.RowGap),
		Size = UDim2.new(1, 0, 0, 0),
		Parent = item,
	})
	local dropPanel = newFrame({
		Name = "Panel",
		BackgroundColor3 = Theme.DropBackground,
		Size = UDim2.new(1, 0, 0, 0),
		Parent = dropClip,
	})
	addCorner(dropPanel, Metrics.RowCorner)
	local accent = newFrame({
		Name = "Accent",
		Position = UDim2.fromOffset(3, Metrics.DropPadV),
		Size = UDim2.new(0, Metrics.AccentBarWidth, 1, -Metrics.DropPadV * 2),
		Parent = dropPanel,
	})
	addCorner(accent, 1)
	addGradient(accent, { Theme.GradLeft, Theme.GradRight }, 90)
	local dropList = newFrame({
		Name = "List",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(Metrics.DropPadLeft, Metrics.DropPadV),
		Size = UDim2.new(1, -(Metrics.DropPadLeft + Metrics.DropPadRight), 1, -Metrics.DropPadV * 2),
		Parent = dropPanel,
	})
	addList(dropList, Enum.FillDirection.Vertical, Metrics.DropRowGap)

	local rowShimmer = window._shimmers:Add(gradient, { Wanted = false })

	local self: Fn = setmetatable({
		Name = options.Name,
		Flag = flag,
		Enabled = false,
		Bind = options.Bind,
		Open = false,
		Settings = {},
		Toggled = SignalImpl.new(),
		BindChanged = SignalImpl.new(),
		Column = column,
		_window = window,
		_maid = maid,
		_item = item,
		_row = row,
		_button = button,
		_fill = fill,
		_rim = rim,
		_label = label,
		_hover = hover,
		_arrow = arrow,
		_dropClip = dropClip,
		_dropPanel = dropPanel,
		_dropList = dropList,
		_bindText = nil,
		_callback = options.Callback,
		_settingsHeight = 0,
		_dropTween = nil,
		_shimmers = shimmers,
		_rowShimmer = rowShimmer,
		_dead = false,
	}, FnImpl) :: any

	buildBindRow(self)
	self._settingsHeight = dropdownHeight(self)
	arrow.Root.Visible = Theme.ArrowAlways
	self:_applyVisual(false)

	-- ── ввод: ЛКМ — вкл/выкл, ПКМ — Dropdown, hover/press, долгое нажатие на сенсоре ──
	local hovered, pressed = false, false
	local suppressClick = false
	local holdToken: {}? = nil
	local longPressed = false

	local function refreshOverlay()
		hover.BackgroundColor3 = if self.Enabled then Color3.new(1, 1, 1) else Color3.new(0, 0, 0)
		local target = 1
		if pressed then
			target = if self.Enabled then 0.8 else 0.85
		elseif hovered then
			target = if self.Enabled then 0.88 else 0.94
		end
		Anim.tween(hover, 0.12, { BackgroundTransparency = target })
	end
	self._refreshOverlay = refreshOverlay

	maid:Give(button.MouseEnter:Connect(function()
		hovered = true
		refreshOverlay()
	end))
	maid:Give(button.MouseLeave:Connect(function()
		hovered = false
		pressed = false
		refreshOverlay()
	end))
	maid:Give(button.MouseButton1Down:Connect(function()
		pressed = true
		refreshOverlay()
	end))
	maid:Give(button.MouseButton2Down:Connect(function()
		pressed = true
		refreshOverlay()
	end))
	maid:Give(button.MouseButton1Up:Connect(function()
		pressed = false
		refreshOverlay()
	end))
	maid:Give(button.MouseButton2Up:Connect(function()
		pressed = false
		refreshOverlay()
	end))
	maid:Give(button.MouseButton1Click:Connect(function()
		if suppressClick then
			suppressClick = false
			return
		end
		self:Toggle()
	end))
	maid:Give(button.MouseButton2Click:Connect(function()
		self:SetOpen(not self.Open)
	end))
	maid:Give(button.InputBegan:Connect(function(input: InputObject)
		if input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		local token = {}
		holdToken = token
		longPressed = false
		task.delay(LONG_PRESS_SECONDS, function()
			if holdToken == token and not self._dead then
				holdToken = nil
				longPressed = true
				self:SetOpen(not self.Open)
			end
		end)
	end))
	maid:Give(button.InputEnded:Connect(function(input: InputObject)
		if input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		holdToken = nil
		if longPressed then
			longPressed = false
			suppressClick = true -- следующий Click принадлежит долгому нажатию
			task.delay(0.35, function()
				suppressClick = false
			end)
		end
	end))

	-- размер строки следует за анимацией Dropdown
	maid:Give(dropClip:GetPropertyChangedSignal("Size"):Connect(function()
		syncItemSize(self)
	end))
	maid:Give(dropClip:GetPropertyChangedSignal("Visible"):Connect(function()
		syncItemSize(self)
	end))

	-- ── регистрация ──
	table.insert(column.Functions, self)
	table.insert(window.Functions, self)
	column:_registerItem(item)
	window.FunctionAdded:Fire(self)

	if options.Default == true then
		-- отложено, чтобы вызывающий код успел добавить настройки до первого Callback
		task.defer(function()
			if not self._dead then
				self:SetEnabled(true)
			end
		end)
	end
	return self
end

function FnImpl._refreshBindText(self: Fn)
	local label = self._bindText
	label.Text = "[" .. bindLabel(self.Bind) .. "]"
	label.TextColor3 = if self.Bind then Theme.SettingText else Theme.SettingMuted
end

-- Визуальное состояние кнопки: градиент включён → белый текст и стрелка, иначе чёрный на белом.
function FnImpl._applyVisual(self: Fn, animate: boolean)
	local on = self.Enabled
	local d = if animate then 0.2 else 0
	Anim.apply(self._fill, d, { BackgroundTransparency = if on then 0 else 1 })
	Anim.apply(self._rim, d, { Transparency = if on then 0.45 else 1 })
	Anim.apply(self._label, d, { TextColor3 = if on then Theme.RowTextOn else Theme.RowText })
	self._arrow.SetColor(if on then Theme.RowTextOn else Theme.RowText, animate)
	self._rowShimmer:SetWanted(on)
	if self._refreshOverlay then
		self._refreshOverlay()
	end
end

function FnImpl.SetEnabled(self: Fn, value: boolean)
	expect(type(value) == "boolean", "SetEnabled ожидает boolean")
	if self._dead or self.Enabled == value then
		return
	end
	self.Enabled = value
	self:_applyVisual(true)
	self.Toggled:Fire(value)
	self._window.FunctionToggled:Fire(self, value)
	if self._callback then
		task.spawn(self._callback, value)
	end
end

function FnImpl.Toggle(self: Fn)
	self:SetEnabled(not self.Enabled)
end

function FnImpl.SetBind(self: Fn, bind: BindValue?)
	expect(bind == nil or (type(bind) == "table" and (bind.Key ~= nil or bind.Mouse ~= nil)), "SetBind: ожидается nil или { Key = ... } / { Mouse = ... }")
	if self._dead or bindEquals(self.Bind, bind) then
		return
	end
	self.Bind = bind
	self:_refreshBindText()
	self.BindChanged:Fire(bind)
	self._window.BindChanged:Fire(self)
end

-- Высота Dropdown считается по известным высотам настроек (не зависит от лейаут-движка и UIScale).
function FnImpl._relayoutDrop(self: Fn, animate: boolean)
	self._settingsHeight = dropdownHeight(self)
	self._dropPanel.Size = UDim2.new(1, 0, 0, self._settingsHeight)
	local target = if self.Open then self._settingsHeight else 0
	if self._dropTween then
		self._dropTween:Cancel()
		self._dropTween = nil
	end
	if target > 0 then
		self._dropClip.Visible = true
	end
	if animate then
		local tween = Anim.tween(self._dropClip, 0.24, { Size = UDim2.new(1, 0, 0, target) }, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		self._dropTween = tween
		tween.Completed:Once(function(state: Enum.PlaybackState)
			if state == Enum.PlaybackState.Completed and not self.Open and not self._dead then
				self._dropClip.Visible = false
			end
		end)
	else
		self._dropClip.Size = UDim2.new(1, 0, 0, target)
		self._dropClip.Visible = target > 0
	end
end

function FnImpl.SetOpen(self: Fn, open: boolean)
	expect(type(open) == "boolean", "SetOpen ожидает boolean")
	if self._dead or self.Open == open then
		return
	end
	self.Open = open
	if not open and self._stopBindCapture then
		self._stopBindCapture()
	end
	self._arrow.SetOpen(open)
	self._shimmers:SetEnabled(open)
	self:_relayoutDrop(true)
end

function FnImpl.GetSetting(self: Fn, flag: string): Setting?
	for _, setting in self.Settings do
		if setting.Flag == flag then
			return setting
		end
	end
	return nil
end

function FnImpl._addSetting(self: Fn, setting: Setting): Setting
	table.insert(self.Settings, setting)
	self._arrow.Root.Visible = true -- есть настройки → показываем ▾ (как в оригинале)
	self:_relayoutDrop(self.Open)
	return setting
end

local function validateSettingName(self: Fn, options: any, kind: string): string
	expect(type(options) == "table", kind .. ": ожидается таблица параметров")
	expect(type(options.Name) == "string" and options.Name ~= "", kind .. ": Name должен быть непустой строкой")
	expect(options.Callback == nil or type(options.Callback) == "function", kind .. ": Callback должен быть функцией")
	local flag = options.Flag or (self.Flag .. "." .. options.Name)
	expect(self:GetSetting(flag) == nil, kind .. ": Flag '" .. flag .. "' уже используется")
	return flag
end

local function newSettingRow(self: Fn, name: string, height: number): Frame
	return newFrame({
		Name = name,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, height),
		LayoutOrder = #self.Settings + 1,
		Parent = self._dropList,
	})
end

local function newSettingLabel(row: Instance, text: string, widthScale: number?): TextLabel
	return newLabel({
		Name = "Label",
		Text = text,
		FontFace = fontFace(Enum.FontWeight.Medium),
		TextSize = Metrics.SettingTextSize,
		TextColor3 = Theme.SettingText,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(widthScale or 1, 0, 0, Metrics.SettingHeight),
		Parent = row,
	})
end

-- ── Toggle (чекбокс) ──
function FnImpl.AddToggle(self: Fn, options: ToggleOptions): Setting
	local flag = validateSettingName(self, options, "AddToggle")
	local value = options.Default == true
	local row = newSettingRow(self, options.Name, Metrics.SettingHeight)
	newSettingLabel(row, options.Name, nil).Size = UDim2.new(1, -16, 0, Metrics.SettingHeight)
	local box = newFrame({
		Name = "Box",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.fromScale(1, 0.5),
		Size = UDim2.fromOffset(10, 10),
		Parent = row,
	})
	addCorner(box, 2.5)
	local boxStroke = addStroke(box, Theme.CheckBorder, 1)
	local fill = newFrame({
		Name = "Fill",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0, 0),
		Parent = box,
	})
	addCorner(fill, 2.5)
	local gradient = addGradient(fill, { Theme.GradLeft, Theme.GradRight }, 0)
	local shimmer = self._shimmers:Add(gradient, { Wanted = value, Amplitude = 0.4, Period = 2.2 })
	local hit = newButton({ Name = "Hit", Size = UDim2.fromScale(1, 1), ZIndex = 2, Parent = row })

	local setting: Setting
	local function apply(animate: boolean)
		local d = if animate then 0.15 else 0
		Anim.apply(fill, d, { Size = if value then UDim2.fromScale(1, 1) else UDim2.fromScale(0, 0) })
		Anim.apply(boxStroke, d, { Transparency = if value then 1 else 0 })
		shimmer:SetWanted(value)
	end
	setting = {
		Name = options.Name,
		Flag = flag,
		Kind = "Toggle",
		Height = Metrics.SettingHeight,
		Root = row,
		Changed = SignalImpl.new(),
		Get = function(_: Setting): any
			return value
		end,
		Set = function(_: Setting, newValue: any)
			if type(newValue) ~= "boolean" or newValue == value then
				return
			end
			value = newValue
			apply(true)
			setting.Changed:Fire(newValue)
			if options.Callback then
				task.spawn(options.Callback, newValue)
			end
		end,
		Destroy = function(_: Setting)
			shimmer:Destroy()
			setting.Changed:Destroy()
			row:Destroy()
		end,
	}
	apply(false)
	self._maid:Give(hit.MouseButton1Click:Connect(function()
		setting:Set(not value)
	end))
	return self:_addSetting(setting)
end

-- ── Slider ──
function FnImpl.AddSlider(self: Fn, options: SliderOptions): Setting
	local flag = validateSettingName(self, options, "AddSlider")
	expect(type(options.Min) == "number" and type(options.Max) == "number" and options.Min < options.Max, "AddSlider: нужны числа Min < Max")
	local min, max = options.Min, options.Max
	local step = options.Step or 1
	expect(type(step) == "number" and step > 0, "AddSlider: Step должен быть > 0")
	local decimals = options.Decimals or (if step < 1 then 1 else 0)
	local suffix = options.Suffix or ""
	local function normalize(raw: number): number
		return cleanFloat(math.clamp(min + snap(raw - min, step), min, max))
	end
	local value = normalize(options.Default or min)

	local row = newSettingRow(self, options.Name, Metrics.SliderHeight)
	newSettingLabel(row, options.Name, nil).Size = UDim2.new(1, -44, 0, 12)
	local valueLabel = newLabel({
		Name = "Value",
		FontFace = fontFace(Enum.FontWeight.SemiBold),
		TextSize = Metrics.SettingTextSize,
		TextColor3 = Theme.Accent,
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(44, 12),
		Parent = row,
	})
	local track = newFrame({
		Name = "Track",
		BackgroundColor3 = Theme.Track,
		Position = UDim2.fromOffset(0, 16),
		Size = UDim2.new(1, 0, 0, 4),
		Parent = row,
	})
	addCorner(track, 2)
	local fill = newFrame({ Name = "Fill", Size = UDim2.fromScale(0, 1), Parent = track })
	addCorner(fill, 2)
	local gradient = addGradient(fill, { Theme.GradLeft, Theme.GradRight }, 0)
	local shimmer = self._shimmers:Add(gradient, { Amplitude = 0.3, Period = 2.8 })
	local knob = newFrame({
		Name = "Knob",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.fromOffset(8, 8),
		ZIndex = 2,
		Parent = track,
	})
	addCorner(knob, 4)
	addStroke(knob, Theme.Accent, 1.2)
	local hit = newButton({
		Name = "Hit",
		Position = UDim2.fromOffset(0, 11),
		Size = UDim2.new(1, 0, 0, 16),
		ZIndex = 3,
		Parent = row,
	})

	local function render()
		local alpha = (value - min) / (max - min)
		fill.Size = UDim2.fromScale(alpha, 1)
		knob.Position = UDim2.fromScale(alpha, 0.5)
		valueLabel.Text = formatNumber(value, decimals) .. suffix
	end

	local setting: Setting
	setting = {
		Name = options.Name,
		Flag = flag,
		Kind = "Slider",
		Height = Metrics.SliderHeight,
		Root = row,
		Changed = SignalImpl.new(),
		Get = function(_: Setting): any
			return value
		end,
		Set = function(_: Setting, newValue: any)
			if type(newValue) ~= "number" or newValue ~= newValue then
				return
			end
			local normalized = normalize(newValue)
			if normalized == value then
				return
			end
			value = normalized
			render()
			setting.Changed:Fire(value)
			if options.Callback then
				task.spawn(options.Callback, value)
			end
		end,
		Destroy = function(_: Setting)
			shimmer:Destroy()
			setting.Changed:Destroy()
			row:Destroy()
		end,
	}
	render()

	-- Перетаскивание: подписки на InputChanged/InputEnded живут только пока кнопка зажата.
	local dragConnections: { RBXScriptConnection } = {}
	local function stopDrag()
		for _, connection in dragConnections do
			connection:Disconnect()
		end
		table.clear(dragConnections)
	end
	local function setFromX(x: number)
		local width = track.AbsoluteSize.X
		if width <= 0 then
			return
		end
		local alpha = clamp01((x - track.AbsolutePosition.X) / width)
		setting:Set(min + alpha * (max - min))
	end
	self._maid:Give(hit.InputBegan:Connect(function(input: InputObject)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		stopDrag()
		setFromX(input.Position.X)
		table.insert(
			dragConnections,
			UserInputService.InputChanged:Connect(function(changed: InputObject)
				if changed.UserInputType == Enum.UserInputType.MouseMovement or changed.UserInputType == Enum.UserInputType.Touch then
					setFromX(changed.Position.X)
				end
			end)
		)
		table.insert(
			dragConnections,
			UserInputService.InputEnded:Connect(function(ended: InputObject)
				if ended.UserInputType == Enum.UserInputType.MouseButton1 or ended.UserInputType == Enum.UserInputType.Touch then
					stopDrag()
				end
			end)
		)
	end))
	self._maid:Give(stopDrag)
	return self:_addSetting(setting)
end

-- ── Mode (выбор из списка: ЛКМ — дальше, ПКМ — назад) ──
function FnImpl.AddMode(self: Fn, options: ModeOptions): Setting
	local flag = validateSettingName(self, options, "AddMode")
	expect(type(options.Options) == "table" and #options.Options >= 1, "AddMode: Options должен быть непустым массивом строк")
	for _, option in options.Options do
		expect(type(option) == "string", "AddMode: все Options должны быть строками")
	end
	local list = options.Options
	local index = (options.Default and table.find(list, options.Default)) or 1

	local row = newSettingRow(self, options.Name, Metrics.SettingHeight)
	newSettingLabel(row, options.Name, 0.42)
	local button = newButton({
		Name = "Value",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.fromScale(1, 0.5),
		Size = UDim2.new(0.58, 0, 1, 0),
		Parent = row,
	})
	local valueLabel = newLabel({
		Name = "Text",
		FontFace = fontFace(Enum.FontWeight.SemiBold),
		TextSize = Metrics.SettingTextSize,
		TextColor3 = Theme.Accent,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.fromScale(1, 1),
		Parent = button,
	})

	local setting: Setting
	local function commit(newIndex: number)
		index = newIndex
		valueLabel.Text = list[index]
		setting.Changed:Fire(list[index])
		if options.Callback then
			task.spawn(options.Callback, list[index])
		end
	end
	setting = {
		Name = options.Name,
		Flag = flag,
		Kind = "Mode",
		Height = Metrics.SettingHeight,
		Root = row,
		Changed = SignalImpl.new(),
		Get = function(_: Setting): any
			return list[index]
		end,
		Set = function(_: Setting, newValue: any)
			if type(newValue) ~= "string" then
				return
			end
			local found = table.find(list, newValue)
			if found == nil then
				warnf("Mode '%s': значение '%s' не входит в Options", options.Name, newValue)
				return
			end
			if found ~= index then
				commit(found)
			end
		end,
		Destroy = function(_: Setting)
			setting.Changed:Destroy()
			row:Destroy()
		end,
	}
	valueLabel.Text = list[index]
	self._maid:Give(button.MouseButton1Click:Connect(function()
		commit(index % #list + 1)
	end))
	self._maid:Give(button.MouseButton2Click:Connect(function()
		commit((index - 2) % #list + 1)
	end))
	return self:_addSetting(setting)
end

function FnImpl.Destroy(self: Fn)
	if self._dead then
		return
	end
	self._dead = true
	local function removeFrom(list: { Fn })
		local position = table.find(list, self)
		if position then
			table.remove(list, position)
		end
	end
	removeFrom(self.Column.Functions)
	removeFrom(self._window.Functions)
	self._window.FunctionRemoved:Fire(self)
	self._shimmers:Destroy()
	self._rowShimmer:Destroy()
	local settings: { Setting } = table.clone(self.Settings)
	for _, setting in settings do
		setting:Destroy()
	end
	self._maid:Clean()
	self._item:Destroy()
	self.Toggled:Destroy()
	self.BindChanged:Destroy()
	self.Column:_relayout()
end

--------------------------------------------------------------------------------
-- Колонка: шапка (градиент, скруглены только верхние углы) + тело со строками функций
--------------------------------------------------------------------------------
local ColumnImpl = {}
ColumnImpl.__index = ColumnImpl

function ColumnImpl.new(window: Window, title: string): Column
	expect(type(title) == "string" and title ~= "", "AddColumn: title должен быть непустой строкой")
	local maid = MaidImpl.new()
	local minBody = Metrics.PadTop + Metrics.PadBottom

	local holder = newFrame({
		Name = "Column_" .. title,
		BackgroundTransparency = 1,
		Size = UDim2.new(0, Metrics.ColumnWidth, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = #window.Columns + 1,
	})
	addList(holder, Enum.FillDirection.Vertical, 0)

	-- Шапка. Верхние углы скруглены, нижние прямые: рисуем градиент на фрейме выше шапки
	-- на радиус скругления, лишнее обрезает ClipsDescendants родителя.
	local header = newFrame({
		Name = "Header",
		BackgroundTransparency = 1,
		ClipsDescendants = true,
		Active = true,
		Size = UDim2.new(1, 0, 0, Metrics.HeaderHeight),
		LayoutOrder = 1,
		ZIndex = 3,
		Parent = holder,
	})
	local headerFill = newFrame({
		Name = "Fill",
		Size = UDim2.new(1, 0, 0, Metrics.HeaderHeight + Metrics.HeaderCorner + 1),
		Parent = header,
	})
	addCorner(headerFill, Metrics.HeaderCorner)
	local headerGradient = addGradient(headerFill, Theme.HeaderStops, Theme.HeaderRotation)
	if Theme.Shimmer.Headers then
		maid:Give(window._shimmers:Add(headerGradient, { Amplitude = 0.22, Period = 4.6 }) :: any)
	end
	newLabel({
		Name = "Title",
		Text = title,
		FontFace = fontFace(Enum.FontWeight.Bold),
		TextSize = Metrics.HeaderTextSize,
		TextColor3 = Theme.HeaderText,
		Size = UDim2.new(1, 0, 0, Metrics.HeaderHeight),
		ZIndex = 2,
		Parent = header,
	})

	-- Тело. Фон тянется вверх под шапку на радиус (верхние углы тела прячутся под шапкой).
	local bodyHolder = newFrame({
		Name = "BodyHolder",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, minBody),
		LayoutOrder = 2,
		ZIndex = 1,
		Parent = holder,
	})
	local bodyBackground = newFrame({
		Name = "Background",
		BackgroundColor3 = Theme.Panel,
		Active = true, -- панель «съедает» клики, чтобы они не уходили в игру
		Position = UDim2.fromOffset(0, -Metrics.PanelCorner),
		Size = UDim2.new(1, 0, 0, minBody + Metrics.PanelCorner),
		ZIndex = 1,
		Parent = bodyHolder,
	})
	addCorner(bodyBackground, Metrics.PanelCorner)
	newFrame({
		Name = "TopLine",
		BackgroundColor3 = Theme.PanelLine,
		Size = UDim2.new(1, 0, 0, 1),
		ZIndex = 2,
		Parent = bodyHolder,
	})
	local scroll = make(Instance.new("ScrollingFrame"), {
		Name = "Body",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = true,
		ScrollBarThickness = 0,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ElasticBehavior = Enum.ElasticBehavior.Never,
		AutomaticCanvasSize = Enum.AutomaticSize.None,
		CanvasSize = UDim2.new(),
		Size = UDim2.new(1, 0, 0, minBody),
		ZIndex = 2,
		Parent = bodyHolder,
	})
	addPadding(scroll, Metrics.PadSide, Metrics.PadSide, Metrics.PadTop, Metrics.PadBottom)
	addList(scroll, Enum.FillDirection.Vertical, Metrics.RowGap)

	local self: Column = setmetatable({
		Title = title,
		Window = window,
		Functions = {},
		Holder = holder,
		Body = scroll,
		_maid = maid,
		_bodyHolder = bodyHolder,
		_bodyBackground = bodyBackground,
		_header = header,
		_contentHeight = minBody,
		_fixedHeight = nil,
		_items = {},
	}, ColumnImpl) :: any
	return self
end

function ColumnImpl.AddFunction(self: Column, options: FunctionOptions): Fn
	return FnImpl.new(self, options)
end

-- Высота тела считается по известным высотам элементов (а не по AbsoluteContentSize):
-- не зависит от UIScale и от момента расчёта лейаута. Выше экрана — включается прокрутка.
function ColumnImpl._relayout(self: Column)
	local alive: { Frame } = {}
	local content = 0
	if self._fixedHeight then
		content = self._fixedHeight
	else
		for _, item in self._items do
			if item.Parent ~= nil then
				if #alive > 0 then
					content += Metrics.RowGap
				end
				content += item.Size.Y.Offset
				table.insert(alive, item)
			end
		end
		self._items = alive
	end
	local total = Metrics.PadTop + content + Metrics.PadBottom
	self._contentHeight = total
	local limit = math.max(self.Window:_maxBodyHeight(), 60)
	local height = math.min(total, limit)
	self._bodyHolder.Size = UDim2.new(1, 0, 0, height)
	self._bodyBackground.Size = UDim2.new(1, 0, 0, height + Metrics.PanelCorner)
	self.Body.Size = UDim2.new(1, 0, 0, height)
	self.Body.CanvasSize = UDim2.new(0, 0, 0, total)
end

function ColumnImpl._registerItem(self: Column, item: Frame)
	item.Parent = self.Body
	table.insert(self._items, item)
	self:_relayout()
end

function ColumnImpl.Destroy(self: Column)
	local functions: { Fn } = table.clone(self.Functions)
	for _, fn in functions do
		fn:Destroy()
	end
	local position = table.find(self.Window.Columns, self)
	if position then
		table.remove(self.Window.Columns, position)
	end
	self._maid:Clean()
	self.Holder:Destroy()
	self.Window:_relayoutScale()
end

--------------------------------------------------------------------------------
-- Окно
--------------------------------------------------------------------------------
local WINDOW_GUI_NAME = "CelestialUI_Window"
local HUD_GUI_NAME = "CelestialUI_HUD"
local ACTIVE_KEY = "__CelestialUI_ActiveWindow" -- в shared: одно активное окно на клиента
local CAPTURE_TIMEOUT = 8 -- секунд ждём клавишу при назначении бинда

local WindowImpl = {}
WindowImpl.__index = WindowImpl

local function createMemoryAdapter(): ConfigAdapter
	local store: { [string]: string } = {}
	return {
		List = function(): { string }
			local names: { string } = {}
			for name in store do
				table.insert(names, name)
			end
			table.sort(names)
			return names
		end,
		Read = function(name: string): string?
			return store[name]
		end,
		Write = function(name: string, json: string)
			store[name] = json
		end,
		Delete = function(name: string)
			store[name] = nil
		end,
		Files = nil,
	}
end

local function createWindow(options: WindowOptions?): Window
	local opts: WindowOptions = options or {}
	expect(type(opts) == "table", "Library.new: ожидается таблица параметров или nil")
	expect(RunService:IsClient(), "CelestialUI нужно запускать в LocalScript (на клиенте)")
	expect(opts.ToggleKey == nil or typeof(opts.ToggleKey) == "EnumItem", "ToggleKey должен быть Enum.KeyCode")
	expect(opts.Scale == nil or (type(opts.Scale) == "number" and opts.Scale > 0), "Scale должен быть числом > 0")
	local player: Player? = Players.LocalPlayer
	expect(player ~= nil, "Players.LocalPlayer недоступен — скрипт запущен не на клиенте?")
	local playerGui = (player :: Player):WaitForChild("PlayerGui")

	-- Повторный запуск скрипта: прежнее окно закрываем целиком (GUI, подписки, HUD, Trails),
	-- иначе его бинды продолжали бы срабатывать невидимо.
	local previous = (shared :: any)[ACTIVE_KEY]
	if type(previous) == "table" and type(previous.Destroy) == "function" then
		previous:Destroy()
	end
	-- Остатки GUI от прошлых запусков убираем, чтобы окна не дублировались.
	for _, name in { WINDOW_GUI_NAME, HUD_GUI_NAME } do
		local stale = playerGui:FindFirstChild(name)
		if stale then
			stale:Destroy()
		end
	end

	local maid = MaidImpl.new()
	local gui = make(Instance.new("ScreenGui"), {
		Name = WINDOW_GUI_NAME,
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 20,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Enabled = false,
		Parent = playerGui,
	})
	-- Root + UIScale: «обратный размер» (1/scale) делает корень ровно по размеру экрана,
	-- а все числа внутри остаются в пикселях референса.
	local root = newFrame({ Name = "Root", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = gui })
	local uiScale = make(Instance.new("UIScale"), { Scale = 1, Parent = root })
	local columnsFrame = newFrame({
		Name = "Columns",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, -400),
		Size = UDim2.new(0, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.XY,
		Parent = root,
	})
	addList(columnsFrame, Enum.FillDirection.Horizontal, Metrics.ColumnGap)

	local self: Window = setmetatable({
		Name = opts.Name or "Celestial",
		UID = opts.UID or "1",
		ToggleKey = opts.ToggleKey or Enum.KeyCode.RightShift,
		Columns = {},
		Functions = {},
		FunctionAdded = SignalImpl.new(),
		FunctionRemoved = SignalImpl.new(),
		FunctionToggled = SignalImpl.new(),
		BindChanged = SignalImpl.new(),
		VisibilityChanged = SignalImpl.new(),
		ConfigsChanged = SignalImpl.new(),
		Destroying = SignalImpl.new(),
		Maid = maid,
		Gui = gui,
		_root = root,
		_uiScale = uiScale,
		_columnsFrame = columnsFrame,
		_shimmers = ShimmerGroupImpl.new(nil, false),
		_visible = false,
		_destroyed = false,
		_scaleOverride = opts.Scale,
		_capture = nil,
		_adapter = opts.ConfigAdapter or createMemoryAdapter(),
		_selectedConfig = "default",
		_closeTween = nil,
	}, WindowImpl) :: any

	-- масштаб следует за размером экрана
	local cameraConnection: RBXScriptConnection? = nil
	local function bindCamera()
		if cameraConnection then
			cameraConnection:Disconnect()
			cameraConnection = nil
		end
		local camera = Workspace.CurrentCamera
		if camera then
			cameraConnection = camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
				self:_relayoutScale()
			end)
		end
		self:_relayoutScale()
	end
	maid:Give(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(bindCamera))
	maid:Give(function()
		if cameraConnection then
			cameraConnection:Disconnect()
		end
	end)
	bindCamera()

	-- Глобальный ввод: захват бинда → показ/скрытие окна → бинды функций.
	maid:Give(UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if self._destroyed then
			return
		end
		local capture = self._capture
		if capture then
			-- ПКМ/ЛКМ — часть интерфейса. Клавиатура и СКМ назначаются; СКМ над GUI приходит с gameProcessed = true.
			local isMiddle = input.UserInputType == Enum.UserInputType.MouseButton3
			local isKey = input.UserInputType == Enum.UserInputType.Keyboard and not gameProcessed
			if isMiddle or isKey then
				self._capture = nil
				capture.onInput(input)
			end
			return
		end
		if gameProcessed then
			return
		end
		if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == self.ToggleKey then
			self:Toggle()
			return
		end
		local functions: { Fn } = table.clone(self.Functions)
		for _, fn in functions do
			local bind = fn.Bind
			if bind and bindMatches(bind, input) then
				fn:Toggle()
			end
		end
	end))

	;(shared :: any)[ACTIVE_KEY] = self

	if opts.Visible ~= false then
		task.defer(function()
			if not self._destroyed then
				self:SetVisible(true)
			end
		end)
	end
	return self
end

function WindowImpl._maxBodyHeight(self: Window): number
	local camera = Workspace.CurrentCamera
	local viewportHeight = if camera then camera.ViewportSize.Y else Metrics.DesignHeight
	return viewportHeight / self._uiScale.Scale - Metrics.TopMargin - Metrics.HeaderHeight - 12
end

-- Масштаб без учёта ширины колонок: по нему масштабируется HUD.
function WindowImpl._autoScale(self: Window): number
	if self._scaleOverride ~= nil then
		return self._scaleOverride
	end
	local camera = Workspace.CurrentCamera
	local height = if camera then camera.ViewportSize.Y else Metrics.DesignHeight
	return math.clamp(height / Metrics.DesignHeight, 0.7, 2.5)
end

function WindowImpl.GetScale(self: Window): number
	return self._uiScale.Scale
end

function WindowImpl.SetScale(self: Window, scale: number?)
	expect(scale == nil or (type(scale) == "number" and scale > 0), "SetScale: число > 0 или nil (авто)")
	self._scaleOverride = scale
	self:_relayoutScale()
end

function WindowImpl._relayoutScale(self: Window)
	local camera = Workspace.CurrentCamera
	local viewport = if camera then camera.ViewportSize else Vector2.new(1280, Metrics.DesignHeight)
	local scale: number
	local override = self._scaleOverride
	if override ~= nil then
		scale = override
	else
		scale = math.clamp(viewport.Y / Metrics.DesignHeight, 0.7, 2.5)
		local count = #self.Columns
		if count > 0 then
			local contentWidth = count * Metrics.ColumnWidth + (count - 1) * Metrics.ColumnGap
			scale = math.min(scale, math.max((viewport.X - 16) / contentWidth, 0.3))
		end
	end
	self._uiScale.Scale = scale
	self._root.Size = UDim2.fromScale(1 / scale, 1 / scale)
	for _, column in self.Columns do
		column:_relayout()
	end
end

function WindowImpl.AddColumn(self: Window, title: string): Column
	expect(not self._destroyed, "AddColumn: окно уже уничтожено")
	local column = ColumnImpl.new(self, title)
	table.insert(self.Columns, column)
	column.Holder.Parent = self._columnsFrame
	self:_relayoutScale()
	return column
end

function WindowImpl.GetFunction(self: Window, flag: string): Fn?
	for _, fn in self.Functions do
		if fn.Flag == flag then
			return fn
		end
	end
	return nil
end

function WindowImpl.IsVisible(self: Window): boolean
	return self._visible
end

function WindowImpl.Toggle(self: Window)
	self:SetVisible(not self._visible)
end

-- Открытие: колонки «выезжают» сверху (Quint Out). Закрытие: уезжают обратно (Quad In),
-- после чего ScreenGui выключается и переливания ставятся на паузу.
function WindowImpl.SetVisible(self: Window, visible: boolean)
	expect(type(visible) == "boolean", "SetVisible ожидает boolean")
	if self._destroyed or self._visible == visible then
		return
	end
	self._visible = visible
	if self._closeTween then
		self._closeTween:Cancel()
		self._closeTween = nil
	end
	-- «за экраном» = выше самой высокой колонки (высота из модели: AbsoluteSize до первого показа равен 0)
	local tallest = 0
	for _, column in self.Columns do
		tallest = math.max(tallest, Metrics.HeaderHeight + column._bodyHolder.Size.Y.Offset)
	end
	local hiddenY = -(tallest + 30)
	if visible then
		self.Gui.Enabled = true
		self._shimmers:SetEnabled(true)
		self._columnsFrame.Position = UDim2.new(0.5, 0, 0, hiddenY)
		Anim.tween(
			self._columnsFrame,
			0.38,
			{ Position = UDim2.new(0.5, 0, 0, Metrics.TopMargin) },
			Enum.EasingStyle.Quint,
			Enum.EasingDirection.Out
		)
	else
		self:_cancelCapture()
		local tween = Anim.tween(
			self._columnsFrame,
			0.26,
			{ Position = UDim2.new(0.5, 0, 0, hiddenY) },
			Enum.EasingStyle.Quad,
			Enum.EasingDirection.In
		)
		self._closeTween = tween
		tween.Completed:Once(function(state: Enum.PlaybackState)
			if state == Enum.PlaybackState.Completed and not self._visible and not self._destroyed then
				self.Gui.Enabled = false
				self._shimmers:SetEnabled(false)
			end
		end)
	end
	self.VisibilityChanged:Fire(visible)
end

-- ── захват бинда ──
function WindowImpl._beginCapture(self: Window, onInput: (input: InputObject) -> (), onCancel: () -> ()): () -> ()
	self:_cancelCapture()
	local capture = { onInput = onInput, onCancel = onCancel }
	self._capture = capture
	task.delay(CAPTURE_TIMEOUT, function()
		if self._capture == capture then
			self:_cancelCapture()
		end
	end)
	-- «тихая» отмена: вызывающий сам обновляет свой UI
	return function()
		if self._capture == capture then
			self._capture = nil
		end
	end
end

function WindowImpl._cancelCapture(self: Window)
	local capture = self._capture
	if capture then
		self._capture = nil
		capture.onCancel()
	end
end

--------------------------------------------------------------------------------
-- Конфиги (состояние всех функций: вкл/выкл, бинды, значения настроек)
--------------------------------------------------------------------------------
function WindowImpl.ExportConfig(self: Window): { [string]: any }
	local functions: { [string]: any } = {}
	for _, fn in self.Functions do
		local entry: { [string]: any } = { enabled = fn.Enabled }
		local bind = bindSerialize(fn.Bind)
		if bind then
			entry.bind = bind
		end
		local settings: { [string]: any } = {}
		for _, setting in fn.Settings do
			settings[setting.Flag] = setting:Get()
		end
		if next(settings) ~= nil then
			entry.settings = settings
		end
		functions[fn.Flag] = entry
	end
	return { version = 1, functions = functions }
end

-- Данные приходят снаружи (файл/JSON) → всё проверяем рантайм-проверками, неизвестное пропускаем.
function WindowImpl.ImportConfig(self: Window, data: any)
	expect(type(data) == "table" and type(data.functions) == "table", "ImportConfig: ожидается { version, functions = {...} }")
	for flag, entry in data.functions do
		local fn = if type(flag) == "string" then self:GetFunction(flag) else nil
		if fn and type(entry) == "table" then
			if type(entry.enabled) == "boolean" then
				fn:SetEnabled(entry.enabled)
			end
			fn:SetBind(bindParse(entry.bind))
			if type(entry.settings) == "table" then
				for settingFlag, value in entry.settings do
					local setting = if type(settingFlag) == "string" then fn:GetSetting(settingFlag) else nil
					if setting then
						setting:Set(value)
					end
				end
			end
		end
	end
end

local function validConfigName(name: any): boolean
	return type(name) == "string" and #name >= 1 and #name <= 32 and string.match(name, "^[%w _%-%.]+$") ~= nil
end

function WindowImpl.ListConfigs(self: Window): { string }
	return self._adapter.List()
end

function WindowImpl.SaveConfig(self: Window, name: string): boolean
	if not validConfigName(name) then
		warnf("SaveConfig: имя конфига должно быть 1–32 символа (буквы, цифры, пробел, _ - .)")
		return false
	end
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(self:ExportConfig())
	end)
	if not ok then
		warnf("SaveConfig: не удалось сериализовать конфиг: %s", tostring(encoded))
		return false
	end
	self._adapter.Write(name, encoded :: string)
	self._selectedConfig = name
	self.ConfigsChanged:Fire()
	return true
end

function WindowImpl.LoadConfig(self: Window, name: string): boolean
	if not validConfigName(name) then
		return false
	end
	local json = self._adapter.Read(name)
	if json == nil then
		warnf("LoadConfig: конфиг '%s' не найден", name)
		return false
	end
	local ok, decoded = pcall(function()
		return HttpService:JSONDecode(json)
	end)
	if not ok then
		warnf("LoadConfig: файл '%s' повреждён: %s", name, tostring(decoded))
		return false
	end
	self:ImportConfig(decoded)
	self._selectedConfig = name
	self.ConfigsChanged:Fire()
	return true
end

function WindowImpl.DeleteConfig(self: Window, name: string)
	if validConfigName(name) then
		self._adapter.Delete(name)
		self.ConfigsChanged:Fire()
	end
end

function WindowImpl.Destroy(self: Window)
	if self._destroyed then
		return
	end
	self._destroyed = true
	if (shared :: any)[ACTIVE_KEY] == self then
		(shared :: any)[ACTIVE_KEY] = nil
	end
	self.Destroying:Fire()
	self._capture = nil
	local columns: { Column } = table.clone(self.Columns)
	for _, column in columns do
		column:Destroy()
	end
	self._shimmers:Destroy()
	self.Maid:Clean()
	self.Gui:Destroy()
	self.FunctionAdded:Destroy()
	self.FunctionRemoved:Destroy()
	self.FunctionToggled:Destroy()
	self.BindChanged:Destroy()
	self.VisibilityChanged:Destroy()
	self.ConfigsChanged:Destroy()
	self.Destroying:Destroy()
end

--------------------------------------------------------------------------------
-- Колонка Configs (список сохранённых состояний + кнопки «+», «−», «Files» + поле имени)
--------------------------------------------------------------------------------
local CONFIG_LIST_HEIGHT = 160
local CONFIG_BUTTON_HEIGHT = 14.5
local CONFIG_INSET = 16.5
local CONFIG_BUTTON_WIDTH = 29.5
local CONFIG_BUTTON_GAP = 4.25
local CONFIG_TEXT_SIZE = 11
local CONFIG_SYMBOL_SIZE = 14

local function newConfigButton(parent: Instance, text: string, index: number): TextButton
	local button = newButton({
		Name = text,
		BackgroundTransparency = 0,
		BackgroundColor3 = Theme.ConfigButton,
		Text = text,
		FontFace = fontFace(Enum.FontWeight.Bold),
		TextSize = if #text == 1 then CONFIG_SYMBOL_SIZE else CONFIG_TEXT_SIZE, -- «+» и «−» крупнее, как в оригинале
		TextColor3 = Theme.ConfigButtonText,
		Position = UDim2.fromOffset(CONFIG_INSET + (index - 1) * (CONFIG_BUTTON_WIDTH + CONFIG_BUTTON_GAP), 0),
		Size = UDim2.fromOffset(CONFIG_BUTTON_WIDTH, CONFIG_BUTTON_HEIGHT),
		Parent = parent,
	})
	addCorner(button, 2.5)
	return button
end

local function buildConfigsUi(window: Window, column: Column)
	local maid = column._maid
	local body = column.Body

	-- список
	local listFrame = newFrame({
		Name = "List",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, CONFIG_LIST_HEIGHT),
		LayoutOrder = 1,
		Parent = body,
	})
	local list = make(Instance.new("ScrollingFrame"), {
		Name = "Scroll",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = true,
		ScrollBarThickness = 0,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ElasticBehavior = Enum.ElasticBehavior.Never,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
		Size = UDim2.fromScale(1, 1),
		Parent = listFrame,
	})
	addList(list, Enum.FillDirection.Vertical, Metrics.RowGap)

	local function refresh()
		for _, child in list:GetChildren() do
			if child:IsA("Frame") then
				child:Destroy()
			end
		end
		for index, name in window:ListConfigs() do
			local row = newFrame({
				Name = "Config_" .. name,
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, Metrics.RowHeight),
				LayoutOrder = index,
				Parent = list,
			})
			local selected = window._selectedConfig == name
			local button = newButton({
				Name = "Button",
				BackgroundTransparency = 0,
				BackgroundColor3 = Theme.Row,
				Text = name,
				FontFace = fontFace(Enum.FontWeight.Bold),
				TextSize = Metrics.RowTextSize,
				TextColor3 = if selected then Theme.RowText else Theme.ConfigTextMuted,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Size = UDim2.fromScale(1, 1),
				ZIndex = 2,
				Parent = row,
			})
			addCorner(button, Metrics.RowCorner)
			button.MouseButton1Click:Connect(function()
				window:LoadConfig(name)
			end)
		end
	end

	-- кнопки и поле имени
	local buttons = newFrame({
		Name = "Buttons",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, CONFIG_BUTTON_HEIGHT),
		LayoutOrder = 2,
		Parent = body,
	})
	local add = newConfigButton(buttons, "+", 1)
	local remove = newConfigButton(buttons, "-", 2)
	local files = newConfigButton(buttons, "Files", 3)

	local nameHolder = newFrame({
		Name = "NameHolder",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, CONFIG_BUTTON_HEIGHT),
		LayoutOrder = 3,
		Parent = body,
	})
	local nameBox = make(Instance.new("TextBox"), {
		Name = "Name",
		BackgroundColor3 = Theme.ConfigButton,
		BorderSizePixel = 0,
		ClearTextOnFocus = false,
		AutoLocalize = false,
		PlaceholderText = "Config name...",
		PlaceholderColor3 = Theme.ConfigButtonText,
		Text = "",
		TextColor3 = Theme.ConfigButtonText,
		FontFace = fontFace(Enum.FontWeight.Bold),
		TextSize = CONFIG_TEXT_SIZE,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(CONFIG_INSET, 0),
		Size = UDim2.new(1, -CONFIG_INSET * 2, 1, 0),
		Parent = nameHolder,
	})
	addCorner(nameBox, 2.5)

	-- «+»: сохранить текущее состояние под введённым именем (пусто → перезаписать выбранный конфиг)
	local function saveFromBox()
		local typed = string.match(nameBox.Text, "^%s*(.-)%s*$") or ""
		local target = if typed ~= "" then typed else window._selectedConfig
		if window:SaveConfig(target) then
			nameBox.Text = ""
		end
	end
	maid:Give(add.MouseButton1Click:Connect(saveFromBox))
	maid:Give(nameBox.FocusLost:Connect(function(enterPressed: boolean)
		if enterPressed then
			saveFromBox()
		end
	end))
	-- «−»: удалить выбранный конфиг ("default" защищён)
	maid:Give(remove.MouseButton1Click:Connect(function()
		local name = window._selectedConfig
		if name == "default" then
			warnf("Конфиг 'default' удалять нельзя")
			return
		end
		window:DeleteConfig(name)
		window._selectedConfig = "default"
		window.ConfigsChanged:Fire()
	end))
	-- «Files»: открыть хранилище — зависит от адаптера (в Roblox нет доступа к файловой системе клиента)
	maid:Give(files.MouseButton1Click:Connect(function()
		local open = window._adapter.Files
		if open then
			open()
		else
			warnf("Files: адаптер конфигов не поддерживает просмотр (задайте ConfigAdapter.Files)")
		end
	end))

	maid:Give(window.ConfigsChanged:Connect(refresh))
	refresh()
end

function WindowImpl.AddConfigsColumn(self: Window, title: string?): Column
	expect(not self._destroyed, "AddConfigsColumn: окно уже уничтожено")
	local column = ColumnImpl.new(self, title or "Configs")
	column._fixedHeight = CONFIG_LIST_HEIGHT + CONFIG_BUTTON_HEIGHT * 2 + Metrics.RowGap * 2
	table.insert(self.Columns, column)
	column.Holder.Parent = self._columnsFrame
	buildConfigsUi(self, column)
	self:_relayoutScale()
	-- "default" = состояние на момент создания колонки (если адаптер его ещё не хранит)
	if self._adapter.Read("default") == nil then
		self:SaveConfig("default")
	end
	return column
end

--------------------------------------------------------------------------------
-- HUD (функция): Watermark, ArrayList, Keybinds, Kill Feed, Info (BPS/XYZ/FPS), Timer.
-- Геометрия снята со второго референса (Celestial) в его пикселях. Общий масштаб HUD =
-- авто-масштаб окна × BaseScale, чтобы пропорции совпадали с главным скриншотом.
--------------------------------------------------------------------------------
export type HudController = {
	PushKill: (self: HudController, text: string) -> (),
	SetTimer: (self: HudController, progress: number?, label: string?) -> (),
	Destroy: (self: HudController) -> (),
}

local HudStrings = {
	Keybinds = "Keybinds",
	KillFeed = "Kill Feed",
	KillEmpty = "Список пуст",
	KillEmptyHint = "Вы ещё никого не убили!",
}

local HudMetrics = {
	BaseScale = 0.78, -- пиксели 2-го скриншота → пиксели 1-го (общий масштаб интерфейса)
	-- Watermark
	WatermarkX = 4,
	WatermarkY = 9,
	WatermarkWidth = 163,
	CircleSize = 54,
	PillX = 27,
	PillY = 6,
	PillWidth = 136,
	PillHeight = 46,
	PillCorner = 9,
	TitleX = 57,
	TitleY = 8,
	TitleSize = 18,
	SubY = 29,
	SubSize = 15,
	-- ArrayList
	ListX = 8,
	ListY = 71,
	EntryHeight = 14.4,
	BarWidth = 4,
	EntryPad = 5,
	EntryTextSize = 13,
	GradientSteps = 18, -- на скольких строках палитра проходит от верха до низа
	-- Панели Keybinds / Kill Feed
	PanelX = 114,
	PanelY = 189,
	PanelWidth = 200,
	PanelGap = 7,
	PanelLine = 4,
	PanelTitleHeight = 27,
	PanelTitleSize = 17,
	KeyRowHeight = 22,
	KeyTextSize = 14,
	KeyPadX = 11,
	PanelPadBottom = 10,
	KillEmptyHeight = 66,
	KillRowHeight = 20,
	KillMaxRows = 5,
	KillLifetime = 8,
	-- Info / Timer
	InfoTextSize = 11,
	InfoMargin = 6,
	TimerWidth = 108,
	TimerHeight = 17,
	TimerBottom = 112,
}

-- Две палитры HUD: «Celestial» (2-й скриншот, фиолетовая) и «Minced» (1-й скриншот, сине-фиолетовая).
local HudThemes = {
	Celestial = {
		PillLeft = rgb(153, 97, 201),
		PillRight = rgb(252, 251, 254),
		CircleTop = rgb(212, 184, 238),
		CircleBottom = rgb(150, 100, 205),
		Ink = rgb(98, 53, 143),
		ListTop = rgb(130, 72, 188),
		ListBottom = rgb(142, 84, 204),
		ListTransparency = 0.05,
		Panel = rgb(26, 17, 36),
		PanelTransparency = 0.1,
		PanelLine = rgb(141, 90, 184),
		Glow = rgb(120, 60, 190),
		TimerTrackLeft = rgb(214, 200, 238),
		TimerTrackRight = rgb(250, 247, 254),
		TimerFillLeft = rgb(106, 56, 200),
		TimerFillRight = rgb(168, 120, 232),
	},
	Minced = {
		PillLeft = rgb(55, 72, 177),
		PillRight = rgb(242, 243, 252),
		CircleTop = rgb(111, 130, 224),
		CircleBottom = rgb(42, 58, 166),
		Ink = rgb(10, 30, 127),
		ListTop = rgb(58, 150, 200),
		ListBottom = rgb(37, 53, 171),
		ListTransparency = 0.08,
		Panel = rgb(16, 20, 38),
		PanelTransparency = 0.1,
		PanelLine = rgb(61, 163, 207),
		Glow = rgb(48, 80, 200),
		TimerTrackLeft = rgb(201, 208, 252),
		TimerTrackRight = rgb(248, 249, 253),
		TimerFillLeft = rgb(41, 66, 244),
		TimerFillRight = rgb(112, 136, 250),
	},
}
type HudPalette = typeof(HudThemes.Celestial)

local function newOutlinedLabel(props: { [string]: any }, outline: Color3?): TextLabel
	local label = newLabel(props)
	addStroke(label, outline or rgb(20, 12, 34), 1, 0.55, Enum.ApplyStrokeMode.Contextual)
	return label
end

-- Мягкая фиолетовая тень текста Watermark (в оригинале не чёрный контур, а лёгкая тень).
local WATERMARK_SHADOW = rgb(88, 52, 132)

-- Логотип-заменитель (если Assets.Logo не задан): три «орбиты» и ядро, как у оригинала.
local function buildAtomLogo(parent: Instance, ink: Color3)
	local holder = newFrame({
		Name = "Atom",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.74, 0.74),
		ZIndex = 3,
		Parent = parent,
	})
	for _, angle in { 0, 60, 120 } do
		local orbit = newFrame({
			Name = "Orbit",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(0.98, 0.4),
			Rotation = angle,
			ZIndex = 3,
			Parent = holder,
		})
		make(Instance.new("UICorner"), { CornerRadius = UDim.new(0.5, 0), Parent = orbit })
		addStroke(orbit, ink, 2.6)
	end
	local nucleus = newFrame({
		Name = "Nucleus",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.2, 0.2),
		ZIndex = 4,
		Parent = holder,
	})
	make(Instance.new("UICorner"), { CornerRadius = UDim.new(0.5, 0), Parent = nucleus })
	addStroke(nucleus, ink, 2.6)
end

-- Иконка «скрещённые мечи» (если Assets.Icons.KillFeed не задан): два меча под ±45°.
local function buildSwordsIcon(parent: Instance, size: number, color: Color3): Frame
	local unit = size / 32
	local root = newFrame({
		Name = "Swords",
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(size, size),
		ZIndex = 3,
		Parent = parent,
	})
	if hasAsset(Assets.Icons.KillFeed) then
		newImage({
			Name = "Icon",
			Image = Assets.Icons.KillFeed,
			ImageColor3 = color,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 3,
			Parent = root,
		})
		return root
	end
	local function part(parentFrame: Instance, x: number, y: number, w: number, h: number, radius: number)
		local piece = newFrame({
			BackgroundColor3 = color,
			Position = UDim2.fromOffset(x * unit, y * unit),
			Size = UDim2.fromOffset(w * unit, h * unit),
			ZIndex = 3,
			Parent = parentFrame,
		})
		addCorner(piece, radius * unit)
	end
	for _, angle in { -45, 45 } do
		local sword = newFrame({
			Name = "Sword",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromOffset(12.5 * unit, 38 * unit),
			Rotation = angle,
			ZIndex = 3,
			Parent = root,
		})
		part(sword, 3.25, 0, 6, 24, 2.2) -- клинок
		part(sword, 0, 24, 12.5, 4, 1.4) -- гарда
		part(sword, 4.75, 28, 3, 6.4, 0.6) -- рукоять
		part(sword, 3.55, 34.4, 5.4, 3.6, 1.6) -- навершие
	end
	return root
end

type HudParts = {
	Gui: ScreenGui,
	Root: Frame,
	Scale: UIScale,
	Left: Frame,
	Right: Frame,
	Watermark: Frame,
	List: Frame,
	Panels: Frame,
	KeybindsHolder: Frame,
	KeyRows: Frame,
	KillHolder: Frame,
	KillEmpty: Frame,
	KillRows: Frame,
	InfoLeft: Frame,
	InfoRight: Frame,
	BpsLabel: TextLabel,
	XyzLabel: TextLabel,
	FpsLabel: TextLabel,
	Timer: Frame,
	TimerFill: Frame,
	TimerText: TextLabel,
	TimerLabel: TextLabel,
}

type HudEntry = {
	Fn: Fn,
	Index: number,
	Frame: Frame,
	Bar: Frame,
	Body: Frame,
	Gradient: UIGradient,
	Width: number,
	Shown: boolean,
	Tween: Tween?,
	GradientIndex: number,
}

local function createHud(window: Window, column: Column): (Fn, HudController)
	local HM = HudMetrics
	local player = Players.LocalPlayer
	local maid = MaidImpl.new() -- живёт, пока жив HUD
	local guiMaid = MaidImpl.new() -- живёт, пока жив текущий ScreenGui (пересоздаётся при смене стиля)
	local palette: HudPalette = HudThemes.Celestial
	local parts: HudParts? = nil
	local hudEnabled = false
	local dead = false
	local entries: { [Fn]: HudEntry } = {}
	local entryCounter = 0
	local killLog: { { Text: string, Token: {} } } = {}
	local timerProgress: number? = nil
	local timerLabel = "Timer"
	local updateConnection: RBXScriptConnection? = nil

	-- прямые объявления (функции ссылаются друг на друга)
	local buildGui: () -> ()
	local destroyGui: () -> ()
	local applyToggles: () -> ()
	local refreshKeybinds: () -> ()
	local refreshKillFeed: () -> ()
	local refreshTimer: () -> ()
	local show: () -> ()
	local hide: () -> ()

	----------------------------------------------------------------------------
	-- Функция HUD и её Dropdown
	----------------------------------------------------------------------------
	local fn = column:AddFunction({
		Name = "HUD",
		Flag = "HUD",
		Callback = function(enabled: boolean)
			hudEnabled = enabled
			if enabled then
				show()
			else
				hide()
			end
		end,
	})
	local function onToggleChanged(_: boolean)
		applyToggles()
	end
	local tWatermark = fn:AddToggle({ Name = "Watermark", Default = true, Callback = onToggleChanged })
	local tList = fn:AddToggle({ Name = "ArrayList", Default = true, Callback = onToggleChanged })
	local tKeybinds = fn:AddToggle({ Name = "Keybinds", Default = true, Callback = onToggleChanged })
	local tKillFeed = fn:AddToggle({ Name = "Kill Feed", Default = true, Callback = onToggleChanged })
	local tInfo = fn:AddToggle({ Name = "Info", Default = true, Callback = onToggleChanged })
	fn:AddMode({
		Name = "Style",
		Options = { "Celestial", "Minced" },
		Default = "Celestial",
		Callback = function(style: string)
			local chosen = (HudThemes :: any)[style]
			if chosen == nil then
				return
			end
			palette = chosen
			if parts then
				buildGui()
				if hudEnabled then
					show()
				end
			end
		end,
	})

	----------------------------------------------------------------------------
	-- Масштаб и обновление Info
	----------------------------------------------------------------------------
	local function applyScale()
		local p = parts
		if not p then
			return
		end
		local scale = window:_autoScale() * HM.BaseScale
		p.Scale.Scale = scale
		p.Root.Size = UDim2.fromScale(1 / scale, 1 / scale)
	end

	local function stopUpdates()
		if updateConnection then
			updateConnection:Disconnect()
			updateConnection = nil
		end
	end

	-- Info обновляется 4 раза в секунду, а не каждый кадр: Heartbeat только копит dt.
	local function startUpdates()
		stopUpdates()
		local accumulated = 0
		local frames = 0
		local lastPosition: Vector3? = nil
		local smoothedSpeed = 0
		updateConnection = RunService.Heartbeat:Connect(function(dt: number)
			frames += 1
			accumulated += dt
			if accumulated < 0.25 then
				return
			end
			local p = parts
			if p then
				local character = player.Character
				local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
				if root and root:IsA("BasePart") then
					local position = root.Position
					if lastPosition then
						local moved = Vector3.new(position.X - lastPosition.X, 0, position.Z - lastPosition.Z).Magnitude
						smoothedSpeed = smoothedSpeed * 0.4 + (moved / accumulated) * 0.6
					end
					lastPosition = position
					p.XyzLabel.Text = string.format("XYZ: %d %d %d", math.floor(position.X), math.floor(position.Y), math.floor(position.Z))
				end
				p.BpsLabel.Text = string.format("BPS: %.2f", smoothedSpeed)
				p.FpsLabel.Text = string.format("FPS: %d", math.floor(frames / accumulated + 0.5))
			end
			accumulated = 0
			frames = 0
		end)
	end

	----------------------------------------------------------------------------
	-- ArrayList: строки включённых функций, по убыванию ширины, градиент сверху вниз
	----------------------------------------------------------------------------
	local function refreshGradients()
		local visible: { HudEntry } = {}
		for _, entry in entries do
			if entry.Shown then
				table.insert(visible, entry)
			end
		end
		table.sort(visible, function(a: HudEntry, b: HudEntry)
			return a.Frame.LayoutOrder < b.Frame.LayoutOrder
		end)
		for index, entry in visible do
			-- перезапись UIGradient.Color дорогая (последовательность пересобирается) — только при смене позиции
			if entry.GradientIndex ~= index then
				entry.GradientIndex = index
				local t0 = math.min((index - 1) / HM.GradientSteps, 1)
				local t1 = math.min(index / HM.GradientSteps, 1)
				entry.Gradient.Color = ColorSequence.new(palette.ListTop:Lerp(palette.ListBottom, t0), palette.ListTop:Lerp(palette.ListBottom, t1))
			end
		end
	end

	local function applyEntryWidth(entry: HudEntry)
		local width = entry.Width
		entry.Frame.LayoutOrder = -math.floor(width) * 100 + entry.Index
		entry.Bar.Size = UDim2.fromOffset(HM.BarWidth, HM.EntryHeight)
		entry.Body.Size = UDim2.fromOffset(width - HM.BarWidth, HM.EntryHeight)
		entry.Frame.Size = UDim2.fromOffset(width, if entry.Shown then HM.EntryHeight else 0)
		refreshGradients()
	end

	local function setEntryShown(entry: HudEntry, shown: boolean, animate: boolean)
		if entry.Shown == shown then
			return
		end
		entry.Shown = shown
		if entry.Tween then
			entry.Tween:Cancel()
			entry.Tween = nil
		end
		local goal = UDim2.fromOffset(entry.Width, if shown then HM.EntryHeight else 0)
		if shown then
			entry.Frame.Visible = true
		end
		if animate then
			local tween = Anim.tween(entry.Frame, 0.22, { Size = goal }, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
			entry.Tween = tween
			if not shown then
				tween.Completed:Once(function(state: Enum.PlaybackState)
					if state == Enum.PlaybackState.Completed and not entry.Shown then
						entry.Frame.Visible = false
					end
				end)
			end
		else
			entry.Frame.Size = goal
			entry.Frame.Visible = shown
		end
		refreshGradients()
	end

	local function createEntry(target: Fn)
		local p = parts
		if not p or entries[target] then
			return
		end
		entryCounter += 1
		local fallbackWidth = #target.Name * 8 + HM.BarWidth + HM.EntryPad * 2
		local frame = newFrame({
			Name = "Entry_" .. target.Name,
			BackgroundTransparency = 1,
			ClipsDescendants = true,
			Visible = false,
			Size = UDim2.fromOffset(fallbackWidth, 0),
			Parent = p.List,
		})
		local bar = newFrame({ Name = "Bar", BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 2, Parent = frame })
		local body = newFrame({
			Name = "Body",
			BackgroundTransparency = palette.ListTransparency,
			Position = UDim2.fromOffset(HM.BarWidth, 0),
			ZIndex = 1,
			Parent = frame,
		})
		local gradient = addGradient(body, { palette.ListTop, palette.ListBottom }, 90)
		newLabel({
			Name = "Label",
			Text = target.Name,
			FontFace = fontFace(Enum.FontWeight.Bold),
			TextSize = HM.EntryTextSize,
			TextXAlignment = Enum.TextXAlignment.Left,
			Position = UDim2.fromOffset(HM.EntryPad, 0),
			Size = UDim2.new(1, -HM.EntryPad, 1, 0),
			ZIndex = 2,
			Parent = body,
		})
		local entry: HudEntry = {
			Fn = target,
			Index = entryCounter,
			Frame = frame,
			Bar = bar,
			Body = body,
			Gradient = gradient,
			Width = fallbackWidth,
			Shown = false,
			Tween = nil,
			GradientIndex = 0,
		}
		entries[target] = entry
		applyEntryWidth(entry)
		setEntryShown(entry, target.Enabled, false)
		-- точная ширина текста (асинхронно): от неё зависит сортировка
		task.spawn(function()
			local measured = measureText(target.Name, HM.EntryTextSize, fontFace(Enum.FontWeight.Bold))
			if frame.Parent == nil then
				return -- GUI уже пересоздан
			end
			entry.Width = math.ceil(measured) + HM.BarWidth + HM.EntryPad * 2
			applyEntryWidth(entry)
		end)
	end

	local function removeEntry(target: Fn)
		local entry = entries[target]
		if entry then
			entries[target] = nil
			entry.Frame:Destroy()
			refreshGradients()
		end
	end

	----------------------------------------------------------------------------
	-- Панели (Keybinds / Kill Feed)
	----------------------------------------------------------------------------
	local function buildPanel(parent: Instance, name: string, title: string, order: number, height: number): Frame
		local holder = newFrame({
			Name = name,
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, height),
			LayoutOrder = order,
			Parent = parent,
		})
		for _, spec in { { 8, 0.9 }, { 4, 0.78 } } do -- мягкое фиолетовое свечение вокруг панели
			local spread: number = spec[1]
			local glow = newFrame({
				Name = "Glow",
				BackgroundColor3 = palette.Glow,
				BackgroundTransparency = spec[2],
				Position = UDim2.fromOffset(-spread, -spread),
				Size = UDim2.new(1, spread * 2, 1, spread * 2),
				ZIndex = 1,
				Parent = holder,
			})
			addCorner(glow, 6 + spread)
		end
		local body = newFrame({
			Name = "Body",
			BackgroundColor3 = palette.Panel,
			BackgroundTransparency = palette.PanelTransparency,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 2,
			Parent = holder,
		})
		addCorner(body, 3)
		local line = newFrame({
			Name = "Line",
			BackgroundColor3 = palette.PanelLine,
			Size = UDim2.new(1, 0, 0, HM.PanelLine),
			ZIndex = 3,
			Parent = holder,
		})
		addCorner(line, 2)
		newOutlinedLabel({
			Name = "Title",
			Text = title,
			FontFace = fontFace(Enum.FontWeight.Bold),
			TextSize = HM.PanelTitleSize,
			Position = UDim2.fromOffset(0, HM.PanelLine),
			Size = UDim2.new(1, 0, 0, HM.PanelTitleHeight),
			ZIndex = 3,
			Parent = holder,
		})
		return holder
	end

	refreshKeybinds = function()
		local p = parts
		if not p then
			return
		end
		for _, child in p.KeyRows:GetChildren() do
			if child:IsA("Frame") then
				child:Destroy()
			end
		end
		local count = 0
		for _, f in window.Functions do
			if f.Bind and f.Enabled then
				count += 1
				local row = newFrame({
					Name = "Key_" .. f.Name,
					BackgroundTransparency = 1,
					Size = UDim2.new(1, 0, 0, HM.KeyRowHeight),
					LayoutOrder = count,
					Parent = p.KeyRows,
				})
				newOutlinedLabel({
					Name = "Name",
					Text = f.Name,
					FontFace = fontFace(Enum.FontWeight.Bold),
					TextSize = HM.KeyTextSize,
					TextXAlignment = Enum.TextXAlignment.Left,
					Size = UDim2.fromScale(0.7, 1),
					ZIndex = 3,
					Parent = row,
				})
				newOutlinedLabel({
					Name = "Bind",
					Text = "[" .. bindLabel(f.Bind) .. "]",
					FontFace = fontFace(Enum.FontWeight.Bold),
					TextSize = HM.KeyTextSize,
					TextXAlignment = Enum.TextXAlignment.Right,
					AnchorPoint = Vector2.new(1, 0),
					Position = UDim2.fromScale(1, 0),
					Size = UDim2.fromScale(0.3, 1),
					ZIndex = 3,
					Parent = row,
				})
			end
		end
		local height = HM.PanelLine + HM.PanelTitleHeight + count * HM.KeyRowHeight + HM.PanelPadBottom
		Anim.tween(p.KeybindsHolder, 0.16, { Size = UDim2.new(1, 0, 0, height) })
	end

	refreshKillFeed = function()
		local p = parts
		if not p then
			return
		end
		for _, child in p.KillRows:GetChildren() do
			if child:IsA("Frame") then
				child:Destroy()
			end
		end
		for index, kill in killLog do
			local row = newFrame({
				Name = "Kill",
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, HM.KillRowHeight),
				LayoutOrder = index,
				Parent = p.KillRows,
			})
			local icon = buildSwordsIcon(row, 14, Color3.new(1, 1, 1))
			icon.AnchorPoint = Vector2.new(0, 0.5)
			icon.Position = UDim2.fromScale(0, 0.5)
			newOutlinedLabel({
				Name = "Text",
				Text = kill.Text,
				FontFace = fontFace(Enum.FontWeight.Bold),
				TextSize = 13,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Position = UDim2.fromOffset(20, 0),
				Size = UDim2.new(1, -20, 1, 0),
				ZIndex = 3,
				Parent = row,
			})
		end
		local empty = #killLog == 0
		p.KillEmpty.Visible = empty
		local height = if empty
			then HM.KillEmptyHeight
			else HM.PanelLine + HM.PanelTitleHeight + #killLog * HM.KillRowHeight + HM.PanelPadBottom
		Anim.tween(p.KillHolder, 0.16, { Size = UDim2.new(1, 0, 0, height) })
	end

	refreshTimer = function()
		local p = parts
		if not p then
			return
		end
		local progress = timerProgress
		p.Timer.Visible = progress ~= nil
		if progress ~= nil then
			local clamped = clamp01(progress)
			p.TimerFill.Size = UDim2.fromScale(clamped, 1)
			p.TimerText.Text = string.format("%d%%", math.floor(clamped * 100 + 0.5))
			p.TimerLabel.Text = timerLabel
		end
	end

	applyToggles = function()
		local p = parts
		if not p then
			return
		end
		p.Watermark.Visible = tWatermark:Get() == true
		p.List.Visible = tList:Get() == true
		p.KeybindsHolder.Visible = tKeybinds:Get() == true
		p.KillHolder.Visible = tKillFeed:Get() == true
		p.InfoLeft.Visible = tInfo:Get() == true
		p.InfoRight.Visible = tInfo:Get() == true
	end

	----------------------------------------------------------------------------
	-- Сборка ScreenGui
	----------------------------------------------------------------------------
	destroyGui = function()
		stopUpdates()
		guiMaid:Clean()
		parts = nil
		table.clear(entries)
	end

	buildGui = function()
		destroyGui()
		local playerGui = player:WaitForChild("PlayerGui")
		local gui = make(Instance.new("ScreenGui"), {
			Name = HUD_GUI_NAME,
			ResetOnSpawn = false,
			IgnoreGuiInset = false, -- ниже верхней панели Roblox (там кнопки меню/чата)
			DisplayOrder = 10,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
			Enabled = false,
			Parent = playerGui,
		})
		guiMaid:Give(gui)
		local root = newFrame({ Name = "Root", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = gui })
		local scale = make(Instance.new("UIScale"), { Scale = 1, Parent = root })
		local left = newFrame({ Name = "Left", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = root })
		local right = newFrame({ Name = "Right", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = root })

		-- Watermark
		local watermark = newFrame({
			Name = "Watermark",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(HM.WatermarkX, HM.WatermarkY),
			Size = UDim2.fromOffset(HM.WatermarkWidth, HM.CircleSize),
			Parent = left,
		})
		local pill = newFrame({
			Name = "Pill",
			Position = UDim2.fromOffset(HM.PillX, HM.PillY),
			Size = UDim2.fromOffset(HM.PillWidth, HM.PillHeight),
			ZIndex = 1,
			Parent = watermark,
		})
		addCorner(pill, HM.PillCorner)
		addGradient(pill, { palette.PillLeft, palette.PillRight }, 0)
		addStroke(pill, Color3.new(1, 1, 1), 1, 0.7)
		local circle = newFrame({
			Name = "Circle",
			Size = UDim2.fromOffset(HM.CircleSize, HM.CircleSize),
			ZIndex = 2,
			Parent = watermark,
		})
		make(Instance.new("UICorner"), { CornerRadius = UDim.new(0.5, 0), Parent = circle })
		addGradient(circle, { palette.CircleTop, palette.CircleBottom }, 45)
		addStroke(circle, Color3.new(1, 1, 1), 2, 0.5) -- светлая кайма вокруг круга, как на референсе
		if hasAsset(Assets.Logo) then
			newImage({
				Name = "Logo",
				Image = Assets.Logo,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromScale(0.74, 0.74),
				ZIndex = 3,
				Parent = circle,
			})
		else
			buildAtomLogo(circle, palette.Ink)
		end
		newOutlinedLabel({
			Name = "Title",
			Text = window.Name,
			FontFace = fontFace(Enum.FontWeight.Bold),
			TextSize = HM.TitleSize,
			TextXAlignment = Enum.TextXAlignment.Left,
			Position = UDim2.fromOffset(HM.TitleX, HM.TitleY),
			Size = UDim2.fromOffset(100, 24),
			ZIndex = 3,
			Parent = watermark,
		}, WATERMARK_SHADOW)
		newOutlinedLabel({
			Name = "Sub",
			Text = "UID: " .. window.UID,
			FontFace = fontFace(Enum.FontWeight.Bold),
			TextSize = HM.SubSize,
			TextTransparency = 0.05,
			TextXAlignment = Enum.TextXAlignment.Left,
			Position = UDim2.fromOffset(HM.TitleX, HM.SubY),
			Size = UDim2.fromOffset(100, 18),
			ZIndex = 3,
			Parent = watermark,
		}, WATERMARK_SHADOW)

		-- ArrayList
		local list = newFrame({
			Name = "ArrayList",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(HM.ListX, HM.ListY),
			Size = UDim2.fromOffset(0, 0),
			AutomaticSize = Enum.AutomaticSize.XY,
			Parent = left,
		})
		addList(list, Enum.FillDirection.Vertical, 0)

		-- Панели Keybinds и Kill Feed (друг под другом, как на референсе)
		local panels = newFrame({
			Name = "Panels",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(HM.PanelX, HM.PanelY),
			Size = UDim2.fromOffset(HM.PanelWidth, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			Parent = left,
		})
		addList(panels, Enum.FillDirection.Vertical, HM.PanelGap)
		local keybindsHolder =
			buildPanel(panels, "Keybinds", HudStrings.Keybinds, 1, HM.PanelLine + HM.PanelTitleHeight + HM.PanelPadBottom)
		local keyRows = newFrame({
			Name = "Rows",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(HM.KeyPadX, HM.PanelLine + HM.PanelTitleHeight),
			Size = UDim2.new(1, -HM.KeyPadX * 2, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			ZIndex = 3,
			Parent = keybindsHolder,
		})
		addList(keyRows, Enum.FillDirection.Vertical, 0)

		local killHolder = buildPanel(panels, "KillFeed", HudStrings.KillFeed, 2, HM.KillEmptyHeight)
		local killEmpty = newFrame({
			Name = "Empty",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(8, HM.PanelLine + 21),
			Size = UDim2.new(1, -16, 0, 34),
			ZIndex = 3,
			Parent = killHolder,
		})
		local swords = buildSwordsIcon(killEmpty, 32, Color3.new(1, 1, 1))
		swords.Position = UDim2.fromOffset(0, 1)
		newOutlinedLabel({
			Name = "Title",
			Text = HudStrings.KillEmpty,
			FontFace = fontFace(Enum.FontWeight.Bold),
			TextSize = 17,
			TextXAlignment = Enum.TextXAlignment.Left,
			Position = UDim2.fromOffset(36, -2),
			Size = UDim2.new(1, -36, 0, 20),
			ZIndex = 3,
			Parent = killEmpty,
		})
		newOutlinedLabel({
			Name = "Hint",
			Text = HudStrings.KillEmptyHint,
			FontFace = fontFace(Enum.FontWeight.Bold),
			TextSize = 10,
			TextXAlignment = Enum.TextXAlignment.Left,
			Position = UDim2.fromOffset(36, 18),
			Size = UDim2.new(1, -36, 0, 14),
			ZIndex = 3,
			Parent = killEmpty,
		})
		local killRows = newFrame({
			Name = "Rows",
			BackgroundTransparency = 1,
			Position = UDim2.fromOffset(HM.KeyPadX, HM.PanelLine + HM.PanelTitleHeight),
			Size = UDim2.new(1, -HM.KeyPadX * 2, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			ZIndex = 3,
			Parent = killHolder,
		})
		addList(killRows, Enum.FillDirection.Vertical, 0)

		-- Info: BPS / XYZ (слева внизу) и FPS (справа внизу)
		local function infoLabel(name: string, order: number, parent: Instance, align: Enum.TextXAlignment): TextLabel
			return newOutlinedLabel({
				Name = name,
				FontFace = fontFace(Enum.FontWeight.Bold),
				TextSize = HM.InfoTextSize,
				TextXAlignment = align,
				AutomaticSize = Enum.AutomaticSize.XY,
				Size = UDim2.fromOffset(0, 0),
				LayoutOrder = order,
				Parent = parent,
			})
		end
		local infoLeft = newFrame({
			Name = "InfoLeft",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(0, 1),
			Position = UDim2.new(0, HM.InfoMargin, 1, -HM.InfoMargin),
			Size = UDim2.fromOffset(0, 0),
			AutomaticSize = Enum.AutomaticSize.XY,
			Parent = left,
		})
		addList(infoLeft, Enum.FillDirection.Vertical, 1)
		local bpsLabel = infoLabel("Bps", 1, infoLeft, Enum.TextXAlignment.Left)
		bpsLabel.Text = "BPS: 0.00"
		local xyzLabel = infoLabel("Xyz", 2, infoLeft, Enum.TextXAlignment.Left)
		xyzLabel.Text = "XYZ: 0 0 0"
		local infoRight = newFrame({
			Name = "InfoRight",
			BackgroundTransparency = 1,
			AnchorPoint = Vector2.new(1, 1),
			Position = UDim2.new(1, -HM.InfoMargin, 1, -HM.InfoMargin),
			Size = UDim2.fromOffset(0, 0),
			AutomaticSize = Enum.AutomaticSize.XY,
			Parent = right,
		})
		local fpsLabel = infoLabel("Fps", 1, infoRight, Enum.TextXAlignment.Right)
		fpsLabel.Text = "FPS: 0"

		-- Timer (виджет из 1-го скриншота; показывается только после HUD:SetTimer)
		local timer = newFrame({
			Name = "Timer",
			BackgroundTransparency = 1,
			Visible = false,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -HM.TimerBottom),
			Size = UDim2.fromOffset(HM.TimerWidth, HM.TimerHeight + 22),
			Parent = root,
		})
		local track = newFrame({ Name = "Track", Size = UDim2.new(1, 0, 0, HM.TimerHeight), Parent = timer })
		addCorner(track, HM.TimerHeight / 2)
		addGradient(track, { palette.TimerTrackLeft, palette.TimerTrackRight }, 0)
		local timerFill = newFrame({ Name = "Fill", Size = UDim2.fromScale(1, 1), ZIndex = 2, Parent = track })
		addCorner(timerFill, HM.TimerHeight / 2)
		addGradient(timerFill, { palette.TimerFillLeft, palette.TimerFillRight }, 0)
		local timerText = newOutlinedLabel({
			Name = "Percent",
			FontFace = fontFace(Enum.FontWeight.Bold),
			TextSize = 10,
			Size = UDim2.fromScale(1, 1),
			ZIndex = 3,
			Parent = track,
		})
		local labelPill = newFrame({
			Name = "LabelPill",
			BackgroundColor3 = palette.Panel,
			BackgroundTransparency = 0.25,
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.new(0.5, 0, 0, HM.TimerHeight + 5),
			Size = UDim2.fromOffset(54, 15),
			Parent = timer,
		})
		addCorner(labelPill, 4)
		local timerLabelText = newLabel({
			Name = "Label",
			FontFace = fontFace(Enum.FontWeight.Bold),
			TextSize = 9,
			Size = UDim2.fromScale(1, 1),
			Parent = labelPill,
		})

		parts = {
			Gui = gui,
			Root = root,
			Scale = scale,
			Left = left,
			Right = right,
			Watermark = watermark,
			List = list,
			Panels = panels,
			KeybindsHolder = keybindsHolder,
			KeyRows = keyRows,
			KillHolder = killHolder,
			KillEmpty = killEmpty,
			KillRows = killRows,
			InfoLeft = infoLeft,
			InfoRight = infoRight,
			BpsLabel = bpsLabel,
			XyzLabel = xyzLabel,
			FpsLabel = fpsLabel,
			Timer = timer,
			TimerFill = timerFill,
			TimerText = timerText,
			TimerLabel = timerLabelText,
		}
		for _, f in window.Functions do
			createEntry(f)
		end
		applyScale()
		applyToggles()
		refreshKeybinds()
		refreshKillFeed()
		refreshTimer()
	end

	show = function()
		if dead then
			return
		end
		if not parts then
			buildGui()
		end
		local p = parts :: HudParts
		applyScale()
		p.Gui.Enabled = true
		p.Left.Position = UDim2.fromOffset(-260, 0)
		p.Right.Position = UDim2.fromOffset(160, 0)
		Anim.tween(p.Left, 0.5, { Position = UDim2.fromOffset(0, 0) }, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		Anim.tween(p.Right, 0.5, { Position = UDim2.fromOffset(0, 0) }, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		startUpdates()
	end

	hide = function()
		local p = parts
		if not p then
			return
		end
		stopUpdates()
		Anim.tween(p.Left, 0.3, { Position = UDim2.fromOffset(-260, 0) }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		local tween = Anim.tween(p.Right, 0.3, { Position = UDim2.fromOffset(160, 0) }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		tween.Completed:Once(function(state: Enum.PlaybackState)
			if state == Enum.PlaybackState.Completed and not hudEnabled and parts == p then
				p.Gui.Enabled = false
			end
		end)
	end

	----------------------------------------------------------------------------
	-- Синхронизация с функциями окна
	----------------------------------------------------------------------------
	maid:Give(window.FunctionAdded:Connect(function(added: Fn)
		createEntry(added)
		refreshKeybinds()
	end))
	maid:Give(window.FunctionRemoved:Connect(function(removed: Fn)
		removeEntry(removed)
		refreshKeybinds()
	end))
	maid:Give(window.FunctionToggled:Connect(function(toggled: Fn, enabled: boolean)
		local entry = entries[toggled]
		if entry then
			setEntryShown(entry, enabled, true)
		end
		refreshKeybinds()
	end))
	maid:Give(window.BindChanged:Connect(function()
		refreshKeybinds()
	end))
	local camera = Workspace.CurrentCamera
	if camera then
		maid:Give(camera:GetPropertyChangedSignal("ViewportSize"):Connect(applyScale))
	end

	----------------------------------------------------------------------------
	-- Публичный контроллер
	----------------------------------------------------------------------------
	local controller: HudController
	controller = {
		PushKill = function(_: HudController, text: string)
			expect(type(text) == "string" and text ~= "", "PushKill: text должен быть непустой строкой")
			while #killLog >= HM.KillMaxRows do
				table.remove(killLog, 1)
			end
			local token = {}
			table.insert(killLog, { Text = text, Token = token })
			refreshKillFeed()
			task.delay(HM.KillLifetime, function()
				for index, kill in killLog do
					if kill.Token == token then
						table.remove(killLog, index)
						refreshKillFeed()
						break
					end
				end
			end)
		end,
		SetTimer = function(_: HudController, progress: number?, label: string?)
			expect(progress == nil or type(progress) == "number", "SetTimer: progress должен быть числом 0..1 или nil")
			timerProgress = progress
			if label ~= nil then
				timerLabel = label
			end
			refreshTimer()
		end,
		Destroy = function(_: HudController)
			if dead then
				return
			end
			dead = true
			destroyGui()
			maid:Clean()
			table.clear(killLog)
		end,
	}
	window.Maid:Give(function()
		controller:Destroy()
	end)
	maid:Give(window.FunctionRemoved:Connect(function(removed: Fn)
		if removed == fn then
			controller:Destroy()
		end
	end))
	return fn, controller
end

--------------------------------------------------------------------------------
-- Trails: тонкая аккуратная линия строго по силуэту персонажа — по всей высоте и ширине,
-- включая аксессуары и инструменты. Реализовано через Highlight (только контур):
--   • контур считает сам движок по реальной геометрии → работает с R6/R15/кастомными ригами;
--   • он «приклеен» к модели в мировом пространстве: не тянется за игроком, не разворачивается
--     к камере (это не Billboard/Trail), не зависит от угла обзора;
--   • ни одного Lua-цикла: цвет «переливается» одной Tween (Offset/Color3), остальное — движок.
-- Свойства Highlight меняются «лёгко» (по документации), поэтому Highlight создаётся один раз на
-- персонажа, а настройки и цвет только меняют его свойства. Лимит движка: 255 Highlight на клиенте.
--------------------------------------------------------------------------------
local function createTrails(window: Window, column: Column): Fn
	local player = Players.LocalPlayer
	local maid = MaidImpl.new() -- подписки самой функции
	local attachMaid = MaidImpl.new() -- ресурсы текущего персонажа
	local highlight: Highlight? = nil
	local colorTween: Tween? = nil
	local dead = false

	local refreshStyle: () -> ()
	local attachCurrent: () -> ()
	local detach: () -> ()

	local fn = column:AddFunction({
		Name = "Trails",
		Flag = "Trails",
		Callback = function(enabled: boolean)
			if enabled then
				attachCurrent()
			else
				detach()
			end
		end,
	})
	local function onChange(_: any)
		refreshStyle()
	end
	local sColor = fn:AddMode({ Name = "Color", Options = { "Theme", "Blue", "Violet", "White" }, Default = "Theme", Callback = onChange })
	local sSpeed = fn:AddSlider({ Name = "Speed", Min = 1, Max = 10, Default = 4, Step = 1, Callback = onChange })
	local sOpacity = fn:AddSlider({ Name = "Opacity", Min = 10, Max = 100, Default = 100, Step = 5, Suffix = "%", Callback = onChange })
	local sFill = fn:AddSlider({ Name = "Fill", Min = 0, Max = 50, Default = 0, Step = 5, Suffix = "%", Callback = onChange })
	local sWalls = fn:AddToggle({ Name = "Through Walls", Default = true, Callback = onChange })

	refreshStyle = function()
		local target = highlight
		if not target then
			return
		end
		if colorTween then
			colorTween:Cancel()
			colorTween = nil
		end
		local mode = sColor:Get()
		local first = Color3.new(1, 1, 1)
		local second = first
		if mode == "Theme" then
			first, second = Theme.GradLeft, Theme.GradRight
		elseif mode == "Blue" then
			first = Theme.GradLeft
			second = first
		elseif mode == "Violet" then
			first = Theme.GradRight
			second = first
		end
		target.OutlineColor = first
		target.FillColor = first
		target.OutlineTransparency = 1 - (sOpacity:Get() :: number) / 100
		target.FillTransparency = 1 - (sFill:Get() :: number) / 100
		target.DepthMode = if sWalls:Get() == true then Enum.HighlightDepthMode.AlwaysOnTop else Enum.HighlightDepthMode.Occluded
		if first ~= second then
			local period = 8 / (sSpeed:Get() :: number)
			local info = TweenInfo.new(period, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
			local tween = TweenService:Create(target, info, { OutlineColor = second, FillColor = second })
			colorTween = tween
			tween:Play()
		end
	end

	detach = function()
		if colorTween then
			colorTween:Cancel()
			colorTween = nil
		end
		attachMaid:Clean()
		highlight = nil
	end

	local function attach(character: Model)
		detach()
		local created = make(Instance.new("Highlight"), {
			Name = "CelestialTrails",
			Adornee = character,
			Enabled = true,
			Parent = character, -- вместе с персонажем при респавне удалится и контур
		})
		highlight = created
		attachMaid:Give(created)
		refreshStyle()
		-- От первого лица голова невидима (LocalTransparencyModifier ≈ 1) — контур тогда не рисуем.
		task.spawn(function()
			local head = character:WaitForChild("Head", 5)
			if head and head:IsA("BasePart") and highlight == created then
				local function sync()
					created.Enabled = head.LocalTransparencyModifier < 0.95
				end
				attachMaid:Give(head:GetPropertyChangedSignal("LocalTransparencyModifier"):Connect(sync))
				sync()
			end
		end)
	end

	attachCurrent = function()
		local character = player.Character
		if character then
			attach(character)
		end
	end

	maid:Give(player.CharacterAdded:Connect(function(character: Model)
		if fn.Enabled and not dead then
			attach(character)
		end
	end))
	maid:Give(player.CharacterRemoving:Connect(function()
		detach()
	end))

	local function destroy()
		if dead then
			return
		end
		dead = true
		detach()
		maid:Clean()
	end
	window.Maid:Give(destroy)
	maid:Give(window.FunctionRemoved:Connect(function(removed: Fn)
		if removed == fn then
			destroy()
		end
	end))
	return fn
end

--------------------------------------------------------------------------------
-- Публичный объект библиотеки
--------------------------------------------------------------------------------
local Library = {
	Assets = Assets, -- можно менять до создания окна: UI.Assets.Logo = "rbxassetid://..."
	Theme = Theme,
	Metrics = Metrics,
	HudThemes = HudThemes,
	HudStrings = HudStrings,
	new = createWindow,
	Features = {
		HUD = createHud, -- (window, column) → Fn, HudController
		Trails = createTrails, -- (window, column) → Fn
	},
}

--------------------------------------------------------------------------------
-- Демо: окно как на референсе — шесть колонок; в Render единственная тестовая функция HUD
-- и реализованная по ТЗ функция Trails. Остальные колонки пустые: функции добавляются так:
--     local combat = window:AddColumn("Combat")
--     combat:AddFunction({ Name = "Attack Aura", Callback = function(enabled) end })
--------------------------------------------------------------------------------
if RUN_DEMO then
	local window = Library.new({ Name = "Celestial", UID = "1", ToggleKey = Enum.KeyCode.RightShift })
	window:AddColumn("Combat")
	window:AddColumn("Movement")
	local render = window:AddColumn("Render")
	window:AddColumn("Player")
	window:AddColumn("Util")

	local hud = Library.Features.HUD(window, render)
	Library.Features.Trails(window, render)
	hud:SetEnabled(true) -- до Configs, чтобы "default" сохранил стартовое состояние

	window:AddConfigsColumn()

	-- корректное закрытие: если скрипт удалили/выключили — убираем весь интерфейс
	script.Destroying:Connect(function()
		window:Destroy()
	end)
end

return Library
