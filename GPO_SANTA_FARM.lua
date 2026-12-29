--// GPO Auto Farm Santa: Cyborg [X] + Kilo-Kilo [E -> Z] Smart CD Priority + Walk Collect + Cyborg [T] Return + Auto Buso + Anti-AFK
--// Logic:
--//   - Anti-AFK handles LocalPlayer.Idled & periodic VirtualUser keepalive
--//   - Auto Buso Haki (Armament J) keeps Buso active whenever holding a tool
--//   - If Kilo [Z] cooldown is ready -> Hold Kilo [E] until Stamina <= 90% -> [Z] Crash -> Walk collect gifts -> Return via [T]
--//   - While Kilo [Z] is on cooldown -> Fire Cyborg [X] instead -> Wait X finish -> Walk collect gifts -> Return via [T]

local genv = (getgenv and getgenv()) or _G
if type(genv._GPO_SANTA_CYBORG_CLEANUP) == "function" then
	pcall(genv._GPO_SANTA_CYBORG_CLEANUP)
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local VirtualUser = nil
pcall(function()
	VirtualUser = game:GetService("VirtualUser")
end)

local lp = Players.LocalPlayer
local Events = ReplicatedStorage:WaitForChild("Events")
local SkillRemote = Events:WaitForChild("Skill")
local HakiRemote = Events:WaitForChild("Haki")
local Modules = ReplicatedStorage:WaitForChild("Modules")

local Skills = require(Modules:WaitForChild("Skills"))
local AimStream = require(Modules:WaitForChild("AimStream"))

local FaceMouseController = nil
pcall(function()
	local ps = lp:FindFirstChild("PlayerScripts")
	local cm = ps and ps:FindFirstChild("ClientMain")
	local ctrls = cm and cm:FindFirstChild("Controllers")
	local fm = ctrls and ctrls:FindFirstChild("FaceMouseController")
	if fm then
		FaceMouseController = require(fm)
	end
end)

local CyborgFlyAnimsFolder = nil
pcall(function()
	local sc = ReplicatedStorage:FindFirstChild("SkillCallbacks")
	local fs = sc and sc:FindFirstChild("FistStyles")
	local cyb = fs and fs:FindFirstChild("Cyborg")
	CyborgFlyAnimsFolder = cyb and cyb:FindFirstChild("Fly")
end)

local KiloCallbacksModule = nil
pcall(function()
	local sc = ReplicatedStorage:FindFirstChild("SkillCallbacks")
	local df = sc and sc:FindFirstChild("DevilFruit")
	KiloCallbacksModule = df and df:FindFirstChild("Kilo-Kilo")
end)

--// จุดยืนหลัก (Main Standing Spot)
local DEFAULT_HOME_POS = Vector3.new(-7383.09, 67.40, -3837.92)
local DEFAULT_HOME_CFRAME = CFrame.new(
	-7383.0894, 67.4016, -3837.9175,
	0.9964, -0.0000, -0.0850,
	0.0000, 1.0000, 0.0000,
	0.0850, -0.0000, 0.9964
)

local state = {
	alive = true,
	enabled = false,
	antiAfk = true,
	autoEquip = true,
	autoBuso = true,
	autoCollectGifts = true,
	autoReturnHome = true,
	autoDistanceLead = true,
	useKiloLoop = true,
	kiloTargetManaPct = 90, -- Hold Kilo E until stamina <= 90% of MaxStamina

	leadSeconds = 0.35,
	distanceLeadDivisor = 360,
	flightReturnSpeed = 65,
	maxGiftRange = 1100,
	maxHoldSeconds = 10.0,

	homeCFrame = DEFAULT_HOME_CFRAME,
	casting = false,
	collecting = false,
	returningHome = false,
	pendingGiftCollect = false,

	cooldownUntil = 0, -- Cyborg Missle Shower (X) CD
	flightCooldownUntil = 0, -- Cyborg Flight (T) CD
	kiloCrashCDUntil = 0, -- Kilo Crash (Z) CD
	lastBusoFire = 0,
	antiAfkCount = 0,
	lastAfkPulse = os.clock(),
	giftsCollectedCount = 0,
	status = "ปิดอยู่ (พร้อมใช้งาน)",
	connections = {},

	lastTarget = nil,
	lastPos = nil,
	lastSampleTime = 0,
	estVelocity = Vector3.zero,

	trackedPrompts = {},
	failedPrompts = {},
}

local function getGuiParent()
	if gethui then
		local ok, hui = pcall(gethui)
		if ok and hui then
			return hui
		end
	end
	local okCG = pcall(function()
		return CoreGui.Name
	end)
	if okCG then
		return CoreGui
	end
	return lp:WaitForChild("PlayerGui")
end

local guiParent = getGuiParent()
local oldGui = guiParent:FindFirstChild("GPOSantaCyborgXGui")
if oldGui then
	oldGui:Destroy()
end

--// Helpers
local function getCharacterParts()
	local char = lp.Character
	if not char then
		return nil, nil, nil
	end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart
	return char, hum, root
end

local function getStatsFolder()
	return ReplicatedStorage:FindFirstChild("Stats" .. lp.Name)
end

local function getStatValue(statName)
	local sf = getStatsFolder()
	local st = sf and sf:FindFirstChild("Stats")
	local val = st and st:FindFirstChild(statName)
	return val and val.Value or nil
end

local function getFightingStyle()
	return getStatValue("FightingStyle") or ""
end

local function getDevilFruit()
	return getStatValue("DF") or ""
end

local function getDevilFruitMastery()
	return getStatValue("DevilFruitMastery") or 0
end

local function getBusoMastery()
	return getStatValue("BusoMastery") or 0
end

local function getBusoBar()
	local sf = getStatsFolder()
	local bb = sf and sf:FindFirstChild("BusoBar")
	if not bb then
		return 0, 1
	end
	local cur = bb.Value or 0
	local maxV = cur
	pcall(function()
		if bb.MaxValue and bb.MaxValue > 0 then
			maxV = bb.MaxValue
		end
	end)
	return cur, math.max(1, maxV)
end

local function isBusoActive(char)
	char = char or lp.Character
	return char ~= nil and char:FindFirstChild("BusoMelee") ~= nil
end

local function ensureBusoHaki(char)
	if not state.autoBuso then
		return false
	end
	char = char or lp.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not (char and hum and hum.Health > 0) then
		return false
	end
	if isBusoActive(char) then
		return true
	end
	if os.clock() - state.lastBusoFire < 2.5 then
		return false
	end
	if getBusoMastery() <= 0 then
		return false
	end
	if char:FindFirstChildWhichIsA("Tool") == nil then
		return false
	end
	local bCur, bMax = getBusoBar()
	if bCur < bMax * 0.15 then
		return false
	end
	if _G.canuse == false then
		return false
	end
	if _G.check and type(_G.check.inspect) == "function" then
		local ok, res = pcall(_G.check.inspect, _G.check, char)
		if not (ok and res == true) then
			return false
		end
	end

	state.lastBusoFire = os.clock()
	pcall(function()
		HakiRemote:FireServer("Buso")
	end)
	return true
end

local function getStamina()
	local sf = getStatsFolder()
	local stam = sf and sf:FindFirstChild("Stamina")
	if not stam then
		return 0, 1
	end
	local cur = stam.Value or 0
	local maxV = cur
	pcall(function()
		if stam.MaxValue and stam.MaxValue > 0 then
			maxV = stam.MaxValue
		end
	end)
	if maxV < cur then
		maxV = cur
	end
	return cur, math.max(1, maxV)
end

local function zeroMotion(root)
	if root and root.Parent then
		pcall(function()
			root.AssemblyLinearVelocity = Vector3.zero
			root.AssemblyAngularVelocity = Vector3.zero
		end)
	end
end

local function raycastWorldFloor(originPos, downDist)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Include
	local inc = {}
	for _, name in ipairs({"Islands", "Env", "Ships"}) do
		local f = workspace:FindFirstChild(name)
		if f then
			table.insert(inc, f)
		end
	end
	if #inc == 0 then
		rp.FilterType = Enum.RaycastFilterType.Exclude
		local exc = {}
		if lp.Character then
			table.insert(exc, lp.Character)
		end
		local eff = workspace:FindFirstChild("Effects")
		if eff then
			table.insert(exc, eff)
		end
		rp.FilterDescendantsInstances = exc
	else
		rp.FilterDescendantsInstances = inc
	end
	return workspace:Raycast(originPos, Vector3.new(0, -(downDist or 15), 0), rp)
end

local function findSantaModel()
	local npcs = workspace:FindFirstChild("NPCs")
	if not npcs then
		return nil
	end

	local exact = npcs:FindFirstChild("Santa's Sleigh")
	if exact and exact:IsA("Model") then
		local hum = exact:FindFirstChildOfClass("Humanoid")
		if hum and hum.Health > 0 then
			return exact
		end
	end

	for _, child in ipairs(npcs:GetChildren()) do
		if child:IsA("Model") and string.find(string.lower(child.Name), "santa", 1, true) then
			local hum = child:FindFirstChildOfClass("Humanoid")
			if hum and hum.Health > 0 then
				return child
			end
		end
	end

	return nil
end

local function getSantaRootPart(santa)
	if not santa then
		return nil
	end
	return santa:FindFirstChild("HumanoidRootPart")
		or santa:FindFirstChild("UpperTorso")
		or santa:FindFirstChild("Head")
		or santa.PrimaryPart
		or santa:FindFirstChild("collisionBox")
end

local function sampleSantaVelocity(santa, rootPart)
	if not (santa and rootPart) then
		state.lastTarget = nil
		state.lastPos = nil
		state.estVelocity = Vector3.zero
		return Vector3.zero
	end

	local now = os.clock()
	local pos = rootPart.Position

	if state.lastTarget == santa and state.lastPos then
		local dt = now - state.lastSampleTime
		if dt >= 0.05 and dt <= 0.6 then
			local rawVel = (pos - state.lastPos) / dt
			if rawVel.Magnitude <= 160 then
				state.estVelocity = state.estVelocity:Lerp(rawVel, 0.45)
			else
				state.estVelocity = Vector3.zero
			end
			state.lastPos = pos
			state.lastSampleTime = now
		elseif dt > 0.6 then
			state.lastPos = pos
			state.lastSampleTime = now
			state.estVelocity = Vector3.zero
		end
	else
		state.lastTarget = santa
		state.lastPos = pos
		state.lastSampleTime = now
		state.estVelocity = Vector3.zero
	end

	if state.estVelocity.Magnitude < 0.5 and rootPart.AssemblyLinearVelocity.Magnitude > 0.5 and rootPart.AssemblyLinearVelocity.Magnitude <= 160 then
		return rootPart.AssemblyLinearVelocity
	end

	return state.estVelocity
end

local function getEffectiveLeadSeconds(myRoot, santaRoot)
	local lead = state.leadSeconds
	if state.autoDistanceLead and myRoot and santaRoot then
		local dist = (myRoot.Position - santaRoot.Position).Magnitude
		lead = lead + (dist / state.distanceLeadDivisor)
	end
	return math.clamp(lead, 0, 3.5)
end

local function getAimPosition(myRoot, santaRoot)
	if not santaRoot then
		return nil
	end
	local pos = santaRoot.Position
	local vel = state.estVelocity
	if vel.Magnitude < 0.5 and santaRoot.AssemblyLinearVelocity.Magnitude > 0.5 and santaRoot.AssemblyLinearVelocity.Magnitude <= 160 then
		vel = santaRoot.AssemblyLinearVelocity
	end
	local effLead = getEffectiveLeadSeconds(myRoot, santaRoot)
	if effLead > 0 and vel.Magnitude > 1 then
		return pos + vel * effLead
	end
	return pos
end

local function makeAimCFrame(myRoot, aimPos)
	local dir = aimPos - myRoot.Position
	if dir.Magnitude < 0.001 then
		dir = myRoot.CFrame.LookVector
	else
		dir = dir.Unit
	end
	return CFrame.lookAt(aimPos, aimPos + dir)
end

local function ensureToolEquipped(char, hum, toolName)
	if not (char and hum and toolName) then
		return nil
	end
	local equipped = char:FindFirstChild(toolName)
	if equipped then
		return equipped
	end
	if not state.autoEquip then
		return nil
	end
	local bp = lp:FindFirstChild("Backpack")
	local inBp = bp and bp:FindFirstChild(toolName)
	if inBp and inBp:IsA("Tool") then
		pcall(function()
			hum:EquipTool(inBp)
		end)
		task.wait(0.14)
		return char:FindFirstChild(toolName)
	end
	return nil
end

local function playAnimObject(char, animObj, speed, priority, looped)
	if not (char and animObj and animObj:IsA("Animation")) then
		return {}
	end
	local tracks = {}
	for _, d in ipairs(char:GetDescendants()) do
		if (d:IsA("Humanoid") or d:IsA("AnimationController")) and (not d:IsA("AnimationController") or (d.Parent and d.Parent:GetAttribute("cyborgModel") ~= nil)) then
			local ok, tr = pcall(function()
				local t = d:LoadAnimation(animObj)
				t.Priority = priority or Enum.AnimationPriority.Action3
				if looped ~= nil then
					t.Looped = looped
				end
				t:AdjustWeight(2)
				t:Play()
				if speed then
					t:AdjustSpeed(speed)
				end
				return t
			end)
			if ok and tr then
				table.insert(tracks, tr)
			end
		end
	end
	return tracks
end

local function playToolAnim(char, animName, speed)
	local tool = char and char:FindFirstChild("Cyborg")
	local main = tool and tool:FindFirstChild("Main")
	local animObj = main and main:FindFirstChild(animName)
	return playAnimObject(char, animObj, speed, Enum.AnimationPriority.Action3)
end

local function stopTracks(tracks)
	if not tracks then
		return
	end
	for _, tr in ipairs(tracks) do
		pcall(function()
			if tr.IsPlaying then
				tr:Stop()
			end
		end)
	end
end

--// Santa Gift Detection
local function getPromptPosition(prompt)
	local p = prompt.Parent
	if not p then
		return nil
	end
	if p:IsA("BasePart") then
		return p.Position
	elseif p:IsA("Attachment") then
		return p.WorldPosition
	elseif p:IsA("Model") then
		return p:GetPivot().Position
	end
	return nil
end

local function isSantaGiftPrompt(prompt)
	if not (prompt and prompt:IsA("ProximityPrompt") and prompt.Parent and prompt.Enabled) then
		return false
	end

	local npcs = workspace:FindFirstChild("NPCs")
	local pcs = workspace:FindFirstChild("PlayerCharacters")
	if (npcs and prompt:IsDescendantOf(npcs)) or (pcs and prompt:IsDescendantOf(pcs)) then
		return false
	end

	local parent = prompt.Parent
	if parent:FindFirstChild("Item") ~= nil then
		return true
	end

	local objText = string.lower(prompt.ObjectText or "")
	local actText = string.lower(prompt.ActionText or "")
	local pName = string.lower(parent.Name or "")
	if string.find(objText, "gift", 1, true)
		or string.find(objText, "present", 1, true)
		or string.find(actText, "gift", 1, true)
		or string.find(actText, "present", 1, true)
		or string.find(pName, "gift", 1, true)
		or string.find(pName, "present", 1, true)
	then
		return true
	end

	return false
end

local function hasPersonalGiftHighlightNear(pos)
	local effects = workspace:FindFirstChild("Effects")
	if not effects then
		return false
	end
	for _, child in ipairs(effects:GetChildren()) do
		if child.Name == "ChristmasGift" and child:IsA("Model") and child:FindFirstChildOfClass("Highlight") then
			local gPos = child:GetPivot().Position
			if (gPos - pos).Magnitude <= 14 then
				return true
			end
		end
	end
	return false
end

local function registerPromptCandidate(inst)
	if inst:IsA("ProximityPrompt") then
		state.trackedPrompts[inst] = true
	end
end

for _, d in ipairs(workspace:GetDescendants()) do
	if d:IsA("ProximityPrompt") then
		registerPromptCandidate(d)
	end
end
table.insert(state.connections, workspace.DescendantAdded:Connect(registerPromptCandidate))

local function findAvailableGifts()
	local now = os.clock()
	local results = {}
	local homePos = state.homeCFrame.Position

	for prompt, _ in pairs(state.trackedPrompts) do
		if not prompt.Parent then
			state.trackedPrompts[prompt] = nil
		else
			local blockedUntil = state.failedPrompts[prompt]
			if blockedUntil and now < blockedUntil then
			elseif isSantaGiftPrompt(prompt) then
				local pos = getPromptPosition(prompt)
				if pos and (pos - homePos).Magnitude <= state.maxGiftRange then
					table.insert(results, {
						prompt = prompt,
						pos = pos,
						isPersonal = hasPersonalGiftHighlightNear(pos),
					})
				end
			end
		end
	end

	local _, _, myRoot = getCharacterParts()
	local refPos = myRoot and myRoot.Position or homePos
	table.sort(results, function(a, b)
		if a.isPersonal ~= b.isPersonal then
			return a.isPersonal
		end
		return (a.pos - refPos).Magnitude < (b.pos - refPos).Magnitude
	end)

	return results
end

--// Natural Walking Movement
local function walkToPosition(targetPos, opts)
	opts = opts or {}
	local stopDist = opts.stopDist or 5.5
	local timeout = opts.timeout or 22
	local maxStuckSec = opts.maxStuckSec or 3.2
	local abortWhen = opts.abortWhen

	local char, hum, root = getCharacterParts()
	if not (char and hum and hum.Health > 0 and root) then
		return false
	end

	local startTime = os.clock()
	local lastProgressTime = startTime
	local lastJumpTime = 0
	local lastPos = root.Position
	local bestDist = (targetPos - root.Position).Magnitude

	if bestDist <= stopDist then
		return true
	end

	local reached = false
	while state.alive do
		if abortWhen and abortWhen() then
			break
		end
		local now = os.clock()
		if now - startTime > timeout then
			break
		end

		char, hum, root = getCharacterParts()
		if not (char and hum and hum.Health > 0 and root) then
			return false
		end

		local curPos = root.Position
		local delta = targetPos - curPos
		local dist3D = delta.Magnitude
		local distXZ = Vector3.new(delta.X, 0, delta.Z).Magnitude

		if dist3D <= stopDist or (distXZ <= stopDist and math.abs(delta.Y) <= 10) then
			reached = true
			break
		end

		hum.PlatformStand = false
		hum:MoveTo(targetPos)

		if (curPos - lastPos).Magnitude >= 1.5 or dist3D < bestDist - 1.2 then
			lastProgressTime = now
			lastPos = curPos
			if dist3D < bestDist then
				bestDist = dist3D
			end
		elseif now - lastProgressTime >= 0.55 then
			if now - lastJumpTime >= 0.75 then
				hum.Jump = true
				lastJumpTime = now
			end
		end

		if now - lastProgressTime >= maxStuckSec then
			break
		end

		task.wait(0.14)
	end

	_, hum, root = getCharacterParts()
	if hum and root then
		pcall(function()
			hum:MoveTo(root.Position)
		end)
	end

	return reached
end

local function triggerGiftPrompt(prompt)
	if not (prompt and prompt.Parent and prompt.Enabled) then
		return false
	end

	if typeof(fireproximityprompt) == "function" then
		pcall(fireproximityprompt, prompt)
		local t0 = os.clock()
		while os.clock() - t0 < 0.45 do
			if not prompt.Parent or not prompt.Enabled then
				return true
			end
			task.wait(0.05)
		end
	end

	if prompt.Parent and prompt.Enabled then
		local hold = math.max(0.05, prompt.HoldDuration or 0)
		pcall(function()
			prompt:InputHoldBegin()
		end)
		task.wait(hold + 0.12)
		pcall(function()
			prompt:InputHoldEnd()
		end)
		local t1 = os.clock()
		while os.clock() - t1 < 0.55 do
			if not prompt.Parent or not prompt.Enabled then
				return true
			end
			task.wait(0.05)
		end
	end

	return (not prompt.Parent) or (not prompt.Enabled)
end

--// Return to HOME_CFRAME using Cyborg [T] Skill
local function flyHomeWithCyborgT()
	local char, hum, root = getCharacterParts()
	if not (char and hum and hum.Health > 0 and root) then
		return false
	end

	if getFightingStyle() ~= "Cyborg" then
		state.status = "หมัดไม่ใช่ Cyborg (ใช้สกิล T ไม่ได้)"
		return false
	end

	local M = nil
	pcall(function()
		M = Skills.GetM("Cyborg Flight")
	end)
	local flightCD = (M and M.cd) or 15
	local flightStamReq = (M and M.stamreq) or 55

	local tool = ensureToolEquipped(char, hum, "Cyborg")
	if not tool then
		state.status = "กรุณาถือหมัด Cyborg เพื่อใช้สกิล T"
		return false
	end

	local nowSrv = workspace:GetServerTimeNow()
	if state.flightCooldownUntil > nowSrv then
		local rem = state.flightCooldownUntil - nowSrv
		state.status = string.format("รอคูลดาวน์สกิล T (%.1fs)...", rem)
		while state.alive and workspace:GetServerTimeNow() < state.flightCooldownUntil do
			task.wait(0.15)
		end
	end

	local curStam = getStamina()
	if curStam < flightStamReq then
		state.status = string.format("รอ Stamina ใช้สกิล T (%d/%d)...", math.floor(curStam), flightStamReq)
		local w0 = os.clock()
		while state.alive and getStamina() < flightStamReq and (os.clock() - w0 < 12) do
			task.wait(0.2)
		end
	end

	if getStamina() < flightStamReq then
		state.status = "Stamina ไม่พอใช้สกิล T"
		return false
	end

	local wUse = os.clock()
	while state.alive and _G.canuse == false and (os.clock() - wUse < 3) do
		task.wait(0.1)
	end

	char, hum, root = getCharacterParts()
	if not (char and hum and hum.Health > 0 and root) then
		return false
	end

	state.status = "กำลังเปิดสกิล T (Cyborg Flight)..."
	hum.PlatformStand = false
	hum.Jump = true
	task.wait(0.22)

	local flightRemote = nil
	local okInvoke = pcall(function()
		flightRemote = SkillRemote:InvokeServer("Cyborg Flight")
	end)

	if not (okInvoke and flightRemote and flightRemote:IsDescendantOf(game)) then
		state.status = "เซิร์ฟเวอร์ยังไม่ให้ใช้สกิล T (รอ 1.5s)"
		task.wait(1.5)
		return false
	end

	local comboBP = char:FindFirstChild("ComboBP", true)
	if comboBP then
		pcall(function()
			comboBP:Destroy()
		end)
	end

	local lowerTorso = char:FindFirstChild("LowerTorso") or root
	local bv = Instance.new("BodyVelocity")
	bv.Name = "geppo"
	bv.MaxForce = Vector3.new(100000000000, 100000000000, 100000000000)
	bv.Velocity = Vector3.zero
	bv.Parent = lowerTorso

	local bg = Instance.new("BodyGyro")
	bg.P = 100000
	bg.D = 2500
	bg.MaxTorque = Vector3.new(100000000000, 100000000000, 100000000000)
	bg.CFrame = root.CFrame
	bg.Parent = root

	local flyTracks = nil
	if CyborgFlyAnimsFolder then
		local frontAnim = CyborgFlyAnimsFolder:FindFirstChild("front") or CyborgFlyAnimsFolder:FindFirstChild("idle")
		if frontAnim then
			flyTracks = playAnimObject(char, frontAnim, 1, Enum.AnimationPriority.Action2)
		end
	end

	local homeCF = state.homeCFrame
	local homePos = homeCF.Position
	local arrived = false
	local startFly = os.clock()

	while state.alive do
		char, hum, root = getCharacterParts()
		if not (char and hum and hum.Health > 0 and root) then
			break
		end
		if not flightRemote.Parent or flightRemote:GetAttribute("waitUntilFinished") == true then
			break
		end
		if char:FindFirstChild("PB") ~= nil or getStamina() <= 1 then
			break
		end
		if os.clock() - startFly > 22 then
			break
		end

		local curPos = root.Position
		local delta = homePos - curPos
		local dist3D = delta.Magnitude
		local distXZ = Vector3.new(delta.X, 0, delta.Z).Magnitude

		if dist3D <= 4.5 then
			arrived = true
			break
		end

		hum.PlatformStand = true
		hum.AutoRotate = false

		local steerTarget = homePos
		if distXZ > 12 then
			steerTarget = homePos + Vector3.new(0, 6, 0)
		elseif dist3D > 6 then
			steerTarget = homePos + Vector3.new(0, 1.5, 0)
		end

		local dir = (steerTarget - curPos)
		local speed = math.clamp(state.flightReturnSpeed, 35, 110)
		if dist3D < 16 then
			speed = math.clamp(dist3D * 3.5, 20, speed)
		end

		if dir.Magnitude > 0.05 then
			bv.Velocity = dir.Unit * speed
			bg.CFrame = CFrame.lookAt(curPos, curPos + dir.Unit)
		else
			bv.Velocity = Vector3.zero
		end

		state.status = string.format("ใช้สกิล T บินกลับจุดยืน (เหลือ %d studs)", math.floor(dist3D))
		RunService.Heartbeat:Wait()
	end

	stopTracks(flyTracks)
	pcall(function()
		if bv and bv.Parent then
			bv:Destroy()
		end
		if bg and bg.Parent then
			bg:Destroy()
		end
	end)

	char, hum, root = getCharacterParts()
	if hum and root then
		hum.AutoRotate = true
		hum.PlatformStand = false
		zeroMotion(root)
		if (root.Position - homePos).Magnitude <= 16 then
			root.CFrame = homeCF
			zeroMotion(root)
			arrived = true
		end
	end

	if flightRemote and flightRemote:IsDescendantOf(game) and flightRemote:GetAttribute("waitUntilFinished") ~= true then
		task.spawn(function()
			pcall(function()
				flightRemote:InvokeServer()
			end)
		end)
	end

	state.flightCooldownUntil = workspace:GetServerTimeNow() + flightCD
	pcall(function()
		if type(_G.keysetup) == "table" and type(_G.keysetup.cooldown) == "function" then
			_G.keysetup:cooldown("Cyborg Flight", flightCD)
		end
		if type(_G.fw) == "function" then
			_G.fw(flightCD)
		end
	end)

	return arrived
end

local function returnToHomeSpot()
	local homeCF = state.homeCFrame
	local homePos = homeCF.Position

	for attempt = 1, 3 do
		if not state.alive then
			return false
		end
		local _, hum, root = getCharacterParts()
		if not (hum and hum.Health > 0 and root) then
			return false
		end

		local delta = homePos - root.Position
		local dist3D = delta.Magnitude
		if dist3D <= 6 then
			if dist3D <= 18 then
				root.CFrame = homeCF
				zeroMotion(root)
			end
			return true
		end

		if math.abs(delta.Y) <= 4.5 and dist3D <= 24 then
			state.status = "กำลังเดินกลับจุดยืนหลัก..."
			local walked = walkToPosition(homePos, {
				stopDist = 4,
				timeout = 4,
				maxStuckSec = 1.1,
			})
			if walked then
				_, hum, root = getCharacterParts()
				if root and (root.Position - homePos).Magnitude <= 12 then
					root.CFrame = homeCF
					zeroMotion(root)
					return true
				end
			end
		end

		local flew = flyHomeWithCyborgT()
		if flew then
			_, hum, root = getCharacterParts()
			if root and (root.Position - homePos).Magnitude <= 12 then
				root.CFrame = homeCF
				zeroMotion(root)
				return true
			end
		end

		task.wait(0.35)
	end

	return false
end

local function collectAllGiftsAndReturn(waitDropCheckSec)
	if state.collecting then
		return
	end
	state.collecting = true
	state.pendingGiftCollect = false

	local ok = pcall(function()
		if waitDropCheckSec and waitDropCheckSec > 0 then
			local checkEnd = os.clock() + waitDropCheckSec
			while state.alive and state.autoCollectGifts and os.clock() < checkEnd do
				if #findAvailableGifts() > 0 then
					break
				end
				task.wait(0.15)
			end
		end

		while state.alive and state.autoCollectGifts do
			local gifts = findAvailableGifts()
			if #gifts == 0 then
				break
			end

			local target = gifts[1]
			local prompt = target.prompt
			local stopDist = math.max(4.5, math.min((prompt.MaxActivationDistance or 8) - 1.0, 7))

			state.status = string.format("พบกล่อง (%d) กำลังเดินไปเก็บ...", #gifts)
			local reached = walkToPosition(target.pos, {
				stopDist = stopDist,
				timeout = 24,
				maxStuckSec = 3.2,
				abortWhen = function()
					return (not state.autoCollectGifts) or (not prompt.Parent) or (not prompt.Enabled)
				end,
			})

			if reached and prompt.Parent and prompt.Enabled then
				task.wait(0.1)
				state.status = "กำลังเปิดกล่องของขวัญ..."
				local opened = triggerGiftPrompt(prompt)
				if opened then
					state.giftsCollectedCount = state.giftsCollectedCount + 1
					state.status = string.format("เก็บกล่องสำเร็จ! (รวม %d กล่อง)", state.giftsCollectedCount)
					task.wait(0.18)
				else
					state.failedPrompts[prompt] = os.clock() + 10
					state.status = "เปิดกล่องไม่ได้ ข้ามชั่วคราว..."
				end
			elseif prompt.Parent and prompt.Enabled and not state.autoCollectGifts then
				break
			elseif prompt.Parent and prompt.Enabled then
				state.failedPrompts[prompt] = os.clock() + 10
				state.status = "เดินไปไม่ถึงกล่อง ข้ามชั่วคราว..."
			end
		end

		if state.autoReturnHome then
			state.returningHome = true
			returnToHomeSpot()
			state.returningHome = false
		end
	end)

	if not ok and state.autoReturnHome then
		state.returningHome = true
		pcall(returnToHomeSpot)
		state.returningHome = false
	end

	state.collecting = false
end

--// Cyborg [X] Missle Shower Casting
local function castMissleShowerOnSanta()
	if state.casting or state.collecting or state.returningHome then
		return false
	end

	local char, hum, myRoot = getCharacterParts()
	if not (char and hum and hum.Health > 0 and myRoot) then
		state.status = "รอตัวละครเกิด..."
		return false
	end

	if getFightingStyle() ~= "Cyborg" then
		state.status = "หมัดปัจจุบันไม่ใช่ Cyborg"
		return false
	end

	local santa = findSantaModel()
	local santaRoot = getSantaRootPart(santa)
	if not (santa and santaRoot) then
		state.status = "ยังไม่พบ Santa's Sleigh"
		return false
	end

	local M = nil
	pcall(function()
		M = Skills.GetM("Missle Shower")
	end)
	local cd = (M and M.cd) or 19
	local stamReq = (M and M.stamreq) or 35

	local nowSrv = workspace:GetServerTimeNow()
	if state.cooldownUntil > nowSrv then
		state.status = string.format("รอคูลดาวน์ X (%.1fs) / Z (%.1fs)", state.cooldownUntil - nowSrv, math.max(0, state.kiloCrashCDUntil - nowSrv))
		return false
	end

	local curStam = getStamina()
	if curStam < stamReq then
		state.status = string.format("Stamina ไม่พอใช้ X (%d/%d)", math.floor(curStam), stamReq)
		return false
	end

	if _G.canuse == false then
		state.status = "ติดสถานะใช้สกิลอื่นอยู่"
		return false
	end

	local tool = ensureToolEquipped(char, hum, "Cyborg")
	if not tool then
		state.status = "กรุณาถือหมัด Cyborg"
		return false
	end

	if state.autoBuso and not isBusoActive(char) then
		if ensureBusoHaki(char) then
			task.wait(0.08)
		end
	end

	local inspectOk = true
	if _G.check and type(_G.check.inspect) == "function" then
		local ok, res = pcall(_G.check.inspect, _G.check, char)
		inspectOk = ok and (res == true)
	end
	if not inspectOk then
		state.status = "ติด Stun / Ragdoll / ใช้ไม่ได้"
		return false
	end

	if type(_G.StamCheck) == "function" then
		local ok, res = pcall(_G.StamCheck, "Missle Shower")
		if not (ok and res == true) then
			state.status = "รอคูลดาวน์สกิล X..."
			return false
		end
	end

	state.casting = true
	_G.canuse = false
	state.status = "กำลังชาร์จยิง Santa (X)..."

	local unbindAim = nil
	local windupTracks = nil
	local loopTracks = nil
	local skillRemoteObj = nil
	local firedOk = false

	local okCast = pcall(function()
		if FaceMouseController and type(FaceMouseController.bindAimPoint) == "function" then
			unbindAim = FaceMouseController.bindAimPoint(myRoot, function()
				local s = findSantaModel()
				local sr = getSantaRootPart(s)
				return sr and getAimPosition(myRoot, sr) or nil
			end)
		end

		windupTracks = playToolAnim(char, "ultWindup")
		task.wait(0.4)

		if not state.enabled or not state.alive then
			return
		end

		local sNow = findSantaModel()
		local srNow = getSantaRootPart(sNow)
		if not (sNow and srNow) then
			return
		end

		local initAim = getAimPosition(myRoot, srNow)
		local initCF = makeAimCFrame(myRoot, initAim)
		_G.MouseCF = initCF

		skillRemoteObj = SkillRemote:InvokeServer("Missle Shower", initCF)
		if not skillRemoteObj then
			state.status = "Server ปฏิเสธการร่าย X (รอคิว)"
			return
		end

		firedOk = true
		stopTracks(windupTracks)
		windupTracks = nil
		loopTracks = playToolAnim(char, "ultLoop", 2)

		local startTick = tick()
		local lastAimSend = 0

		while state.enabled and state.alive do
			if char.Parent ~= workspace:FindFirstChild("PlayerCharacters") and char.Parent ~= workspace then
				break
			end
			if hum.Health <= 0 or char:FindFirstChild("Cyborg") == nil then
				break
			end
			if skillRemoteObj.Parent == nil or skillRemoteObj:GetAttribute("waitUntilFinished") == true then
				break
			end
			if char:FindFirstChild("PB") ~= nil then
				break
			end
			if getStamina() <= 0 then
				break
			end
			if tick() - startTick >= state.maxHoldSeconds then
				break
			end

			local curSanta = findSantaModel()
			local curRoot = getSantaRootPart(curSanta)
			if not (curSanta and curRoot) then
				break
			end

			local aimPos = getAimPosition(myRoot, curRoot)
			_G.MouseCF = makeAimCFrame(myRoot, aimPos)

			if tick() - lastAimSend >= 0.09 then
				pcall(AimStream.send, skillRemoteObj, aimPos)
				lastAimSend = tick()
				if state.pendingGiftCollect then
					state.status = string.format("ยิง X (%.1fs) [รอกล่องหลังจบ]", tick() - startTick)
				else
					state.status = string.format("กำลังยิง Santa (%.1fs)", tick() - startTick)
				end
			end

			task.wait(0.03)
		end

		if skillRemoteObj.Parent ~= nil and skillRemoteObj:GetAttribute("waitUntilFinished") ~= true then
			pcall(function()
				skillRemoteObj:FireServer()
			end)
		end

		stopTracks(loopTracks)
		loopTracks = nil
		_G.FaceMouse = false

		local waitStart = tick()
		local cdAttr = skillRemoteObj:GetAttribute("CooldownUntil")
		while cdAttr == nil and skillRemoteObj.Parent ~= nil and (tick() - waitStart < 2.5) do
			task.wait(0.05)
			cdAttr = skillRemoteObj:GetAttribute("CooldownUntil")
		end

		if type(cdAttr) == "number" then
			state.cooldownUntil = cdAttr
			pcall(function()
				if type(_G.addSkillCD) == "function" then
					_G.addSkillCD("Missle Shower", cd, cdAttr)
				end
				if type(_G.fw) == "function" then
					_G.fw(math.max(0, cdAttr - workspace:GetServerTimeNow()))
				end
			end)
		else
			state.cooldownUntil = workspace:GetServerTimeNow() + cd
		end
	end)

	stopTracks(windupTracks)
	stopTracks(loopTracks)
	if unbindAim then
		pcall(unbindAim)
	end
	_G.FaceMouse = false
	_G.canuse = true
	state.casting = false

	if not okCast then
		state.status = "รีเซ็ตสถานะหลังร่าย X"
	end

	return firedOk
end

local function canUseKiloRightNow()
	if not state.useKiloLoop or getDevilFruit() ~= "Kilo-Kilo" then
		return false
	end
	local char = lp.Character
	local bp = lp:FindFirstChild("Backpack")
	if not char or (char:FindFirstChild("Kilo-Kilo") == nil and (not bp or bp:FindFirstChild("Kilo-Kilo") == nil)) then
		return false
	end

	local nowSrv = workspace:GetServerTimeNow()
	if state.kiloCrashCDUntil > nowSrv then
		return false
	end

	local MCrash = nil
	pcall(function()
		MCrash = Skills.GetM("Kilo Crash")
	end)
	local crashStamReq = (MCrash and MCrash.stamreq) or 65
	local curStam = getStamina()
	if curStam < crashStamReq then
		return false
	end

	if type(_G.StamCheck) == "function" then
		local ok, res = pcall(_G.StamCheck, "Kilo Crash")
		if not (ok and res == true) then
			return false
		end
	end

	return true
end

local function castKiloRiseAndCrash()
	if state.casting or state.collecting or state.returningHome then
		return false
	end

	local char, hum, myRoot = getCharacterParts()
	if not (char and hum and hum.Health > 0 and myRoot) then
		return false
	end

	if not canUseKiloRightNow() then
		return false
	end

	local santa = findSantaModel()
	if not santa then
		state.status = "รอ Santa's Sleigh เกิด..."
		return false
	end

	local MCrash = nil
	pcall(function()
		MCrash = Skills.GetM("Kilo Crash")
	end)
	local crashCD = (MCrash and MCrash.cd) or 50
	local crashStamReq = (MCrash and MCrash.stamreq) or 65

	local targetRatio = math.clamp(state.kiloTargetManaPct / 100, 0.10, 0.95)
	local curStam, maxStam = getStamina()
	local targetStam = maxStam * targetRatio
	local startNeededStam = math.min(maxStam * 0.98, math.max(crashStamReq + 25, targetStam + 25))

	if curStam < startNeededStam then
		local waitStart = os.clock()
		while state.enabled and state.alive and not state.pendingGiftCollect do
			curStam, maxStam = getStamina()
			targetStam = maxStam * targetRatio
			startNeededStam = math.min(maxStam * 0.98, math.max(crashStamReq + 25, targetStam + 25))
			if curStam >= startNeededStam then
				break
			end
			state.status = string.format("Kilo พร้อมแล้ว รอมานา (%d/%d)", math.floor(curStam), math.ceil(startNeededStam))
			if os.clock() - waitStart > 6 then
				return false
			end
			task.wait(0.15)
		end
	end

	if not canUseKiloRightNow() or _G.canuse == false then
		return false
	end

	char, hum, myRoot = getCharacterParts()
	if not (char and hum and hum.Health > 0 and myRoot) then
		return false
	end

	local tool = ensureToolEquipped(char, hum, "Kilo-Kilo")
	if not tool then
		return false
	end

	if state.autoBuso and not isBusoActive(char) then
		if ensureBusoHaki(char) then
			task.wait(0.08)
		end
	end

	state.casting = true
	_G.canuse = false
	state.status = string.format("กด Kilo E ลอยขึ้น (รอถึง %.0f%%)...", state.kiloTargetManaPct)

	local bv = nil
	local riseRemote = nil
	local floatRemote = nil
	local crashRemote = nil
	local riseTracks = nil
	local loopTracks = nil
	local didCrash = false

	local okKilo = pcall(function()
		local riseSpeed = math.clamp(10 + getDevilFruitMastery() / 3, 15, 50)

		bv = Instance.new("BodyVelocity")
		bv.Name = "geppo"
		bv.MaxForce = Vector3.new(0, 100000000000, 0)
		bv.Velocity = Vector3.new(0, riseSpeed, 0)
		bv:SetAttribute("PreserveOnMoverCleanup", true)

		local riseAnim = KiloCallbacksModule and KiloCallbacksModule:FindFirstChild("rise")
		if riseAnim then
			riseTracks = playAnimObject(char, riseAnim, 1, Enum.AnimationPriority.Action3, true)
		end

		hum.PlatformStand = false
		hum.Jump = true
		task.wait(0.18)

		riseRemote = SkillRemote:InvokeServer("Kilo Rise")
		if not riseRemote then
			state.status = "Server ปฏิเสธ Kilo Rise (E)"
			return
		end

		bv.Parent = myRoot
		floatRemote = SkillRemote:InvokeServer("Kilo Float")
		char:WaitForChild("Floating", 3)

		local riseStart = os.clock()
		local minRiseTime = 0.85
		while state.enabled and state.alive do
			char, hum, myRoot = getCharacterParts()
			if not (char and hum and hum.Health > 0 and myRoot) then
				break
			end
			if char:FindFirstChild("Kilo-Kilo") == nil or char:FindFirstChild("PB") ~= nil then
				break
			end
			if char:FindFirstChild("Floating") == nil and (os.clock() - riseStart > 0.6) then
				break
			end

			local sCur, sMax = getStamina()
			local sGoal = sMax * targetRatio
			local hpFactor = math.clamp(hum.Health / math.max(1, hum.MaxHealth), 0.2, 1)
			bv.Velocity = Vector3.new(0, riseSpeed * hpFactor, 0)
			bv.Parent = myRoot

			local curPct = (sCur / math.max(1, sMax)) * 100
			state.status = string.format("Kilo E ลอย (มานา: %.1f%% / %.0f%%)", curPct, state.kiloTargetManaPct)

			local elapsed = os.clock() - riseStart
			if elapsed >= minRiseTime and (sCur <= sGoal or sCur <= crashStamReq + 10) then
				break
			end
			if elapsed >= 20 then
				break
			end

			RunService.Heartbeat:Wait()
		end

		stopTracks(riseTracks)
		riseTracks = nil
		if riseRemote then
			pcall(function()
				riseRemote:FireServer()
			end)
		end

		char, hum, myRoot = getCharacterParts()
		if state.enabled and state.alive and char and hum and hum.Health > 0 and myRoot and getStamina() >= crashStamReq then
			state.status = "กด Kilo Z ดิ่งลงมา!"
			bv.Velocity = Vector3.new(0, -5, 0)

			if floatRemote then
				pcall(function()
					floatRemote:FireServer()
				end)
				floatRemote = nil
			end
			bv.Parent = nil

			local loopAnim = KiloCallbacksModule and KiloCallbacksModule:FindFirstChild("loop")
			if loopAnim then
				loopTracks = playAnimObject(char, loopAnim, 1, Enum.AnimationPriority.Action3, true)
			end

			local startCrashPos = myRoot.Position
			crashRemote = SkillRemote:InvokeServer("Kilo Crash", {
				cf = myRoot.CFrame,
				diff = 15 + (startCrashPos - myRoot.Position).Magnitude / 2,
			})
			didCrash = true

			local fallStart = os.clock()
			local hitResult = nil
			bv.MaxForce = Vector3.zero
			bv.Velocity = Vector3.zero

			while state.alive do
				char, hum, myRoot = getCharacterParts()
				if not (char and hum and hum.Health > 0 and myRoot) then
					break
				end
				if char.Parent ~= workspace:FindFirstChild("PlayerCharacters") and char.Parent ~= workspace then
					break
				end
				if getStamina() <= 0 or (os.clock() - fallStart > 14) or myRoot.Position.Y <= 4 then
					break
				end

				hitResult = raycastWorldFloor(myRoot.Position, 15)
				if hitResult then
					break
				end

				RunService.Stepped:Wait()
			end

			stopTracks(loopTracks)
			loopTracks = nil

			char, hum, myRoot = getCharacterParts()
			if myRoot and hum then
				hum.PlatformStand = false
				bv.Velocity = Vector3.zero
				bv.Parent = nil

				if hitResult then
					pcall(function()
						myRoot.Anchored = true
						local fwd = myRoot.CFrame * CFrame.new(0, 0, -5)
						local norm = (hitResult.Normal == Vector3.zero) and Vector3.new(0, 1, 0) or hitResult.Normal
						local landedCF = CFrame.new(hitResult.Position, hitResult.Position + norm)
							* CFrame.Angles(-math.pi / 2, 0, 0)
							* CFrame.new(0, myRoot.Size.Z * 2.5, 0)
						myRoot.CFrame = landedCF
						local lookCF = CFrame.new(landedCF.Position, Vector3.new(fwd.X, landedCF.Position.Y + 1, fwd.Z))
						if (lookCF.Position - myRoot.Position).Magnitude < 10 then
							myRoot.CFrame = lookCF
						end
					end)

					local crashAnim = KiloCallbacksModule and KiloCallbacksModule:FindFirstChild("crash")
					if crashAnim then
						playAnimObject(char, crashAnim, 1, Enum.AnimationPriority.Action4, false)
					end

					if crashRemote then
						pcall(function()
							crashRemote:FireServer({
								cf = myRoot.CFrame,
								diff = 15 + (startCrashPos - myRoot.Position).Magnitude / 2,
							})
						end)
					end

					task.wait(0.85)
					pcall(function()
						myRoot.Anchored = false
					end)
				elseif crashRemote then
					pcall(function()
						crashRemote:FireServer({
							cf = myRoot.CFrame,
							diff = 15 + (startCrashPos - myRoot.Position).Magnitude / 2,
						})
					end)
				end
			end

			state.kiloCrashCDUntil = workspace:GetServerTimeNow() + crashCD
			pcall(function()
				if type(_G.keysetup) == "table" and type(_G.keysetup.cooldown) == "function" then
					_G.keysetup:cooldown("Kilo Crash", crashCD)
				end
				if type(_G.fw) == "function" then
					_G.fw(crashCD)
				end
			end)
		else
			if floatRemote then
				pcall(function()
					floatRemote:FireServer()
				end)
			end
		end
	end)

	stopTracks(riseTracks)
	stopTracks(loopTracks)
	if floatRemote then
		pcall(function()
			floatRemote:FireServer()
		end)
	end
	if bv then
		pcall(function()
			bv:Destroy()
		end)
	end
	local _, humEnd, rootEnd = getCharacterParts()
	if rootEnd then
		pcall(function()
			rootEnd.Anchored = false
		end)
		zeroMotion(rootEnd)
	end
	if humEnd then
		humEnd.PlatformStand = false
	end
	_G.canuse = true
	state.casting = false

	if not okKilo then
		state.status = "รีเซ็ตสถานะหลังใช้ผล Kilo"
	end

	return didCrash
end

--// UI Construction
local FULL_WIDTH = 320
local FULL_HEIGHT = 468

local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "GPOSantaCyborgXGui"
ScreenGui.ResetOnSpawn = false
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.Parent = guiParent

local Main = Instance.new("Frame")
Main.Name = "Main"
Main.Size = UDim2.fromOffset(FULL_WIDTH, FULL_HEIGHT)
Main.Position = UDim2.new(0.03, 0, 0.16, 0)
Main.BackgroundColor3 = Color3.fromRGB(20, 22, 30)
Main.BorderSizePixel = 0
Main.Active = true
Main.Parent = ScreenGui
Instance.new("UICorner", Main).CornerRadius = UDim.new(0, 10)

local MainStroke = Instance.new("UIStroke")
MainStroke.Color = Color3.fromRGB(68, 130, 255)
MainStroke.Thickness = 1.5
MainStroke.Parent = Main

local Header = Instance.new("Frame")
Header.Size = UDim2.new(1, 0, 0, 36)
Header.BackgroundColor3 = Color3.fromRGB(28, 32, 44)
Header.BorderSizePixel = 0
Header.Parent = Main
Instance.new("UICorner", Header).CornerRadius = UDim.new(0, 10)

local Title = Instance.new("TextLabel")
Title.Size = UDim2.new(1, -68, 1, 0)
Title.Position = UDim2.fromOffset(12, 0)
Title.BackgroundTransparency = 1
Title.Font = Enum.Font.GothamBold
Title.TextSize = 14
Title.TextColor3 = Color3.fromRGB(240, 245, 255)
Title.TextXAlignment = Enum.TextXAlignment.Left
Title.Text = "GPO Santa Cyborg [X] + Kilo [E/Z]"
Title.Parent = Header

local MinBtn = Instance.new("TextButton")
MinBtn.Size = UDim2.fromOffset(24, 24)
MinBtn.Position = UDim2.new(1, -56, 0.5, -12)
MinBtn.BackgroundColor3 = Color3.fromRGB(45, 50, 68)
MinBtn.Font = Enum.Font.GothamBold
MinBtn.TextSize = 14
MinBtn.TextColor3 = Color3.fromRGB(230, 235, 245)
MinBtn.Text = "-"
MinBtn.Parent = Header
Instance.new("UICorner", MinBtn).CornerRadius = UDim.new(0, 6)

local CloseBtn = Instance.new("TextButton")
CloseBtn.Size = UDim2.fromOffset(24, 24)
CloseBtn.Position = UDim2.new(1, -28, 0.5, -12)
CloseBtn.BackgroundColor3 = Color3.fromRGB(190, 55, 65)
CloseBtn.Font = Enum.Font.GothamBold
CloseBtn.TextSize = 13
CloseBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
CloseBtn.Text = "X"
CloseBtn.Parent = Header
Instance.new("UICorner", CloseBtn).CornerRadius = UDim.new(0, 6)

local Body = Instance.new("Frame")
Body.Size = UDim2.new(1, -20, 1, -46)
Body.Position = UDim2.fromOffset(10, 42)
Body.BackgroundTransparency = 1
Body.Parent = Main

local InfoBox = Instance.new("TextLabel")
InfoBox.Size = UDim2.new(1, 0, 0, 86)
InfoBox.BackgroundColor3 = Color3.fromRGB(27, 30, 41)
InfoBox.Font = Enum.Font.Gotham
InfoBox.TextSize = 11
InfoBox.TextColor3 = Color3.fromRGB(215, 224, 240)
InfoBox.TextXAlignment = Enum.TextXAlignment.Left
InfoBox.TextYAlignment = Enum.TextYAlignment.Top
InfoBox.TextWrapped = true
InfoBox.Text = "กำลังโหลดข้อมูล..."
InfoBox.Parent = Body
Instance.new("UICorner", InfoBox).CornerRadius = UDim.new(0, 8)
local infoPad = Instance.new("UIPadding", InfoBox)
infoPad.PaddingTop = UDim.new(0, 6)
infoPad.PaddingLeft = UDim.new(0, 9)
infoPad.PaddingRight = UDim.new(0, 9)

local function makeButton(size, pos, text, textSize)
	local btn = Instance.new("TextButton")
	btn.Size = size
	btn.Position = pos
	btn.BackgroundColor3 = Color3.fromRGB(45, 50, 66)
	btn.Font = Enum.Font.GothamBold
	btn.TextSize = textSize or 12
	btn.TextColor3 = Color3.fromRGB(245, 248, 255)
	btn.Text = text
	btn.Parent = Body
	Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 8)
	return btn
end

local function makeAdjustRow(yPos, labelText)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, 30)
	row.Position = UDim2.fromOffset(0, yPos)
	row.BackgroundColor3 = Color3.fromRGB(27, 30, 41)
	row.Parent = Body
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 8)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -84, 1, 0)
	lbl.Position = UDim2.fromOffset(10, 0)
	lbl.BackgroundTransparency = 1
	lbl.Font = Enum.Font.GothamSemibold
	lbl.TextSize = 12
	lbl.TextColor3 = Color3.fromRGB(220, 230, 245)
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = labelText
	lbl.Parent = row

	local minus = Instance.new("TextButton")
	minus.Size = UDim2.fromOffset(32, 22)
	minus.Position = UDim2.new(1, -72, 0.5, -11)
	minus.BackgroundColor3 = Color3.fromRGB(50, 56, 74)
	minus.Font = Enum.Font.GothamBold
	minus.TextSize = 14
	minus.TextColor3 = Color3.fromRGB(255, 255, 255)
	minus.Text = "-"
	minus.Parent = row
	Instance.new("UICorner", minus).CornerRadius = UDim.new(0, 6)

	local plus = Instance.new("TextButton")
	plus.Size = UDim2.fromOffset(32, 22)
	plus.Position = UDim2.new(1, -36, 0.5, -11)
	plus.BackgroundColor3 = Color3.fromRGB(50, 56, 74)
	plus.Font = Enum.Font.GothamBold
	plus.TextSize = 14
	plus.TextColor3 = Color3.fromRGB(255, 255, 255)
	plus.Text = "+"
	plus.Parent = row
	Instance.new("UICorner", plus).CornerRadius = UDim.new(0, 6)

	return lbl, minus, plus
end

local ToggleMainBtn = makeButton(UDim2.new(1, 0, 0, 32), UDim2.fromOffset(0, 92), "Auto ฟาร์ม Santa [X + Kilo]: OFF", 13)
local ToggleKiloBtn = makeButton(UDim2.new(0.49, 0, 0, 30), UDim2.fromOffset(0, 130), "ใช้ผล Kilo [E->Z]: ON", 12)
local ToggleBusoBtn = makeButton(UDim2.new(0.49, 0, 0, 30), UDim2.new(0.51, 0, 0, 130), "Auto ฮาคิเกาะ: ON", 12)

local ToggleGiftBtn = makeButton(UDim2.new(0.49, 0, 0, 30), UDim2.fromOffset(0, 166), "เดินเก็บกล่อง: ON", 12)
local ToggleReturnBtn = makeButton(UDim2.new(0.49, 0, 0, 30), UDim2.new(0.51, 0, 0, 166), "กลับด้วย [T]: ON", 12)

local ToggleEquipBtn = makeButton(UDim2.new(0.49, 0, 0, 30), UDim2.fromOffset(0, 202), "ถืออัตโนมัติ: ON", 12)
local ToggleDistLeadBtn = makeButton(UDim2.new(0.49, 0, 0, 30), UDim2.new(0.51, 0, 0, 202), "ดักตามระยะ: ON", 12)

local KiloPctLabel, KiloPctMinusBtn, KiloPctPlusBtn = makeAdjustRow(238, "เกณฑ์มานา Kilo E: 90%")
local LeadLabel, LeadMinusBtn, LeadPlusBtn = makeAdjustRow(274, "ดักหน้าพื้นฐาน: 0.35s")
local SpeedLabel, SpeedMinusBtn, SpeedPlusBtn = makeAdjustRow(310, "ความเร็วบิน T กลับจุดยืน: 65")

local ToggleAfkBtn = makeButton(UDim2.new(1, 0, 0, 30), UDim2.fromOffset(0, 348), "Anti-AFK (กันหลุด 20 นาที): ON (0)", 12)

local SetHomeBtn = makeButton(UDim2.new(0.49, 0, 0, 30), UDim2.fromOffset(0, 384), "ตั้งจุดยืนปัจจุบัน", 12)
local GoHomeBtn = makeButton(UDim2.new(0.49, 0, 0, 30), UDim2.new(0.51, 0, 0, 384), "ใช้ T กลับจุดยืน", 12)
SetHomeBtn.BackgroundColor3 = Color3.fromRGB(54, 62, 82)
GoHomeBtn.BackgroundColor3 = Color3.fromRGB(54, 86, 130)

local function refreshButtons()
	ToggleMainBtn.Text = (state.useKiloLoop and "Auto ฟาร์ม [X + Kilo]: " or "Auto ยิง Santa [X]: ") .. (state.enabled and "ON" or "OFF")
	ToggleMainBtn.BackgroundColor3 = state.enabled and Color3.fromRGB(36, 150, 92) or Color3.fromRGB(165, 55, 62)

	ToggleKiloBtn.Text = "ใช้ผล Kilo [E->Z]: " .. (state.useKiloLoop and "ON" or "OFF")
	ToggleKiloBtn.BackgroundColor3 = state.useKiloLoop and Color3.fromRGB(130, 88, 195) or Color3.fromRGB(55, 60, 76)

	ToggleBusoBtn.Text = "Auto ฮาคิเกาะ: " .. (state.autoBuso and "ON" or "OFF")
	ToggleBusoBtn.BackgroundColor3 = state.autoBuso and Color3.fromRGB(35, 135, 130) or Color3.fromRGB(55, 60, 76)

	ToggleGiftBtn.Text = "เดินเก็บกล่อง: " .. (state.autoCollectGifts and "ON" or "OFF")
	ToggleGiftBtn.BackgroundColor3 = state.autoCollectGifts and Color3.fromRGB(48, 128, 175) or Color3.fromRGB(55, 60, 76)

	ToggleReturnBtn.Text = "กลับด้วย [T]: " .. (state.autoReturnHome and "ON" or "OFF")
	ToggleReturnBtn.BackgroundColor3 = state.autoReturnHome and Color3.fromRGB(64, 114, 185) or Color3.fromRGB(55, 60, 76)

	ToggleEquipBtn.Text = "ถืออัตโนมัติ: " .. (state.autoEquip and "ON" or "OFF")
	ToggleEquipBtn.BackgroundColor3 = state.autoEquip and Color3.fromRGB(48, 108, 195) or Color3.fromRGB(55, 60, 76)

	ToggleDistLeadBtn.Text = "ดักตามระยะ: " .. (state.autoDistanceLead and "ON" or "OFF")
	ToggleDistLeadBtn.BackgroundColor3 = state.autoDistanceLead and Color3.fromRGB(48, 108, 195) or Color3.fromRGB(55, 60, 76)

	ToggleAfkBtn.Text = string.format("Anti-AFK (กันหลุด): %s (%d)", state.antiAfk and "ON" or "OFF", state.antiAfkCount)
	ToggleAfkBtn.BackgroundColor3 = state.antiAfk and Color3.fromRGB(42, 130, 88) or Color3.fromRGB(55, 60, 76)

	KiloPctLabel.Text = string.format("เกณฑ์มานา Kilo E: %d%%", state.kiloTargetManaPct)
	local leadTitle = state.autoDistanceLead and "ดักหน้าพื้นฐาน" or "ระยะดักหน้า (Lead)"
	LeadLabel.Text = string.format("%s: %.2fs", leadTitle, state.leadSeconds)
	SpeedLabel.Text = string.format("ความเร็วบิน T กลับจุดยืน: %d", state.flightReturnSpeed)
end
refreshButtons()

-- Anti-AFK pulse helper
local function pulseAntiAfk()
	if not state.antiAfk or not state.alive then
		return false
	end
	local ok = pcall(function()
		if VirtualUser then
			VirtualUser:CaptureController()
			VirtualUser:ClickButton2(Vector2.new())
		end
	end)
	if ok then
		state.antiAfkCount = state.antiAfkCount + 1
		state.lastAfkPulse = os.clock()
		pcall(refreshButtons)
	end
	return ok
end

table.insert(state.connections, lp.Idled:Connect(function()
	pulseAntiAfk()
end))

do
	local dragging = false
	local dragStart, startPos
	table.insert(state.connections, Header.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			startPos = Main.Position
		end
	end))
	table.insert(state.connections, UserInputService.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local delta = input.Position - dragStart
			Main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
		end
	end))
	table.insert(state.connections, UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end))
end

local minimized = false
table.insert(state.connections, MinBtn.MouseButton1Click:Connect(function()
	minimized = not minimized
	Body.Visible = not minimized
	Main.Size = minimized and UDim2.fromOffset(FULL_WIDTH, 36) or UDim2.fromOffset(FULL_WIDTH, FULL_HEIGHT)
	MinBtn.Text = minimized and "+" or "-"
end))

local function cleanup()
	if not state.alive then
		return
	end
	state.alive = false
	state.enabled = false
	state.antiAfk = false
	state.autoBuso = false
	state.autoCollectGifts = false
	state.autoReturnHome = false
	for _, conn in ipairs(state.connections) do
		pcall(function()
			conn:Disconnect()
		end)
	end
	table.clear(state.connections)
	if ScreenGui and ScreenGui.Parent then
		ScreenGui:Destroy()
	end
	if genv._GPO_SANTA_CYBORG_CLEANUP == cleanup then
		genv._GPO_SANTA_CYBORG_CLEANUP = nil
	end
end
genv._GPO_SANTA_CYBORG_CLEANUP = cleanup

table.insert(state.connections, CloseBtn.MouseButton1Click:Connect(cleanup))

table.insert(state.connections, ToggleMainBtn.MouseButton1Click:Connect(function()
	state.enabled = not state.enabled
	state.status = state.enabled and "กำลังเริ่มทำงาน..." or "ปิดอยู่ (พร้อมใช้งาน)"
	refreshButtons()
end))

table.insert(state.connections, ToggleKiloBtn.MouseButton1Click:Connect(function()
	state.useKiloLoop = not state.useKiloLoop
	refreshButtons()
end))

table.insert(state.connections, ToggleBusoBtn.MouseButton1Click:Connect(function()
	state.autoBuso = not state.autoBuso
	refreshButtons()
end))

table.insert(state.connections, ToggleGiftBtn.MouseButton1Click:Connect(function()
	state.autoCollectGifts = not state.autoCollectGifts
	if not state.autoCollectGifts then
		state.pendingGiftCollect = false
	end
	refreshButtons()
end))

table.insert(state.connections, ToggleReturnBtn.MouseButton1Click:Connect(function()
	state.autoReturnHome = not state.autoReturnHome
	refreshButtons()
end))

table.insert(state.connections, ToggleEquipBtn.MouseButton1Click:Connect(function()
	state.autoEquip = not state.autoEquip
	refreshButtons()
end))

table.insert(state.connections, ToggleDistLeadBtn.MouseButton1Click:Connect(function()
	state.autoDistanceLead = not state.autoDistanceLead
	refreshButtons()
end))

table.insert(state.connections, ToggleAfkBtn.MouseButton1Click:Connect(function()
	state.antiAfk = not state.antiAfk
	refreshButtons()
end))

table.insert(state.connections, KiloPctMinusBtn.MouseButton1Click:Connect(function()
	state.kiloTargetManaPct = math.max(10, state.kiloTargetManaPct - 5)
	refreshButtons()
end))

table.insert(state.connections, KiloPctPlusBtn.MouseButton1Click:Connect(function()
	state.kiloTargetManaPct = math.min(95, state.kiloTargetManaPct + 5)
	refreshButtons()
end))

table.insert(state.connections, LeadMinusBtn.MouseButton1Click:Connect(function()
	state.leadSeconds = math.max(0, math.floor((state.leadSeconds - 0.10) * 100 + 0.5) / 100)
	refreshButtons()
end))

table.insert(state.connections, LeadPlusBtn.MouseButton1Click:Connect(function()
	state.leadSeconds = math.min(3.00, math.floor((state.leadSeconds + 0.10) * 100 + 0.5) / 100)
	refreshButtons()
end))

table.insert(state.connections, SpeedMinusBtn.MouseButton1Click:Connect(function()
	state.flightReturnSpeed = math.max(35, state.flightReturnSpeed - 5)
	refreshButtons()
end))

table.insert(state.connections, SpeedPlusBtn.MouseButton1Click:Connect(function()
	state.flightReturnSpeed = math.min(110, state.flightReturnSpeed + 5)
	refreshButtons()
end))

table.insert(state.connections, SetHomeBtn.MouseButton1Click:Connect(function()
	local _, _, root = getCharacterParts()
	if root then
		state.homeCFrame = root.CFrame
		state.status = string.format("ตั้งจุดยืนใหม่แล้ว (%.0f, %.0f, %.0f)", root.Position.X, root.Position.Y, root.Position.Z)
	end
end))

table.insert(state.connections, GoHomeBtn.MouseButton1Click:Connect(function()
	if not state.collecting and not state.returningHome and not state.casting then
		task.spawn(function()
			state.returningHome = true
			pcall(returnToHomeSpot)
			state.returningHome = false
		end)
	elseif state.casting then
		state.status = "รอให้สกิลปัจจุบันจบก่อนกลับจุดยืน..."
	end
end))

-- Passive velocity & UI updater
table.insert(state.connections, RunService.Heartbeat:Connect(function()
	if not state.alive then
		return
	end
	pcall(function()
		local santa = findSantaModel()
		local sr = getSantaRootPart(santa)
		local char, _, myRoot = getCharacterParts()

		local targetLine = "เป้าหมาย: ไม่พบ Santa's Sleigh"
		local leadShow = state.leadSeconds
		if santa and sr then
			local vel = sampleSantaVelocity(santa, sr)
			local dist = myRoot and math.floor((myRoot.Position - sr.Position).Magnitude) or 0
			local hum = santa:FindFirstChildOfClass("Humanoid")
			local hp = hum and math.floor(hum.Health) or 0
			leadShow = getEffectiveLeadSeconds(myRoot, sr)
			targetLine = string.format("Santa ระยะ: %d | เร็ว: %.1f | HP: %d", dist, vel.Magnitude, hp)
		else
			state.lastTarget = nil
		end

		local nowSrv = workspace:GetServerTimeNow()
		local remX = math.max(0, state.cooldownUntil - nowSrv)
		local remT = math.max(0, state.flightCooldownUntil - nowSrv)
		local remZ = math.max(0, state.kiloCrashCDUntil - nowSrv)
		local sCur, sMax = getStamina()
		local sPct = math.floor((sCur / math.max(1, sMax)) * 100 + 0.5)
		local homeDist = myRoot and math.floor((myRoot.Position - state.homeCFrame.Position).Magnitude) or 0
		local busoTag = isBusoActive(char) and "ON" or "OFF"

		InfoBox.Text = string.format(
			"สถานะ: %s\n%s\nLead: %.2fs | กล่อง: %d | จุดยืน: %d | ฮาคิ: %s\nมานา: %d/%d (%d%%) | X:%.0fs T:%.0fs Z:%.0fs",
			state.status,
			targetLine,
			leadShow,
			state.giftsCollectedCount,
			homeDist,
			busoTag,
			math.floor(sCur),
			math.floor(sMax),
			sPct,
			remX,
			remT,
			remZ
		)
	end)
end))

-- Periodic Anti-AFK keepalive (every 240s even before Idled fires)
task.spawn(function()
	while state.alive do
		if state.antiAfk and (os.clock() - state.lastAfkPulse >= 240) then
			pulseAntiAfk()
		end
		task.wait(15)
	end
end)

-- Auto Buso Haki Loop
task.spawn(function()
	while state.alive do
		if state.autoBuso and not state.casting then
			local char = lp.Character
			if char and not isBusoActive(char) then
				pcall(ensureBusoHaki, char)
			end
		end
		task.wait(0.8)
	end
end)

-- Passive Gift Watcher Loop
task.spawn(function()
	while state.alive do
		if state.autoCollectGifts and not state.collecting and not state.returningHome then
			local ok, gifts = pcall(findAvailableGifts)
			if ok and gifts and #gifts > 0 then
				state.pendingGiftCollect = true
				if state.casting then
					while state.casting and state.alive do
						task.wait(0.08)
					end
				end
				if state.alive and state.autoCollectGifts then
					collectAllGiftsAndReturn(0)
				else
					state.pendingGiftCollect = false
				end
			else
				state.pendingGiftCollect = false
			end
		end
		task.wait(0.25)
	end
end)

-- Main Smart Priority Loop:
--   If Kilo [Z] CD is ready -> Kilo [E] to 90% -> Kilo [Z] crash -> Walk collect gifts -> Return via [T]
--   If Kilo [Z] is still on CD -> Fire Cyborg [X] while waiting -> Walk collect gifts -> Return via [T]
task.spawn(function()
	while state.alive do
		if state.enabled and not state.casting and not state.collecting and not state.returningHome and not state.pendingGiftCollect then
			local _, _, root = getCharacterParts()
			if root and state.autoReturnHome and (root.Position - state.homeCFrame.Position).Magnitude > 12 then
				state.returningHome = true
				pcall(returnToHomeSpot)
				state.returningHome = false
			else
				local didAction = false

				if canUseKiloRightNow() then
					local ok, didCrash = pcall(castKiloRiseAndCrash)
					if ok and didCrash == true then
						didAction = true
						if state.alive then
							if state.autoCollectGifts then
								collectAllGiftsAndReturn(1.2)
								while (state.collecting or state.returningHome) and state.alive do
									task.wait(0.1)
								end
							elseif state.autoReturnHome then
								state.returningHome = true
								pcall(returnToHomeSpot)
								state.returningHome = false
							end
						end
					end
				end

				if not didAction and state.enabled and state.alive and not state.casting and not state.collecting and not state.returningHome and not state.pendingGiftCollect then
					local ok, didFireX = pcall(castMissleShowerOnSanta)
					if ok and didFireX and state.alive then
						if state.autoCollectGifts then
							collectAllGiftsAndReturn(1.0)
							while (state.collecting or state.returningHome) and state.alive do
								task.wait(0.1)
							end
						elseif state.autoReturnHome then
							state.returningHome = true
							pcall(returnToHomeSpot)
							state.returningHome = false
						end
					end
				end
			end
		end
		task.wait(0.15)
	end
end)
