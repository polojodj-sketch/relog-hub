--[[
	relog — ROB RUSH executor script
	place 134478737307892 · universe 10778875696 · dump v655 (2026-12-13)

	verified identifiers (from scrdsx/ScrdsxRobRush, built from a place dump):
	  Player  RRRole RRWanted RRInv RRCash RRDirtyCash RRParty
	  Char    RRState RRImmuneUntil Weapon RRAiming RRReloading RRArmor RRArmorMax
	  Tags    RRLootNode RRPickup RRDoor   Prompt <node>.RRLootPromptAt.RRLootPrompt
	  Remotes RobRushCharacter.Inventory · RobRushWeapons.Combat · RRACGuardEvent
	  Shots   GunFeel.computeShot(cfg, hand, stance, camCF, aimed, filter) -> table
	          the shot is computed client-side; the Combat remote only reports results,
	          so silent aim hooks the live GunFeel table (heap walk), not the remote.

	ESP is drawn with plain GUI frames (no Drawing library required).
	The aimbot camera method runs on RenderPriority.Camera + 2 so it lands after the
	game's own shoulder / recoil camera and is not overwritten.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Stats = game:GetService("Stats")

local lp = Players.LocalPlayer

local GC = getgc or (debug and debug.getgc)
local NC = newcclosure or function(f) return f end

-- ============================================================ theme + ui helpers

local theme = {
	bg = Color3.fromRGB(10, 12, 18),
	panel = Color3.fromRGB(16, 20, 30),
	card = Color3.fromRGB(22, 27, 40),
	cardHover = Color3.fromRGB(30, 37, 54),
	cardOn = Color3.fromRGB(27, 36, 56),
	stroke = Color3.fromRGB(43, 52, 74),
	accent = Color3.fromRGB(255, 176, 64),
	accent2 = Color3.fromRGB(255, 122, 69),
	text = Color3.fromRGB(236, 240, 248),
	sub = Color3.fromRGB(140, 149, 170),
	dim = Color3.fromRGB(92, 100, 122),
	ok = Color3.fromRGB(91, 227, 138),
	bad = Color3.fromRGB(255, 92, 110),
	font = Enum.Font.GothamMedium,
	fontBold = Enum.Font.GothamBold,
	fontMono = Enum.Font.Code,
}

local function new(class, props, parent)
	local inst = Instance.new(class)
	if props then
		for k, v in pairs(props) do
			inst[k] = v
		end
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

local function round(inst, r)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r or 8)
	c.Parent = inst
	return inst
end

local function outline(inst, color, thickness, transparency)
	local s = Instance.new("UIStroke")
	s.Color = color or theme.stroke
	s.Thickness = thickness or 1
	s.Transparency = transparency or 0
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = inst
	return s
end

local function tw(inst, props, secs)
	TweenService:Create(inst, TweenInfo.new(secs or 0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), props):Play()
end

local function gradient(inst, c1, c2, rotation)
	local g = Instance.new("UIGradient")
	g.Color = ColorSequence.new(c1, c2)
	g.Rotation = rotation or 0
	g.Parent = inst
	return g
end

-- ============================================================ config / state

local cfg = {
	-- visuals
	espPlayers = true,
	espNpcs = true,
	espBox = true,
	espInfo = true,
	espHealth = true,
	espSkeleton = false,
	espTracers = false,
	espLoot = true,
	espRange = 400,
	fovRing = true,

	-- aimbot
	aim = false,
	aimAlways = false,
	aimKey = { kind = "mouse", name = "MouseButton2" },
	aimPart = "Head",
	aimFov = 200,
	aimSmooth = 14,
	aimWall = true,
	aimSticky = true,
	aimPredict = true,
	aimMethod = "Mouse",

	-- silent aim
	silent = false,
	silentPart = "Head",
	silentFov = 260,
	silentChance = 100,
	silentReach = true,
	silentSync = true,
	silentFace = true,
	silentWall = true,
	nospread = false,

	-- targets
	targetMode = "Auto",
	targetCiv = false,
	targetNpc = true,
	skipFriends = false,

	-- movement
	speed = false,
	speedExtra = 14,
	speedMode = "Glide",
	speedStop = true,
}

local state = {
	aimLock = nil,     -- model locked by the aimbot
	silentTarget = nil,
	acUntil = 0,
	acTrips = 0,
	unloaded = false,
	diag = { hookErr = nil, redirected = 0, espDrawn = 0, lastErr = nil },
}

local refresh = {}
local toast = function() end

local conns = {}
local function track(conn)
	if conn then
		conns[#conns + 1] = conn
	end
	return conn
end

local function now()
	return os.clock()
end

local function dist(a, b)
	if not a or not b then return math.huge end
	return (a - b).Magnitude
end

local warned = {}
local function guard(name, fn)
	return function(...)
		local ok, err = pcall(fn, ...)
		if not ok then
			state.diag.lastErr = name .. ": " .. tostring(err)
			if not warned[name] then
				warned[name] = true
				warn(("[relog] %s error: %s"):format(name, tostring(err)))
			end
		end
	end
end

local function acLocked()
	return now() < state.acUntil
end

local function parentOfGui()
	if gethui then
		local ok, h = pcall(gethui)
		if ok and h then return h end
	end
	return lp:WaitForChild("PlayerGui")
end

-- ============================================================ game model =====

local ROLE_COLOR = {
	Police = Color3.fromRGB(96, 150, 255),
	Criminal = Color3.fromRGB(255, 92, 110),
	Civilian = Color3.fromRGB(170, 176, 190),
}
local ROLE_SHORT = { Police = "POL", Criminal = "CRIM", Civilian = "CIV" }
local OUT_STATE = { Knocked = true, Dead = true, Arrested = true }

local function roleOf(plr, model)
	local r = plr and plr:GetAttribute("RRRole")
	if r == nil and model then
		r = model:GetAttribute("RRRole")
	end
	return type(r) == "string" and r or "Civilian"
end

local function myRole()
	return roleOf(lp, lp.Character)
end

local function inFight(model)
	local s = model and model:GetAttribute("RRState")
	return s == nil or OUT_STATE[s] ~= true
end

local function immune(model)
	local u = model and model:GetAttribute("RRImmuneUntil")
	return type(u) == "number" and u > Workspace:GetServerTimeNow()
end

local function sameParty(plr)
	if not plr then return false end
	local mine = lp:GetAttribute("RRParty")
	return mine ~= nil and mine == plr:GetAttribute("RRParty")
end

local friends = {}
local function isFriend(plr)
	if not plr then return false end
	local c = friends[plr.UserId]
	if c == nil then
		friends[plr.UserId] = false
		task.spawn(function()
			local ok, f = pcall(function()
				return lp:IsFriendsWith(plr.UserId)
			end)
			friends[plr.UserId] = ok and f == true
		end)
		return false
	end
	return c
end

local function isEnemy(u)
	if u.npc then return true end
	if cfg.targetMode == "Everyone" then return true end
	local mine = myRole()
	local theirs = roleOf(u.plr, u.model)
	if mine == "Police" then
		return theirs == "Criminal" or (cfg.targetCiv and theirs == "Civilian")
	elseif mine == "Criminal" then
		return theirs == "Police" or (cfg.targetCiv and theirs == "Civilian")
	end
	return true
end

local function torsoOf(m)
	return m:FindFirstChild("UpperTorso") or m:FindFirstChild("Torso") or m:FindFirstChild("HumanoidRootPart")
end

local function makeUnit(model, plr)
	if not (model and model.Parent) then return nil end
	local hum = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart")
	if not (hum and root) then return nil end
	return {
		plr = plr,
		model = model,
		npc = plr == nil,
		name = plr and plr.DisplayName or model.Name,
		hum = hum,
		root = root,
		head = model:FindFirstChild("Head"),
		torso = torsoOf(model),
	}
end

local function collectUnits()
	local out = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= lp and plr.Character then
			local u = makeUnit(plr.Character, plr)
			if u then out[#out + 1] = u end
		end
	end
	local folder = Workspace:FindFirstChild("RRNpcs")
	if folder then
		for _, m in ipairs(folder:GetChildren()) do
			if m:IsA("Model") then
				local u = makeUnit(m, nil)
				if u then out[#out + 1] = u end
			end
		end
	end
	return out
end

local function validTarget(u)
	if u.plr == lp then return false end
	if u.npc and not cfg.targetNpc then return false end
	if u.hum.Health <= 0 then return false end
	if not isEnemy(u) then return false end
	if sameParty(u.plr) then return false end
	if cfg.skipFriends and u.plr and isFriend(u.plr) then return false end
	local m = u.model
	if not inFight(m) then return false end
	if immune(m) then return false end
	return true
end

local pingCache, pingAt = 0, 0
local function pingMs()
	local t = now()
	if t - pingAt > 1 then
		pingAt = t
		pcall(function()
			pingCache = Stats.Network.ServerStatsItem["Data Ping"]:GetValue()
		end)
	end
	return pingCache
end

-- ============================================================ targets / pick

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = true
local rayFilter = {}

local function blocksPart(p)
	if not p.CanCollide then return false end
	return p.Transparency < 0.5 or p.Name:find("Collision", 1, true) ~= nil
end

local function canSee(part, model, from)
	table.clear(rayFilter)
	rayFilter[1] = model
	if lp.Character then rayFilter[2] = lp.Character end
	local goal = part.Position
	for _ = 1, 5 do
		rayParams.FilterDescendantsInstances = rayFilter
		local hit = Workspace:Raycast(from, goal - from, rayParams)
		if not hit then return true end
		if blocksPart(hit.Instance) then return false end
		rayFilter[#rayFilter + 1] = hit.Instance
	end
	return false
end

local function aimCenter()
	local cam = Workspace.CurrentCamera
	if not cam then return Vector2.zero end
	local vp = cam.ViewportSize
	return Vector2.new(vp.X * 0.5, vp.Y * 0.5)
end

local function screenOfPos(cam, pos)
	local sp, on = cam:WorldToViewportPoint(pos)
	if not on or sp.Z <= 0 then return nil end
	return Vector2.new(sp.X, sp.Y)
end

local function screenOf(part)
	local cam = Workspace.CurrentCamera
	if not (cam and part) then return nil end
	return screenOfPos(cam, part.Position)
end

local function partFor(u, choice)
	if choice == "Torso" then return u.torso end
	if choice == "Closest" then
		local cam = Workspace.CurrentCamera
		if not (cam and u.head and u.torso) then return u.head or u.torso end
		local c = aimCenter()
		local sh = screenOf(u.head)
		local st = screenOf(u.torso)
		if not sh then return u.torso end
		if not st then return u.head end
		if (sh - c).Magnitude <= (st - c).Magnitude then return u.head end
		return u.torso
	end
	return u.head or u.torso
end

-- o = { fov, part, wallCheck, lock = model or nil }
local function pickBest(o)
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local c = aimCenter()
	local from = cam.CFrame.Position

	local function build(u)
		local part = partFor(u, o.part)
		if not (part and part.Parent) then return nil end
		local sp = screenOf(part)
		if not sp then return nil end
		local d = (sp - c).Magnitude
		return {
			u = u,
			plr = u.plr,
			part = part,
			screen = sp,
			score = d,
			dist = (u.root.Position - from).Magnitude,
		}
	end

	-- sticky target: kept while valid and visible, even outside the FOV ring
	if o.lock then
		local lockModel = o.lock
		local lockPlr = Players:GetPlayerFromCharacter(lockModel)
		local u = makeUnit(lockModel, lockPlr)
		if u and validTarget(u) then
			local r = build(u)
			if r and (not o.wallCheck or canSee(r.part, u.model, from)) then
				return r
			end
		end
	end

	local pool = {}
	for _, u in ipairs(collectUnits()) do
		if validTarget(u) then
			local r = build(u)
			if r and r.score <= o.fov then
				pool[#pool + 1] = r
			end
		end
	end
	if #pool == 0 then return nil end
	table.sort(pool, function(a, b) return a.score < b.score end)
	if not o.wallCheck then return pool[1] end
	for i = 1, math.min(#pool, 3) do
		if canSee(pool[i].part, pool[i].u.model, from) then return pool[i] end
	end
	return nil
end

-- ============================================================ tracked sets ====

local nodeSet = setmetatable({}, { __mode = "k" })
local pickupSet = setmetatable({}, { __mode = "k" })

local function registerNode(inst) nodeSet[inst] = true end
local function unregisterNode(inst) nodeSet[inst] = nil end
local function registerPickup(inst) pickupSet[inst] = true end
local function unregisterPickup(inst) pickupSet[inst] = nil end

for _, n in ipairs(CollectionService:GetTagged("RRLootNode")) do registerNode(n) end
for _, p in ipairs(CollectionService:GetTagged("RRPickup")) do registerPickup(p) end
track(CollectionService:GetInstanceAddedSignal("RRLootNode"):Connect(registerNode))
track(CollectionService:GetInstanceRemovedSignal("RRLootNode"):Connect(unregisterNode))
track(CollectionService:GetInstanceAddedSignal("RRPickup"):Connect(registerPickup))
track(CollectionService:GetInstanceRemovedSignal("RRPickup"):Connect(unregisterPickup))

local function lootPromptEnabled(inst)
	local at = inst:FindFirstChild("RRLootPromptAt", true)
	local prompt = at and at:FindFirstChild("RRLootPrompt")
	return prompt ~= nil and prompt.Enabled == true
end

local function posOf(inst)
	if inst:IsA("BasePart") then return inst.Position end
	if inst:IsA("Attachment") then return inst.WorldPosition end
	if inst:IsA("Model") then
		local ok, cf = pcall(inst.GetPivot, inst)
		if ok and cf then return cf.Position end
	end
	local p = inst:FindFirstChildWhichIsA("BasePart", true)
	return p and p.Position or nil
end

-- ============================================================ esp (gui) =====

local SKELETON = {
	{ "Head", "UpperTorso" },
	{ "UpperTorso", "LowerTorso" },
	{ "UpperTorso", "LeftUpperArm" },
	{ "UpperTorso", "RightUpperArm" },
	{ "LeftUpperArm", "LeftHand" },
	{ "RightUpperArm", "RightHand" },
	{ "LowerTorso", "LeftUpperLeg" },
	{ "LowerTorso", "RightUpperLeg" },
	{ "LeftUpperLeg", "LeftFoot" },
	{ "RightUpperLeg", "RightFoot" },
}
local SKELETON_R6 = {
	{ "Head", "Torso" },
	{ "Torso", "Left Arm" },
	{ "Torso", "Right Arm" },
	{ "Torso", "Left Leg" },
	{ "Torso", "Right Leg" },
}

local espGui, espLayer, fovCircle, fovStroke
local espEntries = {}
local lootLabels = {}
local lootUsed = 0

local function createEspGui()
	espGui = new("ScreenGui", {
		Name = "relog_esp",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 50,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, parentOfGui())

	espLayer = new("Frame", {
		Name = "layer",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Active = false,
	}, espGui)

	fovCircle = new("Frame", {
		Name = "fov",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Visible = false,
		Active = false,
		ZIndex = 2,
	}, espLayer)
	local corner = new("UICorner", { CornerRadius = UDim.new(0.5, 0) }, fovCircle)
	fovStroke = outline(fovCircle, theme.accent, 1.5, 0.35)
	corner.Parent = fovCircle
end

local function espColor(u)
	local role = u.npc and (u.model:GetAttribute("RRRole") or "Civilian") or roleOf(u.plr, u.model)
	local col = ROLE_COLOR[role] or ROLE_COLOR.Civilian
	if not u.npc and sameParty(u.plr) then col = theme.ok end
	return col, role
end

local function newEspEntry(u)
	local root = new("Frame", {
		BackgroundTransparency = 1,
		Visible = false,
		Active = false,
		Size = UDim2.fromOffset(0, 0),
		Position = UDim2.fromOffset(0, 0),
		ZIndex = 3,
	}, espLayer)

	local e = { u = u, root = root, corners = {}, lines = {}, slowAt = 0 }
	for i = 1, 8 do
		e.corners[i] = new("Frame", {
			BackgroundColor3 = theme.text,
			BorderSizePixel = 0,
			Visible = false,
			Active = false,
		}, root)
	end
	e.hpBg = new("Frame", {
		BackgroundColor3 = Color3.fromRGB(8, 9, 12),
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
		Visible = false,
		Active = false,
	}, root)
	e.hp = new("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.fromScale(1, 1),
		BorderSizePixel = 0,
	}, e.hpBg)
	e.tracer = new("Frame", {
		BackgroundTransparency = 0.4,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Visible = false,
		Active = false,
	}, root)
	e.nameLbl = new("TextLabel", {
		BackgroundTransparency = 1,
		Font = theme.fontBold,
		TextSize = 13,
		TextColor3 = theme.text,
		TextStrokeTransparency = 0.35,
		TextStrokeColor3 = Color3.new(0, 0, 0),
		Size = UDim2.fromOffset(240, 16),
		AnchorPoint = Vector2.new(0.5, 1),
		Visible = false,
		Active = false,
	}, root)
	e.infoLbl = new("TextLabel", {
		BackgroundTransparency = 1,
		Font = theme.font,
		TextSize = 11,
		TextColor3 = theme.sub,
		TextStrokeTransparency = 0.45,
		TextStrokeColor3 = Color3.new(0, 0, 0),
		Size = UDim2.fromOffset(300, 14),
		AnchorPoint = Vector2.new(0.5, 0),
		Visible = false,
		Active = false,
	}, root)

	espEntries[u.model] = e
	return e
end

local function getLine(e, i)
	local l = e.lines[i]
	if not l then
		l = new("Frame", {
			BackgroundColor3 = theme.text,
			BorderSizePixel = 0,
			AnchorPoint = Vector2.new(0.5, 0.5),
			Visible = false,
			Active = false,
		}, e.root)
		e.lines[i] = l
	end
	return l
end

local function placeLine(frame, ax, ay, bx, by, thickness)
	local dx, dy = bx - ax, by - ay
	local len = math.sqrt(dx * dx + dy * dy)
	if len < 0.5 then
		frame.Visible = false
		return
	end
	frame.Visible = true
	frame.Size = UDim2.fromOffset(len, thickness or 1)
	frame.Position = UDim2.fromOffset((ax + bx) * 0.5, (ay + by) * 0.5)
	frame.Rotation = math.deg(math.atan2(dy, dx))
end

local function slowRead(e, u)
	e.slowAt = now()
	local col, role = espColor(u)
	e.col = col
	e.roleShort = ROLE_SHORT[role] or string.upper(string.sub(role, 1, 3))
	if u.npc then e.roleShort = e.roleShort .. " NPC" end
	local extra = {}
	local w = u.model:GetAttribute("Weapon")
	if type(w) == "string" and w ~= "" then extra[#extra + 1] = w end
	local st = u.model:GetAttribute("RRState")
	if type(st) == "string" and st ~= "" then extra[#extra + 1] = st end
	if not u.npc and u.plr and u.plr:GetAttribute("RRWanted") then extra[#extra + 1] = "WANTED" end
	if immune(u.model) then extra[#extra + 1] = "IMMUNE" end
	e.extra = #extra > 0 and (" · " .. table.concat(extra, " · ")) or ""
end

local function updateEsp()
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local vp = cam.ViewportSize
	local myRoot = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
	local myPos = myRoot and myRoot.Position or cam.CFrame.Position
	local tnow = now()
	local drawn = 0
	local active = {}

	-- FOV ring
	if fovCircle then
		local radius = cfg.aim and cfg.aimFov or (cfg.silent and cfg.silentFov or 0)
		if cfg.fovRing and radius > 0 then
			fovCircle.Visible = true
			fovCircle.Position = UDim2.fromOffset(vp.X * 0.5, vp.Y * 0.5)
			fovCircle.Size = UDim2.fromOffset(radius * 2, radius * 2)
			fovStroke.Color = (state.aimLock or state.silentTarget) and theme.ok or theme.accent
		else
			fovCircle.Visible = false
		end
	end

	if cfg.espPlayers or cfg.espNpcs then
		for _, u in ipairs(collectUnits()) do
			if (u.npc and cfg.espNpcs) or (not u.npc and cfg.espPlayers) then
				active[u.model] = true
				local e = espEntries[u.model] or newEspEntry(u)
				e.u = u
				local distM = (u.root.Position - myPos).Magnitude
				if u.hum.Health > 0 and distM <= cfg.espRange then
					local head = u.head
					local headTop
					if head and head.Parent then
						headTop = head.Position + Vector3.new(0, head.Size.Y * 0.6, 0)
					else
						headTop = u.root.Position + Vector3.new(0, 2.6, 0)
					end
					local hip = u.hum.HipHeight or 2
					local foot = u.root.Position - Vector3.new(0, hip + u.root.Size.Y * 0.5 + 0.2, 0)
					local top, onA = cam:WorldToViewportPoint(headTop)
					local bot, onB = cam:WorldToViewportPoint(foot)
					if onA and onB and top.Z > 0 and bot.Z > 0 then
						if tnow - e.slowAt > 0.25 then slowRead(e, u) end
						local col = e.col or theme.text
						local h = math.max(bot.Y - top.Y, 6)
						local w = h * 0.55
						local x, y = top.X - w * 0.5, top.Y
						e.root.Visible = true
						drawn = drawn + 1

						if cfg.espBox then
							local len = math.clamp(math.floor(math.min(w, h) * 0.25), 3, 16)
							local th = 2
							local spots = {
								{ x, y, len, th }, { x, y, th, len },
								{ x + w - len, y, len, th }, { x + w - th, y, th, len },
								{ x, y + h - th, len, th }, { x, y + h - len, th, len },
								{ x + w - len, y + h - th, len, th }, { x + w - th, y + h - len, th, len },
							}
							for i = 1, 8 do
								local s = spots[i]
								local f = e.corners[i]
								f.Visible = true
								f.Position = UDim2.fromOffset(math.floor(s[1] + 0.5), math.floor(s[2] + 0.5))
								f.Size = UDim2.fromOffset(math.max(1, math.floor(s[3] + 0.5)), math.max(1, math.floor(s[4])))
								f.BackgroundColor3 = col
							end
						else
							for i = 1, 8 do e.corners[i].Visible = false end
						end

						if cfg.espHealth then
							local frac = math.clamp(u.hum.Health / math.max(u.hum.MaxHealth, 1), 0, 1)
							e.hpBg.Visible = true
							e.hpBg.Position = UDim2.fromOffset(math.floor(x - 6), math.floor(y))
							e.hpBg.Size = UDim2.fromOffset(4, math.floor(h))
							e.hp.Size = UDim2.fromScale(1, frac)
							e.hp.BackgroundColor3 = Color3.fromRGB(255, 92, 110):Lerp(Color3.fromRGB(91, 227, 138), frac)
						else
							e.hpBg.Visible = false
						end

						if cfg.espInfo then
							e.nameLbl.Visible = true
							e.nameLbl.Text = u.name
							e.nameLbl.TextColor3 = col
							e.nameLbl.Position = UDim2.fromOffset(math.floor(x + w * 0.5), math.floor(y - 3))
							e.infoLbl.Visible = true
							e.infoLbl.Text = ("%s · %dm%s"):format(e.roleShort or "CIV", math.floor(distM + 0.5), e.extra or "")
							e.infoLbl.TextColor3 = col:Lerp(theme.sub, 0.35)
							e.infoLbl.Position = UDim2.fromOffset(math.floor(x + w * 0.5), math.floor(y + h + 2))
						else
							e.nameLbl.Visible = false
							e.infoLbl.Visible = false
						end

						if cfg.espSkeleton and u.torso then
							local list = u.model:FindFirstChild("UpperTorso") and SKELETON or SKELETON_R6
							local li = 0
							for _, pair in ipairs(list) do
								local a = u.model:FindFirstChild(pair[1])
								local b = u.model:FindFirstChild(pair[2])
								if a and b and a:IsA("BasePart") and b:IsA("BasePart") then
									local sa, oa = cam:WorldToViewportPoint(a.Position)
									local sb, ob = cam:WorldToViewportPoint(b.Position)
									if oa and ob and sa.Z > 0 and sb.Z > 0 then
										li = li + 1
										local f = getLine(e, li)
										placeLine(f, sa.X, sa.Y, sb.X, sb.Y, 1.5)
										f.BackgroundColor3 = col
										f.BackgroundTransparency = 0.15
									end
								end
							end
							for i = li + 1, #e.lines do
								e.lines[i].Visible = false
							end
						else
							for i = 1, #e.lines do e.lines[i].Visible = false end
						end

						if cfg.espTracers then
							placeLine(e.tracer, vp.X * 0.5, vp.Y, bot.X, bot.Y, 1)
							e.tracer.BackgroundColor3 = col
							e.tracer.BackgroundTransparency = 0.4
						else
							e.tracer.Visible = false
						end
					else
						e.root.Visible = false
					end
				else
					e.root.Visible = false
				end
			end
		end
	end

	-- hide entries that left / are filtered, and free destroyed models
	for model, e in pairs(espEntries) do
		if not active[model] then
			e.root.Visible = false
			if model.Parent == nil then
				e.root:Destroy()
				espEntries[model] = nil
			end
		end
	end

	-- loot nodes / pickups
	if cfg.espLoot then
		lootUsed = 0
		local function label(text, pos, size, color)
			local l = lootLabels[lootUsed + 1]
			if not l then
				l = new("TextLabel", {
					BackgroundTransparency = 1,
					Font = theme.fontBold,
					TextSize = size,
					TextStrokeTransparency = 0.35,
					TextStrokeColor3 = Color3.new(0, 0, 0),
					Size = UDim2.fromOffset(180, 16),
					AnchorPoint = Vector2.new(0.5, 0.5),
					Visible = false,
					Active = false,
					ZIndex = 3,
				}, espLayer)
				lootLabels[lootUsed + 1] = l
			end
			lootUsed = lootUsed + 1
			l.Visible = true
			l.TextSize = size
			l.Text = text
			l.TextColor3 = color
			l.Position = UDim2.fromOffset(math.floor(pos.X), math.floor(pos.Y))
		end
		local nDrawn = 0
		for inst in pairs(nodeSet) do
			if nDrawn >= 120 then break end
			if inst:IsDescendantOf(Workspace) and lootPromptEnabled(inst) then
				local pos = posOf(inst)
				local d = pos and dist(myPos, pos) or math.huge
				if pos and d <= cfg.espRange then
					local sp = screenOfPos(cam, pos)
					if sp then
						label(("LOOT %dm"):format(math.floor(d + 0.5)), sp, 12, Color3.fromRGB(255, 200, 40))
						nDrawn = nDrawn + 1
					end
				end
			end
		end
		for inst in pairs(pickupSet) do
			if nDrawn >= 150 then break end
			if inst:IsDescendantOf(Workspace) then
				local pos = posOf(inst)
				local d = pos and dist(myPos, pos) or math.huge
				if pos and d <= cfg.espRange then
					local sp = screenOfPos(cam, pos)
					if sp then
						label("ITEM", sp, 11, Color3.fromRGB(91, 227, 138))
						nDrawn = nDrawn + 1
					end
				end
			end
		end
		for i = lootUsed + 1, #lootLabels do
			lootLabels[i].Visible = false
		end
	else
		for i = 1, #lootLabels do
			lootLabels[i].Visible = false
		end
	end

	state.diag.espDrawn = drawn
end

createEspGui()
track(RunService.RenderStepped:Connect(guard("esp", updateEsp)))

-- ============================================================ silent aim ====

local hookedTables = {}
local lastSync = 0
local redirected = 0
local srvStats = { shots = 0, hits = 0, dmg = 0 }

local function combatRemote()
	local f = ReplicatedStorage:FindFirstChild("RobRushWeapons")
	return f and f:FindFirstChild("Combat")
end

local function scanGunFeel(list, out, seen)
	if type(list) ~= "table" then return end
	for _, t in ipairs(list) do
		if type(t) == "table" and not seen[t] then
			local ok, yes = pcall(function()
				return type(rawget(t, "computeShot")) == "function" and type(rawget(t, "castPellet")) == "function"
			end)
			if ok and yes then
				seen[t] = true
				out[#out + 1] = t
			end
		end
	end
end

local function liveGunFeel()
	local out, seen = {}, {}
	if GC then
		local ok, res = pcall(GC, true)
		if ok and type(res) == "table" then
			scanGunFeel(res, out, seen)
		else
			local ok2, res2 = pcall(GC)
			if ok2 and type(res2) == "table" then
				scanGunFeel(res2, out, seen)
			end
		end
	end
	if #out == 0 and getreg then
		local ok, res = pcall(getreg)
		if ok and type(res) == "table" then
			scanGunFeel(res, out, seen)
		end
	end
	if #out == 0 then
		local f = ReplicatedStorage:FindFirstChild("RobRushWeapons")
		local m = f and f:FindFirstChild("GunFeel")
		if m and m:IsA("ModuleScript") then
			local ok, t = pcall(require, m)
			if ok and type(t) == "table" and not seen[t] and type(rawget(t, "computeShot")) == "function" then
				out[1] = t
			end
		end
	end
	return out
end

local function wrapCompute(orig)
	return NC(function(cfgW, hand, stance, camCF, aimed, filter)
		local look = camCF
		local targetPos = nil
		if cfg.silent and not acLocked() then
			local t = state.silentTarget
			if t and t.part and t.part.Parent and math.random(1, 100) <= cfg.silentChance then
				local target = t.part.Position
				if cfg.aimPredict and t.u.root then
					target = target + t.u.root.AssemblyLinearVelocity * math.clamp(pingMs() / 2000, 0, 0.25)
				end
				if (target - camCF.Position).Magnitude > 0.5 then
					look = CFrame.lookAt(camCF.Position, target)
					targetPos = target
					redirected = redirected + 1
					state.diag.redirected = redirected
					if cfg.silentSync then
						local tNow = now()
						if tNow - lastSync > 0.08 then
							lastSync = tNow
							local r = combatRemote()
							if r then
								pcall(r.FireServer, r, "aim", nil, look.LookVector, camCF.Position)
							end
						end
					end
					if cfg.silentFace then
						local rig = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
						if rig then
							local flat = Vector3.new(target.X, rig.Position.Y, target.Z)
							if (flat - rig.Position).Magnitude > 0.5 then
								rig.CFrame = CFrame.lookAt(rig.Position, flat)
							end
						end
					end
				end
			end
		end
		local res = orig(cfgW, hand, stance, look, aimed, filter)
		if type(res) == "table" then
			if targetPos then
				local origin = type(res.origin) == "Vector3" and res.origin or camCF.Position
				local dirRes = type(res.dir) == "Vector3" and res.dir or look.LookVector
				local startD = tonumber(res.start) or 0
				local from = origin + dirRes * startD
				local to = targetPos - from
				if to.Magnitude > 0.05 then
					local d = to.Unit
					res.dir = d
					if type(res.pellets) == "table" then
						for i = 1, #res.pellets do
							res.pellets[i] = d
						end
					end
					if cfg.silentReach and type(res.range) == "number" and res.range < to.Magnitude + 6 then
						res.range = to.Magnitude + 6
					end
				end
			elseif cfg.nospread then
				local d = look.LookVector
				res.dir = d
				if type(res.pellets) == "table" then
					for i = 1, #res.pellets do
						res.pellets[i] = d
					end
				end
			end
		end
		return res
	end)
end

local function copies()
	local n = 0
	for _ in pairs(hookedTables) do n = n + 1 end
	return n
end

local function installShotHook()
	local any = false
	for _, t in ipairs(liveGunFeel()) do
		if not hookedTables[t] then
			local orig = rawget(t, "computeShot")
			if type(orig) == "function" then
				local wrapper = wrapCompute(orig)
				local ok = pcall(function()
					t.computeShot = wrapper
				end)
				if ok then
					hookedTables[t] = { orig = orig, wrapper = wrapper }
					any = true
				end
			end
		end
	end
	return any
end

local function uninstallShotHook()
	for t, h in pairs(hookedTables) do
		pcall(function()
			if rawget(t, "computeShot") == h.wrapper then
				t.computeShot = h.orig
			end
		end)
	end
	table.clear(hookedTables)
end

task.spawn(function()
	local lastScan = 0
	while not state.unloaded do
		task.wait(0.25)
		local want = cfg.silent or cfg.nospread
		local n = copies()
		if want then
			local t = now()
			if n == 0 or t - lastScan > 1 then
				lastScan = t
				installShotHook()
				n = copies()
			end
			if n == 0 then
				state.diag.hookErr = "GunFeel table not found (getgc/getreg missing?)"
			else
				state.diag.hookErr = nil
			end
		elseif n > 0 then
			uninstallShotHook()
			state.diag.hookErr = nil
		end
	end
end)

local pickSilentLoop = guard("silent.pick", function()
	if cfg.silent and not acLocked() then
		state.silentTarget = pickBest({
			fov = cfg.silentFov,
			part = cfg.silentPart,
			wallCheck = cfg.silentWall,
		})
	else
		state.silentTarget = nil
	end
end)

task.spawn(function()
	while not state.unloaded do
		task.wait(0.05)
		pickSilentLoop()
	end
end)

task.spawn(function()
	local f = ReplicatedStorage:WaitForChild("RobRushWeapons", 60)
	local combat = f and f:WaitForChild("Combat", 60)
	if not combat then return end
	track(combat.OnClientEvent:Connect(function(kind, a, b, _c, _d, e)
		if state.unloaded then return end
		if kind == "shot" and a == lp then
			srvStats.shots = srvStats.shots + 1
		elseif kind == "hit" and e == lp then
			srvStats.hits = srvStats.hits + 1
			srvStats.dmg = tonumber(b) or srvStats.dmg
		end
	end))
end)

-- ============================================================ aimbot ========

local touchInputs = {}
track(UserInputService.InputBegan:Connect(function(input, gp)
	if input.UserInputType == Enum.UserInputType.Touch and not gp then
		touchInputs[input] = true
	end
end))
track(UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.Touch then
		touchInputs[input] = nil
	end
end))

local function keyHeld(k)
	if not k then return false end
	if k.kind == "mouse" then
		local ok, uit = pcall(function()
			return Enum.UserInputType[k.name]
		end)
		return ok and uit ~= nil and UserInputService:IsMouseButtonPressed(uit)
	elseif k.kind == "touch" then
		return next(touchInputs) ~= nil
	end
	local ok, kc = pcall(function()
		return Enum.KeyCode[k.name]
	end)
	return ok and kc ~= nil and UserInputService:IsKeyDown(kc)
end

local function typing()
	return UserInputService:GetFocusedTextBox() ~= nil
end

local CAM_BIND = "relog_camera"

local function mouseMove(dx, dy)
	local f = mousemoverel
		or (syn and syn.mousemoverel) or (fluxus and fluxus.mousemoverel)
		or (getgenv and getgenv().mousemoverel)
	if type(f) == "function" then
		local ok = pcall(f, dx, dy)
		return ok
	end
	return false
end

local aimStep = guard("aim", function(dt)
	local active = cfg.aim and not acLocked() and not typing() and (cfg.aimAlways or keyHeld(cfg.aimKey))
	if not active then
		state.aimLock = nil
		return
	end
	local t = pickBest({
		fov = cfg.aimFov,
		part = cfg.aimPart,
		wallCheck = cfg.aimWall,
		lock = cfg.aimSticky and state.aimLock or nil,
	})
	if not t then
		state.aimLock = nil
		return
	end
	state.aimLock = t.u.model
	local pos = t.part.Position
	if cfg.aimPredict and t.u.root then
		pos = pos + t.u.root.AssemblyLinearVelocity * math.clamp(pingMs() / 2000, 0, 0.25)
	end
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local alpha = cfg.aimSmooth >= 30 and 1 or (1 - math.exp(-cfg.aimSmooth * dt))
	local c = aimCenter()
	if cfg.aimMethod == "Mouse" then
		local sp = screenOfPos(cam, pos)
		if sp and mouseMove((sp.X - c.X) * alpha, (sp.Y - c.Y) * alpha) then
			return
		end
	end
	-- camera method, running after the game's own camera scripts (RenderPriority.Camera + 2)
	local cf = cam.CFrame
	cam.CFrame = cf:Lerp(CFrame.lookAt(cf.Position, pos), alpha)
end)

pcall(function()
	RunService:UnbindFromRenderStep(CAM_BIND)
	RunService:BindToRenderStep(CAM_BIND, Enum.RenderPriority.Camera.Value + 2, aimStep)
end)

-- ============================================================ speed + AC ====

local baseWalk = 16

local function myRig()
	local ch = lp.Character
	if not ch then return nil end
	local hum = ch:FindFirstChildOfClass("Humanoid")
	local root = ch:FindFirstChild("HumanoidRootPart")
	if not hum or not root or hum.Health <= 0 then return nil end
	return hum, root
end

local function setSpeed(on)
	local was = cfg.speed
	cfg.speed = on
	if refresh.speed then refresh.speed(on) end
	local hum = myRig()
	if on then
		if not was and hum then
			baseWalk = hum.WalkSpeed
		end
		if was and hum and cfg.speedMode ~= "WalkSpeed" then
			hum.WalkSpeed = baseWalk
		end
	else
		if hum and (cfg.speedMode == "WalkSpeed" or hum.WalkSpeed > baseWalk) then
			hum.WalkSpeed = baseWalk
		end
	end
end

task.spawn(function()
	local ev = ReplicatedStorage:WaitForChild("RRACGuardEvent", 60)
	if not ev then return end
	track(ev.OnClientEvent:Connect(function(kind, secs)
		if state.unloaded then return end
		if kind == "clear" then
			state.acUntil = 0
			return
		end
		if kind ~= "lock" and kind ~= "blocked" then return end
		local s = type(secs) == "number" and secs or 10
		state.acUntil = now() + s
		state.acTrips = state.acTrips + 1
		state.aimLock = nil
		if cfg.speed and cfg.speedStop then
			setSpeed(false)
		end
		toast(("AC: actions paused %ds"):format(math.ceil(s)), "bad")
	end))
end)

track(RunService.Heartbeat:Connect(guard("speed", function(dt)
	if state.unloaded or not cfg.speed or acLocked() then return end
	local hum, root = myRig()
	if not hum or not root then return end
	if cfg.speedMode == "WalkSpeed" then
		hum.WalkSpeed = baseWalk + cfg.speedExtra
		return
	end
	local dir = hum.MoveDirection
	if dir.Magnitude < 0.05 then return end
	local human = 0.94 + 0.12 * (math.noise(os.clock() * 1.7, 0.5) + 0.5)
	human = math.clamp(human, 0.9, 1.1)
	root.CFrame = root.CFrame + dir.Unit * cfg.speedExtra * human * math.min(dt, 0.1)
end)))

-- ============================================================ gui ===========

local gui = {}
local sliders = {}

local function buildMenu()
	local sg = new("ScreenGui", {
		Name = "relog",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 70,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, parentOfGui())
	gui.sg = sg

	local W, H = 520, 396
	local camNow = Workspace.CurrentCamera
	local vp0 = camNow and camNow.ViewportSize or Vector2.new(1280, 720)
	local function fitScale()
		local cam = Workspace.CurrentCamera
		local vp = cam and cam.ViewportSize or vp0
		return math.clamp(math.min((vp.X - 24) / W, (vp.Y - 24) / H), 0.55, 1)
	end
	local scale = fitScale()

	local panel = new("Frame", {
		Name = "panel",
		Size = UDim2.fromOffset(W, H),
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -14, 0, 14),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
	}, sg)
	round(panel, 16)
	outline(panel, theme.stroke, 1, 0.3)
	gradient(panel, Color3.fromRGB(20, 25, 38), Color3.fromRGB(10, 12, 18), 90)
	local us = new("UIScale", { Scale = scale }, panel)
	gui.uiscale = us
	gui.panel = panel

	if Workspace.CurrentCamera then
		track(Workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			pcall(function()
				us.Scale = fitScale()
			end)
		end))
	end

	-- ===== header
	local header = new("Frame", {
		Size = UDim2.new(1, 0, 0, 54),
		Position = UDim2.fromOffset(0, 0),
		BackgroundTransparency = 1,
	}, panel)

	local notch = new("Frame", {
		Size = UDim2.fromOffset(64, 3),
		Position = UDim2.fromOffset(22, 0),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
	}, header)
	round(notch, 2)
	gradient(notch, theme.accent, theme.accent2, 0)

	local logo = new("Frame", {
		Size = UDim2.fromOffset(32, 32),
		Position = UDim2.fromOffset(20, 14),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
	}, header)
	round(logo, 10)
	gradient(logo, theme.accent, theme.accent2, 45)
	new("TextLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Font = theme.fontBold,
		TextSize = 19,
		TextColor3 = Color3.fromRGB(22, 14, 6),
		Text = "r",
	}, logo)

	new("TextLabel", {
		Size = UDim2.fromOffset(160, 22),
		Position = UDim2.fromOffset(62, 10),
		BackgroundTransparency = 1,
		Font = theme.fontBold,
		TextSize = 20,
		TextColor3 = theme.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "relog",
	}, header)

	new("TextLabel", {
		Size = UDim2.fromOffset(280, 14),
		Position = UDim2.fromOffset(63, 32),
		BackgroundTransparency = 1,
		Font = theme.font,
		TextSize = 11,
		TextColor3 = theme.sub,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "ROB RUSH · dump v655 · RShift",
	}, header)

	local minBtn = new("TextButton", {
		Size = UDim2.fromOffset(30, 28),
		Position = UDim2.new(1, -44, 0, 13),
		BackgroundColor3 = theme.card,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = theme.fontBold,
		TextSize = 16,
		TextColor3 = theme.sub,
		Text = "–",
	}, header)
	round(minBtn, 9)
	outline(minBtn, theme.stroke, 1, 0.4)
	minBtn.MouseButton1Click:Connect(function()
		panel.Visible = false
		if gui.floating then gui.floating.Visible = true end
	end)

	local divider = new("Frame", {
		Size = UDim2.new(1, -40, 0, 1),
		Position = UDim2.fromOffset(20, 54),
		BackgroundColor3 = theme.stroke,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
	}, panel)

	-- ===== sidebar
	local sidebar = new("Frame", {
		Size = UDim2.new(0, 122, 1, -80),
		Position = UDim2.fromOffset(14, 66),
		BackgroundTransparency = 1,
	}, panel)

	-- ===== content area
	local CX = 152
	local CW = W - CX - 16

	local pageTitle = new("TextLabel", {
		Size = UDim2.fromOffset(CW, 22),
		Position = UDim2.fromOffset(CX, 60),
		BackgroundTransparency = 1,
		Font = theme.fontBold,
		TextSize = 17,
		TextColor3 = theme.text,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, panel)

	local pageSub = new("TextLabel", {
		Size = UDim2.fromOffset(CW, 14),
		Position = UDim2.fromOffset(CX, 83),
		BackgroundTransparency = 1,
		Font = theme.font,
		TextSize = 11,
		TextColor3 = theme.sub,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, panel)

	local content = new("Frame", {
		Size = UDim2.fromOffset(CW, H - 104 - 14),
		Position = UDim2.fromOffset(CX, 104),
		BackgroundTransparency = 1,
		ClipsDescendants = true,
	}, panel)
	gui.content = content

	local pages = {}
	local function page(name)
		local sc = new("ScrollingFrame", {
			Name = name,
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScrollBarThickness = 3,
			ScrollBarImageColor3 = theme.stroke,
			CanvasSize = UDim2.new(0, 0, 0, 0),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			Visible = false,
			ClipsDescendants = true,
		}, content)
		local lay = new("UIListLayout", {
			Padding = UDim.new(0, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, sc)
		new("UIPadding", {
			PaddingBottom = UDim.new(0, 10),
			PaddingRight = UDim.new(0, 4),
		}, sc)
		pages[name] = sc
		return sc
	end
	gui.pages = pages

	local pgVisuals = page("Visuals")
	local pgCombat = page("Combat")
	local pgMove = page("Movement")

	local tabDefs = {
		{ name = "Visuals", page = pgVisuals, title = "Visuals", sub = "ESP · loot · FOV ring" },
		{ name = "Combat", page = pgCombat, title = "Combat", sub = "Aimbot · silent aim · targets" },
		{ name = "Movement", page = pgMove, title = "Movement", sub = "Speed · anti-cheat · unload" },
	}
	local tabBtns = {}
	local function selectTab(idx)
		for i, d in ipairs(tabDefs) do
			d.page.Visible = i == idx
			local b = tabBtns[i]
			if b then
				tw(b, { BackgroundColor3 = i == idx and theme.cardOn or theme.card }, 0.12)
				b.TextColor3 = i == idx and theme.text or theme.sub
				local ind = b:FindFirstChild("ind")
				if ind then ind.Visible = i == idx end
				local dot = b:FindFirstChild("dot")
				if dot then dot.BackgroundColor3 = i == idx and theme.accent or theme.dim end
			end
		end
		pageTitle.Text = tabDefs[idx].title
		pageSub.Text = tabDefs[idx].sub
	end

	for i, d in ipairs(tabDefs) do
		local b = new("TextButton", {
			Size = UDim2.new(1, 0, 0, 38),
			Position = UDim2.fromOffset(0, (i - 1) * 44),
			BackgroundColor3 = theme.card,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Font = theme.font,
			TextSize = 13,
			TextColor3 = theme.sub,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "     " .. d.name,
		}, sidebar)
		round(b, 10)
		local ind = new("Frame", {
			Name = "ind",
			Size = UDim2.new(0, 3, 0, 18),
			Position = UDim2.fromOffset(0, 10),
			BackgroundColor3 = theme.accent,
			BorderSizePixel = 0,
			Visible = false,
		}, b)
		round(ind, 2)
		local dot = new("Frame", {
			Name = "dot",
			Size = UDim2.fromOffset(6, 6),
			Position = UDim2.fromOffset(16, 16),
			BackgroundColor3 = theme.dim,
			BorderSizePixel = 0,
		}, b)
		round(dot, 3)
		tabBtns[i] = b
		b.MouseButton1Click:Connect(function()
			selectTab(i)
		end)
	end
	selectTab(1)

	new("TextLabel", {
		Size = UDim2.new(1, 0, 0, 14),
		Position = UDim2.new(0, 8, 1, -2),
		BackgroundTransparency = 1,
		Font = theme.fontMono,
		TextSize = 10,
		TextColor3 = theme.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "v2 · keyless",
	}, sidebar)

	-- ===== widgets
	local order = 0
	local function nextOrder()
		order = order + 1
		return order
	end

	local function section(pg, title)
		local l = new("TextLabel", {
			Size = UDim2.new(1, 0, 0, 24),
			BackgroundTransparency = 1,
			Font = theme.fontBold,
			TextSize = 10,
			TextColor3 = theme.accent,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			Text = title:upper(),
			LayoutOrder = nextOrder(),
		}, pg)
		new("Frame", {
			Size = UDim2.new(1, 0, 0, 1),
			Position = UDim2.new(0, 0, 1, -1),
			BackgroundColor3 = theme.stroke,
			BackgroundTransparency = 0.6,
			BorderSizePixel = 0,
		}, l)
		return l
	end

	local function card(pg, h)
		local c = new("Frame", {
			Size = UDim2.new(1, 0, 0, h or 36),
			BackgroundColor3 = theme.card,
			BorderSizePixel = 0,
			LayoutOrder = nextOrder(),
		}, pg)
		round(c, 10)
		outline(c, theme.stroke, 1, 0.5)
		c.MouseEnter:Connect(function()
			tw(c, { BackgroundColor3 = theme.cardHover }, 0.1)
		end)
		c.MouseLeave:Connect(function()
			tw(c, { BackgroundColor3 = theme.card }, 0.1)
		end)
		return c
	end

	local function rowLabel(c, text, shrink)
		return new("TextLabel", {
			Size = UDim2.new(1, -(shrink or 80), 1, 0),
			Position = UDim2.fromOffset(12, 0),
			BackgroundTransparency = 1,
			Font = theme.font,
			TextSize = 13,
			TextColor3 = theme.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = text,
		}, c)
	end

	local function toggle(pg, key, text, onChange)
		local c = card(pg, 36)
		rowLabel(c, text, 80)
		local pill = new("Frame", {
			Size = UDim2.fromOffset(42, 22),
			Position = UDim2.new(1, -54, 0.5, -11),
			BackgroundColor3 = cfg[key] and theme.accent or theme.stroke,
			BorderSizePixel = 0,
		}, c)
		round(pill, 11)
		local knob = new("Frame", {
			Size = UDim2.fromOffset(16, 16),
			Position = UDim2.fromOffset(cfg[key] and 23 or 3, 3),
			BackgroundColor3 = Color3.fromRGB(244, 246, 251),
			BorderSizePixel = 0,
		}, pill)
		round(knob, 8)
		local function paint()
			local on = cfg[key] and true or false
			tw(pill, { BackgroundColor3 = on and theme.accent or theme.stroke }, 0.12)
			tw(knob, { Position = UDim2.fromOffset(on and 23 or 3, 3) }, 0.12)
		end
		local btn = new("TextButton", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
		}, c)
		btn.MouseButton1Click:Connect(function()
			cfg[key] = not cfg[key]
			paint()
			if onChange then onChange(cfg[key]) end
		end)
		refresh[key] = function(v)
			cfg[key] = v
			paint()
		end
		return c
	end

	local function slider(pg, key, text, min, max, step, suffix, onChange)
		local c = card(pg, 56)
		new("TextLabel", {
			Size = UDim2.new(1, -110, 0, 18),
			Position = UDim2.fromOffset(12, 8),
			BackgroundTransparency = 1,
			Font = theme.font,
			TextSize = 13,
			TextColor3 = theme.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = text,
		}, c)
		local val = new("TextLabel", {
			Size = UDim2.fromOffset(90, 18),
			Position = UDim2.new(1, -102, 0, 8),
			BackgroundTransparency = 1,
			Font = theme.fontMono,
			TextSize = 12,
			TextColor3 = theme.accent,
			TextXAlignment = Enum.TextXAlignment.Right,
			Text = tostring(cfg[key]) .. (suffix or ""),
		}, c)
		local hit = new("TextButton", {
			Size = UDim2.new(1, -24, 0, 26),
			Position = UDim2.fromOffset(12, 28),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
		}, c)
		local track = new("Frame", {
			Size = UDim2.new(1, 0, 0, 4),
			Position = UDim2.new(0, 0, 0.5, -2),
			BackgroundColor3 = theme.stroke,
			BorderSizePixel = 0,
		}, hit)
		round(track, 2)
		local frac0 = (cfg[key] - min) / (max - min)
		local fill = new("Frame", {
			Size = UDim2.fromScale(frac0, 1),
			BackgroundColor3 = theme.accent,
			BorderSizePixel = 0,
		}, track)
		round(fill, 2)
		local knob = new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Size = UDim2.fromOffset(12, 12),
			Position = UDim2.new(frac0, 0, 0.5, 0),
			BackgroundColor3 = theme.text,
			BorderSizePixel = 0,
		}, track)
		round(knob, 6)
		local entry = { drag = false }
		entry.apply = function(mx)
			local abs = hit.AbsolutePosition
			local w = math.max(hit.AbsoluteSize.X, 1)
			local f = math.clamp((mx - abs.X) / w, 0, 1)
			local v = min + (max - min) * f
			v = math.floor((v - min) / step + 0.5) * step + min
			v = math.clamp(v, min, max)
			cfg[key] = v
			local nf = (v - min) / (max - min)
			fill.Size = UDim2.fromScale(nf, 1)
			knob.Position = UDim2.new(nf, 0, 0.5, 0)
			val.Text = tostring(v) .. (suffix or "")
			if onChange then onChange(v) end
		end
		sliders[#sliders + 1] = entry
		hit.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				entry.drag = true
				entry.apply(UserInputService:GetMouseLocation().X)
			end
		end)
		refresh[key] = function(v)
			cfg[key] = v
			local nf = (v - min) / (max - min)
			fill.Size = UDim2.fromScale(nf, 1)
			knob.Position = UDim2.new(nf, 0, 0.5, 0)
			val.Text = tostring(v) .. (suffix or "")
		end
		return c
	end

	local function cycle(pg, key, text, options, onChange)
		local c = card(pg, 36)
		rowLabel(c, text, 160)
		local btn = new("TextButton", {
			Size = UDim2.fromOffset(136, 24),
			Position = UDim2.new(1, -148, 0.5, -12),
			BackgroundColor3 = theme.cardOn,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Font = theme.fontMono,
			TextSize = 11,
			TextColor3 = theme.accent,
			Text = tostring(cfg[key]),
		}, c)
		round(btn, 8)
		outline(btn, theme.stroke, 1, 0.4)
		btn.MouseButton1Click:Connect(function()
			local idx = 1
			for i, o in ipairs(options) do
				if o == cfg[key] then idx = i; break end
			end
			idx = idx % #options + 1
			cfg[key] = options[idx]
			btn.Text = tostring(cfg[key])
			if onChange then onChange(cfg[key]) end
		end)
		refresh[key] = function(v)
			cfg[key] = v
			btn.Text = tostring(v)
		end
		return c
	end

	local function keybind(pg, key, text)
		local c = card(pg, 36)
		rowLabel(c, text, 160)
		local btn = new("TextButton", {
			Size = UDim2.fromOffset(136, 24),
			Position = UDim2.new(1, -148, 0.5, -12),
			BackgroundColor3 = theme.cardOn,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Font = theme.fontMono,
			TextSize = 11,
			TextColor3 = theme.accent,
			Text = cfg[key] and cfg[key].name or "None",
		}, c)
		round(btn, 8)
		outline(btn, theme.stroke, 1, 0.4)
		local capturing = false
		btn.MouseButton1Click:Connect(function()
			if capturing then return end
			capturing = true
			btn.Text = "press a key…"
			local conn
			conn = UserInputService.InputBegan:Connect(function(input, gp)
				if input.UserInputType == Enum.UserInputType.Keyboard then
					cfg[key] = { kind = "key", name = input.KeyCode.Name }
				elseif input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.MouseButton2 or input.UserInputType == Enum.UserInputType.MouseButton3 then
					if gp then return end
					cfg[key] = { kind = "mouse", name = input.UserInputType.Name }
				elseif input.UserInputType == Enum.UserInputType.Touch and not gp then
					cfg[key] = { kind = "touch", name = "Touch" }
				else
					return
				end
				capturing = false
				btn.Text = cfg[key].name
				conn:Disconnect()
			end)
			task.delay(4, function()
				if capturing then
					capturing = false
					btn.Text = cfg[key] and cfg[key].name or "None"
					conn:Disconnect()
				end
			end)
		end)
		return c
	end

	local function button(pg, text, color, fn)
		local c = card(pg, 36)
		local btn = new("TextButton", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			Font = theme.fontBold,
			TextSize = 12,
			TextColor3 = color or theme.accent,
			Text = text,
		}, c)
		btn.MouseButton1Click:Connect(fn)
		return c
	end

	local function info(pg, h)
		local c = card(pg, h or 60)
		return new("TextLabel", {
			Size = UDim2.new(1, -20, 1, -10),
			Position = UDim2.fromOffset(12, 6),
			BackgroundTransparency = 1,
			Font = theme.fontMono,
			TextSize = 11,
			TextColor3 = theme.sub,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			TextWrapped = true,
			Text = "",
		}, c)
	end

	-- ===== slider drag pipes
	track(UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			for _, s in ipairs(sliders) do
				if s.drag then s.apply(UserInputService:GetMouseLocation().X) end
			end
		end
	end))
	track(UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			for _, s in ipairs(sliders) do s.drag = false end
		end
	end))

	-- ===== Visuals page
	section(pgVisuals, "ESP")
	toggle(pgVisuals, "espPlayers", "Players")
	toggle(pgVisuals, "espNpcs", "NPCs")
	toggle(pgVisuals, "espBox", "Boxes")
	toggle(pgVisuals, "espInfo", "Name · role · distance")
	toggle(pgVisuals, "espHealth", "Health bar")
	toggle(pgVisuals, "espSkeleton", "Skeleton")
	toggle(pgVisuals, "espTracers", "Tracers")
	toggle(pgVisuals, "espLoot", "Loot nodes")
	slider(pgVisuals, "espRange", "ESP distance", 50, 1000, 25, "m")
	section(pgVisuals, "HUD")
	toggle(pgVisuals, "fovRing", "FOV ring")

	-- ===== Combat page
	section(pgCombat, "Aimbot")
	toggle(pgCombat, "aim", "Aimbot")
	toggle(pgCombat, "aimAlways", "Always on (no key)")
	keybind(pgCombat, "aimKey", "Aim key")
	cycle(pgCombat, "aimPart", "Aim at", { "Head", "Torso", "Closest" })
	cycle(pgCombat, "aimMethod", "Method", { "Mouse", "Camera" })
	slider(pgCombat, "aimFov", "FOV radius", 20, 600, 10, "px")
	slider(pgCombat, "aimSmooth", "Speed (30 = snap)", 1, 30, 1, "")
	toggle(pgCombat, "aimWall", "Visible targets only")
	toggle(pgCombat, "aimSticky", "Sticky target")
	toggle(pgCombat, "aimPredict", "Ping prediction")

	section(pgCombat, "Silent aim")
	toggle(pgCombat, "silent", "Silent aim")
	cycle(pgCombat, "silentPart", "Hit", { "Head", "Torso", "Closest" })
	slider(pgCombat, "silentFov", "FOV radius", 20, 600, 10, "px")
	slider(pgCombat, "silentChance", "Hit chance", 5, 100, 5, "%")
	toggle(pgCombat, "silentReach", "Reach past gun range")
	toggle(pgCombat, "silentSync", "Tell server I'm aiming")
	toggle(pgCombat, "silentFace", "Turn body to target")
	toggle(pgCombat, "silentWall", "Visible targets only")
	toggle(pgCombat, "nospread", "No spread")

	section(pgCombat, "Targets")
	cycle(pgCombat, "targetMode", "Mode", { "Auto", "Everyone" })
	toggle(pgCombat, "targetCiv", "Include civilians")
	toggle(pgCombat, "targetNpc", "Include NPCs")
	toggle(pgCombat, "skipFriends", "Skip friends")
	gui.silentInfo = info(pgCombat, 54)
	gui.targetInfo = info(pgCombat, 44)

	-- ===== Movement page
	section(pgMove, "Speed")
	toggle(pgMove, "speed", "Speed", function(v)
		setSpeed(v)
	end)
	slider(pgMove, "speedExtra", "Extra speed", 2, 120, 2, " u/s")
	cycle(pgMove, "speedMode", "Mode", { "Glide", "WalkSpeed" }, function(mode)
		local hum = myRig()
		if cfg.speed and mode ~= "WalkSpeed" and hum then
			hum.WalkSpeed = baseWalk
		end
	end)
	toggle(pgMove, "speedStop", "Stop on AC trip")
	gui.acInfo = info(pgMove, 44)

	section(pgMove, "Script")
	button(pgMove, "Unload script", theme.bad, function()
		if gui.unload then gui.unload() end
	end)

	-- ===== drag
	local dragging = false
	local dragStart, startPos
	header.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = UserInputService:GetMouseLocation()
			startPos = panel.Position
		end
	end)
	track(UserInputService.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local delta = UserInputService:GetMouseLocation() - dragStart
			panel.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
		end
	end))
	track(UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end))

	-- ===== watermark
	local wm = new("Frame", {
		Name = "watermark",
		Size = UDim2.fromOffset(232, 44),
		Position = UDim2.fromOffset(12, 12),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
	}, sg)
	round(wm, 12)
	outline(wm, theme.stroke, 1, 0.35)
	gradient(wm, Color3.fromRGB(20, 25, 38), Color3.fromRGB(12, 15, 23), 90)
	local wmLogo = new("Frame", {
		Size = UDim2.fromOffset(26, 26),
		Position = UDim2.fromOffset(9, 9),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
	}, wm)
	round(wmLogo, 8)
	gradient(wmLogo, theme.accent, theme.accent2, 45)
	new("TextLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Font = theme.fontBold,
		TextSize = 15,
		TextColor3 = Color3.fromRGB(22, 14, 6),
		Text = "r",
	}, wmLogo)
	new("TextLabel", {
		Size = UDim2.fromOffset(120, 16),
		Position = UDim2.fromOffset(42, 6),
		BackgroundTransparency = 1,
		Font = theme.fontBold,
		TextSize = 13,
		TextColor3 = theme.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "relog",
	}, wm)
	gui.wmLine = new("TextLabel", {
		Size = UDim2.fromOffset(182, 14),
		Position = UDim2.fromOffset(42, 22),
		BackgroundTransparency = 1,
		Font = theme.fontMono,
		TextSize = 10,
		TextColor3 = theme.sub,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "0 fps · 0ms · AC ok",
	}, wm)

	-- ===== floating button
	local floating = new("TextButton", {
		Size = UDim2.fromOffset(42, 42),
		Position = UDim2.fromOffset(12, 66),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = theme.fontBold,
		TextSize = 19,
		TextColor3 = Color3.fromRGB(22, 14, 6),
		Text = "r",
		Visible = false,
	}, sg)
	round(floating, 13)
	gradient(floating, theme.accent, theme.accent2, 45)
	gui.floating = floating
	floating.MouseButton1Click:Connect(function()
		panel.Visible = true
		floating.Visible = false
	end)

	-- ===== RightShift toggle
	track(UserInputService.InputBegan:Connect(function(input, gp)
		if gp then return end
		if input.KeyCode == Enum.KeyCode.RightShift then
			panel.Visible = not panel.Visible
			floating.Visible = not panel.Visible
		end
	end))

	-- ===== toast
	toast = function(text, kind)
		if not (gui.sg and gui.sg.Parent) then
			print("[relog] " .. text)
			return
		end
		local col = theme.accent
		if kind == "bad" then
			col = theme.bad
		elseif kind == "ok" then
			col = theme.ok
		end
		local t = new("Frame", {
			Size = UDim2.fromOffset(340, 36),
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -18),
			BackgroundColor3 = theme.panel,
			BackgroundTransparency = 0.04,
			BorderSizePixel = 0,
			ZIndex = 10,
		}, sg)
		round(t, 11)
		outline(t, col, 1, 0.2)
		local label = new("TextLabel", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Font = theme.font,
			TextSize = 12,
			TextColor3 = col,
			Text = text,
		}, t)
		tw(t, { Position = UDim2.new(0.5, 0, 1, -26) }, 0.16)
		task.delay(2.4, function()
			if t and t.Parent then
				tw(t, { BackgroundTransparency = 1, Position = UDim2.new(0.5, 0, 1, -10) }, 0.25)
				tw(label, { TextTransparency = 1 }, 0.25)
				task.delay(0.3, function()
					if t then t:Destroy() end
				end)
			end
		end)
	end
end

buildMenu()

-- ============================================================ status loop ===

local fpsCount = 0
track(RunService.RenderStepped:Connect(function()
	fpsCount = fpsCount + 1
end))

task.spawn(function()
	while not state.unloaded do
		task.wait(0.3)
		local locked = acLocked()
		local fps = math.floor(fpsCount / 0.3 + 0.5)
		fpsCount = 0

		if gui.wmLine then
			gui.wmLine.Text = ("%d fps · %dms · %s"):format(
				fps, math.floor(pingMs() + 0.5),
				locked and ("AC " .. math.ceil(state.acUntil - now()) .. "s") or "AC ok")
			gui.wmLine.TextColor3 = locked and theme.bad or theme.sub
		end

		if gui.acInfo then
			if locked then
				gui.acInfo.Text = ("  AC paused %.1fs · trips %d"):format(state.acUntil - now(), state.acTrips)
				gui.acInfo.TextColor3 = theme.bad
			else
				gui.acInfo.Text = ("  AC ok · trips %d · speed %s"):format(state.acTrips, cfg.speed and "on" or "off")
				gui.acInfo.TextColor3 = theme.sub
			end
		end

		if gui.silentInfo then
			local tgt = state.silentTarget
			local stateTxt = "off"
			if cfg.silent then
				if locked then
					stateTxt = "paused (AC)"
				elseif tgt then
					stateTxt = "lock " .. tgt.u.name
				else
					stateTxt = "no target in FOV"
				end
			end
			local err = state.diag.hookErr and ("\n  hook: " .. state.diag.hookErr) or ""
			gui.silentInfo.Text = ("  silent: %s\n  hook %d · redirect %d · hits %d/%d%s"):format(
				stateTxt, copies(), redirected, srvStats.hits, srvStats.shots, err)
			gui.silentInfo.TextColor3 = theme.sub
		end

		if gui.targetInfo then
			local seen, valid = 0, 0
			for _, u in ipairs(collectUnits()) do
				seen = seen + 1
				if validTarget(u) then valid = valid + 1 end
			end
			gui.targetInfo.Text = ("  units %d · shootable %d · mode %s · you %s"):format(
				seen, valid, cfg.targetMode, string.upper(string.sub(myRole(), 1, 3)))
			gui.targetInfo.TextColor3 = theme.sub
		end
	end
end)

-- ============================================================ unload ========

gui.unload = function()
	if state.unloaded then return end
	state.unloaded = true
	pcall(function()
		RunService:UnbindFromRenderStep(CAM_BIND)
	end)
	uninstallShotHook()
	local hum = myRig()
	if hum then
		hum.WalkSpeed = baseWalk
	end
	for _, conn in ipairs(conns) do
		pcall(function() conn:Disconnect() end)
	end
	table.clear(conns)
	for _, e in pairs(espEntries) do
		pcall(function() e.root:Destroy() end)
	end
	table.clear(espEntries)
	for _, l in ipairs(lootLabels) do
		pcall(function() l:Destroy() end)
	end
	table.clear(lootLabels)
	if espGui then
		pcall(function() espGui:Destroy() end)
		espGui = nil
	end
	if gui.sg then
		pcall(function() gui.sg:Destroy() end)
	end
	if getgenv then
		local env = getgenv()
		env.relogLoaded = nil
		env.relogUnload = nil
	end
	print("[relog] unloaded")
end

if getgenv then
	local env = getgenv()
	env.relogLoaded = true
	env.relogUnload = gui.unload
end

print("[relog] loaded · role " .. myRole())
toast("relog loaded · RShift or the r button", "ok")
