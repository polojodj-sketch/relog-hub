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
local RS = ReplicatedStorage

local DRAW = Drawing
local MMR = mousemoverel
	or (syn and syn.mousemoverel) or (fluxus and fluxus.mousemoverel)
	or (getgenv and getgenv().mousemoverel) or nil
local GC = getgc or (debug and debug.getgc)
local NC = newcclosure or function(f) return f end

local cfg = {
	espPlayers = true,
	espBox = true,
	espInfo = true,
	espHealth = true,
	espSkeleton = false,
	espTracers = false,
	espLoot = true,
	espRange = 400,
	fovRing = true,

	aim = false,
	aimKey = { kind = "mouse", name = "MouseButton2" },
	aimPart = "Head",
	aimFov = 200,
	aimSmooth = 14,
	aimWall = true,
	aimSticky = true,
	aimPredict = true,
	aimMethod = "Mouse",

	silent = false,
	silentPart = "Head",
	silentFov = 260,
	silentChance = 100,
	silentReach = true,
	silentSync = true,
	silentFace = true,
	silentWall = true,

	nospread = false,

	targetMode = "Auto",
	targetCiv = false,
	skipFriends = false,

	speed = false,
	speedExtra = 14,
	speedMode = "Glide",
	speedStop = true,
}

local state = {
	aimLock = nil,
	silentTarget = nil,
	acUntil = 0,
	acTrips = 0,
	unloaded = false,
}

local refresh = {}
local toast = function() end

local conns = {}
local function track(conn)
	if conn then conns[#conns + 1] = conn end
	return conn
end

local function now()
	return os.clock()
end

local function dist(a, b)
	if not a or not b then return math.huge end
	return (a - b).Magnitude
end

local ROLE_COLOR = {
	Police = Color3.fromRGB(96, 150, 255),
	Criminal = Color3.fromRGB(255, 92, 110),
	Civilian = Color3.fromRGB(170, 176, 190),
}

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

local function isEnemy(plr)
	if not plr then return false end
	if cfg.targetMode == "Everyone" then return true end
	local mine = myRole()
	local theirs = roleOf(plr)
	if mine == "Police" then
		return theirs == "Criminal" or (cfg.targetCiv and theirs == "Civilian")
	elseif mine == "Criminal" then
		return theirs == "Police" or (cfg.targetCiv and theirs == "Civilian")
	end
	return true
end

local function unitOf(plr)
	local model = plr.Character
	if not model then return nil end
	local hum = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart")
	if not hum or not root or hum.Health <= 0 then return nil end
	local head = model:FindFirstChild("Head")
	local torso = model:FindFirstChild("UpperTorso") or model:FindFirstChild("Torso")
	return { plr = plr, model = model, hum = hum, root = root, head = head, torso = torso }
end

local function validTarget(plr, u)
	if not plr or plr == lp then return false end
	if not isEnemy(plr) then return false end
	if sameParty(plr) then return false end
	if cfg.skipFriends and isFriend(plr) then return false end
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

-- ============================================================ targets / pick ===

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

local function screenOf(part)
	local cam = Workspace.CurrentCamera
	if not (cam and part) then return nil end
	local sp, on = cam:WorldToViewportPoint(part.Position)
	if not on or sp.Z <= 0 then return nil end
	return Vector2.new(sp.X, sp.Y)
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

local function pickBest(o)
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local c = aimCenter()
	local from = cam.CFrame.Position
	local lock = o.lock
	if lock and lock.Character then
		local u = unitOf(lock)
		local part = u and partFor(u, o.part)
		local sp = part and screenOf(part)
		if u and part and sp and validTarget(lock, u) then
			local d = (sp - c).Magnitude
			if o.any or d <= o.fov then
				if not o.wallCheck or canSee(part, u.model, from) then
					return { plr = lock, u = u, part = part, screen = sp, score = d, dist = (u.root.Position - from).Magnitude }
				end
			end
		end
	end
	local pool = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= lp then
			local u = unitOf(plr)
			if u and validTarget(plr, u) then
				local part = partFor(u, o.part)
				if part then
					local sp = screenOf(part)
					local d
					if o.any then
						d = (u.root.Position - from).Magnitude
					else
						d = sp and (sp - c).Magnitude or nil
					end
					if d and (o.any or d <= o.fov) then
						pool[#pool + 1] = { plr = plr, u = u, part = part, screen = sp, score = d, dist = (u.root.Position - from).Magnitude }
					end
				end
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

-- ============================================================ tracked sets ===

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

-- ============================================================ drawing pool ===

local Pool = { free = { Line = {}, Text = {}, Circle = {} }, taken = { Line = {}, Text = {}, Circle = {} } }

local function acq(kind)
	local o = table.remove(Pool.free[kind])
	if not o then
		if not DRAW then return nil end
		local ok, v = pcall(DRAW.new, DRAW, kind)
		if not (ok and v) then return nil end
		o = v
	end
	Pool.taken[kind][#Pool.taken[kind] + 1] = o
	return o
end

local function beginFrame()
	for kind, list in pairs(Pool.taken) do
		local free = Pool.free[kind]
		for i = 1, #list do
			local o = list[i]
			pcall(function() o.Visible = false end)
			free[#free + 1] = o
		end
		table.clear(list)
	end
end

local function dline(a, b, color, thick, trans)
	local o = acq("Line")
	if not o then return end
	o.From = a
	o.To = b
	o.Color = color
	o.Thickness = thick or 1
	o.Transparency = trans or 0
	o.Visible = true
end

local function dtext(pos, str, size, color, center, trans)
	local o = acq("Text")
	if not o then return end
	o.Text = str
	o.Position = pos
	o.Size = size
	o.Color = color
	o.Center = center ~= false
	o.Outline = true
	o.OutlineColor = Color3.new(0, 0, 0)
	o.Transparency = trans or 0
	o.Visible = true
end

local function dcircle(pos, radius, color, thick, trans)
	local o = acq("Circle")
	if not o then return end
	o.Position = pos
	o.Radius = radius
	o.Thickness = thick or 1.4
	o.Color = color
	o.Transparency = trans or 0
	o.NumSides = 48
	o.Visible = true
end

-- ============================================================ esp ============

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

local function projectBox(model)
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local ok, cf, size = pcall(function()
		return model:GetBoundingBox()
	end)
	if not ok or not cf then return nil end
	local vp = cam.ViewportSize
	local minX, minY = math.huge, math.huge
	local maxX, maxY = -math.huge, -math.huge
	local any = false
	for ix = -0.5, 0.5, 1 do
		for iy = -0.5, 0.5, 1 do
			for iz = -0.5, 0.5, 1 do
				local world = (cf * CFrame.new(size.X * ix, size.Y * iy, size.Z * iz)).Position
				local sp, on = cam:WorldToViewportPoint(world)
				if on and sp.Z > 0 then
					any = true
					minX = math.min(minX, sp.X)
					minY = math.min(minY, sp.Y)
					maxX = math.max(maxX, sp.X)
					maxY = math.max(maxY, sp.Y)
				end
			end
		end
	end
	if not any then return nil end
	minX = math.clamp(minX, 0, vp.X)
	maxX = math.clamp(maxX, 0, vp.X)
	minY = math.clamp(minY, 0, vp.Y)
	maxY = math.clamp(maxY, 0, vp.Y)
	if maxX - minX < 3 or maxY - minY < 6 then return nil end
	return minX, minY, maxX, maxY
end

local function playerLabel(u, distM)
	local plr = u.plr
	local role = roleOf(plr, u.model)
	local line = ("%s [%s] %dm"):format(plr.Name, role:sub(1, 3), math.floor(distM + 0.5))
	local st = u.model:GetAttribute("RRState")
	if type(st) == "string" then line = line .. " · " .. st end
	if plr:GetAttribute("RRWanted") then line = line .. " !" end
	local wep = u.model:GetAttribute("Weapon")
	if type(wep) == "string" and wep ~= "" then line = line .. " · " .. wep end
	return line
end

local function drawSkeleton(model, color)
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local list = model:FindFirstChild("UpperTorso") and SKELETON or SKELETON_R6
	for _, pair in ipairs(list) do
		local a = model:FindFirstChild(pair[1])
		local b = model:FindFirstChild(pair[2])
		if a and b then
			local sa, oa = cam:WorldToViewportPoint(a.Position)
			local sb, ob = cam:WorldToViewportPoint(b.Position)
			if oa and ob and sa.Z > 0 and sb.Z > 0 then
				dline(Vector2.new(sa.X, sa.Y), Vector2.new(sb.X, sb.Y), color, 1, 0.3)
			end
		end
	end
end

local function lootPromptEnabled(inst)
	local at = inst:FindFirstChild("RRLootPromptAt", true)
	local prompt = at and at:FindFirstChild("RRLootPrompt")
	return prompt ~= nil and prompt.Enabled == true
end

local function drawESP()
	local cam = Workspace.CurrentCamera
	if not cam then return end
	beginFrame()
	local vp = cam.ViewportSize
	local c = aimCenter()
	local bottom = Vector2.new(vp.X * 0.5, vp.Y)
	local myRoot = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
	local myPos = myRoot and myRoot.Position or nil

	if cfg.fovRing then
		local radius = cfg.aim and cfg.aimFov or cfg.silentFov
		local col = Color3.fromRGB(255, 176, 64)
		if state.aimLock or state.silentTarget then col = Color3.fromRGB(91, 227, 138) end
		dcircle(c, radius, col, 1.4, 0.55)
	end

	if cfg.espPlayers then
		for _, plr in ipairs(Players:GetPlayers()) do
			if plr ~= lp then
				local u = unitOf(plr)
				if u then
					local d = dist(myPos, u.root.Position)
					if d <= cfg.espRange then
						local color = ROLE_COLOR[roleOf(plr, u.model)] or ROLE_COLOR.Civilian
						if sameParty(plr) then
							color = Color3.fromRGB(91, 227, 138)
						end
						local minX, minY, maxX, maxY = projectBox(u.model)
						if minX and cfg.espBox then
							local a = Vector2.new(minX, minY)
							local b = Vector2.new(maxX, minY)
							local cc = Vector2.new(maxX, maxY)
							local dd = Vector2.new(minX, maxY)
							dline(a, b, color, 1, 0)
							dline(b, cc, color, 1, 0)
							dline(cc, dd, color, 1, 0)
							dline(dd, a, color, 1, 0)
						end
						if minX and cfg.espHealth then
							local frac = math.clamp(u.hum.Health / math.max(u.hum.MaxHealth, 1), 0, 1)
							local top = Vector2.new(maxX + 5, minY)
							local bot = Vector2.new(maxX + 5, maxY)
							dline(top, bot, Color3.fromRGB(24, 24, 28), 3, 0.15)
							local fillTop = Vector2.new(maxX + 5, maxY - (maxY - minY) * frac)
							local hcol = Color3.fromRGB(255, 92, 110):Lerp(Color3.fromRGB(91, 227, 138), frac)
							dline(fillTop, bot, hcol, 3, 0)
						end
						if minX and cfg.espInfo then
							dtext(Vector2.new((minX + maxX) * 0.5, minY - 16), playerLabel(u, d), 13, color, true, 0)
						end
						if cfg.espSkeleton then
							drawSkeleton(u.model, color)
						end
						if cfg.espTracers then
							local head = screenOf(u.head)
							if head then
								dline(bottom, head, color, 1, 0.35)
							end
						end
					end
				end
			end
		end
	end

	if cfg.espLoot then
		local drawn = 0
		for inst in pairs(nodeSet) do
			if drawn >= 120 then break end
			if inst:IsDescendantOf(Workspace) and lootPromptEnabled(inst) then
				local ok, cf = pcall(function() return inst:GetPivot() end)
				local pos = ok and cf and cf.Position or nil
				local d = dist(myPos, pos)
				if pos and d <= cfg.espRange then
					local sp = screenOf(inst)
					if sp then
						dtext(sp, ("LOOT %dm"):format(math.floor(d + 0.5)), 12, Color3.fromRGB(255, 200, 40), true, 0.05)
						drawn = drawn + 1
					end
				end
			end
		end
		for inst in pairs(pickupSet) do
			if drawn >= 150 then break end
			if inst:IsDescendantOf(Workspace) then
				local sp = screenOf(inst)
				if sp then
					dtext(sp, "ITEM", 11, Color3.fromRGB(91, 227, 138), true, 0.1)
					drawn = drawn + 1
				end
			end
		end
	end
end

local fbPlayers = setmetatable({}, { __mode = "k" })
local fbLoot = setmetatable({}, { __mode = "k" })

local function fallbackUpdate()
	local myRoot = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
	local myPos = myRoot and myRoot.Position or nil
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= lp and cfg.espPlayers then
			local u = unitOf(plr)
			if u then
				local color = ROLE_COLOR[roleOf(plr, u.model)] or ROLE_COLOR.Civilian
				if sameParty(plr) then color = Color3.fromRGB(91, 227, 138) end
				local e = fbPlayers[u.model]
				if not e then
					local h = Instance.new("Highlight")
					h.Name = "relogHL"
					h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
					h.FillTransparency = 0.82
					h.OutlineTransparency = 0.25
					h.Adornee = u.model
					h.Parent = u.model
					local bb = Instance.new("BillboardGui")
					bb.Name = "relogBB"
					bb.Size = UDim2.fromOffset(200, 22)
					bb.StudsOffset = Vector3.new(0, 3, 0)
					bb.AlwaysOnTop = true
					bb.MaxDistance = cfg.espRange
					bb.Adornee = u.head or u.root
					bb.Parent = u.head or u.root
					local tl = Instance.new("TextLabel")
					tl.BackgroundTransparency = 1
					tl.Size = UDim2.fromScale(1, 1)
					tl.Font = Enum.Font.GothamBold
					tl.TextSize = 13
					tl.TextStrokeTransparency = 0.2
					tl.Parent = bb
					e = { hl = h, bb = bb, label = tl }
					fbPlayers[u.model] = e
				end
				e.hl.FillColor = color
				e.hl.OutlineColor = color
				e.label.TextColor3 = color
				e.label.Text = playerLabel(u, dist(myPos, u.root.Position))
			end
		end
	end
	for model, e in pairs(fbPlayers) do
		local plr = Players:GetPlayerFromCharacter(model)
		if not plr or plr == lp or not cfg.espPlayers or not model.Parent then
			e.hl:Destroy()
			e.bb:Destroy()
			fbPlayers[model] = nil
		end
	end
	if cfg.espLoot then
		for inst in pairs(nodeSet) do
			if inst:IsDescendantOf(Workspace) and not fbLoot[inst] then
				local h = Instance.new("Highlight")
				h.Name = "relogLoot"
				h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
				h.FillColor = Color3.fromRGB(255, 200, 40)
				h.OutlineColor = Color3.fromRGB(255, 200, 40)
				h.FillTransparency = 0.8
				h.Adornee = inst
				h.Parent = Workspace
				fbLoot[inst] = { hl = h }
			end
		end
	else
		for inst, e in pairs(fbLoot) do
			e.hl:Destroy()
			fbLoot[inst] = nil
		end
	end
end

local fbClock = 0
track(RunService.RenderStepped:Connect(function(dt)
	if state.unloaded then return end
	if DRAW then
		pcall(drawESP)
	else
		fbClock = fbClock + dt
		if fbClock >= 0.25 then
			fbClock = 0
			pcall(fallbackUpdate)
		end
	end
end))

-- ============================================================ silent aim ====

local hookedTables = {}
local lastSync = 0
local aimPos = nil
local redirected = 0
local srvStats = { shots = 0, hits = 0, dmg = 0 }

local function combatRemote()
	local f = RS:FindFirstChild("RobRushWeapons")
	return f and f:FindFirstChild("Combat")
end

local function liveGunFeel()
	local out, seen = {}, {}
	if GC then
		local ok, list = pcall(GC, true)
		if ok and type(list) == "table" then
			for _, t in ipairs(list) do
				if type(t) == "table" and not seen[t] then
					local ok2, yes = pcall(function()
						return type(rawget(t, "computeShot")) == "function" and type(rawget(t, "castPellet")) == "function"
					end)
					if ok2 and yes then
						seen[t] = true
						out[#out + 1] = t
					end
				end
			end
		end
	end
	if #out == 0 then
		local f = RS:FindFirstChild("RobRushWeapons")
		local m = f and f:FindFirstChild("GunFeel")
		if m and m:IsA("ModuleScript") then
			local ok, t = pcall(require, m)
			if ok and type(t) == "table" and type(rawget(t, "computeShot")) == "function" then
				out[1] = t
			end
		end
	end
	return out
end

local function wrapCompute(orig)
	return NC(function(cfgW, hand, stance, camCF, aimed, filter)
		local look = camCF
		local target = nil
		if cfg.silent then
			local t = state.silentTarget
			if t and t.part and t.part.Parent and math.random(1, 100) <= cfg.silentChance then
				target = t.part.Position
				if cfg.aimPredict and t.u.root then
					target = target + t.u.root.AssemblyLinearVelocity * math.clamp(pingMs() / 2000, 0, 0.25)
				end
				look = CFrame.lookAt(camCF.Position, target)
				aimPos = target
				redirected = redirected + 1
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
		local res = orig(cfgW, hand, stance, look, aimed, filter)
		if type(res) == "table" then
			if aimPos then
				local origin = type(res.origin) == "Vector3" and res.origin or camCF.Position
				local dirRes = type(res.dir) == "Vector3" and res.dir or look.LookVector
				local startD = tonumber(res.start) or 0
				local from = origin + dirRes * startD
				local to = aimPos - from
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
				aimPos = nil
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
	while not state.unloaded do
		task.wait(1 / 3)
		local want = cfg.silent or cfg.nospread
		if want and copies() == 0 then
			installShotHook()
		elseif not want and copies() > 0 then
			uninstallShotHook()
		end
	end
end)

task.spawn(function()
	while not state.unloaded do
		task.wait(0.05)
		if cfg.silent then
			state.silentTarget = pickBest({
				fov = cfg.silentFov,
				part = cfg.silentPart,
				wallCheck = cfg.silentWall,
				sort = "Crosshair",
			})
		else
			state.silentTarget = nil
		end
	end
end)

task.spawn(function()
	local f = RS:WaitForChild("RobRushWeapons", 60)
	local combat = f and f:WaitForChild("Combat", 60)
	if not combat then return end
	track(combat.OnClientEvent:Connect(function(kind, a, b, _c, _d, e)
		if kind == "shot" and a == lp then
			srvStats.shots = srvStats.shots + 1
		elseif kind == "hit" and e == lp then
			srvStats.hits = srvStats.hits + 1
			srvStats.dmg = tonumber(b) or srvStats.dmg
		end
	end))
end)

-- ============================================================ aimbot ========

local function keyHeld(k)
	if not k then return false end
	if k.kind == "mouse" then
		local ok, uit = pcall(function()
			return Enum.UserInputType[k.name]
		end)
		return ok and uit ~= nil and UserInputService:IsMouseButtonPressed(uit)
	end
	local ok, kc = pcall(function()
		return Enum.KeyCode[k.name]
	end)
	return ok and kc ~= nil and UserInputService:IsKeyDown(kc)
end

track(RunService.RenderStepped:Connect(function(dt)
	if state.unloaded then return end
	if not cfg.aim or not keyHeld(cfg.aimKey) then
		state.aimLock = nil
		return
	end
	local t = pickBest({
		fov = cfg.aimFov,
		part = cfg.aimPart,
		wallCheck = cfg.aimWall,
		sort = "Crosshair",
		lock = cfg.aimSticky and state.aimLock or nil,
	})
	if not t then
		state.aimLock = nil
		return
	end
	state.aimLock = t.plr
	local pos = t.part.Position
	if cfg.aimPredict and t.u.root then
		pos = pos + t.u.root.AssemblyLinearVelocity * math.clamp(pingMs() / 2000, 0, 0.25)
	end
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local alpha = cfg.aimSmooth >= 30 and 1 or (1 - math.exp(-cfg.aimSmooth * dt))
	local c = aimCenter()
	if cfg.aimMethod == "Mouse" and MMR then
		local sp, on = cam:WorldToViewportPoint(pos)
		if on and sp.Z > 0 then
			pcall(MMR, (sp.X - c.X) * alpha, (sp.Y - c.Y) * alpha)
		end
	else
		cam.CFrame = cam.CFrame:Lerp(CFrame.lookAt(cam.CFrame.Position, pos), alpha)
	end
end))

-- ============================================================ speed + AC ====

local baseWalk = 16

local function acLocked()
	return now() < state.acUntil
end

local function myRig()
	local ch = lp.Character
	if not ch then return nil end
	local hum = ch:FindFirstChildOfClass("Humanoid")
	local root = ch:FindFirstChild("HumanoidRootPart")
	if not hum or not root or hum.Health <= 0 then return nil end
	return hum, root
end

local function setSpeed(on)
	cfg.speed = on
	local hum = myRig()
	if on then
		if hum then baseWalk = hum.WalkSpeed end
	elseif hum and cfg.speedMode == "WalkSpeed" then
		hum.WalkSpeed = baseWalk
	end
end

task.spawn(function()
	local ev = RS:WaitForChild("RRACGuardEvent", 60)
	if not ev then return end
	track(ev.OnClientEvent:Connect(function(kind, secs)
		if kind == "clear" then
			state.acUntil = 0
			return
		end
		if kind ~= "lock" and kind ~= "blocked" then return end
		local s = type(secs) == "number" and secs or 10
		state.acUntil = now() + s
		state.acTrips = state.acTrips + 1
		if cfg.speedStop and cfg.speed then
			cfg.speed = false
			if refresh.speed then refresh.speed(false) end
		end
		toast(("AC: actions paused %ds"):format(math.ceil(s)), "bad")
	end))
end)

track(RunService.Heartbeat:Connect(function(dt)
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
end))

-- ============================================================ gui ===========

local theme = {
	bg = Color3.fromRGB(13, 15, 21),
	panel = Color3.fromRGB(19, 22, 30),
	row = Color3.fromRGB(26, 30, 41),
	rowOn = Color3.fromRGB(36, 42, 57),
	stroke = Color3.fromRGB(42, 48, 62),
	accent = Color3.fromRGB(255, 176, 64),
	text = Color3.fromRGB(234, 237, 244),
	sub = Color3.fromRGB(138, 147, 166),
	ok = Color3.fromRGB(91, 227, 138),
	bad = Color3.fromRGB(255, 92, 110),
}
local FN = Enum.Font.GothamMedium
local FNB = Enum.Font.GothamBold
local FNC = Enum.Font.Code

local gui = {}

local function new(class, props, parent)
	local inst = Instance.new(class)
	for k, v in pairs(props) do
		inst[k] = v
	end
	inst.Parent = parent
	return inst
end

local function roundify(inst, r)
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
	return inst
end

local function tw(inst, props, secs)
	TweenService:Create(inst, TweenInfo.new(secs or 0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), props):Play()
end

local sliders = {}
UserInputService.InputChanged:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
		for _, s in ipairs(sliders) do
			if s.drag then
				s.apply(UserInputService:GetMouseLocation().X)
			end
		end
	end
end)
UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		for _, s in ipairs(sliders) do
			s.drag = false
		end
	end
end)

local function buildGui()
	local parent = lp:WaitForChild("PlayerGui")
	if gethui then
		local ok, h = pcall(gethui)
		if ok and h then
			parent = h
		end
	end
	local sg = Instance.new("ScreenGui")
	sg.Name = "relog"
	sg.ResetOnSpawn = false
	sg.IgnoreGuiInset = true
	sg.DisplayOrder = 70
	sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	sg.Parent = parent
	gui.sg = sg

	local W, H = 468, 356
	local panel = new("Frame", {
		Name = "panel",
		Size = UDim2.fromOffset(W, H),
		Position = UDim2.new(1, -(W + 18), 0, 18),
		BackgroundColor3 = theme.panel,
		BackgroundTransparency = 0.04,
		BorderSizePixel = 0,
	}, sg)
	roundify(panel, 14)
	outline(panel, theme.stroke, 1, 0.2)
	local cam0 = Workspace.CurrentCamera
	if cam0 then
		local vp = cam0.ViewportSize
		local scale = math.clamp(math.min((vp.X - 32) / W, (vp.Y - 32) / H), 0.55, 1)
		if scale < 1 then
			local us = Instance.new("UIScale")
			us.Scale = scale
			us.Parent = panel
			panel.Position = UDim2.new(1, -(W * scale + 18), 0, 18)
		end
	end
	gui.panel = panel

	local topLine = new("Frame", {
		Size = UDim2.fromOffset(64, 3),
		Position = UDim2.fromOffset(18, 0),
		BackgroundColor3 = theme.accent,
		BorderSizePixel = 0,
	}, panel)
	roundify(topLine, 2)

	local header = new("Frame", {
		Size = UDim2.new(1, 0, 0, 46),
		BackgroundTransparency = 1,
	}, panel)
	gui.header = header

	new("TextLabel", {
		Size = UDim2.fromOffset(140, 22),
		Position = UDim2.fromOffset(18, 9),
		BackgroundTransparency = 1,
		Font = FNB,
		TextSize = 19,
		TextColor3 = theme.accent,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "relog",
	}, header)

	new("TextLabel", {
		Size = UDim2.fromOffset(240, 14),
		Position = UDim2.fromOffset(18, 28),
		BackgroundTransparency = 1,
		Font = FN,
		TextSize = 11,
		TextColor3 = theme.sub,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "ROB RUSH · dump v655 · RShift",
	}, header)

	local close = new("TextButton", {
		Size = UDim2.fromOffset(26, 26),
		Position = UDim2.new(1, -36, 0, 10),
		BackgroundColor3 = theme.row,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = FNB,
		TextSize = 12,
		TextColor3 = theme.sub,
		Text = "X",
	}, header)
	roundify(close, 8)
	close.MouseButton1Click:Connect(function()
		panel.Visible = false
		if gui.floating then
			gui.floating.Visible = true
		end
	end)

	local sidebar = new("Frame", {
		Size = UDim2.new(0, 122, 1, -58),
		Position = UDim2.fromOffset(10, 52),
		BackgroundTransparency = 1,
	}, panel)

	local content = new("Frame", {
		Size = UDim2.new(1, -146, 1, -58),
		Position = UDim2.fromOffset(136, 52),
		BackgroundTransparency = 1,
		ClipsDescendants = true,
	}, panel)
	gui.content = content

	local pages = {}
	local function page(name)
		local pg = new("ScrollingFrame", {
			Name = name,
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScrollBarThickness = 3,
			ScrollBarImageColor3 = theme.stroke,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			Visible = false,
		}, content)
		local lay = Instance.new("UIListLayout")
		lay.Padding = UDim.new(0, 6)
		lay.SortOrder = Enum.SortOrder.LayoutOrder
		lay.Parent = pg
		pages[name] = pg
		return pg
	end
	gui.pages = pages

	local pgVisuals = page("Visuals")
	local pgCombat = page("Combat")
	local pgMove = page("Movement")

	local tabDefs = {
		{ name = "Visuals", page = pgVisuals },
		{ name = "Combat", page = pgCombat },
		{ name = "Movement", page = pgMove },
	}
	local tabBtns = {}
	local function selectTab(idx)
		for i, d in ipairs(tabDefs) do
			d.page.Visible = i == idx
			local b = tabBtns[i]
			if b then
				tw(b, { BackgroundColor3 = i == idx and theme.rowOn or theme.row }, 0.12)
				b.TextColor3 = i == idx and theme.text or theme.sub
				local ind = b:FindFirstChild("ind")
				if ind then
					ind.Visible = i == idx
				end
			end
		end
	end
	for i, d in ipairs(tabDefs) do
		local b = new("TextButton", {
			Size = UDim2.new(1, 0, 0, 34),
			Position = UDim2.fromOffset(0, (i - 1) * 40),
			BackgroundColor3 = theme.row,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Font = FN,
			TextSize = 13,
			TextColor3 = theme.sub,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "   " .. d.name,
		}, sidebar)
		roundify(b, 9)
		local ind = new("Frame", {
			Name = "ind",
			Size = UDim2.new(0, 3, 0, 16),
			Position = UDim2.fromOffset(0, 9),
			BackgroundColor3 = theme.accent,
			BorderSizePixel = 0,
			Visible = false,
		}, b)
		roundify(ind, 2)
		tabBtns[i] = b
		b.MouseButton1Click:Connect(function()
			selectTab(i)
		end)
	end
	selectTab(1)

	local order = 0
	local function nextOrder()
		order = order + 1
		return order
	end

	local function section(pg, title)
		return new("TextLabel", {
			Size = UDim2.new(1, -8, 0, 24),
			BackgroundTransparency = 1,
			Font = FNB,
			TextSize = 11,
			TextColor3 = theme.accent,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "  " .. title:upper(),
			LayoutOrder = nextOrder(),
		}, pg)
	end

	local function row(pg, h)
		local r = new("Frame", {
			Size = UDim2.new(1, -8, 0, h or 32),
			BackgroundColor3 = theme.row,
			BorderSizePixel = 0,
			LayoutOrder = nextOrder(),
		}, pg)
		roundify(r, 9)
		return r
	end

	local function rowLabel(r, text)
		new("TextLabel", {
			Size = UDim2.new(1, -80, 1, 0),
			Position = UDim2.fromOffset(12, 0),
			BackgroundTransparency = 1,
			Font = FN,
			TextSize = 13,
			TextColor3 = theme.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = text,
		}, r)
	end

	local function toggle(pg, key, label, onChange)
		local r = row(pg, 32)
		rowLabel(r, label)
		local pill = new("Frame", {
			Size = UDim2.fromOffset(38, 20),
			Position = UDim2.new(1, -50, 0.5, -10),
			BackgroundColor3 = cfg[key] and theme.accent or theme.stroke,
			BorderSizePixel = 0,
		}, r)
		roundify(pill, 10)
		local knob = new("Frame", {
			Size = UDim2.fromOffset(14, 14),
			Position = UDim2.fromOffset(cfg[key] and 21 or 3, 3),
			BackgroundColor3 = Color3.fromRGB(16, 16, 20),
			BorderSizePixel = 0,
		}, pill)
		roundify(knob, 7)
		local function paint()
			tw(pill, { BackgroundColor3 = cfg[key] and theme.accent or theme.stroke }, 0.12)
			tw(knob, { Position = UDim2.fromOffset(cfg[key] and 21 or 3, 3) }, 0.12)
		end
		local btn = new("TextButton", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Text = "",
		}, r)
		btn.MouseButton1Click:Connect(function()
			cfg[key] = not cfg[key]
			paint()
			if onChange then
				onChange(cfg[key])
			end
		end)
		refresh[key] = function(v)
			cfg[key] = v
			paint()
		end
		return r
	end

	local function slider(pg, key, label, min, max, step, suffix, onChange)
		local r = row(pg, 48)
		new("TextLabel", {
			Size = UDim2.new(1, -80, 0, 18),
			Position = UDim2.fromOffset(12, 7),
			BackgroundTransparency = 1,
			Font = FN,
			TextSize = 13,
			TextColor3 = theme.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = label,
		}, r)
		local val = new("TextLabel", {
			Size = UDim2.fromOffset(70, 18),
			Position = UDim2.new(1, -82, 0, 7),
			BackgroundTransparency = 1,
			Font = FNC,
			TextSize = 12,
			TextColor3 = theme.accent,
			TextXAlignment = Enum.TextXAlignment.Right,
			Text = tostring(cfg[key]) .. (suffix or ""),
		}, r)
		local track = new("TextButton", {
			Size = UDim2.new(1, -24, 0, 4),
			Position = UDim2.fromOffset(12, 35),
			BackgroundColor3 = theme.stroke,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Text = "",
		}, r)
		roundify(track, 2)
		local fill = new("Frame", {
			Size = UDim2.fromScale((cfg[key] - min) / (max - min), 1),
			BackgroundColor3 = theme.accent,
			BorderSizePixel = 0,
		}, track)
		roundify(fill, 2)
		local entry = { drag = false }
		entry.apply = function(mx)
			local abs = track.AbsolutePosition
			local w = math.max(track.AbsoluteSize.X, 1)
			local frac = math.clamp((mx - abs.X) / w, 0, 1)
			local v = min + (max - min) * frac
			v = math.floor((v - min) / step + 0.5) * step + min
			v = math.clamp(v, min, max)
			cfg[key] = v
			fill.Size = UDim2.fromScale((v - min) / (max - min), 1)
			val.Text = tostring(v) .. (suffix or "")
			if onChange then
				onChange(v)
			end
		end
		sliders[#sliders + 1] = entry
		track.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				entry.drag = true
				entry.apply(UserInputService:GetMouseLocation().X)
			end
		end)
		refresh[key] = function(v)
			cfg[key] = v
			fill.Size = UDim2.fromScale((v - min) / (max - min), 1)
			val.Text = tostring(v) .. (suffix or "")
		end
		return r
	end

	local function cycle(pg, key, label, options, onChange)
		local r = row(pg, 32)
		rowLabel(r, label)
		local btn = new("TextButton", {
			Size = UDim2.fromOffset(118, 22),
			Position = UDim2.new(1, -130, 0.5, -11),
			BackgroundColor3 = theme.rowOn,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Font = FNC,
			TextSize = 11,
			TextColor3 = theme.accent,
			Text = tostring(cfg[key]),
		}, r)
		roundify(btn, 7)
		btn.MouseButton1Click:Connect(function()
			local idx = 1
			for i, o in ipairs(options) do
				if o == cfg[key] then
					idx = i
					break
				end
			end
			idx = idx % #options + 1
			cfg[key] = options[idx]
			btn.Text = tostring(cfg[key])
			if onChange then
				onChange(cfg[key])
			end
		end)
		refresh[key] = function(v)
			cfg[key] = v
			btn.Text = tostring(v)
		end
		return r
	end

	local function keybind(pg, key, label)
		local r = row(pg, 32)
		rowLabel(r, label)
		local btn = new("TextButton", {
			Size = UDim2.fromOffset(118, 22),
			Position = UDim2.new(1, -130, 0.5, -11),
			BackgroundColor3 = theme.rowOn,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Font = FNC,
			TextSize = 11,
			TextColor3 = theme.accent,
			Text = cfg[key] and cfg[key].name or "None",
		}, r)
		roundify(btn, 7)
		local capturing = false
		btn.MouseButton1Click:Connect(function()
			if capturing then
				return
			end
			capturing = true
			btn.Text = "press key..."
			local conn
			conn = UserInputService.InputBegan:Connect(function(input, gp)
				if gp then
					return
				end
				if input.UserInputType == Enum.UserInputType.Keyboard then
					cfg[key] = { kind = "key", name = input.KeyCode.Name }
				elseif input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.MouseButton2 or input.UserInputType == Enum.UserInputType.MouseButton3 then
					cfg[key] = { kind = "mouse", name = input.UserInputType.Name }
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
					btn.Text = cfg[key].name
					conn:Disconnect()
				end
			end)
		end)
		return r
	end

	local function button(pg, label, fn)
		local r = row(pg, 30)
		local btn = new("TextButton", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			Font = FN,
			TextSize = 12,
			TextColor3 = theme.accent,
			Text = label,
		}, r)
		btn.MouseButton1Click:Connect(fn)
		return r
	end

	local function info(pg, text)
		local l = new("TextLabel", {
			Size = UDim2.new(1, -8, 0, 36),
			BackgroundColor3 = theme.row,
			BackgroundTransparency = 0.5,
			BorderSizePixel = 0,
			Font = FNC,
			TextSize = 11,
			TextColor3 = theme.sub,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			TextWrapped = true,
			Text = " " .. text,
			LayoutOrder = nextOrder(),
		}, pg)
		roundify(l, 9)
		return l
	end

	section(pgVisuals, "ESP")
	toggle(pgVisuals, "espPlayers", "Players")
	toggle(pgVisuals, "espBox", "Boxes")
	toggle(pgVisuals, "espInfo", "Name · role · distance")
	toggle(pgVisuals, "espHealth", "Health bar")
	toggle(pgVisuals, "espSkeleton", "Skeleton")
	toggle(pgVisuals, "espTracers", "Tracers")
	toggle(pgVisuals, "espLoot", "Loot nodes")
	slider(pgVisuals, "espRange", "ESP distance", 50, 600, 25, "m")
	toggle(pgVisuals, "fovRing", "FOV circle")

	section(pgCombat, "Aimbot")
	toggle(pgCombat, "aim", "Aimbot")
	keybind(pgCombat, "aimKey", "Aim key")
	cycle(pgCombat, "aimPart", "Aim at", { "Head", "Torso", "Closest" })
	cycle(pgCombat, "aimMethod", "Method", { "Mouse", "Camera" })
	slider(pgCombat, "aimFov", "FOV", 20, 600, 10, "px")
	slider(pgCombat, "aimSmooth", "Smooth (30 = snap)", 1, 30, 1, "")
	toggle(pgCombat, "aimWall", "Visible targets only")
	toggle(pgCombat, "aimSticky", "Sticky target")
	toggle(pgCombat, "aimPredict", "Ping prediction")

	section(pgCombat, "Silent aim")
	toggle(pgCombat, "silent", "Silent aim")
	cycle(pgCombat, "silentPart", "Hit", { "Head", "Torso", "Closest" })
	slider(pgCombat, "silentFov", "FOV", 20, 600, 10, "px")
	slider(pgCombat, "silentChance", "Hit chance", 1, 100, 5, "%")
	toggle(pgCombat, "silentReach", "Reach past gun range")
	toggle(pgCombat, "silentSync", "Tell server I'm aiming")
	toggle(pgCombat, "silentFace", "Turn body to target")
	toggle(pgCombat, "silentWall", "Visible targets only")
	toggle(pgCombat, "nospread", "No spread")

	section(pgCombat, "Targets")
	cycle(pgCombat, "targetMode", "Mode", { "Auto", "Everyone" })
	toggle(pgCombat, "targetCiv", "Include civilians")
	toggle(pgCombat, "skipFriends", "Skip friends")
	gui.silentInfo = info(pgCombat, "silent: off")

	section(pgMove, "Speed")
	toggle(pgMove, "speed", "Speed", function(v)
		setSpeed(v)
	end)
	slider(pgMove, "speedExtra", "Extra speed", 2, 120, 2, " u/s")
	cycle(pgMove, "speedMode", "Mode", { "Glide", "WalkSpeed" }, function()
		local hum = myRig()
		if hum and not cfg.speed then
			hum.WalkSpeed = baseWalk
		end
	end)
	toggle(pgMove, "speedStop", "Stop on AC trip")
	gui.acInfo = info(pgMove, "AC: ok")

	button(pgMove, "Unload script", function()
		gui.unload()
	end)

	-- drag
	local dragging = false
	local dragStart, startPos
	local function beginDrag()
		dragging = true
		dragStart = UserInputService:GetMouseLocation()
		startPos = panel.Position
	end
	header.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			beginDrag()
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local delta = UserInputService:GetMouseLocation() - dragStart
			panel.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end)
end

buildGui()

gui.unload = function()
	if state.unloaded then return end
	state.unloaded = true
	uninstallShotHook()
	local hum = myRig()
	if hum then
		hum.WalkSpeed = baseWalk
	end
	for _, conn in ipairs(conns) do
		pcall(function() conn:Disconnect() end)
	end
	table.clear(conns)
	for _, kind in pairs(Pool.free) do
		for _, o in ipairs(kind) do
			pcall(function() o:Remove() end)
		end
	end
	for _, kind in pairs(Pool.taken) do
		for _, o in ipairs(kind) do
			pcall(function() o:Remove() end)
		end
	end
	for model, e in pairs(fbPlayers) do
		pcall(function() e.hl:Destroy() end)
		pcall(function() e.bb:Destroy() end)
		fbPlayers[model] = nil
	end
	for inst, e in pairs(fbLoot) do
		pcall(function() e.hl:Destroy() end)
		fbLoot[inst] = nil
	end
	pcall(function() gui.sg:Destroy() end)
end

local wm = new("Frame", {
	Size = UDim2.fromOffset(220, 44),
	Position = UDim2.fromOffset(12, 14),
	BackgroundColor3 = theme.panel,
	BackgroundTransparency = 0.12,
	BorderSizePixel = 0,
}, gui.sg)
roundify(wm, 10)
outline(wm, theme.stroke, 1, 0.25)

new("TextLabel", {
	Size = UDim2.fromOffset(200, 18),
	Position = UDim2.fromOffset(10, 4),
	BackgroundTransparency = 1,
	Font = FNB,
	TextSize = 14,
	TextColor3 = theme.accent,
	TextXAlignment = Enum.TextXAlignment.Left,
	Text = "relog",
}, wm)

local wmLine = new("TextLabel", {
	Size = UDim2.fromOffset(200, 16),
	Position = UDim2.fromOffset(10, 22),
	BackgroundTransparency = 1,
	Font = FNC,
	TextSize = 11,
	TextColor3 = theme.sub,
	TextXAlignment = Enum.TextXAlignment.Left,
	Text = "0 fps · 0ms · AC ok",
}, wm)

local fpsCount = 0
track(RunService.RenderStepped:Connect(function()
	fpsCount = fpsCount + 1
end))
task.spawn(function()
	while not state.unloaded do
		task.wait(0.5)
		local fps = math.floor(fpsCount / 0.5 + 0.5)
		fpsCount = 0
		local locked = now() < state.acUntil
		wmLine.Text = ("%d fps · %dms · %s"):format(fps, math.floor(pingMs() + 0.5), locked and ("AC " .. math.ceil(state.acUntil - now()) .. "s") or "AC ok")
		wmLine.TextColor3 = locked and theme.bad or theme.sub
	end
end)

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
		Size = UDim2.fromOffset(320, 34),
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -18),
		BackgroundColor3 = theme.panel,
		BackgroundTransparency = 0.06,
		BorderSizePixel = 0,
	}, gui.sg)
	roundify(t, 10)
	outline(t, col, 1, 0.15)
	local label = new("TextLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Font = FN,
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
				t:Destroy()
			end)
		end
	end)
end

local floating = new("TextButton", {
	Size = UDim2.fromOffset(34, 34),
	Position = UDim2.fromOffset(12, 66),
	BackgroundColor3 = theme.panel,
	BackgroundTransparency = 0.1,
	BorderSizePixel = 0,
	AutoButtonColor = false,
	Font = FNB,
	TextSize = 16,
	TextColor3 = theme.accent,
	Text = "r",
	Visible = false,
}, gui.sg)
roundify(floating, 10)
outline(floating, theme.stroke, 1, 0.2)
gui.floating = floating
floating.MouseButton1Click:Connect(function()
	gui.panel.Visible = true
	floating.Visible = false
end)

track(UserInputService.InputBegan:Connect(function(input, gp)
	if gp then return end
	if input.KeyCode == Enum.KeyCode.RightShift then
		gui.panel.Visible = not gui.panel.Visible
		if gui.panel.Visible then
			floating.Visible = false
		end
	end
end))

task.spawn(function()
	while not state.unloaded do
		task.wait(0.3)
		if gui.acInfo then
			if now() < state.acUntil then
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
				stateTxt = tgt and ("lock " .. tgt.plr.Name) or "no target"
			end
			gui.silentInfo.Text = ("  silent: %s · hook %d · redirect %d\n  server: %d shots · %d hits"):format(
				stateTxt, copies(), redirected, srvStats.shots, srvStats.hits)
			gui.silentInfo.TextColor3 = theme.sub
		end
	end
end)

print("[relog] loaded · role " .. myRole())
toast("relog loaded · RShift menu", "ok")
