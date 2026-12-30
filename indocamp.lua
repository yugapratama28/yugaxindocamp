-- yugaxindocamp | Indo Camp Auto Fish + Skip Minigame + Pre-Cast + Direct Sell
if _G.__IndoCampFishCleanup then
	pcall(_G.__IndoCampFishCleanup)
	_G.__IndoCampFishCleanup = nil
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VirtualUser = game:GetService("VirtualUser")
local CollectionService = game:GetService("CollectionService")
local ProximityPromptService = game:GetService("ProximityPromptService")
local Workspace = game:GetService("Workspace")
local CoreGui = game:GetService("CoreGui")

local LP = Players.LocalPlayer
local PlayerGui = LP:WaitForChild("PlayerGui")

-- Locate service RemoteEvents (freyzs7_net)
local function findServiceRemote(serviceName)
	local pkg = ReplicatedStorage:WaitForChild("Packages", 10)
	local idx = pkg and pkg:FindFirstChild("_Index")
	if idx then
		for _, child in ipairs(idx:GetChildren()) do
			if child.Name:find("freyzs7_net") then
				local net = child:FindFirstChild("net")
				local rem = net and net:FindFirstChild("_remotes")
				local srv = rem and rem:FindFirstChild(serviceName)
				local ev = srv and srv:FindFirstChild("RemoteEvent")
				if ev and ev:IsA("RemoteEvent") then
					return ev
				end
			end
		end
	end
	return nil
end

local FishRemote = findServiceRemote("FishingService")
assert(FishRemote, "[yugaxindocamp] FishingService RemoteEvent tidak ditemukan!")
local DivingRemote = findServiceRemote("DivingService")

-- Pure stateless modules (safe even if executor isolates require cache)
local SharedModules = ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Modules")
local FightPlay = require(SharedModules:WaitForChild("FightPlay"))
local FightRules = require(SharedModules:WaitForChild("FightRules"))
local FightLog = require(SharedModules:WaitForChild("FightLog"))
local FishCodec = require(SharedModules:WaitForChild("FishCodec"))
local FishRules = require(SharedModules:WaitForChild("FishRules"))
local HotbarRules = require(SharedModules:WaitForChild("HotbarRules"))
local CastRules = require(SharedModules:WaitForChild("CastRules"))
local Playable = require(SharedModules:WaitForChild("Playable"))
local RodMoves = require(SharedModules:WaitForChild("RodMoves"))

-- Optional visual / UI modules
local FightDriver, LineFx = nil, nil
pcall(function()
	FightDriver = require(ReplicatedStorage.Game.Features.Services.Fishing.FightDriver)
end)
pcall(function()
	LineFx = require(ReplicatedStorage.Game.Features.Services.Fishing.LineFx)
end)

if FightDriver and not _G.__IndoCampOrigFightStart then
	_G.__IndoCampOrigFightStart = FightDriver.start
end
if FightDriver and not _G.__IndoCampOrigFightStop then
	_G.__IndoCampOrigFightStop = FightDriver.stop
end
local origFightStart = _G.__IndoCampOrigFightStart
local origFightStop = _G.__IndoCampOrigFightStop

local CFG = {
	AutoFish = false,
	SkipMinigame = true,
	PreCast = false,
	SkipCutscene = true,
	Humanize = true,
	InstantPrompt = true,
	DivingHold = 0.68,    -- server PICK_HOLD(1.0) - slack(0.5) = 0.50 + ping buffer
	AntiAFK = true,
	AutoSellFull = true,
	BlinkSell = false,
	SkipPreset = "Turbo", -- "Turbo", "Fast", "Safe"
	BypassScale = 0.862,  -- server FightRules.SLACK = 0.85
	CastPower = 0.98,     -- >= 0.90 = Perfect zone
	Password = "yugaganteng",
	LogoAsset = "",       -- optional rbxassetid://... if uploaded to Roblox
}

local PRESET_SCALES = {
	Turbo = 0.862,
	Fast = 0.885,
	Safe = 0.915,
}

local STATE = {
	Alive = true,
	Stage = "idle", -- "idle", "casting", "waiting", "fighting"
	StageAt = os.clock(),
	CycleStartAt = 0,
	CastSentAt = 0,
	BiteAt = 0,
	LastBiteDur = 0,
	LastSkipDur = 0,
	LastTotalDur = 0,
	CastId = nil,
	BobberPos = nil,
	Caught = 0,
	Lost = 0,
	SoldCount = 0,
	SellingLock = false,
	LastSoldResult = nil,
	LastCastRejectAt = 0,
	BypassCastIds = {},
	HandledBites = {},
	PendingToken = 0,
	CastingLock = false,
	AnchorDir = nil,
	AnchorPos = nil,
	LastInfo = "Siap digunakan!",
	Connections = {},
}

local function setStage(s)
	STATE.Stage = s
	STATE.StageAt = os.clock()
end

local function addConn(c)
	table.insert(STATE.Connections, c)
	return c
end

local function isToolRod(tool)
	if not tool or not tool:IsA("Tool") then return false end
	local okAttr, key = pcall(function() return tool:GetAttribute(HotbarRules.KEY_ATTRIBUTE) end)
	if okAttr and key then
		local okRod, res = pcall(FishRules.isRod, key)
		if okRod and res then return true end
	end
	return tool.Name:lower():find("rod") ~= nil
end

local function ensureRodEquipped()
	local char = LP.Character
	if not char then return false end
	local held = char:FindFirstChildOfClass("Tool")
	if isToolRod(held) then
		return true
	end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local bp = LP:FindFirstChild("Backpack")
	if hum and bp then
		for _, item in ipairs(bp:GetChildren()) do
			if isToolRod(item) then
				pcall(function() hum:EquipTool(item) end)
				task.wait(0.15)
				local nowHeld = char:FindFirstChildOfClass("Tool")
				if isToolRod(nowHeld) then
					return true
				end
			end
		end
	end
	return false
end

local function getCastDirection(applyJitter)
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local base = Vector3.new(0, 0, -1)
	if hrp and hrp:IsA("BasePart") then
		if STATE.AnchorDir and STATE.AnchorPos and (hrp.Position - STATE.AnchorPos).Magnitude <= 1.5 then
			base = STATE.AnchorDir
		else
			local lv = hrp.CFrame.LookVector
			local flat = Vector3.new(lv.X, 0, lv.Z)
			base = if flat.Magnitude > 0.001 then flat.Unit else lv
			STATE.AnchorDir = base
			STATE.AnchorPos = hrp.Position
		end
	end
	if applyJitter and CFG.Humanize then
		local deg = math.random(-55, 55) / 10
		local okTurn, turned = pcall(CastRules.turned, base, deg)
		if okTurn and typeof(turned) == "Vector3" and turned.Magnitude > 0.001 then
			return turned.Unit
		end
	end
	return base
end

-- Native Rod + Player Animation Controller (replicates to other players via Humanoid.Animator)
local AnimCtrl = {
	tool = nil,
	tracks = {},
	current = nil,
	pullTrack = nil,
	step = nil,
	seq = 0,
	pullSeq = 0,
}

function AnimCtrl.clearTracks()
	AnimCtrl.seq = AnimCtrl.seq + 1
	AnimCtrl.pullSeq = AnimCtrl.pullSeq + 1
	AnimCtrl.current = nil
	AnimCtrl.pullTrack = nil
	AnimCtrl.step = nil
	for _, pair in pairs(AnimCtrl.tracks) do
		if pair.player then
			pcall(function() pair.player:Stop(0); pair.player:Destroy() end)
		end
		if pair.rod then
			pcall(function() pair.rod:Stop(0); pair.rod:Destroy() end)
		end
	end
	table.clear(AnimCtrl.tracks)
end

local function loadAnimTrack(animator, folder, moveName)
	if not animator or not folder then return nil end
	local anim = folder:FindFirstChild(moveName)
	if not (anim and anim:IsA("Animation")) then return nil end
	local okPlay, playable = pcall(Playable.of, anim)
	local target = if okPlay and playable then playable else anim
	local okLoad, track = pcall(animator.LoadAnimation, animator, target)
	if okLoad and track then
		return track
	end
	return nil
end

function AnimCtrl.getTool()
	local char = LP.Character
	local tool = char and char:FindFirstChildOfClass("Tool")
	if not isToolRod(tool) then tool = nil end
	if tool ~= AnimCtrl.tool then
		AnimCtrl.clearTracks()
		AnimCtrl.tool = tool
	end
	return tool
end

function AnimCtrl.hasMove(moveName)
	local tool = AnimCtrl.tool
	if not tool then return false end
	local anims = tool:FindFirstChild("Animations")
	if anims and anims:FindFirstChild(moveName) then return true end
	local rig = tool:FindFirstChild("Rig")
	local rigAnims = rig and rig:FindFirstChild("Animations")
	return rigAnims ~= nil and rigAnims:FindFirstChild(moveName) ~= nil
end

function AnimCtrl.pairOf(moveName)
	local cached = AnimCtrl.tracks[moveName]
	if cached then return cached end
	local tool = AnimCtrl.tool
	if not tool then return nil end

	local char = LP.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local pAnim = hum and (hum:FindFirstChildOfClass("Animator") or Instance.new("Animator", hum))

	local rig = tool:FindFirstChild("Rig")
	local ac = rig and rig:FindFirstChildOfClass("AnimationController")
	local rAnim = ac and ac:FindFirstChildOfClass("Animator")

	local pair = {
		player = loadAnimTrack(pAnim, tool:FindFirstChild("Animations"), moveName),
		rod = loadAnimTrack(rAnim, rig and rig:FindFirstChild("Animations"), moveName),
	}
	if pair.player or pair.rod then
		AnimCtrl.tracks[moveName] = pair
		return pair
	end
	return nil
end

function AnimCtrl.set(stepName)
	local tool = AnimCtrl.getTool()
	if not tool then return end
	local stepDef = RodMoves.STEPS[stepName]
	if not stepDef then return end
	local moveName = RodMoves.pick(stepName, AnimCtrl.hasMove)
	local pair = if moveName then AnimCtrl.pairOf(moveName) else nil
	local lead = if pair then (pair.player or pair.rod) else nil

	if AnimCtrl.step == stepName and AnimCtrl.current == pair and lead and lead.IsPlaying and stepDef.looped then
		return
	end

	AnimCtrl.seq = AnimCtrl.seq + 1
	local mySeq = AnimCtrl.seq
	AnimCtrl.step = stepName
	AnimCtrl.pullSeq = AnimCtrl.pullSeq + 1

	if AnimCtrl.pullTrack then
		local pt = AnimCtrl.pullTrack
		AnimCtrl.pullTrack = nil
		if pt.player then pcall(function() pt.player:Stop(0.15) end) end
		if pt.rod then pcall(function() pt.rod:Stop(0.15) end) end
	end

	if AnimCtrl.current and AnimCtrl.current ~= pair then
		local old = AnimCtrl.current
		if old.player then pcall(function() old.player:Stop(0.15) end) end
		if old.rod then pcall(function() old.rod:Stop(0.15) end) end
	end

	if not pair or not lead then
		AnimCtrl.current = nil
		if stepDef.after then
			AnimCtrl.set(stepDef.after)
		end
		return
	end

	AnimCtrl.current = pair
	local prio = Enum.AnimationPriority[stepDef.priority]
	if pair.player then
		pcall(function()
			pair.player.Looped = stepDef.looped
			pair.player.Priority = prio
			pair.player:Play(0.15)
		end)
	end
	if pair.rod then
		pcall(function()
			pair.rod.Looped = stepDef.looped
			pair.rod.Priority = prio
			pair.rod:Play(0.15)
		end)
	end

	if stepDef.after then
		local function onward()
			if STATE.Alive and AnimCtrl.seq == mySeq then
				AnimCtrl.set(stepDef.after)
			end
		end
		lead.Stopped:Once(onward)
		if lead.Length > 0.3 then
			task.delay(lead.Length - 0.15, onward)
		end
	end
end

function AnimCtrl.pull(dir)
	local tool = AnimCtrl.getTool()
	if not tool or AnimCtrl.step ~= "reel" or not AnimCtrl.current then return end
	local moveName = RodMoves.PULLS[dir]
	if not moveName or not AnimCtrl.hasMove(moveName) then return end
	local pair = AnimCtrl.pairOf(moveName)
	if not pair then return end

	local pullCfg = RodMoves.PULL
	if AnimCtrl.pullTrack and AnimCtrl.pullTrack ~= pair then
		local old = AnimCtrl.pullTrack
		local fade = (pullCfg.fadeIn + pullCfg.fadeOut) * 0.5
		if old.player then pcall(function() old.player:Stop(fade) end) end
		if old.rod then pcall(function() old.rod:Stop(fade) end) end
	end

	local prio = Enum.AnimationPriority[pullCfg.priority]
	local function startPull(tr, baseTr)
		if not tr then return end
		if AnimCtrl.pullTrack == pair and tr.IsPlaying then return end
		pcall(function()
			tr.Looped = true
			tr.Priority = prio
			tr:Play(pullCfg.fadeIn)
			if baseTr and baseTr.IsPlaying and tr.Length > 0 then
				tr.TimePosition = baseTr.TimePosition % tr.Length
			end
		end)
	end
	startPull(pair.player, AnimCtrl.current.player)
	startPull(pair.rod, AnimCtrl.current.rod)

	AnimCtrl.pullTrack = pair
	AnimCtrl.pullSeq = AnimCtrl.pullSeq + 1
	local pSeq = AnimCtrl.pullSeq
	task.delay(pullCfg.fadeIn + pullCfg.hold, function()
		if AnimCtrl.pullSeq == pSeq and AnimCtrl.pullTrack then
			local pt = AnimCtrl.pullTrack
			AnimCtrl.pullTrack = nil
			if pt.player then pcall(function() pt.player:Stop(pullCfg.fadeOut) end) end
			if pt.rod then pcall(function() pt.rod:Stop(pullCfg.fadeOut) end) end
		end
	end)
end

local function safeLineCast(pos)
	if LineFx and typeof(pos) == "Vector3" then
		pcall(LineFx.cast, LP, pos)
	end
end

local function safeLinePlace(pos)
	if LineFx and typeof(pos) == "Vector3" then
		pcall(LineFx.place, LP, pos)
	end
end

local function safeLineClear()
	if LineFx then
		pcall(LineFx.clear, LP)
	end
end

-- Fast / Instant ProximityPrompt (Diving safe bypass > 0.50s + auto-adapt, others 0s)
local PromptCtrl = {
	orig = setmetatable({}, { __mode = "k" }),
}

function PromptCtrl.isDivingPrompt(p)
	local spots = Workspace:FindFirstChild("DivingSpots")
	if spots and p:IsDescendantOf(spots) then
		return true
	end
	local cur = p
	for _ = 1, 3 do
		if not cur then break end
		if CollectionService:HasTag(cur, "DivingSpot") then
			return true
		end
		cur = cur.Parent
	end
	local act = string.upper(tostring(p.ActionText or ""))
	return act == "PICK UP"
end

function PromptCtrl.applyPrompt(p)
	if not CFG.InstantPrompt then return end
	if typeof(p) == "Instance" and p:IsA("ProximityPrompt") then
		if PromptCtrl.orig[p] == nil then
			PromptCtrl.orig[p] = p.HoldDuration
		end
		local origDur = PromptCtrl.orig[p]
		local target = 0
		if PromptCtrl.isDivingPrompt(p) and origDur > 0 then
			if origDur >= 2.2 then
				target = math.max(origDur - 0.35, CFG.DivingHold)
			else
				target = math.min(origDur, CFG.DivingHold)
			end
		end
		if math.abs(p.HoldDuration - target) > 0.001 then
			p.HoldDuration = target
		end
	end
end

function PromptCtrl.applyAll()
	if not CFG.InstantPrompt then return end
	for _, d in ipairs(Workspace:GetDescendants()) do
		if d:IsA("ProximityPrompt") then
			PromptCtrl.applyPrompt(d)
		end
	end
end

function PromptCtrl.restoreAll()
	for p, origDur in pairs(PromptCtrl.orig) do
		if p and p.Parent and typeof(origDur) == "number" then
			pcall(function() p.HoldDuration = origDur end)
		end
	end
end

addConn(Workspace.DescendantAdded:Connect(function(d)
	if STATE.Alive and CFG.InstantPrompt and d:IsA("ProximityPrompt") then
		task.defer(PromptCtrl.applyPrompt, d)
	end
end))

addConn(ProximityPromptService.PromptShown:Connect(function(p)
	if STATE.Alive and CFG.InstantPrompt then
		PromptCtrl.applyPrompt(p)
	end
end))

if DivingRemote then
	addConn(DivingRemote.OnClientEvent:Connect(function(ev)
		if not STATE.Alive or not CFG.InstantPrompt then return end
		if ev == "slipped" then
			CFG.DivingHold = math.min(CFG.DivingHold + 0.06, 0.96)
			PromptCtrl.applyAll()
			STATE.LastInfo = string.format("Diving slipped -> Auto naik %.2fs", CFG.DivingHold)
		end
	end))
end

if CFG.InstantPrompt then
	task.defer(PromptCtrl.applyAll)
end

-- Simulate a 100% valid winning FightPlay run + FightLog buffer
local function simulateWinningFight(fightCfg)
	local startedAt = os.clock()
	local state = FightPlay.new(fightCfg, startedAt)
	local zones = FightRules.zones(fightCfg.strike)
	local strikeOffset = zones[#zones - 1].to * FightRules.STRIKE_SWEEP + 0.001
	local curT = startedAt + strikeOffset
	FightPlay.strike(state, curT)

	for _ = 1, 100000 do
		if state.phase == "won" or state.phase == "lost" then
			break
		end
		local arrow = state.arrow
		if state.phase == "arrows" and arrow and not arrow.answered then
			curT = math.max(curT, arrow.at + 0.002)
			FightPlay.steer(state, arrow.dir, curT)
		else
			local nextEvT = FightPlay.nextAt(state)
			local nextTapT = if state.phase == "tarik"
				then math.max(curT, state.lastTap + (1 / FightRules.TAP_MAX) + 0.0012)
				else 1e999
			if nextTapT < nextEvT then
				curT = nextTapT
				FightPlay.tap(state, curT)
			else
				curT = nextEvT
				FightPlay.step(state, curT)
			end
		end
	end

	return state
end

-- Hook FightDriver.start so manual mode also suppresses local fight minigame UI if shared
if FightDriver and origFightStart then
	FightDriver.start = function(fightCfg, callbacks)
		if STATE.Alive and CFG.SkipMinigame then
			return function() end
		end
		return origFightStart(fightCfg, callbacks)
	end
end

local CAST_FAIL_MSG = {
	fly = "Tidak bisa mancing sambil terbang",
	swim = "Tidak bisa mancing sambil berenang",
	anchor = "Turunkan jangkar (G) dulu!",
	land = "Hadapkan karakter ke arah air!",
	full = "Tas ikan penuh! Jual ikan dulu",
	busy = "Masih ada kail aktif di air",
	state = "Tidak bisa mancing sekarang",
}

local tryCast -- forward declaration

local function getSellerCFrame()
	local tagged = CollectionService:GetTagged("FishSeller")
	for _, inst in ipairs(tagged) do
		if inst:IsA("BasePart") then
			return inst.CFrame
		elseif inst:IsA("Model") then
			return inst:GetPivot()
		else
			local mdl = inst:FindFirstAncestorWhichIsA("Model")
			if mdl then return mdl:GetPivot() end
			local part = inst:FindFirstAncestorWhichIsA("BasePart")
			if part then return part.CFrame end
		end
	end
	return nil
end

local function sellAllFish(allowBlink)
	if STATE.SellingLock or not STATE.Alive then return end
	STATE.SellingLock = true
	task.spawn(function()
		STATE.LastSoldResult = nil
		STATE.LastInfo = "Menjual semua ikan..."
		FishRemote:FireServer("sell", { "all" })

		local t0 = os.clock()
		while STATE.Alive and STATE.LastSoldResult == nil and os.clock() - t0 < 1.5 do
			task.wait(0.05)
		end

		local res = STATE.LastSoldResult
		if res and not res.ok and res.why == "far" and allowBlink then
			local char = LP.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local sellerCF = getSellerCFrame()
			if hrp and hrp:IsA("BasePart") and sellerCF and not (hum and hum.SeatPart) then
				local savedCF = hrp.CFrame
				hrp.CFrame = sellerCF * CFrame.new(0, 2, 4)
				task.wait(0.2)
				STATE.LastSoldResult = nil
				FishRemote:FireServer("sell", { "all" })
				local t1 = os.clock()
				while STATE.Alive and STATE.LastSoldResult == nil and os.clock() - t1 < 1.5 do
					task.wait(0.05)
				end
				task.wait(0.08)
				if hrp.Parent then
					hrp.CFrame = savedCF
				end
			elseif hum and hum.SeatPart then
				STATE.LastInfo = "Turun perahu dulu untuk blink sell!"
			end
		end
		STATE.SellingLock = false
	end)
end

local function handleBite(castId, fightCfg)
	if not STATE.Alive or not CFG.SkipMinigame then return end
	if type(castId) ~= "number" or type(fightCfg) ~= "table" then return end
	if STATE.HandledBites[castId] then return end
	STATE.HandledBites[castId] = true

	STATE.BiteAt = os.clock()
	if STATE.CastSentAt > 0 then
		STATE.LastBiteDur = STATE.BiteAt - STATE.CastSentAt
	end

	local okSim, wonState = pcall(simulateWinningFight, fightCfg)
	if not okSim or type(wonState) ~= "table" or wonState.phase ~= "won" then
		STATE.LastInfo = "Simulasi fight gagal!"
		return
	end

	local okEnc, logBuf = pcall(FightLog.encode, wonState)
	if not okEnc or typeof(logBuf) ~= "buffer" then
		STATE.LastInfo = "Encode FightLog gagal!"
		return
	end

	setStage("fighting")
	STATE.PendingToken = STATE.PendingToken + 1
	local token = STATE.PendingToken

	local simDur = math.max((wonState.endedAt or wonState.startedAt) - wonState.startedAt, 0.1)
	local okFast, srvFastest = pcall(FightPlay.fastest, fightCfg)
	local fastestDur = if okFast and type(srvFastest) == "number" and srvFastest < 1e9 then math.max(srvFastest, simDur) else simDur

	local waitDur = math.max(fastestDur * CFG.BypassScale, 0.2)
	STATE.BypassCastIds[castId] = true
	STATE.LastSkipDur = waitDur
	STATE.LastInfo = string.format("Skip (%s %.2fs)", CFG.SkipPreset, waitDur)

	AnimCtrl.set("bite")

	-- Animate line & natural left/right pulls during skip fight window
	task.spawn(function()
		local basePos = STATE.BobberPos or Vector3.new(0, 0, 0)
		local dir = getCastDirection(false)
		local rightVec = Vector3.new(-dir.Z, 0, dir.X)
		local lastPull = 0
		local pullFlip = true
		local tFight = os.clock()
		while STATE.Alive and STATE.PendingToken == token and STATE.Stage == "fighting" do
			local el = os.clock() - tFight
			local sway = math.sin(el * 5.2) * 3.2
			local tug = math.abs(math.sin(el * 2.8)) * 1.4
			safeLinePlace(basePos + rightVec * sway - dir * tug)
			if CFG.Humanize and el > 0.25 and el - lastPull > 0.48 then
				lastPull = el
				pullFlip = not pullFlip
				AnimCtrl.pull(if pullFlip then "L" else "R")
			end
			task.wait(0.06)
		end
	end)

	task.delay(waitDur, function()
		if not STATE.Alive or STATE.PendingToken ~= token then
			return
		end
		if FightDriver and origFightStop then
			pcall(origFightStop)
		end
		local fishPos = STATE.BobberPos or Vector3.new(0, 0, 0)
		FishRemote:FireServer("finish", castId, true, fishPos, logBuf)

		if CFG.PreCast and CFG.AutoFish and not STATE.SellingLock and tryCast then
			STATE.CastId = nil
			safeLineClear()
			setStage("idle")
			task.delay(0.02, tryCast)
		end
	end)
end

-- Listen directly to server FishingService RemoteEvent
addConn(FishRemote.OnClientEvent:Connect(function(ev, a, b, c)
	if not STATE.Alive then return end

	if ev == "castResult" then
		local ok = a
		if ok == true and typeof(b) == "Vector3" and type(c) == "number" then
			STATE.CastId = c
			STATE.BobberPos = b
			setStage("waiting")
			AnimCtrl.set("cast")
			safeLineCast(b)
			STATE.LastInfo = "Menunggu ikan makan..."
		else
			STATE.CastId = nil
			STATE.BobberPos = nil
			STATE.LastCastRejectAt = os.clock()
			setStage("idle")
			AnimCtrl.set("hold")
			safeLineClear()
			local why = tostring(b or "state")
			STATE.LastInfo = CAST_FAIL_MSG[why] or ("Cast ditolak: " .. why)
			if why == "full" and CFG.AutoSellFull then
				sellAllFish(CFG.BlinkSell)
			end
		end
	elseif ev == "bite" then
		local castId, fightCfg = a, b
		if type(b) == "table" and typeof(STATE.BobberPos) ~= "Vector3" then
			local char = LP.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			if hrp then STATE.BobberPos = hrp.Position + getCastDirection(false) * 15 end
		end
		handleBite(castId, fightCfg)
	elseif ev == "caught" then
		local castId, packedFish, meta = a, b, c
		STATE.Caught = STATE.Caught + 1
		STATE.BypassCastIds[castId] = nil
		if STATE.CycleStartAt > 0 then
			STATE.LastTotalDur = os.clock() - STATE.CycleStartAt
		end

		safeLineClear()
		AnimCtrl.set("caught")

		local fishText = "Ikan"
		local unpacked = FishCodec.unpack(packedFish)
		if unpacked then
			local mut = (unpacked.mutation and unpacked.mutation ~= "" and unpacked.mutation ~= "None")
				and ("[" .. unpacked.mutation .. "] ") or ""
			fishText = string.format("%s%s (%.2fkg)", mut, unpacked.species, unpacked.weight)
		end
		STATE.LastInfo = "Dapat: " .. fishText

		if CFG.SkipCutscene and type(meta) == "table" and meta.cutscene == true then
			pcall(function()
				FishRemote:FireServer("revealed", castId, false)
			end)
			task.spawn(function()
				for _ = 1, 15 do
					local cs = PlayerGui:FindFirstChild("FishCutscene")
					if cs then cs:Destroy() break end
					task.wait(0.03)
				end
			end)
		end

		if STATE.CastId == castId or STATE.Stage == "fighting" then
			STATE.CastId = nil
			setStage("idle")
			if CFG.AutoFish and tryCast then
				local postWait = if CFG.Humanize then math.random(22, 42) / 100 else 0
				if postWait > 0 then
					task.delay(postWait, tryCast)
				else
					task.defer(tryCast)
				end
			end
		end
	elseif ev == "sold" then
		local ok, count, totalOrWhy = a, b, c
		if ok == true then
			local cnt = tonumber(count) or 0
			local amt = tonumber(totalOrWhy) or 0
			STATE.SoldCount = STATE.SoldCount + cnt
			STATE.LastSoldResult = { ok = true, count = cnt, total = amt }
			STATE.LastInfo = string.format("Terjual %d ikan (+%d)", cnt, amt)
		else
			local why = tostring(totalOrWhy or "none")
			STATE.LastSoldResult = { ok = false, why = why }
			if why == "far" then
				STATE.LastInfo = "Jauh dari Mang Lupi!"
			elseif why == "none" then
				STATE.LastInfo = "Tidak ada ikan utk dijual"
			else
				STATE.LastInfo = "Sell gagal: " .. why
			end
		end
	elseif ev == "lost" then
		local castId = a
		STATE.Lost = STATE.Lost + 1
		safeLineClear()
		AnimCtrl.set("hold")
		if STATE.BypassCastIds[castId] then
			CFG.BypassScale = math.min(CFG.BypassScale + 0.015, 0.94)
			STATE.LastInfo = "Terlalu cepat -> Auto naik " .. string.format("%.3fx", CFG.BypassScale)
		else
			STATE.LastInfo = "Ikan lepas!"
		end
		STATE.BypassCastIds[castId] = nil
		if STATE.CastId == castId or STATE.Stage == "fighting" or STATE.Stage == "waiting" then
			STATE.CastId = nil
			setStage("idle")
			if CFG.AutoFish and tryCast then
				task.defer(tryCast)
			end
		end
	end
end))

-- Anti-AFK
addConn(LP.Idled:Connect(function()
	if not STATE.Alive or not CFG.AntiAFK then return end
	pcall(function()
		VirtualUser:CaptureController()
		VirtualUser:ClickButton2(Vector2.new())
	end)
end))

tryCast = function()
	if not STATE.Alive or not CFG.AutoFish or STATE.CastingLock or STATE.SellingLock or STATE.Stage ~= "idle" then
		return
	end
	if os.clock() - STATE.LastCastRejectAt < 0.25 then
		return
	end
	STATE.CastingLock = true
	if not ensureRodEquipped() then
		STATE.LastInfo = "Pegang / miliki Rod dulu!"
		STATE.CastingLock = false
		return
	end

	setStage("casting")
	local char = LP.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local isSeated = hum ~= nil and hum.SeatPart ~= nil

	local dir = getCastDirection(true)

	-- Natural windup & subtle body shift so character looks alive to observers
	if CFG.Humanize then
		STATE.LastInfo = "Mengayun joran..."
		if hrp and hrp:IsA("BasePart") and not isSeated and dir.Magnitude > 0.001 then
			pcall(function()
				hrp.CFrame = hrp.CFrame:Lerp(CFrame.lookAt(hrp.Position, hrp.Position + dir), 0.35)
			end)
		end
		AnimCtrl.set("precast")
		local windup = math.random(24, 42) / 100
		task.wait(windup)
		if not STATE.Alive or not CFG.AutoFish or STATE.Stage ~= "casting" then
			AnimCtrl.set("hold")
			STATE.CastingLock = false
			return
		end
	end

	local power = if CFG.Humanize then (0.915 + math.random() * 0.075) else CFG.CastPower
	STATE.CycleStartAt = os.clock()
	STATE.CastSentAt = STATE.CycleStartAt
	STATE.LastInfo = "Melempar pancingan..."
	FishRemote:FireServer("cast", power, dir, false)
	STATE.CastingLock = false
end

-- Auto Fish watchdog loop
task.spawn(function()
	while STATE.Alive do
		if CFG.AutoFish then
			local now = os.clock()
			if STATE.Stage == "idle" then
				tryCast()
				task.wait(0.28)
			elseif STATE.Stage == "casting" and now - STATE.StageAt > 2.5 then
				setStage("idle")
				STATE.LastInfo = "Timeout castResult, ulang..."
				task.wait(0.2)
			elseif STATE.Stage == "waiting" and now - STATE.StageAt > 45 then
				if STATE.CastId then
					pcall(function() FishRemote:FireServer("reel", STATE.CastId) end)
				end
				STATE.CastId = nil
				setStage("idle")
			elseif STATE.Stage == "fighting" and now - STATE.StageAt > 60 then
				STATE.CastId = nil
				setStage("idle")
			else
				task.wait(0.15)
			end
		else
			task.wait(0.15)
		end
	end
end)

-- Inosuke Boar-Mask Theme Palette (from user logo)
local PAL = {
	BgDark = Color3.fromRGB(24, 18, 16),
	BgWarm = Color3.fromRGB(40, 30, 27),
	Header = Color3.fromRGB(46, 35, 31),
	Card = Color3.fromRGB(54, 41, 37),
	CardHover = Color3.fromRGB(66, 51, 46),
	ConsoleBg = Color3.fromRGB(16, 12, 11),
	FurBeige = Color3.fromRGB(196, 163, 149),
	TextMain = Color3.fromRGB(247, 238, 233),
	TextMuted = Color3.fromRGB(189, 162, 150),
	NoseRed = Color3.fromRGB(212, 56, 75),
	NoseDark = Color3.fromRGB(115, 25, 37),
	EyeBlue = Color3.fromRGB(99, 180, 229),
	StickerIce = Color3.fromRGB(186, 224, 245),
	Ivory = Color3.fromRGB(247, 244, 242),
	ToggleOff = Color3.fromRGB(82, 65, 59),
	ToggleOn = Color3.fromRGB(99, 180, 229),
}

local function buildInosukeBadge(parent)
	local badge = Instance.new("Frame", parent)
	badge.Size = UDim2.fromOffset(38, 38)
	badge.Position = UDim2.fromOffset(10, 6)
	badge.BackgroundColor3 = PAL.BgDark
	badge.BorderSizePixel = 0
	Instance.new("UICorner", badge).CornerRadius = UDim.new(0, 10)
	local bStroke = Instance.new("UIStroke", badge)
	bStroke.Color = PAL.StickerIce
	bStroke.Thickness = 1.6

	-- Support custom asset/local file if available
	local customUrl = nil
	if CFG.LogoAsset ~= "" then
		customUrl = CFG.LogoAsset
	elseif type(getcustomasset) == "function" and type(isfile) == "function" then
		for _, fname in ipairs({"yugax_logo.png", "yugax_logo.jpg", "yugaxindocamp.png", "yugaxindocamp.jpg"}) do
			local okEx, exists = pcall(isfile, fname)
			if okEx and exists then
				local okAst, ast = pcall(getcustomasset, fname)
				if okAst and type(ast) == "string" and ast ~= "" then
					customUrl = ast
					break
				end
			end
		end
	end

	if customUrl then
		local img = Instance.new("ImageLabel", badge)
		img.Size = UDim2.new(1, -4, 1, -4)
		img.Position = UDim2.fromOffset(2, 2)
		img.BackgroundTransparency = 1
		img.ScaleType = Enum.ScaleType.Fit
		img.Image = customUrl
		return badge
	end

	-- Crisp procedural Inosuke mask emblem
	local function part(sz, pos, col, r, rot)
		local f = Instance.new("Frame", badge)
		f.Size = sz
		f.Position = pos
		f.AnchorPoint = Vector2.new(0.5, 0.5)
		f.BackgroundColor3 = col
		f.BorderSizePixel = 0
		if rot then f.Rotation = rot end
		if r then Instance.new("UICorner", f).CornerRadius = UDim.new(r, 0) end
		return f
	end

	-- Ears + red inner tips
	part(UDim2.fromScale(0.24, 0.24), UDim2.fromScale(0.23, 0.24), PAL.FurBeige, 0.25, -20)
	part(UDim2.fromScale(0.24, 0.24), UDim2.fromScale(0.77, 0.24), PAL.FurBeige, 0.25, 20)
	part(UDim2.fromScale(0.14, 0.14), UDim2.fromScale(0.22, 0.22), PAL.NoseRed, 0.25, -20)
	part(UDim2.fromScale(0.14, 0.14), UDim2.fromScale(0.78, 0.22), PAL.NoseRed, 0.25, 20)

	-- Mask head
	local head = part(UDim2.fromScale(0.76, 0.68), UDim2.fromScale(0.5, 0.55), PAL.FurBeige, 0.38)
	local hStroke = Instance.new("UIStroke", head)
	hStroke.Color = Color3.fromRGB(32, 22, 18)
	hStroke.Thickness = 1

	-- Eye sockets + Ice Blue eyes + pupils
	part(UDim2.fromScale(0.22, 0.20), UDim2.fromScale(0.32, 0.48), Color3.fromRGB(58, 39, 32), 1)
	part(UDim2.fromScale(0.22, 0.20), UDim2.fromScale(0.68, 0.48), Color3.fromRGB(58, 39, 32), 1)
	part(UDim2.fromScale(0.17, 0.17), UDim2.fromScale(0.32, 0.46), PAL.EyeBlue, 1)
	part(UDim2.fromScale(0.17, 0.17), UDim2.fromScale(0.68, 0.46), PAL.EyeBlue, 1)
	part(UDim2.fromScale(0.06, 0.06), UDim2.fromScale(0.32, 0.46), PAL.ConsoleBg, 1)
	part(UDim2.fromScale(0.06, 0.06), UDim2.fromScale(0.68, 0.46), PAL.ConsoleBg, 1)

	-- Ivory tusks
	part(UDim2.fromScale(0.12, 0.20), UDim2.fromScale(0.29, 0.71), PAL.Ivory, 0.35, -22)
	part(UDim2.fromScale(0.12, 0.20), UDim2.fromScale(0.71, 0.71), PAL.Ivory, 0.35, 22)

	-- Crimson nose + nostrils
	part(UDim2.fromScale(0.28, 0.25), UDim2.fromScale(0.5, 0.69), PAL.NoseRed, 0.38)
	part(UDim2.fromScale(0.07, 0.11), UDim2.fromScale(0.44, 0.70), PAL.NoseDark, 1, -10)
	part(UDim2.fromScale(0.07, 0.11), UDim2.fromScale(0.56, 0.70), PAL.NoseDark, 1, 10)

	return badge
end

-- Build Upgraded UI
local parentGui = nil
pcall(function() if gethui then parentGui = gethui() end end)
if not parentGui then
	pcall(function()
		if CoreGui and CoreGui:FindFirstChild("RobloxGui") then parentGui = CoreGui end
	end)
end
if not parentGui then parentGui = PlayerGui end

local sg = Instance.new("ScreenGui")
sg.Name = "YugaxIndoCampUI"
sg.ResetOnSpawn = false
sg.DisplayOrder = 950
sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
sg.Parent = parentGui

local panel = Instance.new("Frame")
panel.Name = "MainPanel"
panel.Size = UDim2.fromOffset(316, 444)
panel.Position = UDim2.fromOffset(24, 110)
panel.BackgroundColor3 = PAL.BgDark
panel.BorderSizePixel = 0
panel.Active = true
panel.Draggable = true
panel.Visible = false
panel.Parent = sg
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 12)

local grad = Instance.new("UIGradient", panel)
grad.Rotation = 90
grad.Color = ColorSequence.new(PAL.BgWarm, PAL.BgDark)

local stroke = Instance.new("UIStroke", panel)
stroke.Color = PAL.StickerIce
stroke.Thickness = 1.5
stroke.Transparency = 0.25

local header = Instance.new("Frame", panel)
header.Size = UDim2.new(1, 0, 0, 50)
header.BackgroundColor3 = PAL.Header
header.BorderSizePixel = 0
Instance.new("UICorner", header).CornerRadius = UDim.new(0, 12)

local headerAccent = Instance.new("Frame", header)
headerAccent.Size = UDim2.new(1, 0, 0, 2)
headerAccent.Position = UDim2.new(0, 0, 1, -2)
headerAccent.BackgroundColor3 = PAL.NoseRed
headerAccent.BorderSizePixel = 0

buildInosukeBadge(header)

local title = Instance.new("TextLabel", header)
title.Size = UDim2.new(1, -124, 0, 20)
title.Position = UDim2.fromOffset(56, 7)
title.BackgroundTransparency = 1
title.Font = Enum.Font.GothamBlack
title.Text = "yugaxindocamp"
title.TextSize = 15
title.TextColor3 = PAL.TextMain
title.TextXAlignment = Enum.TextXAlignment.Left

local subtitle = Instance.new("TextLabel", header)
subtitle.Size = UDim2.new(1, -124, 0, 14)
subtitle.Position = UDim2.fromOffset(56, 27)
subtitle.BackgroundTransparency = 1
subtitle.Font = Enum.Font.GothamMedium
subtitle.Text = "Indo Camp  •  Direct Auto Fish"
subtitle.TextSize = 11
subtitle.TextColor3 = PAL.TextMuted
subtitle.TextXAlignment = Enum.TextXAlignment.Left

local minBtn = Instance.new("TextButton", header)
minBtn.Size = UDim2.fromOffset(26, 24)
minBtn.Position = UDim2.new(1, -60, 0.5, -12)
minBtn.BackgroundColor3 = PAL.Card
minBtn.Font = Enum.Font.GothamBold
minBtn.Text = "-"
minBtn.TextSize = 15
minBtn.TextColor3 = PAL.TextMain
Instance.new("UICorner", minBtn).CornerRadius = UDim.new(0, 7)

local closeBtn = Instance.new("TextButton", header)
closeBtn.Size = UDim2.fromOffset(26, 24)
closeBtn.Position = UDim2.new(1, -30, 0.5, -12)
closeBtn.BackgroundColor3 = PAL.NoseRed
closeBtn.Font = Enum.Font.GothamBold
closeBtn.Text = "X"
closeBtn.TextSize = 12
closeBtn.TextColor3 = PAL.Ivory
Instance.new("UICorner", closeBtn).CornerRadius = UDim.new(0, 7)

local body = Instance.new("Frame", panel)
body.Size = UDim2.new(1, -16, 1, -58)
body.Position = UDim2.fromOffset(8, 54)
body.BackgroundTransparency = 1

-- Top stats cards (Caught / Lost / Sold)
local function makeStatCard(xScale, wScale, labelText, accentCol)
	local card = Instance.new("Frame", body)
	card.Size = UDim2.new(wScale, 0, 0, 34)
	card.Position = UDim2.fromScale(xScale, 0)
	card.BackgroundColor3 = PAL.ConsoleBg
	card.BorderSizePixel = 0
	Instance.new("UICorner", card).CornerRadius = UDim.new(0, 8)
	local cs = Instance.new("UIStroke", card)
	cs.Color = accentCol
	cs.Thickness = 1
	cs.Transparency = 0.6

	local t = Instance.new("TextLabel", card)
	t.Size = UDim2.new(1, 0, 0, 13)
	t.Position = UDim2.fromOffset(0, 2)
	t.BackgroundTransparency = 1
	t.Font = Enum.Font.GothamBold
	t.Text = labelText
	t.TextSize = 9
	t.TextColor3 = PAL.TextMuted

	local v = Instance.new("TextLabel", card)
	v.Size = UDim2.new(1, 0, 0, 18)
	v.Position = UDim2.fromOffset(0, 14)
	v.BackgroundTransparency = 1
	v.Font = Enum.Font.GothamBlack
	v.Text = "0"
	v.TextSize = 13
	v.TextColor3 = accentCol
	return v
end

local statCaught = makeStatCard(0.00, 0.32, "CAUGHT", PAL.EyeBlue)
local statLost   = makeStatCard(0.34, 0.32, "LOST", PAL.NoseRed)
local statSold   = makeStatCard(0.68, 0.32, "SOLD", PAL.FurBeige)

local function makeCompactToggle(xScale, yPx, wScale, labelText, initial, onChange)
	local row = Instance.new("TextButton", body)
	row.Size = UDim2.new(wScale, 0, 0, 36)
	row.Position = UDim2.new(xScale, 0, 0, yPx)
	row.BackgroundColor3 = PAL.Card
	row.Text = ""
	row.AutoButtonColor = false
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 8)

	local rStroke = Instance.new("UIStroke", row)
	rStroke.Thickness = 1
	rStroke.Transparency = 0.65

	local lbl = Instance.new("TextLabel", row)
	lbl.Size = UDim2.new(1, -50, 1, 0)
	lbl.Position = UDim2.fromOffset(9, 0)
	lbl.BackgroundTransparency = 1
	lbl.Font = Enum.Font.GothamSemibold
	lbl.Text = labelText
	lbl.TextSize = 12
	lbl.TextColor3 = PAL.TextMain
	lbl.TextXAlignment = Enum.TextXAlignment.Left

	local pill = Instance.new("Frame", row)
	pill.Size = UDim2.fromOffset(36, 18)
	pill.Position = UDim2.new(1, -44, 0.5, -9)
	pill.BorderSizePixel = 0
	Instance.new("UICorner", pill).CornerRadius = UDim.new(1, 0)

	local knob = Instance.new("Frame", pill)
	knob.Size = UDim2.fromOffset(14, 14)
	knob.BackgroundColor3 = PAL.Ivory
	knob.BorderSizePixel = 0
	Instance.new("UICorner", knob).CornerRadius = UDim.new(1, 0)

	local val = initial
	local function render()
		pill.BackgroundColor3 = if val then PAL.ToggleOn else PAL.ToggleOff
		knob.Position = if val then UDim2.fromOffset(20, 2) else UDim2.fromOffset(2, 2)
		rStroke.Color = if val then PAL.EyeBlue else PAL.ToggleOff
	end
	render()

	row.MouseButton1Click:Connect(function()
		val = not val
		render()
		onChange(val)
	end)
end

-- 2-column grid of sleek toggles
makeCompactToggle(0.00, 42, 0.49, "Auto Fish", CFG.AutoFish, function(v)
	CFG.AutoFish = v
	if v then
		STATE.AnchorDir = nil
		STATE.AnchorPos = nil
	else
		STATE.AnchorDir = nil
		STATE.AnchorPos = nil
		if STATE.Stage == "waiting" and STATE.CastId then
			pcall(function() FishRemote:FireServer("reel", STATE.CastId) end)
		end
		STATE.CastId = nil
		safeLineClear()
		AnimCtrl.set("hold")
		setStage("idle")
	end
end)

makeCompactToggle(0.51, 42, 0.49, "Skip Fight", CFG.SkipMinigame, function(v)
	CFG.SkipMinigame = v
end)

makeCompactToggle(0.00, 84, 0.49, "Pre-Cast", CFG.PreCast, function(v)
	CFG.PreCast = v
end)

makeCompactToggle(0.51, 84, 0.49, "Skip Scene", CFG.SkipCutscene, function(v)
	CFG.SkipCutscene = v
end)

makeCompactToggle(0.00, 126, 0.49, "Auto Sell", CFG.AutoSellFull, function(v)
	CFG.AutoSellFull = v
end)

makeCompactToggle(0.51, 126, 0.49, "Blink Sell", CFG.BlinkSell, function(v)
	CFG.BlinkSell = v
end)

makeCompactToggle(0.00, 168, 0.49, "Humanize", CFG.Humanize, function(v)
	CFG.Humanize = v
end)

makeCompactToggle(0.51, 168, 0.49, "Anti-AFK", CFG.AntiAFK, function(v)
	CFG.AntiAFK = v
end)

makeCompactToggle(0.00, 210, 1.00, "Fast Prompt (Diving Bypass)", CFG.InstantPrompt, function(v)
	CFG.InstantPrompt = v
	if v then
		PromptCtrl.applyAll()
	else
		PromptCtrl.restoreAll()
	end
end)

-- Action bar: Speed Preset | Sell All | Reset
local modeBtn = Instance.new("TextButton", body)
modeBtn.Size = UDim2.new(0.49, 0, 0, 32)
modeBtn.Position = UDim2.fromOffset(0, 252)
modeBtn.BackgroundColor3 = Color3.fromRGB(42, 58, 74)
modeBtn.Font = Enum.Font.GothamBold
modeBtn.TextSize = 11
modeBtn.TextColor3 = PAL.StickerIce
Instance.new("UICorner", modeBtn).CornerRadius = UDim.new(0, 8)
local mStroke = Instance.new("UIStroke", modeBtn)
mStroke.Color = PAL.EyeBlue
mStroke.Thickness = 1
mStroke.Transparency = 0.4

local presets = {"Turbo", "Fast", "Safe"}
local function updateModeText()
	modeBtn.Text = string.format("Speed: %s (%.3fx)", CFG.SkipPreset, CFG.BypassScale)
end
updateModeText()

modeBtn.MouseButton1Click:Connect(function()
	local idx = table.find(presets, CFG.SkipPreset) or 1
	CFG.SkipPreset = presets[(idx % #presets) + 1]
	CFG.BypassScale = PRESET_SCALES[CFG.SkipPreset] or 0.862
	updateModeText()
end)

local sellBtn = Instance.new("TextButton", body)
sellBtn.Size = UDim2.new(0.245, 0, 0, 32)
sellBtn.Position = UDim2.new(0.51, 0, 0, 252)
sellBtn.BackgroundColor3 = Color3.fromRGB(58, 78, 66)
sellBtn.Font = Enum.Font.GothamBold
sellBtn.Text = "Sell All"
sellBtn.TextSize = 11
sellBtn.TextColor3 = PAL.Ivory
Instance.new("UICorner", sellBtn).CornerRadius = UDim.new(0, 8)

sellBtn.MouseButton1Click:Connect(function()
	sellAllFish(CFG.BlinkSell)
end)

local resetBtn = Instance.new("TextButton", body)
resetBtn.Size = UDim2.new(0.225, 0, 0, 32)
resetBtn.Position = UDim2.new(0.775, 0, 0, 252)
resetBtn.BackgroundColor3 = PAL.NoseDark
resetBtn.Font = Enum.Font.GothamBold
resetBtn.Text = "Reset"
resetBtn.TextSize = 11
resetBtn.TextColor3 = PAL.Ivory
Instance.new("UICorner", resetBtn).CornerRadius = UDim.new(0, 8)

resetBtn.MouseButton1Click:Connect(function()
	STATE.PendingToken = STATE.PendingToken + 1
	if STATE.CastId then
		pcall(function() FishRemote:FireServer("reel", STATE.CastId) end)
	end
	STATE.CastId = nil
	safeLineClear()
	AnimCtrl.set("hold")
	setStage("idle")
	STATE.LastInfo = "State di-reset ke idle"
end)

-- Live Status Console
local statusBox = Instance.new("Frame", body)
statusBox.Size = UDim2.new(1, 0, 0, 88)
statusBox.Position = UDim2.fromOffset(0, 292)
statusBox.BackgroundColor3 = PAL.ConsoleBg
statusBox.BorderSizePixel = 0
Instance.new("UICorner", statusBox).CornerRadius = UDim.new(0, 9)
local sStroke = Instance.new("UIStroke", statusBox)
sStroke.Color = PAL.Card
sStroke.Thickness = 1

local stageBadge = Instance.new("TextLabel", statusBox)
stageBadge.Size = UDim2.fromOffset(74, 18)
stageBadge.Position = UDim2.fromOffset(8, 7)
stageBadge.BackgroundColor3 = PAL.NoseDark
stageBadge.Font = Enum.Font.GothamBlack
stageBadge.Text = "IDLE"
stageBadge.TextSize = 10
stageBadge.TextColor3 = PAL.Ivory
Instance.new("UICorner", stageBadge).CornerRadius = UDim.new(0, 5)

local timingLbl = Instance.new("TextLabel", statusBox)
timingLbl.Size = UDim2.new(1, -96, 0, 18)
timingLbl.Position = UDim2.fromOffset(88, 7)
timingLbl.BackgroundTransparency = 1
timingLbl.Font = Enum.Font.Code
timingLbl.Text = "B:0.0s  S:0.00s  Tot:0.0s"
timingLbl.TextSize = 11
timingLbl.TextColor3 = PAL.StickerIce
timingLbl.TextXAlignment = Enum.TextXAlignment.Left

local infoLbl = Instance.new("TextLabel", statusBox)
infoLbl.Size = UDim2.new(1, -16, 0, 52)
infoLbl.Position = UDim2.fromOffset(8, 30)
infoLbl.BackgroundTransparency = 1
infoLbl.Font = Enum.Font.GothamMedium
infoLbl.TextWrapped = true
infoLbl.TextYAlignment = Enum.TextYAlignment.Top
infoLbl.TextXAlignment = Enum.TextXAlignment.Left
infoLbl.TextSize = 12
infoLbl.TextColor3 = PAL.TextMain
infoLbl.Text = "Siap digunakan!"

local minimized = false
minBtn.MouseButton1Click:Connect(function()
	minimized = not minimized
	body.Visible = not minimized
	panel.Size = if minimized then UDim2.fromOffset(316, 50) else UDim2.fromOffset(316, 444)
	minBtn.Text = if minimized then "+" else "-"
end)

local function cleanup()
	if not STATE.Alive then return end
	STATE.Alive = false
	CFG.AutoFish = false
	STATE.PendingToken = STATE.PendingToken + 1
	safeLineClear()
	AnimCtrl.clearTracks()
	PromptCtrl.restoreAll()
	if FightDriver and origFightStart then
		pcall(function() FightDriver.start = origFightStart end)
	end
	if FightDriver and origFightStop then
		pcall(function() FightDriver.stop = origFightStop end)
	end
	for _, c in ipairs(STATE.Connections) do
		pcall(function()
			if typeof(c) == "RBXScriptConnection" then
				c:Disconnect()
			elseif type(c) == "function" then
				c()
			end
		end)
	end
	table.clear(STATE.Connections)
	pcall(function() sg:Destroy() end)
end

closeBtn.MouseButton1Click:Connect(cleanup)
_G.__IndoCampFishCleanup = cleanup

-- Loading Splash + Password Gate ("yugaganteng")
task.spawn(function()
	local gate = Instance.new("Frame")
	gate.Name = "AuthGate"
	gate.Size = UDim2.fromOffset(300, 194)
	gate.Position = UDim2.fromScale(0.5, 0.5)
	gate.AnchorPoint = Vector2.new(0.5, 0.5)
	gate.BackgroundColor3 = PAL.BgDark
	gate.BorderSizePixel = 0
	gate.Active = true
	gate.Draggable = true
	gate.Parent = sg
	Instance.new("UICorner", gate).CornerRadius = UDim.new(0, 12)

	local gGrad = Instance.new("UIGradient", gate)
	gGrad.Rotation = 90
	gGrad.Color = ColorSequence.new(PAL.BgWarm, PAL.BgDark)

	local gStroke = Instance.new("UIStroke", gate)
	gStroke.Color = PAL.StickerIce
	gStroke.Thickness = 1.6
	gStroke.Transparency = 0.2

	local gHead = Instance.new("Frame", gate)
	gHead.Size = UDim2.new(1, 0, 0, 50)
	gHead.BackgroundColor3 = PAL.Header
	gHead.BorderSizePixel = 0
	Instance.new("UICorner", gHead).CornerRadius = UDim.new(0, 12)

	local gLine = Instance.new("Frame", gHead)
	gLine.Size = UDim2.new(1, 0, 0, 2)
	gLine.Position = UDim2.new(0, 0, 1, -2)
	gLine.BackgroundColor3 = PAL.NoseRed
	gLine.BorderSizePixel = 0

	buildInosukeBadge(gHead)

	local gTitle = Instance.new("TextLabel", gHead)
	gTitle.Size = UDim2.new(1, -96, 0, 20)
	gTitle.Position = UDim2.fromOffset(56, 7)
	gTitle.BackgroundTransparency = 1
	gTitle.Font = Enum.Font.GothamBlack
	gTitle.Text = "yugaxindocamp"
	gTitle.TextSize = 15
	gTitle.TextColor3 = PAL.TextMain
	gTitle.TextXAlignment = Enum.TextXAlignment.Left

	local gSub = Instance.new("TextLabel", gHead)
	gSub.Size = UDim2.new(1, -96, 0, 14)
	gSub.Position = UDim2.fromOffset(56, 27)
	gSub.BackgroundTransparency = 1
	gSub.Font = Enum.Font.GothamMedium
	gSub.Text = "Security Check"
	gSub.TextSize = 11
	gSub.TextColor3 = PAL.TextMuted
	gSub.TextXAlignment = Enum.TextXAlignment.Left

	local gClose = Instance.new("TextButton", gHead)
	gClose.Size = UDim2.fromOffset(26, 24)
	gClose.Position = UDim2.new(1, -32, 0.5, -12)
	gClose.BackgroundColor3 = PAL.NoseRed
	gClose.Font = Enum.Font.GothamBold
	gClose.Text = "X"
	gClose.TextSize = 12
	gClose.TextColor3 = PAL.Ivory
	Instance.new("UICorner", gClose).CornerRadius = UDim.new(0, 7)
	gClose.MouseButton1Click:Connect(cleanup)

	-- Loading container
	local loadFrame = Instance.new("Frame", gate)
	loadFrame.Size = UDim2.new(1, -24, 1, -60)
	loadFrame.Position = UDim2.fromOffset(12, 56)
	loadFrame.BackgroundTransparency = 1

	local loadTxt = Instance.new("TextLabel", loadFrame)
	loadTxt.Size = UDim2.new(1, 0, 0, 24)
	loadTxt.Position = UDim2.fromOffset(0, 24)
	loadTxt.BackgroundTransparency = 1
	loadTxt.Font = Enum.Font.GothamSemibold
	loadTxt.Text = "Memuat modul Indo Camp..."
	loadTxt.TextSize = 12
	loadTxt.TextColor3 = PAL.TextMain

	local barBg = Instance.new("Frame", loadFrame)
	barBg.Size = UDim2.new(1, 0, 0, 12)
	barBg.Position = UDim2.fromOffset(0, 56)
	barBg.BackgroundColor3 = PAL.ConsoleBg
	barBg.BorderSizePixel = 0
	Instance.new("UICorner", barBg).CornerRadius = UDim.new(1, 0)

	local barFill = Instance.new("Frame", barBg)
	barFill.Size = UDim2.new(0, 0, 1, 0)
	barFill.BackgroundColor3 = PAL.EyeBlue
	barFill.BorderSizePixel = 0
	Instance.new("UICorner", barFill).CornerRadius = UDim.new(1, 0)

	local pctTxt = Instance.new("TextLabel", loadFrame)
	pctTxt.Size = UDim2.new(1, 0, 0, 18)
	pctTxt.Position = UDim2.fromOffset(0, 74)
	pctTxt.BackgroundTransparency = 1
	pctTxt.Font = Enum.Font.Code
	pctTxt.Text = "0%"
	pctTxt.TextSize = 11
	pctTxt.TextColor3 = PAL.StickerIce

	local steps = {
		{ 0.30, "Menghubungkan FishingService..." },
		{ 0.65, "Memuat FightPlay & FishCodec..." },
		{ 0.90, "Menyiapkan UI yugaxindocamp..." },
		{ 1.00, "Selesai!" },
	}
	local curP = 0
	for _, st in ipairs(steps) do
		if not STATE.Alive then return end
		loadTxt.Text = st[2]
		local target = st[1]
		while STATE.Alive and curP < target do
			curP = math.min(curP + 0.05, target)
			barFill.Size = UDim2.new(curP, 0, 1, 0)
			pctTxt.Text = string.format("%d%%", math.floor(curP * 100 + 0.5))
			task.wait(0.025)
		end
		task.wait(0.12)
	end

	if not STATE.Alive then return end
	loadFrame.Visible = false

	-- Password container
	local authFrame = Instance.new("Frame", gate)
	authFrame.Size = UDim2.new(1, -24, 1, -60)
	authFrame.Position = UDim2.fromOffset(12, 56)
	authFrame.BackgroundTransparency = 1

	local authMsg = Instance.new("TextLabel", authFrame)
	authMsg.Size = UDim2.new(1, 0, 0, 18)
	authMsg.Position = UDim2.fromOffset(0, 4)
	authMsg.BackgroundTransparency = 1
	authMsg.Font = Enum.Font.GothamMedium
	authMsg.Text = "Masukkan password untuk membuka:"
	authMsg.TextSize = 11
	authMsg.TextColor3 = PAL.TextMuted
	authMsg.TextXAlignment = Enum.TextXAlignment.Left

	local passBox = Instance.new("TextBox", authFrame)
	passBox.Size = UDim2.new(1, 0, 0, 36)
	passBox.Position = UDim2.fromOffset(0, 26)
	passBox.BackgroundColor3 = PAL.ConsoleBg
	passBox.Font = Enum.Font.GothamSemibold
	passBox.PlaceholderText = "Masukkan password..."
	passBox.PlaceholderColor3 = PAL.ToggleOff
	passBox.Text = ""
	passBox.TextSize = 13
	passBox.TextColor3 = PAL.TextMain
	passBox.ClearTextOnFocus = false
	passBox.BorderSizePixel = 0
	Instance.new("UICorner", passBox).CornerRadius = UDim.new(0, 8)
	local pStroke = Instance.new("UIStroke", passBox)
	pStroke.Color = PAL.Card
	pStroke.Thickness = 1.2

	local errLbl = Instance.new("TextLabel", authFrame)
	errLbl.Size = UDim2.new(1, 0, 0, 16)
	errLbl.Position = UDim2.fromOffset(0, 66)
	errLbl.BackgroundTransparency = 1
	errLbl.Font = Enum.Font.GothamSemibold
	errLbl.Text = ""
	errLbl.TextSize = 11
	errLbl.TextColor3 = PAL.NoseRed
	errLbl.TextXAlignment = Enum.TextXAlignment.Left

	local unlockBtn = Instance.new("TextButton", authFrame)
	unlockBtn.Size = UDim2.new(1, 0, 0, 34)
	unlockBtn.Position = UDim2.fromOffset(0, 86)
	unlockBtn.BackgroundColor3 = PAL.EyeBlue
	unlockBtn.Font = Enum.Font.GothamBlack
	unlockBtn.Text = "UNLOCK"
	unlockBtn.TextSize = 13
	unlockBtn.TextColor3 = PAL.ConsoleBg
	Instance.new("UICorner", unlockBtn).CornerRadius = UDim.new(0, 8)

	local function tryUnlock()
		if not STATE.Alive then return end
		local input = tostring(passBox.Text or ""):gsub("^%s*(.-)%s*$", "%1")
		if input == CFG.Password then
			pStroke.Color = PAL.EyeBlue
			errLbl.TextColor3 = PAL.EyeBlue
			errLbl.Text = "Berhasil! Membuka panel..."
			task.wait(0.25)
			if gate and gate.Parent then gate:Destroy() end
			if panel and panel.Parent then panel.Visible = true end
		else
			pStroke.Color = PAL.NoseRed
			errLbl.TextColor3 = PAL.NoseRed
			errLbl.Text = "Password salah!"
			passBox.Text = ""
		end
	end

	unlockBtn.MouseButton1Click:Connect(tryUnlock)
	passBox.FocusLost:Connect(function(enterPressed)
		if enterPressed then
			tryUnlock()
		end
	end)
end)

-- UI Updater
local STAGE_COLORS = {
	idle = PAL.ToggleOff,
	casting = PAL.FurBeige,
	waiting = Color3.fromRGB(58, 124, 168),
	fighting = PAL.NoseRed,
}

task.spawn(function()
	while STATE.Alive do
		statCaught.Text = tostring(STATE.Caught)
		statLost.Text = tostring(STATE.Lost)
		statSold.Text = tostring(STATE.SoldCount)
		stageBadge.Text = string.upper(STATE.Stage)
		stageBadge.BackgroundColor3 = STAGE_COLORS[STATE.Stage] or PAL.ToggleOff
		timingLbl.Text = string.format(
			"B:%.1fs  S:%.2fs  Tot:%.1fs%s",
			STATE.LastBiteDur, STATE.LastSkipDur, STATE.LastTotalDur,
			if CFG.PreCast then " [PC]" else ""
		)
		infoLbl.Text = tostring(STATE.LastInfo)
		task.wait(0.12)
	end
end)

print("[yugaxindocamp] UI & Pre-Cast siap dipakai!")
