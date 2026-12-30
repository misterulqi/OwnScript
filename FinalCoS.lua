----------------------------------------------------------------
-- ulqi | Creatures of Sonaria
-- Single-file hub (Delta, Android). Panel ulqi VD embedded.
--
-- Struktur:
--   1  Services        2  Config
--   3  State           4  Helper          5  Anti-Cheat Control
--   6  Game modules + fitur inti (tween/ESP/keen/loop)
--   7  UI library      8  Combat+Potato   9  Farm/Event/Quest
--   10 Laydown+Eat/Drink                  11 Movement+Status hook
--   12 Status          13 Unload          14 Bootstrap
----------------------------------------------------------------
--!nocheck
--[[ ============================================================
     Creatures of Sonaria — Anti-Cheat Control + Features
     Target : 5233782396 (Sonar)
     Exec   : Delta (butuh getconnections / hookfunction / newcclosure)

     Susunan file:
       1. Services        6. Fitur game
       2. Config          7. UI
       3. State           8. Unload
       4. Helper          9. Bootstrap
       5. Anti-cheat

     AC tidak menghapus proteksi server. Dia mute popup, log pemicu,
     clamp WalkSpeed, kasih grace-window teleport, dan rate-limit remote.
============================================================ ]]

----------------------------------------------------------------
-- 1. SERVICES
----------------------------------------------------------------
local Players      = game:GetService("Players")
local RS           = game:GetService("ReplicatedStorage")
local WS           = game:GetService("Workspace")
local RunService   = game:GetService("RunService")
local HttpService  = game:GetService("HttpService")
local TweenService = game:GetService("TweenService")
local UIS          = game:GetService("UserInputService")

local LP   = Players.LocalPlayer
local genv = (getgenv and getgenv()) or _G

if genv.__CoS_Unload then pcall(genv.__CoS_Unload) end

----------------------------------------------------------------
-- 2. CONFIG
----------------------------------------------------------------
local CFG = {
	AC = {
		Mode          = "log",  -- "silent" | "log" | "strict"
		MutePrompt    = true,
		PurgeGui      = false, -- prompt AC pakai PromptGui generik, purge nama GUI tidak pernah match
		SpeedGuard    = true,
		SpeedMult     = 1.35,
		TeleportGrace = 1.2,
		RateLimit     = true,
		Verbose       = true,
		-- interval minimal per remote; yang tidak terdaftar tidak dibatasi
		Limits = {
			-- Damage/ability TIDAK dibatasi: hook ini global, membatasi
			-- mereka bisa menelan hit/ability sah milik game sendiri.
			BreathToggle           = 0.10,
			HitboxPhysicsSolver    = 0.20,
			SharedSniffRemote      = 0.25,
			FoodPickup             = 0.05,
			PickupResource         = 0.05,
		},
	},

	Features = {
		Stamina    = false,
		Aggro      = false,
		Sheltered  = false,
		Oxygen     = false,
		MushroomEsp = false,
		Keen       = false,
		EspDist    = 1500,
		KeenDist   = 250,
		TweenSpeed = 150,
		InstantTp  = false,
	},
}

local ESP_LIMIT     = 200
local TELEPORT_OFFSET = Vector3.new(0, 4, 0)
local SNAP_DISTANCE   = 6
local TICK_RATE       = 30

----------------------------------------------------------------
-- 3. STATE
----------------------------------------------------------------
local RUNNING = true

local S = {
	-- anti-cheat
	graceUntil  = 0,
	detections  = 0,
	lastPayload = nil,
	muted       = 0,
	hooked      = false,
	fireStamps  = {},
	-- fitur
	tpToken     = 0,
	keenTracked = {},
	savedPos    = nil,
	hitbox = false, hitboxMult = 3,
	potato = false, potatoFx = true, potatoMat = true, potatoTex = false,
	potatoCrowd = true, potatoFog = 300,
	tweenOn = true, tweenMode = "Auto",
	biteSpeed = 1,
	autoLobby = false, autoLobbyPct = 10,
	aerialBoost = false,
	speedOn = false, walkMult = 1, runMult = 1, ambushMult = 1,
	laydown = false, autoEatRemote = false, autoDrinkRemote = false, autoMud = false, eatSatiatedOnly = true, abilityNoCd = false, unlimitedBreath = false, noFog = false, killAura = false, killAuraRadius = 30,
	autoCandy = false, autoShoom = false, autoCurrency = false, autoQuest = false, antiAfk = false,
}

local Conns = {}
local function conn(c) table.insert(Conns, c) return c end

-- Placeholder unload sejak awal: kalau section mana pun error saat
-- load, loop/hook yang sudah jalan tetap bisa dimatikan. Ditimpa
-- unload() lengkap di section 13.
genv.__CoS_Unload = function()
	RUNNING = false
	for _, c in ipairs(Conns) do pcall(function() c:Disconnect() end) end
	table.clear(Conns)
end

----------------------------------------------------------------
-- 4. HELPER
----------------------------------------------------------------
local function log(tag, ...)
	-- Verbose mengatur AC + Loop; Features selalu tampil (umpan balik user)
	if tag ~= "Features" and not CFG.AC.Verbose then return end
	print(("[%s]"):format(tag), ...)
end

local function safe(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then log("AC", "err:", err) end
	return ok
end

local remotesFolder = nil
local remoteCache = {}
local function getRemote(name, timeout)
	if remoteCache[name] and remoteCache[name].Parent then
		return remoteCache[name]
	end
	if not remotesFolder or not remotesFolder.Parent then
		remotesFolder = RS:FindFirstChild("Remotes")
			or (timeout and RS:WaitForChild("Remotes", timeout))
	end
	if not remotesFolder then return nil end
	local remote = remotesFolder:FindFirstChild(name)
		or (timeout and remotesFolder:WaitForChild(name, timeout))
	if remote then remoteCache[name] = remote end
	return remote
end

local fireWarned = {}
local function fire(name, ...)
	local remote = getRemote(name)
	if not remote then
		if not fireWarned[name] then
			fireWarned[name] = true
			warn("[Features] remote tidak ditemukan: " .. name)
		end
		return
	end

	local args = table.pack(...)
	local ok, err = pcall(function()
		remote:FireServer(table.unpack(args, 1, args.n))
	end)
	if not ok and not fireWarned[name] then
		fireWarned[name] = true
		warn("[Features] " .. name .. ": " .. tostring(err))
	end
end

local function resolvePath(path)
	local node = WS
	for segment in string.gmatch(path, "[^/]+") do
		node = node and node:FindFirstChild(segment)
	end
	return node
end

local function childrenOf(path)
	local node = resolvePath(path)
	return node and node:GetChildren() or {}
end

local function posOf(inst)
	if not inst then return nil end
	if inst:IsA("BasePart") then return inst.Position end
	if inst:IsA("Model") then
		local ok, pivot = pcall(function() return inst:GetPivot() end)
		if ok then return pivot.Position end
	end
	local part = inst:FindFirstChildWhichIsA("BasePart", true)
	return part and part.Position
end

local function ownModel()
	-- Karakter creature ada di workspace.Characters, LP.Character
	-- hanya fallback (menu/avatar).
	local chars = WS:FindFirstChild("Characters")
	local model = chars and chars:FindFirstChild(LP.Name)
	return model or LP.Character
end

local function getRoot()
	local char = ownModel()
	if not char then return nil end
	-- PrimaryPart adalah root sebenarnya menurut CharacterController
	-- game; HumanoidRootPart hanya fallback.
	return char.PrimaryPart or char:FindFirstChild("HumanoidRootPart")
end

----------------------------------------------------------------
-- 5. ANTI-CHEAT
----------------------------------------------------------------
local AC = {}
local ACConns = {}
local function acConn(c) table.insert(ACConns, c) return c end
local mutedConns = {}

local function muteSignal(signal)
	if not getconnections then return 0 end
	local muted = 0
	for _, c in ipairs(getconnections(signal)) do
		-- Jangan mute listener kita sendiri (handleDetection)
		if c.Enabled and safe(function() c:Disable() end) then
			muted = muted + 1
			table.insert(mutedConns, c)
		end
	end
	return muted
end

local function restoreMuted()
	for _, c in ipairs(mutedConns) do
		pcall(function() c:Enable() end)
	end
	table.clear(mutedConns)
	S.muted = 0
end

local function encodeValue(value)
	if type(value) ~= "table" then return tostring(value) end
	local ok, json = pcall(HttpService.JSONEncode, HttpService, value)
	return ok and json or "<table>"
end

local function handleDetection(...)
	S.detections = S.detections + 1
	local args = table.pack(...)
	S.lastPayload = args

	if CFG.AC.Mode == "log" or CFG.AC.Mode == "strict" then
		-- payload hanya disimpan sebagai ringkasan, bukan referensi instance
		local parts = {}
		for i = 1, args.n do
			parts[i] = encodeValue(args[i])
		end
		warn(("[AC] DETECTED #%d → %s"):format(S.detections, table.concat(parts, " | ")))
		S.lastPayload = table.concat(parts, " | ")
	end

	if CFG.AC.Mode == "strict" then
		local char = LP.Character
		local hum  = char and char:FindFirstChildOfClass("Humanoid")
		local data = char and char:FindFirstChild("Data")
		if hum and data then
			local base = data:GetAttribute("Speed")
			if typeof(base) == "number" then
				hum.WalkSpeed = base
			end
		end
	end
end

local function installRemoteHook()
	local remote = getRemote("AntiExploitTriggeredRemote", 20)
	if not remote then
		log("AC", "AntiExploitTriggeredRemote tidak muncul, skip.")
		return
	end

	if CFG.AC.MutePrompt then
		S.muted = muteSignal(remote.OnClientEvent)
		log("AC", ("muted %d listener prompt"):format(S.muted))
	end

	acConn(remote.OnClientEvent:Connect(handleDetection))
end

local function isGuiPattern(name)
	local lower = name:lower()
	return lower:find("antiexploit") or lower:find("anti_exploit") or lower:find("anticheat")
end

local function purgeGui()
	local pg = LP:FindFirstChild("PlayerGui")
	if not pg then return end
	for _, gui in ipairs(pg:GetChildren()) do
		if isGuiPattern(gui.Name) then
			safe(function() gui:Destroy() end)
			log("AC", "gui purged:", gui.Name)
		end
	end
end

local function watchGui()
	local pg = LP:WaitForChild("PlayerGui", 15)
	if not pg then return end
	acConn(pg.ChildAdded:Connect(function(gui)
		if not CFG.AC.PurgeGui or not isGuiPattern(gui.Name) then return end
		task.defer(function()
			safe(function() gui:Destroy() end)
			log("AC", "gui purged (live):", gui.Name)
		end)
	end))
end

local guardLastAt = 0
local function guardStep()
	if not CFG.AC.SpeedGuard then return end
	local now = os.clock()
	if now - guardLastAt < 0.15 then return end -- throttle, bukan tiap frame
	guardLastAt = now
	if now < S.graceUntil then return end

	local char = ownModel()
	if not char then return end

	local hum  = char:FindFirstChildOfClass("Humanoid")
	local data = char:FindFirstChild("Data")
	if not hum or not data then return end

	-- Cap terhadap kecepatan tertinggi yang sah (sprint bisa jauh di
	-- atas Speed jalan), bukan Speed jalan saja.
	local base = data:GetAttribute("Speed")
	local sprint = data:GetAttribute("SprintSpeed")
	if typeof(sprint) == "number" and sprint > 0 then
		base = math.max(typeof(base) == "number" and base or 0, sprint)
	end
	if typeof(base) ~= "number" or base <= 0 then return end

	local cap = base * CFG.AC.SpeedMult
	if hum.WalkSpeed > cap then
		hum.WalkSpeed = cap
	end
end

function AC.grace(seconds)
	S.graceUntil = os.clock() + (seconds or CFG.AC.TeleportGrace)
end

function AC.tp(target, grace)
	AC.grace(grace)

	local root = getRoot()
	if not root then
		S.graceUntil = 0
		return false
	end

	local pos = typeof(target) == "CFrame" and target.Position or target
	if typeof(pos) ~= "Vector3" then return false end

	local dest = pos + Vector3.new(0, 3, 0)
	root.CFrame = CFrame.new(dest) * (root.CFrame - root.CFrame.Position)
	root.AssemblyLinearVelocity = Vector3.zero
	return true
end

function AC.smoothTp(target, seconds)
	seconds = math.max(seconds or 0.6, 0.05)
	AC.grace(seconds + 0.5)

	local root = getRoot()
	local pos  = typeof(target) == "CFrame" and target.Position or target
	if not root or typeof(pos) ~= "Vector3" then return end

	local from = root.CFrame
	local dest = CFrame.new(pos + Vector3.new(0, 3, 0))
		* (from - from.Position)
	local started = os.clock()

	local connection
	connection = conn(RunService.Heartbeat:Connect(function()
		if not RUNNING or not root.Parent then
			connection:Disconnect()
			return
		end
		local alpha = math.clamp((os.clock() - started) / seconds, 0, 1)
		local ease  = alpha * alpha * (3 - 2 * alpha)
		local ok = pcall(function()
			root.CFrame = from:Lerp(dest, ease)
		end)
		if not ok or alpha >= 1 then
			connection:Disconnect()
			if ok then root.AssemblyLinearVelocity = Vector3.zero end
		end
	end))
end

local function installRateLimit()
	-- State bersama antar-execute: hook dipasang sekali, config/stamp
	-- selalu dibaca dari tabel ini yang diperbarui tiap execute.
	local shared = genv.__CoS_RateState
	if not shared then
		shared = { enabled = true, limits = {}, stamps = {} }
		genv.__CoS_RateState = shared
	end
	shared.enabled = CFG.AC.RateLimit
	shared.limits = CFG.AC.Limits
	if genv.__CoS_RateHooked then
		S.hooked = true
		return
	end
	if not (getrawmetatable and hookfunction and newcclosure) then
		log("AC", "executor tanpa hookfunction, rate limit off.")
		return
	end

	local ok = pcall(function()
		local sample = Instance.new("RemoteEvent")
		local meta = getrawmetatable(sample)
		local index = meta and meta.__index
		-- Di banyak executor __index adalah function, bukan table:
		-- mengakses index.FireServer di situ melempar error.
		if type(index) ~= "table" or type(index.FireServer) ~= "function" then
			sample:Destroy()
			error("metatable __index bukan table")
		end
		local oldFire = index.FireServer
		local oldInvoke = index.InvokeServer
		sample:Destroy()

		hookfunction(oldFire, newcclosure(function(self, ...)
			if shared.enabled then
				local limit = shared.limits[self.Name]
				if limit then
					local now = os.clock()
					if now - (shared.stamps[self] or 0) < limit then return end
					shared.stamps[self] = now
				end
			end
			return oldFire(self, ...)
		end))

		if type(oldInvoke) == "function" then
			hookfunction(oldInvoke, newcclosure(function(self, ...)
				if shared.enabled then
					local limit = shared.limits[self.Name]
					if limit then
						-- Stamp ditulis SEBELUM wait, supaya thread
						-- yang menunggu tidak fire bersamaan (burst).
						local now = os.clock()
						local wait = limit - (now - (shared.stamps[self] or 0))
						shared.stamps[self] = now + math.max(wait, 0)
						if wait > 0 then task.wait(wait) end
					end
				end
				return oldInvoke(self, ...)
			end))
		end
	end)
	if ok then
		genv.__CoS_RateHooked = true
		S.hooked = true
	else
		log("AC", "rate limit hook gagal dipasang, fitur lain tetap jalan.")
	end
end

function AC.enable()
	if S.acEnabled then return end -- idempoten, tidak menggandakan koneksi
	S.acEnabled = true
	safe(installRemoteHook)
	if CFG.AC.PurgeGui then
		purgeGui()
		watchGui()
	end
	if CFG.AC.RateLimit then
		safe(installRateLimit)
	end
	acConn(RunService.Heartbeat:Connect(guardStep))
	log("AC", "aktif — mode:", CFG.AC.Mode)
end

function AC.disable()
	-- Hanya koneksi AC sendiri; Conns global milik fitur/UI tidak disentuh.
	for _, c in ipairs(ACConns) do
		safe(function() c:Disconnect() end)
	end
	table.clear(ACConns)
	restoreMuted()
	if genv.__CoS_RateState then
		genv.__CoS_RateState.enabled = false
	end
	S.acEnabled = false
	log("AC", "nonaktif")
end

function AC.scan()
	local remote = getRemote("AntiExploitTriggeredRemote", 5)
	if not remote then
		warn("[AC] remote tidak ditemukan.")
		return
	end
	if not getconnections then
		warn("[AC] getconnections tidak tersedia.")
		return
	end
	local list = getconnections(remote.OnClientEvent)
	print(("[AC] %d listener terpasang"):format(#list))
	for i, c in ipairs(list) do
		print(("  [%d] enabled=%s fn=%s"):format(i, tostring(c.Enabled), tostring(c.Function)))
	end
end

----------------------------------------------------------------
-- 6. GAME MODULES + FITUR
----------------------------------------------------------------
local Sonar, OverheadHealthbar, GuiUtils, WorldspaceGuiUtils, OverheadGuiAsset

task.spawn(function()
	-- Retry sampai siap: execute terlalu awal tidak boleh membuat
	-- ownCharacter()/canFly() nil selamanya.
	local deadline = os.clock() + 60
	while RUNNING and os.clock() < deadline do
		local ok, err = pcall(function()
			if not Sonar then
				Sonar = require(RS:WaitForChild("Sonar", 10))
			end
			OverheadHealthbar  = OverheadHealthbar or Sonar("OverheadHealthbar")
			GuiUtils           = GuiUtils or Sonar("GuiUtils")
			WorldspaceGuiUtils = WorldspaceGuiUtils or Sonar("WorldspaceGuiUtils")
			OverheadGuiAsset   = OverheadGuiAsset
				or Sonar("StorageUtils").GetAsset("Billboards", "OverheadGui")()
		end)
		if ok then
			log("Features", "game modules: ready")
			return
		end
		log("Features", "game modules belum siap, retry:", tostring(err))
		task.wait(2)
	end
	log("Features", "game modules gagal dimuat setelah 60 detik")
end)

local function ownCharacter()
	if not Sonar then return nil end
	local ok, char = pcall(function()
		return Sonar("PlayerWrapper"):GetClient():GetCurrentCharacter()
	end)
	return ok and char or nil
end

-- pile yang sudah diambil modelnya tetap ada (nunggu respawn),
-- jadi blacklist Id-nya supaya tidak jadi target terdekat terus
local shoomDone = {}
local shoomKnown = {}
local shoomCache, shoomCacheAt = nil, 0
local function shoomKey(model)
	return tostring(model:GetAttribute("Region")) .. "/"
		.. tostring(model:GetAttribute("Id"))
end

local function shoomPiles()
	-- Cache 1 detik: ESP (1,5s) + farm (0,5s) tidak perlu scan ulang
	-- GetDescendants tiap panggilan.
	if shoomCache and os.clock() - shoomCacheAt < 1 then
		return shoomCache
	end
	local out  = {}
	local root = resolvePath("Interactions/ShoomPiles")
	if not root then
		shoomCache, shoomCacheAt = out, os.clock()
		return out
	end

	for _, model in ipairs(root:GetDescendants()) do
		local id = model:GetAttribute("Id")
		local region = model:GetAttribute("Region")
		if id ~= nil and region then
			local key = tostring(region) .. "/" .. tostring(id)
			if not (shoomDone[key]
				and os.clock() - shoomDone[key] < 600) then
				local position = posOf(model)
				if position then
					local label = tostring(model:GetAttribute("Rarity") or "")
						.. " Shoom (" .. tostring(region) .. ")"
					shoomKnown[key] = {
						inst = model, pos = position,
						region = region, id = id,
						isEvent = model:GetAttribute("IsEvent"),
						label = label,
					}
					table.insert(out, {
						inst  = model,
						pos   = position,
						label = label,
						key   = key,
					})
				end
			end
		end
	end
	-- Buang referensi instance yang sudah hancur dari ingatan
	-- (posisi/label tetap disimpan untuk target farm jarak jauh).
	for _, entry in pairs(shoomKnown) do
		if entry.inst and not entry.inst.Parent then
			entry.inst = nil
		end
	end
	shoomCache, shoomCacheAt = out, os.clock()
	return out
end

local function instantLobby()
	-- Jalur langsung: SaveSelectionClient.Return(true) adalah fungsi yang
	-- dipanggil HUDGui setelah timer 10 detik habis. Cara lama (set
	-- Constants.NextReturnToMenu ke masa lalu) gampang dibatalkan game:
	-- HUDGui menghapusnya begitu kamu bergerak (MovingSignal) atau kena
	-- hit (LastHit berubah) sebelum tick 0,25 detiknya jalan -- persis
	-- kondisi HP rendah, jadi auto lobby kemarin diam saja.
	if Sonar then
		local ok, done = pcall(function()
			return Sonar("SaveSelectionClient").Return(true)
		end)
		if ok and done then
			log("Features", "instant lobby sent (Return langsung)")
			return true
		end
		-- Return menolak (Transitioning/AttemptingToSpawn): JANGAN
		-- langsung tembak jalur lain di tick yang sama. Auto lobby
		-- akan mencoba lagi 1 detik kemudian; tombol manual cukup
		-- ditekan ulang. SelfDespawn hanya kalau Sonar tidak ada.
		log("Features", "instant lobby ditolak, coba lagi sebentar")
		return false
	end
	fire("SelfDespawn")
	log("Features", "SelfDespawn sent (fallback)")
	return false
end


-- Tween = natural flight, flying species only.
-- Uses the game's own Fly(true) so wings flap and flight physics/
-- animation are real; we only steer velocity toward the target.
-- Non-fliers: Go falls back to plain teleport.
local function canFly()
	local char = ownCharacter()
	if not char then return false end
	if char.CanFly ~= nil then return char.CanFly == true end
	local ok, v = pcall(function()
		return char.CharacterData:GetCached("Flier")
	end)
	return ok and v == true
end
local function teleportTo(position, label)
	local root = getRoot()
	if not root or not position then
		log("Features", "teleport: tanpa karakter/target")
		return
	end
	local destination = position + TELEPORT_OFFSET
	local distance = (destination - root.Position).Magnitude

	if not S.tweenOn or not canFly() then
		S.tpToken = S.tpToken + 1
		AC.grace()
		root.CFrame = CFrame.new(destination)
		root.AssemblyLinearVelocity = Vector3.zero
		log("Features", "teleported to " .. (label or "?")
			.. (S.tweenOn and " (species tidak bisa terbang)" or ""))
		return
	end

	S.tpToken = S.tpToken + 1
	local token = S.tpToken
	AC.grace(distance / CFG.Features.TweenSpeed + 3)
	log("Features", "terbang ke " .. (label or "?") .. "...")

	task.spawn(function()
		local char = ownCharacter()
		-- real takeoff (wings, animation, stamina cost as normal)
		if char and not char.Flying then
			pcall(function() char:Fly(true) end)
			task.wait(0.6)
		end
		local cruiseY = math.max(root.Position.Y, destination.Y) + 50
		local lastPos, stallTime = nil, 0
		local lift = 0
		local lastFlyTry = 0
		local deadline = tick() + distance / math.max(CFG.Features.TweenSpeed, 20) + 30

		while token == S.tpToken and RUNNING and S.tweenOn do
			local r = getRoot()
			local c = ownCharacter()
			if not r or not c then return end
			if tick() > deadline then
				log("Features", "tween timeout, berhenti")
				if r then r.AssemblyLinearVelocity = Vector3.zero end
				if c.Flying then pcall(function() c:Fly(false) end) end
				return
			end
			if not c.Flying and tick() - lastFlyTry > 2 then
				lastFlyTry = tick()
				pcall(function() c:Fly(true) end)
			end

			local delta = destination - r.Position
			local flatDist = Vector3.new(delta.X, 0, delta.Z).Magnitude
			if delta.Magnitude < SNAP_DISTANCE + 4 then
				r.AssemblyLinearVelocity = Vector3.zero
				pcall(function() c:Fly(false) end)
				AC.grace()
				log("Features", "mendarat: " .. (label or "?"))
				return
			end
			if lastPos and (r.Position - lastPos).Magnitude < 0.5 then
				stallTime = stallTime + 1 / TICK_RATE
				if stallTime > 0.8 then
					stallTime = 0
					lift = math.min(lift + 30, 150)
				end
			else
				stallTime = 0
			end
			lastPos = r.Position

			-- waypoint: climb to cruise, travel, descend near target
			local targetY = flatDist > 70 and (cruiseY + lift)
				or destination.Y
			local goal = Vector3.new(destination.X, targetY, destination.Z)
			local toGoal = goal - r.Position
			local speed = CFG.Features.TweenSpeed
			local vel = toGoal.Magnitude > 0.5
				and toGoal.Unit * math.min(speed, toGoal.Magnitude * 2)
				or Vector3.zero
			r.AssemblyLinearVelocity = vel
			if vel.Magnitude > 1 then
				r.CFrame = CFrame.lookAt(r.Position,
					r.Position + Vector3.new(vel.X, vel.Y * 0.6, vel.Z))
			end
			task.wait(1 / TICK_RATE)
		end
		-- Hanya cleanup kalau loop ini masih pemilik token terbaru.
		-- Kalau teleport baru sudah dimulai, loop lama tidak boleh
		-- menolkan velocity / mematikan Fly penerbangan baru.
		if token == S.tpToken then
			local c = ownCharacter()
			local r = getRoot()
			if r then r.AssemblyLinearVelocity = Vector3.zero end
			if c and c.Flying then pcall(function() c:Fly(false) end) end
			log("Features", "tween stopped")
		end
	end)
end

----------------------------------------------------------------
-- 6b. ESP
----------------------------------------------------------------
local overlayParent
if gethui then pcall(function() overlayParent = gethui() end) end
if not overlayParent then
	pcall(function() overlayParent = game:GetService("CoreGui") end)
end

local Overlay = Instance.new("ScreenGui")
Overlay.Name = "CoS_Features_Overlay"
Overlay.ResetOnSpawn = false
Overlay.IgnoreGuiInset = true
local parented = overlayParent and pcall(function() Overlay.Parent = overlayParent end)
if not parented or not Overlay.Parent then
	Overlay.Parent = LP:WaitForChild("PlayerGui")
end

local EspFolder = Instance.new("Folder")
EspFolder.Name = "ESP"
EspFolder.Parent = Overlay

local espPool = {} -- [key] = {bb, lbl}
local function renderEsp()
	if not CFG.Features.MushroomEsp then
		for _, entry in pairs(espPool) do
			entry.bb.Enabled = false
		end
		return
	end

	local root = getRoot()
	local entries = {}
	for _, entry in ipairs(shoomPiles()) do
		local distance = root and (root.Position - entry.pos).Magnitude
			or math.huge
		if distance <= CFG.Features.EspDist then
			table.insert(entries, { entry = entry, distance = distance })
		end
	end
	table.sort(entries, function(a, b) return a.distance < b.distance end)

	local seen = {}
	for i, item in ipairs(entries) do
		if i > ESP_LIMIT then break end
		local entry = item.entry
		local key = entry.key or entry.label
		seen[key] = true
		local pooled = espPool[key]
		if not pooled then
			local bb = Instance.new("BillboardGui")
			bb.Size = UDim2.new(0, 170, 0, 36)
			bb.AlwaysOnTop = true
			bb.Parent = EspFolder
			local lbl = Instance.new("TextLabel")
			lbl.Size = UDim2.new(1, 0, 1, 0)
			lbl.BackgroundTransparency = 1
			lbl.TextColor3 = Color3.fromRGB(255, 215, 90)
			lbl.Font = Enum.Font.GothamBold
			lbl.TextSize = 12
			lbl.TextStrokeTransparency = 0.4
			lbl.Parent = bb
			pooled = { bb = bb, lbl = lbl }
			espPool[key] = pooled
		end
		pooled.bb.MaxDistance = CFG.Features.EspDist
		pooled.bb.Adornee = entry.inst and (entry.inst:IsA("BasePart")
			and entry.inst
			or entry.inst:FindFirstChildWhichIsA("BasePart", true))
		pooled.bb.Enabled = pooled.bb.Adornee ~= nil
		pooled.lbl.Text = entry.label .. "\n"
			.. math.floor(item.distance) .. " stud"
	end
	for key, pooled in pairs(espPool) do
		if not seen[key] then
			pooled.bb.Enabled = false
		end
	end
end

----------------------------------------------------------------
-- 6c. KEEN OBSERVER
----------------------------------------------------------------
local function keenRemove(model)
	local entry = S.keenTracked[model]
	if not entry then return end
	S.keenTracked[model] = nil
	if WorldspaceGuiUtils and entry.gui then
		pcall(function()
			if WorldspaceGuiUtils.RemoveWorldspaceGui then
				WorldspaceGuiUtils.RemoveWorldspaceGui(entry.gui)
			end
		end)
	end
	if entry.healthbar then pcall(function() entry.healthbar:Destroy() end) end
	if entry.gui then entry.gui:Destroy() end
end

local function keenClear()
	for model in pairs(S.keenTracked) do
		keenRemove(model)
	end
end

local function keenAttach(model)
	if not OverheadGuiAsset or not OverheadHealthbar then return end
	local player = Players:FindFirstChild(model.Name)
	local isNpc  = string.match(model.Name, "^NPC%-") ~= nil
	if not player and not isNpc then return end

	local gui = OverheadGuiAsset:Clone()
	gui.Name = model.Name .. "KeenObserverUI"
	gui.MaxDistance = CFG.Features.KeenDist
	gui.Enabled = true

	local okParent = GuiUtils and pcall(function()
		GuiUtils.ParentToWorkspaceGui(gui)
	end)
	if not okParent or not gui.Parent then
		gui.Parent = Overlay
	end
	if WorldspaceGuiUtils then
		pcall(function() WorldspaceGuiUtils.AddWorldspaceGui(gui) end)
	end
	gui.Adornee = model

	local ok, healthbar = pcall(function()
		return OverheadHealthbar.new(player, gui.Health, model)
	end)
	if ok then
		S.keenTracked[model] = { gui = gui, healthbar = healthbar }
	else
		gui:Destroy()
	end
end

local function keenStep()
	if not CFG.Features.Keen then
		if next(S.keenTracked) then keenClear() end
		return
	end
	if not (OverheadHealthbar and OverheadGuiAsset) then return end

	local root = getRoot()
	local chars = WS:FindFirstChild("Characters")
	if chars and root then
		for _, model in ipairs(chars:GetChildren()) do
			if model:IsA("Model") and model.Name ~= LP.Name
				and not S.keenTracked[model] then
				-- Hanya attach yang dalam jarak; MaxDistance saja
				-- tidak menghentikan koneksi healthbar per pemain.
				local pos = posOf(model)
				if pos and (pos - root.Position).Magnitude
					<= CFG.Features.KeenDist then
					keenAttach(model)
				end
			end
		end
	end

	for model in pairs(S.keenTracked) do
		local pos = model.Parent and posOf(model)
		if not model.Parent or (root and pos
			and (pos - root.Position).Magnitude
				> CFG.Features.KeenDist * 1.2) then
			keenRemove(model)
		end
	end
end

----------------------------------------------------------------

-- 6d. MAIN LOOP (stamina/sheltered/oxygen/aggro)
----------------------------------------------------------------
local function startLoop(interval, body)
	task.spawn(function()
		local lastErrAt = 0
		while RUNNING do
			local ok, err = pcall(body)
			if not ok then
				if os.clock() - lastErrAt > 10 then
					lastErrAt = os.clock()
					log("Loop", "error: " .. tostring(err))
				end
				task.wait(2)
			end
			task.wait(interval)
		end
	end)
end

-- Auto lobby: HP di bawah ambang -> lobby otomatis.
-- Percobaan yang gagal TIDAK dikunci selamanya: selama HP masih di
-- bawah ambang, dicoba lagi tiap 1 detik. Versi kemarin sekali gagal
-- (timer dibatalkan gerakan/hit) langsung berhenti total.
local autoLobbyTryAt = 0
local autoLobbyLogAt = 0
local function readHpPct()
	local ok, pct, hp = pcall(function()
		local char = ownCharacter()
		local data = char and char.CharacterData
		if data then
			local ratio = data:GetHealthRatio()
			-- GetWithModifiers("Health") adalah stat maksimum, bukan
			-- HP saat ini. HP aktual = ratio x max.
			local maxHealth = data:GetWithModifiers("Health")
			if type(ratio) == "number" and type(maxHealth) == "number" then
				return ratio * 100, ratio * maxHealth
			end
		end
		return nil
	end)
	if ok and pct then return pct, hp end
	local model = LP.Character
		or (WS:FindFirstChild("Characters")
			and WS.Characters:FindFirstChild(LP.Name))
	local hum = model and model:FindFirstChildOfClass("Humanoid")
	if hum and hum.MaxHealth > 0 then
		return hum.Health / hum.MaxHealth * 100, hum.Health
	end
	return nil
end
startLoop(0.5, function()
	if not S.autoLobby then
		autoLobbyTryAt = 0
		return
	end
	local pct, hp = readHpPct()
	if not pct then
		if os.clock() - autoLobbyLogAt > 5 then
			autoLobbyLogAt = os.clock()
			log("Features", "auto lobby: HP tidak terbaca")
		end
		return
	end
	if os.clock() - autoLobbyLogAt > 5 then
		autoLobbyLogAt = os.clock()
		log("Features", string.format("auto lobby: HP %.1f%% (ambang %d%%)",
			pct, S.autoLobbyPct))
	end
	if pct <= S.autoLobbyPct and hp > 0
		and os.clock() - autoLobbyTryAt >= 1 then
		autoLobbyTryAt = os.clock()
		log("Features", string.format("HP %.1f%%, auto lobby!", pct))
		instantLobby()
	end
end)

-- Aggro effect = ailment "Aggression" (Damage x1.25, stamina regen
-- x0.5). Real flow: Pose("Aggression", true), hold the pose state
-- for ActionToAilmentMap.Aggression = 10s, then the client fires
-- StateAilment("Aggression") and the server grants the ailment.
-- We run the real pose, kill only the animation track (state must
-- stay "Aggression"), report the ailment, and re-check every 2s.
-- No spam loops: one activation per ~12s at most.
local AggroStatusObj
local aggroLockedChar = nil
local aggroPendingUntil = 0
local aggroToken = 0
local function aggroStack()
	local model = LP.Character
		or (WS:FindFirstChild("Characters")
			and WS.Characters:FindFirstChild(LP.Name))
	local ailments = model and model:FindFirstChild("Ailments")
	return ailments and ailments:GetAttribute("Aggression")
end
local function aggroActivate()
	local char = ownCharacter()
	if not char then return end
	aggroToken = aggroToken + 1
	local token = aggroToken
	aggroPendingUntil = tick() + 12
	if char ~= aggroLockedChar then
		aggroLockedChar = char
		char._reportPose = function() end
	end
	pcall(function() char:Pose("Aggression", true) end)
	-- skip the long animation, keep State == "Aggression"
	pcall(function()
		local track = char.AnimationTracks
			and char.AnimationTracks["Aggression"]
		if track then track:Stop(0) end
	end)
	char.State = "Aggression"
	char.ActivePose = "Aggression"
	char._reportedPose = "Aggression"
	char.Posing = nil
	fire("Pose", "Aggression")
	-- try immediate report; if server enforces the 10s hold,
	-- the delayed report below is the one that lands
	fire("StateAilment", "Aggression")
	task.delay(10.3, function()
		if RUNNING and token == aggroToken
			and CFG.Features.Aggro and not aggroStack() then
			local c = ownCharacter()
			if c then c.State = "Aggression" end
			fire("Pose", "Aggression")
			fire("StateAilment", "Aggression")
		end
	end)
end
local function aggroRelease()
	aggroToken = aggroToken + 1 -- batalkan delayed report yang pending
	-- Pulihkan karakter yang dikunci, bukan karakter saat ini
	-- (bisa sudah berganti).
	local char = aggroLockedChar or ownCharacter()
	if char then
		pcall(function()
			char._reportPose = nil
			char.Posing = nil
			char._reportedPose = nil
		end)
	end
	aggroLockedChar = nil
	aggroPendingUntil = 0
	fire("Pose", nil)
end

startLoop(2, function()
	if CFG.Features.Aggro and not aggroStack()
		and tick() >= aggroPendingUntil then
		aggroActivate()
	end
end)
local shelteredLastAt = 0
startLoop(1, function()
	if CFG.Features.Sheltered
		and os.clock() - shelteredLastAt >= 5 then
		shelteredLastAt = os.clock()
		fire("Sheltered", true)
	end
	if AggroStatusObj then
		local stack = aggroStack()
		pcall(function()
			AggroStatusObj:Set(stack
				and ("Aggro effect: ACTIVE (stack " .. tostring(stack)
					.. ", damage x1.25)")
				or "Aggro effect: not active yet")
		end)
	end
end)

startLoop(0.4, function()
	local char = ownCharacter()
	if not char then return end
	if CFG.Features.Stamina and char.StaminaTracker then
		pcall(function() char.StaminaTracker:Increment(999) end)
	end
	if CFG.Features.Oxygen and char.OxygenTracker then
		pcall(function() char.OxygenTracker:Reset() end)
	end
end)

startLoop(1.5, renderEsp)
startLoop(1, keenStep)

----------------------------------------------------------------
-- 7. UI LIBRARY (panel ulqi VD embedded)
----------------------------------------------------------------
----------------------------------------------------------------
-- 7. UI LIBRARY (panel ulqi VD + adapter API lama)
-- Fitur di bawah tetap memakai API Window/Tab/Section yang sama;
-- adapter ini menerjemahkannya ke panel VD (UI.*) supaya logika
-- fitur tidak berubah. Pill/dock VD sudah bisa digeser.
----------------------------------------------------------------
_G.UlqiScript = _G.UlqiScript or {}

local UI
-- ============================================================
-- ULQI PANEL (default panel, extracted from vd_0.lua section 2)
-- ============================================================
do
	local function _run()
		if not game:IsLoaded() then
			game.Loaded:Wait()
		end
		local Players = game:GetService("Players")
		local player = Players.LocalPlayer or Players.PlayerAdded:Wait()
		local TweenService = game:GetService("TweenService")
		local UserInputService = game:GetService("UserInputService")
		local RunService = game:GetService("RunService")
		local COLORS = {
			glassPrimary = Color3.fromRGB(10, 15, 28),
			glassSurface = Color3.fromRGB(13, 20, 35),
			glassCard = Color3.fromRGB(18, 28, 47),
			glassHover = Color3.fromRGB(25, 39, 61),
			glassActive = Color3.fromRGB(24, 47, 68),
			accentCyan = Color3.fromRGB(56, 205, 240),
			accentViolet = Color3.fromRGB(155, 137, 255),
			accentBlend = Color3.fromRGB(98, 164, 248),
			accentGlow = Color3.fromRGB(56, 205, 240),
			accentMuted = Color3.fromRGB(52, 69, 91),
			toggleOn = Color3.fromRGB(56, 205, 240),
			toggleOff = Color3.fromRGB(52, 61, 79),
			textPrimary = Color3.fromRGB(228, 234, 246),
			textSecondary = Color3.fromRGB(186, 200, 220),
			textMuted = Color3.fromRGB(155, 174, 198),
			textWhite = Color3.fromRGB(246, 249, 255),
			borderGlass = Color3.fromRGB(64, 77, 100),
			borderGlow = Color3.fromRGB(74, 111, 139),
			dangerRed = Color3.fromRGB(255, 110, 126),
			successGreen = Color3.fromRGB(92, 219, 166),
			shadow = Color3.fromRGB(3, 5, 10),
		}
		local FONTS = {
			Body = Enum.Font.BuilderSansMedium,
			Heading = Enum.Font.BuilderSansBold,
			Regular = Enum.Font.BuilderSans,
			Mono = Enum.Font.RobotoMono,
		}
		local CONTEXT = { Game = "Current experience" }
		local APPEARANCE = {
			Version = 1,
			Theme = "Ulqi",
			Accent = "",
			Secondary = "",
			Background = "",
			Wallpaper = "Silk",
			Image = "",
			ImageOpacity = 24,
			PanelOpacity = 94,
			Roundness = 16,
			Font = "Builder Sans",
			Motion = true,
		}
		local themeBindings = {}
		local themeColorRoles = {}
		local themePalette = table.clone(COLORS)
		local refreshPageTheme = function() end
		local function refreshThemeColorRoles()
			themeColorRoles = {}
			themePalette = table.clone(COLORS)
			for _, token in ipairs({
				"glassPrimary",
				"glassSurface",
				"glassCard",
				"glassHover",
				"glassActive",
				"accentCyan",
				"accentViolet",
				"accentBlend",
				"accentMuted",
				"toggleOff",
				"textPrimary",
				"textSecondary",
				"textMuted",
				"textWhite",
				"borderGlass",
				"borderGlow",
				"dangerRed",
				"successGreen",
				"shadow",
			}) do
				local key = tostring(COLORS[token])
				if not themeColorRoles[key] then
					themeColorRoles[key] = token
				end
			end
		end
		refreshThemeColorRoles()
		local paintThemeObject = function() end
		local function fixedPalette(object)
			local parent = object
			while parent do
				if parent:GetAttribute("FixedPalette") then
					return true
				end
				parent = parent.Parent
			end
			return false
		end
		local function bindTheme(object, roles, paletteColors)
			local binding = themeBindings[object]
			if not binding then
				if fixedPalette(object) then
					return
				end
				binding = { Properties = {} }
				local properties = binding.Properties
				binding.IsGui = object:IsA("GuiObject")
				if binding.IsGui then
					table.insert(properties, "BackgroundColor3")
				end
				if object:IsA("TextLabel") or object:IsA("TextButton") or object:IsA("TextBox") then
					table.insert(properties, "TextColor3")
					if object:IsA("TextBox") then
						table.insert(properties, "PlaceholderColor3")
					end
					local currentFont = object.Font
					for name, font in pairs(FONTS) do
						if currentFont == font then
							binding.Font = name
							break
						end
					end
				end
				if object:IsA("ImageLabel") or object:IsA("ImageButton") then
					table.insert(properties, "ImageColor3")
				end
				if object:IsA("UIStroke") then
					table.insert(properties, "Color")
				end
				if object:IsA("ScrollingFrame") then
					table.insert(properties, "ScrollBarImageColor3")
				end
			elseif object:GetAttribute("FixedPalette") then
				themeBindings[object] = nil
				return
			end
			local properties = binding.Properties
			if not roles and binding.Font then
				local currentFont = object.Font
				for name, font in pairs(FONTS) do
					if currentFont == font then
						binding.Font = name
						break
					end
				end
			end
			roles = roles or themeColorRoles
			paletteColors = paletteColors or themePalette
			for _, property in ipairs(properties) do
				local value = object[property]
				local token = roles[tostring(value)]
				if token and value == paletteColors[token] then
					binding[property] = token
				elseif themeColorRoles[tostring(value)] and value == COLORS[themeColorRoles[tostring(value)]] then
					binding[property] = themeColorRoles[tostring(value)]
				end
			end
			if binding.IsGui and binding.BaseTransparency == nil then
				binding.BaseTransparency = object.BackgroundTransparency
			end
			if not binding.Initialized and object:IsA("UICorner") and object.CornerRadius.Scale == 0 then
				binding.Corner = object.CornerRadius.Offset
				binding.FixedRadius = object:GetAttribute("FixedRadius")
				local parentName = object.Parent and object.Parent.Name
				binding.WindowCorner = parentName == "MainFrame"
					or parentName == "AmbientBackdrop"
					or parentName == "BackgroundImage"
					or parentName == "BackgroundVeil"
				binding.ShadowCorner = parentName == "ShadowBacking"
			end
			if binding.Corner ~= nil then
				binding.FixedRadius = object:GetAttribute("FixedRadius")
			end
			if not binding.Initialized then
				local ancestor = object
				while ancestor do
					if
						ancestor.Name:sub(1, 5) == "Page_"
						or ancestor.Name == "WeatherHopperWindow"
						or ancestor.Name == "DropdownOverlay"
					then
						binding.VisibilityRoot = ancestor
						break
					end
					ancestor = ancestor.Parent
				end
			end
			binding.PaletteRoles, binding.PaletteColors = roles, paletteColors
			binding.Initialized = true
			binding.DockSurface = binding.DockSurface
				or object.Name == "RestoreButton"
				or object.Name == "EdgeAttachment"
			themeBindings[object] = binding
		end
		local function animationInfo(duration, style, direction)
			return TweenInfo.new(
				APPEARANCE.Motion and duration or 0,
				style or Enum.EasingStyle.Quad,
				direction or Enum.EasingDirection.Out
			)
		end
		local TRANSPARENCY = {
			glassMain = 0,
			glassSurface = 0,
			glassCard = 0,
			glassSidebar = 0,
			glassTopBar = 0,
			border = 0.65,
			borderGlow = 0.55,
		}
		local CORNER =
			{ large = UDim.new(0, 16), medium = UDim.new(0, 10), small = UDim.new(0, 8), pill = UDim.new(1, 0) }

		local parentGui = player:WaitForChild("PlayerGui")
		if _G.Ulqi_Panel_Cleanup then
			pcall(_G.Ulqi_Panel_Cleanup)
		end
		local previous = _G.Ulqi_Panel_UI
		if previous and previous.Destroy then
			previous.Destroy()
		elseif previous and previous.Gui then
			previous.Gui:Destroy()
		end
		local oldParents = { parentGui }
		pcall(function()
			table.insert(oldParents, (gethui and gethui()) or game:GetService("CoreGui"))
		end)
		for _, parent in ipairs(oldParents) do
			for _, name in ipairs({ "Ulqi_Panel", "Ulqi_VD", "Ulqi" }) do
				-- hapus SEMUA duplikat panel lama, bukan cuma yang pertama;
				-- sisa panel lama yang tertinggal menimpa panel baru
				for _, old in ipairs(parent:GetChildren()) do
					if old.Name == name and old:IsA("ScreenGui") then
						old:Destroy()
					end
				end
			end
		end

		local function applyGlass(frame, opts)
			opts = opts or {}
			local corner = Instance.new("UICorner")
			corner.CornerRadius = opts.corner or CORNER.medium
			corner.Parent = frame
			bindTheme(corner)
			paintThemeObject(corner)
			if opts.stroke and not frame:GetAttribute("ControlRow") then
				local stroke = Instance.new("UIStroke")
				stroke.Color = opts.strokeColor or COLORS.borderGlass
				stroke.Thickness = opts.strokeThickness or 1
				stroke.Transparency = opts.strokeTransparency or TRANSPARENCY.border
				stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
				stroke.Parent = frame
				bindTheme(stroke)
				paintThemeObject(stroke)
			end
		end
		local function applyPadding(parent, l, r, t, b)
			local pad = Instance.new("UIPadding")
			pad.PaddingLeft, pad.PaddingRight = UDim.new(0, l or 0), UDim.new(0, r or 0)
			pad.PaddingTop, pad.PaddingBottom = UDim.new(0, t or 0), UDim.new(0, b or 0)
			pad.Parent = parent
			return pad
		end
		local function applyListLayout(parent, padding, sortOrder)
			local layout = Instance.new("UIListLayout")
			layout.SortOrder = sortOrder or Enum.SortOrder.LayoutOrder
			layout.Padding = UDim.new(0, padding or 8)
			layout.Parent = parent
			return layout
		end
		local function make(class, name, parent, props)
			local object = Instance.new(class)
			object.Name = name
			if object:IsA("GuiObject") then
				object.BorderSizePixel = 0
			end
			for key, value in pairs(props or {}) do
				object[key] = value
			end
			object.Parent = parent
			bindTheme(object)
			paintThemeObject(object)
			return object
		end
		local function text(name, parent, value, size, color, props)
			local label = make("TextLabel", name, parent, {
				BackgroundTransparency = 1,
				Text = value,
				Font = FONTS.Body,
				TextSize = math.max(size, 11),
				TextColor3 = color or COLORS.textPrimary,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				ZIndex = 4,
			})
			for key, val in pairs(props or {}) do
				label[key] = val
			end
			bindTheme(label)
			paintThemeObject(label)
			return label
		end

		local gui = make("ScreenGui", "Ulqi_Panel", nil, {
			ResetOnSpawn = false,
			AutoLocalize = false,
			IgnoreGuiInset = true,
			DisplayOrder = 2147483647,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		pcall(function()
			gui.Parent = parentGui
		end)
		if not gui.Parent then
			gui.Parent = player.PlayerGui
		end
		local connections = {}
		local function connect(signal, callback, owner)
			local connection = signal:Connect(callback)
			if owner then
				owner.Destroying:Once(function()
					connection:Disconnect()
				end)
			else
				table.insert(connections, connection)
			end
			return connection
		end
		gui.Destroying:Once(function()
			for _, connection in ipairs(connections) do
				connection:Disconnect()
			end
			table.clear(connections)
		end)

		local ICONS = {
			home = 98755624629571,
			farm = 100091687832508,
			tasks = 99809353635593,
			barn = 78388887451080,
			shop = 71885477293226,
			event = 113822048130017,
			eye = 100033680381365,
			pin = 84279202219901,
			settings = 135684703553372,
			search = 121018724060431,
			down = 134243273101015,
			right = 92473583511724,
			arrow = 113692007244654,
			expand = 76045941763188,
			close = 110786993356448,
			minus = 118026365011536,
			activity = 94212016861936,
			wifi = 104669375183960,
			users = 115398113982385,
			clock = 121808839832144,
			sliders = 85538382643347,
			power = 96479131758775,
			layers = 81973586053257,
			edit = 107551944047171,
			sparkles = 138635884129147,
			command = 93648221906330,
			bell = 97392696311902,
			check = 93898873302694,
			zap = 130551565616516,
		}
		local function icon(parent, name, size, position, color)
			return make("ImageLabel", "Icon", parent, {
				Size = UDim2.fromOffset(size or 18, size or 18),
				Position = position or UDim2.new(),
				BackgroundTransparency = 1,
				Image = "rbxassetid://" .. (ICONS[name] or ICONS.layers),
				ImageColor3 = color or COLORS.textSecondary,
				ZIndex = parent.ZIndex + 1,
			})
		end
		local function brandMark(parent)
			local mark = make(
				"Frame",
				"Monogram",
				parent,
				{ Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = parent.ZIndex + 1 }
			)
			for _, info in ipairs({
				{ "Left", 0.25, 0.24, 0.13, 0.52, COLORS.accentCyan },
				{ "Right", 0.62, 0.24, 0.13, 0.52, COLORS.accentViolet },
			}) do
				local bar = make("Frame", info[1], mark, {
					Size = UDim2.fromScale(info[4], info[5]),
					Position = UDim2.fromScale(info[2], info[3]),
					BackgroundColor3 = info[6],
					ZIndex = mark.ZIndex,
				})
				applyGlass(bar, { corner = UDim.new(0, 1) })
			end
			local bridge = make("Frame", "Bridge", mark, {
				Size = UDim2.fromScale(0.34, 0.11),
				Position = UDim2.fromScale(0.33, 0.445),
				BackgroundColor3 = Color3.new(1, 1, 1),
				ZIndex = mark.ZIndex,
			})
			applyGlass(bridge, { corner = UDim.new(0, 1) })
			make(
				"UIGradient",
				"BrandGradient",
				bridge,
				{ Color = ColorSequence.new(COLORS.accentCyan, COLORS.accentViolet) }
			)
			return mark
		end
		local tweens = setmetatable({}, { __mode = "k" })
		local function motion(object, properties, duration, style)
			if tweens[object] then
				tweens[object]:Cancel()
			end
			local tween = TweenService:Create(
				object,
				animationInfo(duration or 0.18, style or Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
				properties
			)
			tweens[object] = tween
			tween.Completed:Once(function()
				if tweens[object] == tween then
					tweens[object] = nil
				end
			end)
			tween:Play()
			return tween
		end
		local function gradient(frame, first, last, rotation)
			return make("UIGradient", "SurfaceGradient", frame, {
				Color = ColorSequence.new(first, last),
				Rotation = rotation or 30,
			})
		end
		local function buttonFeedback(button)
			button.AutoButtonColor = false
			local scale = make("UIScale", "PressScale", button)
			button.MouseButton1Down:Connect(function()
				motion(scale, { Scale = 0.96 }, 0.1)
			end)
			button.MouseButton1Up:Connect(function()
				motion(scale, { Scale = 1 }, 0.22, Enum.EasingStyle.Back)
			end)
			button.MouseLeave:Connect(function()
				motion(scale, { Scale = 1 }, 0.16)
			end)
		end
		local sectionOpeners = setmetatable({}, { __mode = "k" })
		local controlStates = setmetatable({}, { __mode = "k" })
		local refreshActivity = function() end
		local function registerControl(frame, label, glyph)
			frame.ClipsDescendants = true
			frame:SetAttribute("ControlRow", true)
			frame:SetAttribute("SearchLabel", tostring(label))
			frame.BackgroundTransparency = 1
			frame.BackgroundColor3 = COLORS.glassHover
			local glyphObject = icon(frame, glyph, 17, UDim2.new(0, 12, 0.5, -8), COLORS.textMuted)
			glyphObject.Name = "ControlIcon"
			if glyph == "sliders" then
				glyphObject.Position = UDim2.fromOffset(12, 8)
			end
			frame.MouseEnter:Connect(function()
				motion(frame, { BackgroundTransparency = 0.38 })
				motion(glyphObject, { ImageColor3 = COLORS.accentCyan })
			end)
			frame.MouseLeave:Connect(function()
				motion(frame, { BackgroundTransparency = 1 })
				motion(
					glyphObject,
					{ ImageColor3 = frame:GetAttribute("Enabled") and COLORS.accentCyan or COLORS.textMuted }
				)
			end)
			if glyph == "layers" or glyph == "edit" then
				local function resizeRow()
					if not frame.Parent then
						return
					end
					local label = frame:FindFirstChild("Title") or frame:FindFirstChildOfClass("TextLabel")
					local field = frame:FindFirstChildOfClass("TextButton") or frame:FindFirstChildOfClass("TextBox")
					if not label or not field then
						return
					end
					local small = frame.AbsoluteSize.X < 340
					frame.Size = UDim2.new(1, 0, 0, small and 80 or 48)
					label.Position = small and UDim2.fromOffset(42, 4) or UDim2.fromOffset(42, 0)
					label.Size = small and UDim2.new(1, -56, 0, 24) or UDim2.new(0.51, -48, 1, 0)
					field.Position = small and UDim2.fromOffset(12, 38) or UDim2.new(0.55, 0, 0.5, -16)
					field.Size = small and UDim2.new(1, -24, 0, 32) or UDim2.new(0.45, -12, 0, 32)
					glyphObject.Position = small and UDim2.fromOffset(12, 8) or UDim2.new(0, 12, 0.5, -8)
				end
				frame:GetPropertyChangedSignal("AbsoluteSize"):Connect(resizeRow)
				task.defer(resizeRow)
			end
		end

		local defaultWidth, defaultHeight = 860, 620
		local shadowFrame = make("Frame", "ShadowBacking", gui, {
			Size = UDim2.fromOffset(defaultWidth + 12, defaultHeight + 12),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			BackgroundColor3 = COLORS.shadow,
			BackgroundTransparency = 0.45,
			ZIndex = 0,
		})
		applyGlass(shadowFrame, { corner = UDim.new(0, 22) })
		local mainFrame = make("Frame", "MainFrame", gui, {
			Size = UDim2.fromOffset(defaultWidth, defaultHeight),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			BackgroundColor3 = COLORS.glassPrimary,
			ClipsDescendants = true,
		})
		applyGlass(
			mainFrame,
			{ corner = CORNER.large, stroke = true, strokeColor = COLORS.borderGlow, strokeTransparency = 0.36 }
		)
		local uiScale = make("UIScale", "InterfaceScale", mainFrame)
		local shadowScale = make("UIScale", "ShadowScale", shadowFrame)
		uiScale:GetPropertyChangedSignal("Scale"):Connect(function()
			shadowScale.Scale = uiScale.Scale
		end)
		local function syncShadow()
			shadowFrame.Position = mainFrame.Position
			shadowFrame.Size = mainFrame.Size + UDim2.fromOffset(12, 12)
			shadowFrame.Visible = mainFrame.Visible
			shadowScale.Scale = uiScale.Scale
		end
		local topBar = make("Frame", "TopBar", mainFrame, {
			Size = UDim2.new(1, 0, 0, 60),
			BackgroundTransparency = 1,
			ZIndex = 4,
		})
		local titleLogo = make("ImageLabel", "TitleLogo", topBar, {
			Size = UDim2.fromOffset(48, 48),
			Position = UDim2.fromOffset(12, 6),
			BackgroundTransparency = 1,
			ScaleType = Enum.ScaleType.Fit,
			ZIndex = 5,
		})
		brandMark(titleLogo)
		local hubTitle = text("HubTitle", topBar, "Ulqi", 21, COLORS.textWhite, {
			Size = UDim2.fromOffset(168, 25),
			Position = UDim2.fromOffset(72, 10),
			Font = FONTS.Heading,
			ZIndex = 5,
		})
		text("BrandCaption", topBar, "CONTROL CENTER", 11, COLORS.textMuted, {
			Size = UDim2.fromOffset(140, 16),
			Position = UDim2.fromOffset(73, 34),
			ZIndex = 5,
		})
		local badge = text("GameBadge", topBar, CONTEXT.Game, 12, COLORS.textPrimary, {
			Size = UDim2.fromOffset(300, 28),
			Position = UDim2.fromOffset(252, 16),
			BackgroundColor3 = COLORS.glassSurface,
			BackgroundTransparency = 0.4,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = 5,
		})
		applyGlass(badge, { corner = CORNER.small })
		applyPadding(badge, 10, 10, 0, 0)
		local fpsBadge = text("FpsBadge", topBar, "-- FPS", 11, COLORS.successGreen, {
			Size = UDim2.fromOffset(78, 28),
			Position = UDim2.new(1, -198, 0, 16),
			TextXAlignment = Enum.TextXAlignment.Center,
			ZIndex = 5,
		})
		local function chrome(name, glyph, offset)
			local button = make("TextButton", name, topBar, {
				Size = UDim2.fromOffset(32, 32),
				Position = UDim2.new(1, offset, 0, 14),
				BackgroundColor3 = COLORS.glassHover,
				BackgroundTransparency = 1,
				Text = "",
				ZIndex = 5,
			})
			applyGlass(button, { corner = CORNER.small })
			local image = icon(button, glyph, 16, UDim2.fromOffset(8, 8))
			button.MouseEnter:Connect(function()
				motion(button, { BackgroundTransparency = 0.1 })
				motion(image, { ImageColor3 = name == "CloseButton" and COLORS.dangerRed or COLORS.accentCyan })
			end)
			button.MouseLeave:Connect(function()
				motion(button, { BackgroundTransparency = 1 })
				motion(image, { ImageColor3 = COLORS.textSecondary })
			end)
			buttonFeedback(button)
			return button
		end
		local minimizeButton = chrome("MinimizeButton", "minus", -120)
		local fullscreenButton = chrome("FullscreenButton", "expand", -84)
		local closeButton = chrome("CloseButton", "close", -48)
		make("Frame", "TopDivider", topBar, {
			Size = UDim2.new(1, -32, 0, 1),
			Position = UDim2.new(0, 16, 1, -1),
			BackgroundColor3 = COLORS.borderGlass,
			BackgroundTransparency = 0.7,
			ZIndex = 5,
		})

		local sidebar = make("Frame", "Sidebar", mainFrame, {
			Size = UDim2.new(0, 192, 1, -60),
			Position = UDim2.fromOffset(0, 60),
			BackgroundTransparency = 1,
			ZIndex = 2,
		})
		local searchButton = make("TextButton", "SearchButton", sidebar, {
			Size = UDim2.new(1, -24, 0, 36),
			Position = UDim2.fromOffset(12, 14),
			Text = "",
			BackgroundColor3 = COLORS.glassCard,
			ZIndex = 3,
		})
		applyGlass(searchButton, { stroke = true, strokeTransparency = 0.75, corner = CORNER.small })
		icon(searchButton, "search", 16, UDim2.fromOffset(10, 10))
		text(
			"SearchHint",
			searchButton,
			"Find a feature",
			11,
			COLORS.textMuted,
			{ Size = UDim2.new(1, -62, 1, 0), Position = UDim2.fromOffset(33, 0) }
		)
		text("Shortcut", searchButton, "/", 11, COLORS.textSecondary, {
			Size = UDim2.fromOffset(20, 22),
			Position = UDim2.new(1, -26, 0, 7),
			BackgroundColor3 = COLORS.glassHover,
			BackgroundTransparency = 0,
			TextXAlignment = Enum.TextXAlignment.Center,
		})
		applyGlass(searchButton.Shortcut, { corner = UDim.new(0, 5) })
		text(
			"NavigationCaption",
			sidebar,
			"WORKSPACE",
			9,
			COLORS.textMuted,
			{ Size = UDim2.new(1, -40, 0, 20), Position = UDim2.fromOffset(20, 63) }
		)
		local navHighlight = make("Frame", "NavHighlight", sidebar, {
			Size = UDim2.fromOffset(168, 40),
			Position = UDim2.fromOffset(12, 91),
			BackgroundColor3 = Color3.new(1, 1, 1),
			ZIndex = 2,
		})
		applyGlass(navHighlight, { stroke = true, strokeColor = COLORS.accentCyan, strokeTransparency = 0.8 })
		gradient(navHighlight, Color3.fromRGB(28, 57, 77), Color3.fromRGB(27, 30, 57), 15)
		local navAccent = make("Frame", "Accent", navHighlight, {
			Size = UDim2.fromOffset(3, 18),
			Position = UDim2.new(0, 0, 0.5, -9),
			BackgroundColor3 = COLORS.accentCyan,
			ZIndex = 3,
		})
		applyGlass(navAccent, { corner = CORNER.pill })
		local tabContainer = make("ScrollingFrame", "TabContainer", sidebar, {
			Size = UDim2.new(1, 0, 1, -166),
			Position = UDim2.fromOffset(0, 91),
			BackgroundTransparency = 1,
			ScrollBarThickness = 0,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ZIndex = 3,
		})
		applyListLayout(tabContainer, 4)
		applyPadding(tabContainer, 12, 12, 0, 8)
		make("Frame", "SidebarDivider", sidebar, {
			Size = UDim2.new(0, 1, 1, -16),
			Position = UDim2.new(1, -1, 0, 8),
			BackgroundColor3 = COLORS.borderGlass,
			BackgroundTransparency = 0.7,
		})
		local profileCard = make("TextButton", "UserProfile", sidebar, {
			Size = UDim2.new(1, -24, 0, 56),
			Position = UDim2.new(0, 12, 1, -68),
			BackgroundColor3 = COLORS.glassCard,
			Text = "",
			ZIndex = 3,
		})
		applyGlass(profileCard, { stroke = true, strokeTransparency = 0.8 })
		local avatarLabel = make("ImageLabel", "AvatarLabel", profileCard, {
			Size = UDim2.fromOffset(30, 30),
			Position = UDim2.new(0, 10, 0.5, -15),
			BackgroundColor3 = COLORS.glassHover,
			ZIndex = 4,
			Image = "rbxthumb://type=AvatarHeadShot&id=" .. player.UserId .. "&w=150&h=150",
		})
		applyGlass(avatarLabel, { corner = CORNER.pill })
		local onlineDot = make("Frame", "Online", avatarLabel, {
			Size = UDim2.fromOffset(7, 7),
			Position = UDim2.new(1, -5, 1, -5),
			BackgroundColor3 = COLORS.successGreen,
			ZIndex = 5,
		})
		applyGlass(onlineDot, { corner = CORNER.pill })
		local usernameLabel = text("UsernameLabel", profileCard, player.DisplayName, 12, COLORS.textPrimary, {
			Size = UDim2.new(1, -70, 0, 18),
			Position = UDim2.fromOffset(48, 10),
		})
		local profileCaption = text("ProfileCaption", profileCard, "Session connected", 9, COLORS.successGreen, {
			Size = UDim2.new(1, -62, 0, 16),
			Position = UDim2.fromOffset(48, 28),
		})
		icon(profileCard, "settings", 14, UDim2.new(1, -24, 0, 13))
		buttonFeedback(profileCard)

		local contentArea = make("Frame", "ContentArea", mainFrame, {
			Size = UDim2.new(1, -192, 1, -164),
			Position = UDim2.fromOffset(192, 134),
			BackgroundTransparency = 1,
			ClipsDescendants = true,
		})
		local pageHeader = make("Frame", "PageHeader", mainFrame, {
			Size = UDim2.new(1, -232, 0, 68),
			Position = UDim2.fromOffset(212, 69),
			BackgroundTransparency = 1,
		})
		local pageHeaderSurface = make("Frame", "HeaderSurface", pageHeader, {
			Size = UDim2.new(1, 20, 0, 60),
			Position = UDim2.fromOffset(-10, 0),
			BackgroundColor3 = COLORS.glassSurface,
			BackgroundTransparency = 0.08,
			ZIndex = 2,
		})
		applyGlass(pageHeaderSurface, { corner = CORNER.medium })
		local pageIconTile = make("Frame", "PageIconTile", pageHeader, {
			Size = UDim2.fromOffset(36, 36),
			Position = UDim2.fromOffset(0, 10),
			BackgroundColor3 = COLORS.glassActive,
			ZIndex = 3,
		})
		applyGlass(pageIconTile, { stroke = true, strokeColor = COLORS.accentCyan, strokeTransparency = 0.75 })
		local pageIcon = icon(pageIconTile, "home", 19, UDim2.fromOffset(8, 8), COLORS.accentCyan)
		local pageTitle = text(
			"PageTitle",
			pageHeader,
			"Home",
			21,
			COLORS.textWhite,
			{ Size = UDim2.new(1, -56, 0, 28), Position = UDim2.fromOffset(48, 6), Font = FONTS.Heading }
		)
		local pageSubtitle = text("PageSubtitle", pageHeader, "Your session, at a glance.", 12, COLORS.textSecondary, {
			Size = UDim2.new(1, -56, 0, 20),
			Position = UDim2.fromOffset(49, 34),
		})
		local footer = text("Footer", mainFrame, "ALL SYSTEMS READY", 9, COLORS.textMuted, {
			Size = UDim2.new(1, -232, 0, 30),
			Position = UDim2.new(0, 212, 1, -30),
		})
		local keyHint = text("KeyHint", mainFrame, "RCTRL  Â·  MINI VIEW", 9, COLORS.textMuted, {
			Size = UDim2.fromOffset(140, 30),
			Position = UDim2.new(1, -164, 1, -30),
			TextXAlignment = Enum.TextXAlignment.Right,
		})
		local resizeGrip = make("TextButton", "ResizeGrip", mainFrame, {
			Size = UDim2.fromOffset(24, 24),
			Position = UDim2.new(1, -24, 1, -24),
			BackgroundTransparency = 1,
			Text = "",
			ZIndex = 100,
		})
		icon(resizeGrip, "expand", 12, UDim2.fromOffset(6, 6), COLORS.textMuted)

		local dropdownDismissArea = make("TextButton", "DropdownDismissArea", mainFrame, {
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = COLORS.shadow,
			BackgroundTransparency = 0.42,
			Text = "",
			Visible = false,
			ZIndex = 499,
		})
		local activeOverlay, activeTrigger
		local function closeDropdowns()
			if activeOverlay then
				activeOverlay.Visible = false
			end
			if activeTrigger and activeTrigger.Parent and activeTrigger:FindFirstChild("Arrow") then
				motion(activeTrigger.Arrow, { Rotation = 0 }, 0.18)
			end
			activeOverlay = nil
			activeTrigger = nil
			dropdownDismissArea.Visible = false
		end
		dropdownDismissArea.MouseButton1Click:Connect(closeDropdowns)
		local tabs, activeTab, windowFade = {}, nil, nil
		local tabDetails = {
			Home = { "home", "Your session, at a glance." },
			Main = { "zap", "Main features, in one place." },
			Combat = { "power", "Combat tools and automation." },
			Farm = { "farm", "Farming and collection automation." },
			Teleport = { "pin", "Places, players and quick travel." },
			Visuals = { "eye", "ESP and visual information." },
			Player = { "users", "Movement and player tools." },
			Misc = { "settings", "Appearance, config and keybind." },
		}
		local compact = false
		local closeSearch = function() end
		local transitionVersion = 0
		local function placeHighlight(animate)
			local tab = tabs[activeTab]
			if not tab then
				return
			end
			local y = tab.Button.AbsolutePosition.Y - sidebar.AbsolutePosition.Y
			local scale = uiScale.Scale > 0 and uiScale.Scale or 1
			local target = { Position = UDim2.fromOffset(12, y / scale), Size = UDim2.new(1, -24, 0, 40) }
			navHighlight.Visible = tab.Button.AbsolutePosition.Y >= tabContainer.AbsolutePosition.Y - 1
				and tab.Button.AbsolutePosition.Y + 40 * scale
					<= tabContainer.AbsolutePosition.Y + tabContainer.AbsoluteSize.Y + 1
			if animate then
				motion(navHighlight, target, 0.28)
			else
				navHighlight.Position, navHighlight.Size = target.Position, target.Size
			end
		end
		local function layoutNavigation()
			compact = mainFrame.Size.X.Offset < 650
			local rail = compact and 68 or 192
			sidebar.Size = UDim2.new(0, rail, 1, -60)
			sidebar.NavigationCaption.Visible = not compact
			searchButton.SearchHint.Visible, searchButton.Shortcut.Visible = not compact, not compact
			searchButton.Icon.Position = compact and UDim2.new(0.5, -8, 0.5, -8) or UDim2.fromOffset(10, 10)
			local short = mainFrame.Size.Y.Offset < 480
			contentArea.Position, contentArea.Size = UDim2.fromOffset(rail, short and 122 or 134),
				UDim2.new(1, -rail, 1, short and -148 or -164)
			local inset = math.max(20, (mainFrame.Size.X.Offset - rail - 1000) / 2 + 20)
			pageHeader.Position = UDim2.fromOffset(rail + inset, 69)
			pageHeader.Size = UDim2.fromOffset(math.min(mainFrame.Size.X.Offset - rail - 40, 960),
				mainFrame.Size.Y.Offset < 480 and 50 or 68)
			footer.Position, footer.Size = UDim2.new(0, rail + 20, 1, -30), UDim2.new(1, -rail - 40, 0, 30)
			keyHint.Visible = not compact
			if topBar:FindFirstChild("AppearanceButton") then
				topBar.AppearanceButton.Visible = not compact
			end
			badge.Visible, fpsBadge.Visible, topBar.BrandCaption.Visible = not compact, not compact, not compact
			badge.Size = UDim2.fromOffset(math.clamp(mainFrame.Size.X.Offset - 512, 80, 300), 28)
			profileCard.BackgroundTransparency = compact and 1 or 0
			avatarLabel.Position = compact and UDim2.new(0.5, -15, 0.5, -15) or UDim2.new(0, 10, 0.5, -15)
			usernameLabel.Visible, profileCaption.Visible, profileCard.Icon.Visible =
				not compact, not compact, not compact
			for _, tab in pairs(tabs) do
				tab.Label.Visible = not compact
				tab.Icon.Position = compact and UDim2.new(0.5, -9, 0.5, -9) or UDim2.new(0, 13, 0.5, -9)
			end
			task.defer(function()
				if gui.Parent then
					placeHighlight(false)
				end
			end)
		end
		mainFrame:GetPropertyChangedSignal("Size"):Connect(function()
			layoutNavigation()
			syncShadow()
			closeDropdowns()
			closeSearch()
		end)
		tabContainer:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
			placeHighlight(false)
		end)
		local function createTabContent(name)
			local group = make("Frame", "Page_" .. name, contentArea, {
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Visible = false,
			})
			local frame = make("ScrollingFrame", "Tab_" .. name, group, {
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				ScrollBarThickness = 6,
				ScrollBarImageColor3 = COLORS.accentMuted,
				CanvasSize = UDim2.new(),
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
				ScrollingEnabled = true,
				ClipsDescendants = true,
				ZIndex = 2,
			})
			frame.AnchorPoint = Vector2.new(0.5, 0)
			frame.Position = UDim2.fromScale(0.5, 0)
			make("UISizeConstraint", "ContentWidth", frame, { MaxSize = Vector2.new(1000, 100000) })
			applyPadding(frame, 20, 20, 0, 20)
			applyListLayout(frame, 10)
			return frame, group
		end
		local function resetPageFade(tab)
			if not tab.Fade then
				return
			end
			for _, item in ipairs(tab.Fade) do
				item.Tween:Cancel()
				if item.Object.Parent then
					for property, value in pairs(item.Values) do
						item.Object[property] = value
					end
				end
			end
			tab.Fade = nil
		end
		local function fadePage(tab, fromAlpha, toAlpha, duration, unclipped)
			local items = {}
			local viewport = tab.Frame
			local minimum, maximum = viewport.AbsolutePosition, viewport.AbsolutePosition + viewport.AbsoluteSize
			local visibleObjects = {}
			local function collect(parent, clipMinimum, clipMaximum)
				for _, object in ipairs(parent:GetChildren()) do
					if object:IsA("GuiObject") then
						if not object.Visible then
							continue
						end
						local position, size = object.AbsolutePosition, object.AbsoluteSize
						local edge = position + size
						local intersects = unclipped
							or (
								edge.X > clipMinimum.X
								and edge.Y > clipMinimum.Y
								and position.X < clipMaximum.X
								and position.Y < clipMaximum.Y
							)
						if intersects then
							table.insert(visibleObjects, object)
						end
						if not unclipped and object.ClipsDescendants then
							if intersects then
								collect(
									object,
									Vector2.new(
										math.max(clipMinimum.X, position.X),
										math.max(clipMinimum.Y, position.Y)
									),
									Vector2.new(math.min(clipMaximum.X, edge.X), math.min(clipMaximum.Y, edge.Y))
								)
							end
						else
							collect(object, clipMinimum, clipMaximum)
						end
					elseif object:IsA("UIStroke") then
						table.insert(visibleObjects, object)
					end
				end
			end
			collect(viewport, minimum, maximum)
			for _, object in ipairs(visibleObjects) do
				local values = {}
				local function remember(property)
					if object[property] < 1 then
						values[property] = object[property]
					end
				end
				if object:IsA("UIStroke") then
					remember("Transparency")
				else
					remember("BackgroundTransparency")
					if object:IsA("TextLabel") or object:IsA("TextButton") or object:IsA("TextBox") then
						remember("TextTransparency")
						remember("TextStrokeTransparency")
					elseif object:IsA("ImageLabel") or object:IsA("ImageButton") then
						remember("ImageTransparency")
					end
				end
				if not next(values) then
					continue
				end
				local target = {}
				for property, value in pairs(values) do
					object[property] = value + (1 - value) * fromAlpha
					target[property] = value + (1 - value) * toAlpha
				end
				local tween = TweenService:Create(
					object,
					animationInfo(duration, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
					target
				)
				table.insert(items, { Object = object, Values = values, Tween = tween })
				tween:Play()
			end
			tab.Fade = items
		end
		gui.Destroying:Once(function()
			for _, tab in pairs(tabs) do
				resetPageFade(tab)
			end
		end)
		local function selectTab(tabName, instant)
			if windowFade then
				resetPageFade(windowFade)
			end
			instant = instant or not APPEARANCE.Motion
			if not tabs[tabName] then
				return
			end
			refreshPageTheme(tabs[tabName].Frame.Parent)
			if activeTab == tabName then
				-- tetap sembunyikan halaman lain kalau ada yang nyangkut Visible
				for name, tab in pairs(tabs) do
					if name ~= tabName then
						tab.Group.Visible = false
						tab.Frame.Visible = false
					end
				end
				closeDropdowns()
				return
			end
			transitionVersion = transitionVersion + 1
			local version = transitionVersion
			local previousTab = activeTab and tabs[activeTab]
			activeTab = tabName
			for name, tab in pairs(tabs) do
				resetPageFade(tab)
				local selected = name == tabName
				motion(tab.Label, { TextColor3 = selected and COLORS.textWhite or COLORS.textSecondary }, 0.2)
				motion(tab.Icon, { ImageColor3 = selected and COLORS.accentCyan or COLORS.textMuted }, 0.2)
				if not selected then
					tab.Group.Visible = false
					tab.Frame.Visible = false
				end
			end
			if previousTab and previousTab.Name ~= tabName then
				-- Sembunyikan tab lama SEKETIKA. Versi lama membiarkannya
				-- Visible selama fade 0,15 detik; di HP halaman lama
				-- (mis. Combat) menimpa halaman baru (Main) dan kontrol
				-- terlihat bertumpuk.
				previousTab.Group.Visible = false
				previousTab.Frame.Visible = false
				resetPageFade(previousTab)
			end
			local tab = tabs[tabName]
			tab.Frame.Visible, tab.Group.Visible = true, true
			tab.Group.Position = instant and UDim2.new() or UDim2.fromOffset(24, 4)
			if not instant then
				fadePage(tab, 1, 0, 0.3)
			end
			motion(tab.Group, { Position = UDim2.new() }, instant and 0 or 0.3)
			task.delay(0.31, function()
				if gui.Parent and version == transitionVersion then
					resetPageFade(tab)
				end
			end)
			pageTitle.Text = tabName == "Misc" and "Settings" or tabName
			pageSubtitle.Text = (tabDetails[tabName] or { nil, "Everything you need, in one place." })[2]
			pageIcon.Image = "rbxassetid://" .. (ICONS[(tabDetails[tabName] or {})[1]] or ICONS.layers)
			pageIcon.Rotation = -12
			motion(pageIcon, { Rotation = 0 }, 0.3, Enum.EasingStyle.Back)
			task.defer(function()
				if gui.Parent and version == transitionVersion then
					placeHighlight(not instant)
				end
			end)
			closeDropdowns()
			closeSearch()
		end
		local function addTab(name, layoutOrder)
			if tabs[name] then
				return tabs[name].Frame
			end
			local button = make("TextButton", "Nav_" .. name, tabContainer, {
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = COLORS.glassHover,
				BackgroundTransparency = 1,
				Text = "",
				AutoButtonColor = false,
				LayoutOrder = layoutOrder or 1,
				ZIndex = 3,
			})
			applyGlass(button, { corner = CORNER.small })
			local glyph =
				icon(button, (tabDetails[name] or { "layers" })[1], 18, UDim2.new(0, 13, 0.5, -9), COLORS.textMuted)
			glyph.Name = "NavIcon"
			local label = text("NavLabel", button, name == "Misc" and "Settings" or name, 14, COLORS.textSecondary, {
				Size = UDim2.new(1, -50, 1, 0),
				Position = UDim2.fromOffset(43, 0),
			})
			local frame, group = createTabContent(name)
			tabs[name] = { Name = name, Frame = frame, Group = group, Button = button, Icon = glyph, Label = label }
			button.MouseButton1Click:Connect(function()
				selectTab(name)
			end)
			button.MouseEnter:Connect(function()
				if activeTab ~= name then
					motion(button, { BackgroundTransparency = 0.5 })
					motion(glyph, { ImageColor3 = COLORS.accentBlend, Rotation = -6 })
				end
			end)
			button.MouseLeave:Connect(function()
				motion(button, { BackgroundTransparency = 1 })
				motion(
					glyph,
					{ Rotation = 0, ImageColor3 = activeTab == name and COLORS.accentCyan or COLORS.textMuted }
				)
			end)
			buttonFeedback(button)
			layoutNavigation()
			return frame
		end
		profileCard.MouseButton1Click:Connect(function()
			selectTab("Misc")
		end)

		local cameraConnection, dock
		local isFullscreen = false
		local defaultSize, defaultPos = mainFrame.Size, mainFrame.Position
		local responsiveScale = 1
		local function viewportSize()
			return workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
		end
		local function placeAt(target, topLeft, animate, sizeOverride)
			local size = sizeOverride or target.AbsoluteSize
			local point = target.AnchorPoint
			local position = UDim2.fromOffset(topLeft.X + size.X * point.X, topLeft.Y + size.Y * point.Y)
			if animate then
				motion(target, { Position = position }, 0.32, Enum.EasingStyle.Back)
			else
				target.Position = position
			end
		end
		local function refitDocked(target)
			local vp, size, position =
				viewportSize(), target.AbsoluteSize, target.AbsolutePosition - gui.AbsolutePosition
			local island = dock and target == dock.Bar
			local xSide, ySide = target:GetAttribute("DockX"), target:GetAttribute("DockY")
			local inset = island and 0 or 12
			local x = xSide == "Left" and inset or (xSide == "Right" and vp.X - size.X - inset or position.X)
			local y = ySide == "Top" and inset or (ySide == "Bottom" and vp.Y - size.Y - inset or position.Y)
			placeAt(
				target,
				Vector2.new(
					math.clamp(
						x,
						island and xSide == "Left" and 0 or 8,
						math.max(8, vp.X - size.X - (island and xSide == "Right" and 0 or 8))
					),
					math.clamp(
						y,
						island and ySide == "Top" and 0 or 8,
						math.max(8, vp.Y - size.Y - (island and ySide == "Bottom" and 0 or 8))
					)
				),
				false
			)
		end
		local function snapToEdges(target)
			local vp, size, position =
				viewportSize(), target.AbsoluteSize, target.AbsolutePosition - gui.AbsolutePosition
			local right, bottom = vp.X - size.X - 12, vp.Y - size.Y - 12
			local xSide, ySide = "", ""
			if math.abs(position.X - 12) <= 48 then
				xSide = "Left"
			elseif math.abs(position.X - right) <= 48 then
				xSide = "Right"
			end
			if math.abs(position.Y - 12) <= 48 then
				ySide = "Top"
			elseif math.abs(position.Y - bottom) <= 48 then
				ySide = "Bottom"
			end
			target:SetAttribute("DockX", xSide)
			target:SetAttribute("DockY", ySide)
			local island = dock and target == dock.Bar
			local x, y, inset = position.X, position.Y, island and 0 or 12
			if island then
				local previous = size
				size = dock.ConfigureDock(ySide ~= "" and ySide or xSide)
				x, y = position.X + (previous.X - size.X) / 2, position.Y + (previous.Y - size.Y) / 2
			end
			if xSide == "Left" then
				x = inset
			elseif xSide == "Right" then
				x = vp.X - size.X - inset
			end
			if ySide == "Top" then
				y = inset
			elseif ySide == "Bottom" then
				y = vp.Y - size.Y - inset
			end
			if island then
				if xSide == "" then
					x = math.clamp(x, 8, math.max(8, vp.X - size.X - 8))
				end
				if ySide == "" then
					y = math.clamp(y, 8, math.max(8, vp.Y - size.Y - 8))
				end
			end
			if xSide == "" and ySide == "" and not island then
				return false
			end
			placeAt(target, Vector2.new(x, y), true, size)
			local stroke = target:FindFirstChildOfClass("UIStroke")
			if stroke and not target:GetAttribute("DockAttached") then
				local color, transparency = stroke.Color, stroke.Transparency
				stroke.Color, stroke.Transparency = COLORS.accentCyan, 0.1
				motion(stroke, { Color = color, Transparency = transparency }, 0.6)
			end
			return xSide ~= "" or ySide ~= ""
		end

		mainFrame:GetPropertyChangedSignal("Position"):Connect(syncShadow)
		local function fitWindow(reset)
			local vp = viewportSize()
			-- Panel di-resize langsung muat viewport (skala 1).
			-- UIScale di mainFrame membuat ScrollingFrame di dalamnya
			-- tidak bisa di-scroll sentuh dan panel tetap kepotong.
			responsiveScale = 1
			uiScale.Scale = 1
			local maxW, maxH = vp.X - 24, vp.Y - 24
			local w, h =
				reset and defaultWidth or mainFrame.Size.X.Offset, reset and defaultHeight or mainFrame.Size.Y.Offset
			if isFullscreen then
				w, h = maxW, maxH
			end
			mainFrame.Size = UDim2.fromOffset(math.min(w, maxW), math.min(h, maxH))
			local half = Vector2.new(mainFrame.Size.X.Offset, mainFrame.Size.Y.Offset) / 2
			local position = mainFrame.Position
			local x, y = position.X.Scale * vp.X + position.X.Offset, position.Y.Scale * vp.Y + position.Y.Offset
			mainFrame.Position = UDim2.fromOffset(
				math.clamp(math.round(x), half.X + 8, math.max(half.X + 8, vp.X - half.X - 8)),
				math.clamp(math.round(y), half.Y + 8, math.max(half.Y + 8, vp.Y - half.Y - 8))
			)
			syncShadow()
		end
		local function bindCamera()
			if cameraConnection then
				cameraConnection:Disconnect()
			end
			if workspace.CurrentCamera then
				cameraConnection = workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
					fitWindow(true)
					if mainFrame:GetAttribute("DockX") ~= nil then
						refitDocked(mainFrame)
					end
					if dock then
						refitDocked(dock.Bar)
					end
				end)
			end
			fitWindow(true)
		end
		connect(workspace:GetPropertyChangedSignal("CurrentCamera"), bindCamera)
		bindCamera()
		fullscreenButton.MouseButton1Click:Connect(function()
			mainFrame:SetAttribute("DockX", nil)
			mainFrame:SetAttribute("DockY", nil)
			isFullscreen = not isFullscreen
			if isFullscreen then
				defaultSize, defaultPos = mainFrame.Size, mainFrame.Position
				mainFrame.Position = UDim2.fromScale(0.5, 0.5)
			else
				mainFrame.Size, mainFrame.Position = defaultSize, defaultPos
			end
			fitWindow(false)
		end)

		local function buildDock()
			local bar = make("ImageButton", "RestoreButton", gui, {
				Size = UDim2.fromOffset(310, 48),
				AutoButtonColor = false,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 12),
				BackgroundColor3 = COLORS.glassSurface,
				Visible = false,
				Image = "",
				ClipsDescendants = true,
				ZIndex = 50,
			})
			applyGlass(
				bar,
				{ corner = UDim.new(0, 24), stroke = true, strokeColor = COLORS.borderGlow, strokeTransparency = 0.5 }
			)
			bar.UICorner:SetAttribute("FixedRadius", true)
			local attachment = make(
				"Frame",
				"EdgeAttachment",
				bar,
				{ Size = UDim2.new(1, 0, 0, 26), BackgroundColor3 = COLORS.glassSurface, Visible = false, ZIndex = 50 }
			)
			local header = make(
				"Frame",
				"IslandHeader",
				bar,
				{ Size = UDim2.new(1, 0, 0, 48), BackgroundTransparency = 1, ZIndex = 51 }
			)
			local logo = make("ImageLabel", "DockLogo", header, {
				Size = UDim2.fromOffset(40, 40),
				Position = UDim2.fromOffset(4, 2),
				BackgroundTransparency = 1,
				ScaleType = Enum.ScaleType.Fit,
				ZIndex = 52,
			})
			brandMark(logo)
			text("Brand", header, "Ulqi", 13, COLORS.textWhite, {
				Size = UDim2.fromOffset(128, 20),
				Position = UDim2.fromOffset(49, 7),
				Font = FONTS.Heading,
				ZIndex = 52,
			})
			local workspaceLabel = text(
				"Workspace",
				header,
				"Home",
				11,
				COLORS.textMuted,
				{ Size = UDim2.fromOffset(90, 15), Position = UDim2.fromOffset(50, 26), ZIndex = 52 }
			)
			local time = text(
				"SessionTime",
				header,
				"00:00",
				12,
				COLORS.textPrimary,
				{ Size = UDim2.fromOffset(60, 48), Position = UDim2.fromOffset(148, 0), ZIndex = 52 }
			)
			local fps = text(
				"FrameRate",
				header,
				"-- FPS",
				11,
				COLORS.successGreen,
				{ Size = UDim2.fromOffset(54, 24), Position = UDim2.fromOffset(214, 12), ZIndex = 52 }
			)
			local peek = make("TextButton", "PeekButton", header, {
				Size = UDim2.fromOffset(32, 32),
				Position = UDim2.new(1, -39, 0, 8),
				Text = "",
				BackgroundColor3 = COLORS.glassCard,
				BackgroundTransparency = 0.4,
				ZIndex = 53,
			})
			applyGlass(peek, { corner = CORNER.pill })
			local chevron = icon(peek, "down", 16, UDim2.fromOffset(8, 8), COLORS.accentCyan)
			local panel = make("Frame", "MiniPanel", bar, {
				Size = UDim2.new(1, -24, 0, 140),
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 48),
				BackgroundTransparency = 1,
				Visible = false,
				ZIndex = 51,
			})
			local metrics = {}
			for index, info in ipairs({ { "activity", "FRAME RATE" }, { "wifi", "LATENCY" } }) do
				local cell = make("Frame", "Metric" .. index, panel, {
					Size = UDim2.new(0.5, -4, 0, 64),
					Position = UDim2.new((index - 1) * 0.5, index == 1 and 0 or 4, 0, 4),
					BackgroundColor3 = COLORS.glassCard,
					BackgroundTransparency = 0.3,
					ZIndex = 51,
				})
				applyGlass(cell, { corner = CORNER.medium })
				icon(
					cell,
					info[1],
					13,
					UDim2.fromOffset(10, 9),
					index == 1 and COLORS.successGreen or COLORS.accentCyan
				)
				text(
					"Label",
					cell,
					info[2],
					11,
					COLORS.textMuted,
					{ Size = UDim2.new(1, -37, 0, 20), Position = UDim2.fromOffset(29, 5), ZIndex = 52 }
				)
				metrics[index] = text("Value", cell, "--", 24, COLORS.textWhite, {
					Size = UDim2.new(1, -20, 0, 30),
					Position = UDim2.fromOffset(10, 27),
					Font = FONTS.Heading,
					ZIndex = 52,
				})
			end
			local active = make("Frame", "Metric3", panel, {
				Size = UDim2.fromOffset(85, 24),
				Position = UDim2.fromOffset(0, 76),
				BackgroundColor3 = COLORS.glassActive,
				ZIndex = 51,
			})
			applyGlass(active, { corner = CORNER.pill })
			metrics[3] = text("Value", active, "0", 13, COLORS.accentCyan, {
				Size = UDim2.fromOffset(22, 24),
				Position = UDim2.fromOffset(9, 0),
				Font = FONTS.Heading,
				ZIndex = 52,
			})
			text(
				"Label",
				active,
				"RUNNING",
				11,
				COLORS.textSecondary,
				{ Size = UDim2.fromOffset(50, 24), Position = UDim2.fromOffset(30, 0), ZIndex = 52 }
			)
			local activity = text("Activity", panel, "No controls enabled", 12, COLORS.textSecondary, {
				Size = UDim2.new(1, -96, 0, 24),
				Position = UDim2.fromOffset(96, 76),
				ZIndex = 52,
			})
			make("Frame", "ActionDivider", panel, {
				Size = UDim2.new(1, 0, 0, 1),
				Position = UDim2.fromOffset(0, 107),
				BackgroundColor3 = COLORS.borderGlass,
				BackgroundTransparency = 0.7,
				ZIndex = 52,
			})
			local restore = make("TextButton", "OpenWorkspace", panel, {
				Size = UDim2.new(1, 0, 0, 28),
				Position = UDim2.fromOffset(0, 111),
				BackgroundColor3 = COLORS.glassHover,
				BackgroundTransparency = 1,
				Text = "Back to workspace",
				TextXAlignment = Enum.TextXAlignment.Left,
				TextSize = 13,
				Font = FONTS.Body,
				TextColor3 = COLORS.textPrimary,
				ZIndex = 52,
			})
			applyGlass(restore, { corner = CORNER.small })
			local arrow = icon(restore, "arrow", 17, UDim2.new(1, -21, 0, 6), COLORS.textMuted)
			restore.MouseEnter:Connect(function()
				motion(restore, { TextColor3 = COLORS.accentCyan })
				motion(arrow, { Position = UDim2.new(1, -17, 0, 6), ImageColor3 = COLORS.accentCyan })
			end)
			restore.MouseLeave:Connect(function()
				motion(restore, { TextColor3 = COLORS.textPrimary })
				motion(arrow, { Position = UDim2.new(1, -21, 0, 6), ImageColor3 = COLORS.textMuted })
			end)
			buttonFeedback(peek)
			buttonFeedback(restore)
			local flyout = make("Frame", "SideDockFlyout", gui, {
				Size = UDim2.fromOffset(320, 184),
				BackgroundColor3 = COLORS.glassSurface,
				Visible = false,
				ClipsDescendants = true,
				ZIndex = 51,
			})
			applyGlass(
				flyout,
				{ corner = UDim.new(0, 18), stroke = true, strokeColor = COLORS.borderGlow, strokeTransparency = 0.45 }
			)
			local flyoutBrand = text("Brand", flyout, "Ulqi", 15, COLORS.textWhite, {
				Size = UDim2.new(1, -100, 0, 25),
				Position = UDim2.fromOffset(13, 10),
				Font = FONTS.Heading,
				ZIndex = 52,
			})
			local flyoutWorkspace = text("Workspace", flyout, "Home", 11, COLORS.textMuted, {
				Size = UDim2.fromOffset(100, 25),
				Position = UDim2.new(1, -148, 0, 10),
				TextXAlignment = Enum.TextXAlignment.Right,
				ZIndex = 52,
			})
			local flyoutClose = make("TextButton", "Close", flyout, {
				Size = UDim2.fromOffset(28, 28),
				Position = UDim2.new(1, -38, 0, 9),
				BackgroundColor3 = COLORS.glassCard,
				Text = "",
				ZIndex = 53,
			})
			applyGlass(flyoutClose, { corner = CORNER.pill })
			icon(flyoutClose, "close", 14, UDim2.fromOffset(7, 7), COLORS.textSecondary)
			buttonFeedback(flyoutClose)

			local expanded, dragging, dockSide = false, false, ""
			local hoverLockedUntil = 0
			local hoveringBar, hoveringPanel, hoveringFlyout = false, false, false
			local hoverVersion = 0
			local bodyFade = { Frame = panel }
			local flyoutFade = { Frame = flyout }
			local function cornerRadius(open)
				if dockSide == "Top" or dockSide == "Bottom" then
					return open and 16 or 12
				end
				return 24
			end
			local function compactSize()
				if dockSide == "Left" or dockSide == "Right" then
					return Vector2.new(52, 108)
				end
				if dockSide == "Top" or dockSide == "Bottom" then
					return Vector2.new(280, 44)
				end
				return Vector2.new(310, 48)
			end
			local function collapsedBounds()
				local vp, size = gui.AbsoluteSize, compactSize()
				local point = Vector2.new(
					bar.Position.X.Scale * vp.X + bar.Position.X.Offset,
					bar.Position.Y.Scale * vp.Y + bar.Position.Y.Offset
				)
				return point - Vector2.new(size.X * bar.AnchorPoint.X, size.Y * bar.AnchorPoint.Y), size
			end
			local function headerLayout(open, animate)
				local vertical = dockSide == "Left" or dockSide == "Right"
				local horizontal = dockSide == "Top" or dockSide == "Bottom"
				local linkVisible = header.Brand:GetAttribute("LinkVisible") == true
				local height = horizontal and 44 or 48
				header.Size = vertical and UDim2.fromScale(1, 1) or UDim2.new(1, 0, 0, height)
				header.Brand.Visible, workspaceLabel.Visible = not vertical, not vertical
				fps.Visible = not open and dockSide == "" and not linkVisible
				time.TextXAlignment = vertical and Enum.TextXAlignment.Center or Enum.TextXAlignment.Left
				time.TextSize = vertical and 11 or 12
				time.Size = vertical and UDim2.new(1, 0, 0, 20) or UDim2.fromOffset(horizontal and 48 or 60, 48)
				local logoPosition = vertical and UDim2.new(0.5, -20, 0, 5)
					or UDim2.fromOffset(4, horizontal and 2 or 4)
				local timePosition = vertical and UDim2.fromOffset(0, 46)
					or (
						(horizontal or linkVisible) and UDim2.new(1, -96, 0, horizontal and -2 or 0)
						or (open and UDim2.new(1, -112, 0, 0) or UDim2.fromOffset(148, 0))
					)
				local peekPosition = vertical and UDim2.new(0.5, -12, 0, 76) or UDim2.new(1, -39, 0, 8)
				local peekSize = UDim2.fromOffset(vertical and 24 or 32, vertical and 24 or 32)
				if animate then
					motion(logo, { Position = logoPosition }, 0.25)
					motion(time, { Position = timePosition }, 0.25)
					motion(peek, { Position = peekPosition, Size = peekSize }, 0.25)
				else
					logo.Position, time.Position, peek.Position, peek.Size =
						logoPosition, timePosition, peekPosition, peekSize
				end
				chevron.Position = UDim2.fromOffset(vertical and 4 or 8, vertical and 4 or 8)
				local rotation = dockSide == "Left" and -90
					or (dockSide == "Right" and 90 or (dockSide == "Bottom" and 180 or 0))
				motion(chevron, { Rotation = rotation + (open and 180 or 0) }, animate and 0.25 or 0)
			end
			local function configureDirection()
				local position, size = collapsedBounds()
				local vp = viewportSize()
				local vertical = dockSide == "Left" or dockSide == "Right"
				local up = dockSide == "Bottom" or (dockSide == "" and position.Y + 188 > vp.Y - 12)
				local ax = dockSide == "Left" and 0
					or (
						dockSide == "Right" and 1
						or (
							bar:GetAttribute("DockX") == "Left" and 0
							or (bar:GetAttribute("DockX") == "Right" and 1 or 0.5)
						)
					)
				local ay = up and 1 or 0
				if vertical then
					ay = position.Y < 94 and 0 or (vp.Y - position.Y - size.Y < 94 and 1 or 0.5)
				end
				bar.AnchorPoint = Vector2.new(ax, ay)
				bar.Position = UDim2.fromOffset(position.X + size.X * ax, position.Y + size.Y * ay)
				local height = dockSide == "Top" or dockSide == "Bottom"
				height = height and 44 or 48
				header.Position = UDim2.new()
				panel.Position = UDim2.new(0.5, 0, 0, height)
				bar:SetAttribute(
					"Expansion",
					vertical and (dockSide == "Left" and "Right" or "Left") or (up and "Up" or "Down")
				)
			end
			local function collapse()
				hoverVersion = hoverVersion + 1
				expanded = false
				if tweens[bar] then
					tweens[bar]:Cancel()
				end
				resetPageFade(bodyFade)
				resetPageFade(flyoutFade)
				if tweens[flyout] then
					tweens[flyout]:Cancel()
				end
				flyout.Visible, hoveringFlyout = false, false
				panel.Parent = bar
				panel.Position = UDim2.new(0.5, 0, 0, 48)
				local size = compactSize()
				bar.Size = UDim2.fromOffset(size.X, size.Y)
				bar.UICorner.CornerRadius = UDim.new(0, cornerRadius(false))
				panel.Visible = false
				header.Position = UDim2.new()
				headerLayout(false, false)
				bar:SetAttribute("Expanded", false)
			end
			local function configureDock(side)
				dockSide = side or ""
				local size = compactSize()
				bar:SetAttribute("DockSide", dockSide)
				bar:SetAttribute("DockAttached", dockSide ~= "")
				bar:SetAttribute("TopAttached", dockSide == "Top")
				bar:SetAttribute("CompactWidth", size.X)
				bar:SetAttribute("CompactHeight", size.Y)
				attachment.Visible = dockSide ~= ""
				attachment.Size = (dockSide == "Left" or dockSide == "Right") and UDim2.new(0, 26, 1, 0)
					or UDim2.new(1, 0, 0, 26)
				attachment.Position = dockSide == "Right" and UDim2.new(1, -26, 0, 0)
					or (dockSide == "Bottom" and UDim2.new(0, 0, 1, -26) or UDim2.new())
				bar.UIStroke.Transparency = dockSide == "" and 0.5 or 1
				bar.BackgroundTransparency = dockSide == "" and (1 - APPEARANCE.PanelOpacity / 100) or 0
				collapse()
				return size
			end
			local function setExpanded(value)
				if value and (not bar.Visible or dragging) then
					return
				end
				if expanded == value then
					return
				end
				expanded = value
				hoverVersion = hoverVersion + 1
				local version = hoverVersion
				local sideDock = dockSide == "Left" or dockSide == "Right"
				if sideDock then
					resetPageFade(bodyFade)
					resetPageFade(flyoutFade)
					bar:SetAttribute("Expanded", value)
					bar:SetAttribute("Expansion", dockSide == "Left" and "Right" or "Left")
					headerLayout(value, true)
					if value then
						local position, size = collapsedBounds()
						local vp, width = viewportSize(), math.min(320, viewportSize().X - 88)
						local x = dockSide == "Left" and position.X + size.X + 10 or position.X - width - 10
						local y = math.clamp(position.Y + (size.Y - 184) / 2, 12, vp.Y - 196)
						panel.Parent, panel.Position, panel.Visible = flyout, UDim2.new(0.5, 0, 0, 44), true
						flyoutWorkspace.Text = activeTab or "Home"
						flyout.Size = UDim2.fromOffset(width, 184)
						flyout.Position = UDim2.fromOffset(x + (dockSide == "Left" and -10 or 10), y)
						flyout.BackgroundTransparency = 1
						flyout.Visible = true
						fadePage(flyoutFade, 1, 0, 0.2, true)
						motion(flyout, { Position = UDim2.fromOffset(x, y), BackgroundTransparency = 0.02 }, 0.24)
					else
						fadePage(flyoutFade, 0, 1, 0.12, true)
						motion(flyout, { BackgroundTransparency = 1 }, 0.12)
						task.delay(0.13, function()
							if bar.Parent and hoverVersion == version then
								flyout.Visible, panel.Visible = false, false
								resetPageFade(flyoutFade)
							end
						end)
					end
					return
				end
				resetPageFade(bodyFade)
				if value then
					configureDirection()
					panel.Visible = true
					fadePage(bodyFade, 1, 0, 0.24, true)
				else
					fadePage(bodyFade, 0, 1, 0.13, true)
				end
				bar:SetAttribute("Expanded", value)
				headerLayout(value, true)
				motion(bar.UICorner, { CornerRadius = UDim.new(0, cornerRadius(value)) }, 0.28)
				local compact = compactSize()
				local height = (dockSide == "Top" or dockSide == "Bottom") and 184 or 188
				motion(bar, {
					Size = UDim2.fromOffset(
						value and math.min(320, viewportSize().X - 24) or compact.X,
						value and height or compact.Y
					),
				}, value and 0.4 or 0.3, Enum.EasingStyle.Back)
				task.delay(value and 0.41 or 0.31, function()
					if not bar.Parent or hoverVersion ~= version then
						return
					end
					if not expanded then
						panel.Visible = false
					end
					resetPageFade(bodyFade)
				end)
			end

			local function leave()
				hoverVersion = hoverVersion + 1
				local version = hoverVersion
				task.delay(0.22, function()
					if
						bar.Parent
						and hoverVersion == version
						and not hoveringBar
						and not hoveringPanel
						and not hoveringFlyout
						and not dragging
					then
						setExpanded(false)
					end
				end)
			end
			bar.MouseEnter:Connect(function()
				hoveringBar = true
				if os.clock() >= hoverLockedUntil then
					setExpanded(true)
				end
			end)
			bar.MouseLeave:Connect(function()
				hoveringBar = false
				leave()
			end)
			panel.MouseEnter:Connect(function()
				hoveringPanel = true
				hoverVersion = hoverVersion + 1
			end)
			panel.MouseLeave:Connect(function()
				hoveringPanel = false
				leave()
			end)
			flyout.MouseEnter:Connect(function()
				hoveringFlyout = true
				hoverVersion = hoverVersion + 1
			end)
			flyout.MouseLeave:Connect(function()
				hoveringFlyout = false
				leave()
			end)
			flyoutClose.MouseButton1Click:Connect(function()
				setExpanded(false)
			end)
			peek.MouseButton1Click:Connect(function()
				setExpanded(not expanded)
			end)
			return {
				Bar = bar,
				Panel = panel,
				Header = header,
				Logo = logo,
				Time = time,
				Fps = fps,
				Workspace = workspaceLabel,
				Metrics = metrics,
				Activity = activity,
				Restore = restore,
				Collapse = collapse,
				Radius = cornerRadius,
				Brand = header.Brand,
				FlyoutBrand = flyoutBrand,
				RefreshHeader = function()
					headerLayout(expanded, true)
				end,
				Bounds = collapsedBounds,
				ConfigureDock = configureDock,
				Detach = function()
					configureDock("")
				end,
				SetDragging = function(value)
					dragging = value
					if value then
						hoverLockedUntil = math.huge
						collapse()
					else
						hoverLockedUntil = os.clock() + 0.4
					end
				end,
			}
		end

		dock = buildDock()
		dock.ConfigureDock("Top")
		dock.Bar:SetAttribute("DockY", "Top")
		dock.Bar.Position = UDim2.new(0.5, 0, 0, 0)
		local restoreButton = dock.Bar
		local rotatingBrands = {
			{ Label = hubTitle, Root = mainFrame, Size = 21, LinkSize = 15 },
			{ Label = dock.Brand, Root = dock.Bar, Size = 13, LinkSize = 13 },
			{ Label = dock.FlyoutBrand, Root = dock.FlyoutBrand.Parent, Size = 15, LinkSize = 13 },
		}
		for _, entry in ipairs(rotatingBrands) do
			entry.Position, entry.Version, entry.Link = entry.Label.Position, 0, false
		end
		local function resetBranding()
			for _, entry in ipairs(rotatingBrands) do
				entry.Version = entry.Version + 1
				if tweens[entry.Label] then
					tweens[entry.Label]:Cancel()
				end
				entry.Label.Position, entry.Label.TextTransparency = entry.Position, 0
				entry.Label.Text = entry.Link and "Ulqi" or "Ulqi"
				entry.Label.TextSize = entry.Link and entry.LinkSize or entry.Size
			end
		end
		local function rotateBranding(showLink)
			local changed = false
			for _, entry in ipairs(rotatingBrands) do
				if entry.Link ~= showLink then
					changed = true
					entry.Link, entry.Version = showLink, entry.Version + 1
					local version, label = entry.Version, entry.Label
					label:SetAttribute("LinkVisible", showLink)
					local function replace()
						label.Text = showLink and "Ulqi" or "Ulqi"
						label.TextSize = showLink and entry.LinkSize or entry.Size
					end
					if APPEARANCE.Motion and entry.Root.Visible and label.Visible then
						motion(
							label,
							{ Position = entry.Position - UDim2.fromOffset(0, 5), TextTransparency = 1 },
							0.14
						)
						task.delay(0.14, function()
							if gui.Parent and entry.Version == version then
								replace()
								label.Position = entry.Position + UDim2.fromOffset(0, 5)
								motion(label, { Position = entry.Position, TextTransparency = 0 }, 0.22)
							end
						end)
					else
						replace()
					end
				end
			end
			if changed then
				dock.RefreshHeader()
			end
		end
		local function syncLogoFallbacks()
			titleLogo.Monogram.Visible = titleLogo.Image == ""
			dock.Logo.Image = titleLogo.Image
			dock.Logo.Monogram.Visible = titleLogo.Image == ""
		end
		titleLogo:GetPropertyChangedSignal("Image"):Connect(syncLogoFallbacks)
		task.spawn(function()
			local asset = getcustomasset or getsynasset
			if not asset or not writefile then
				return
			end
			local LOGO_DATA = table.concat({
				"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",
			})
			local function decode(data)
				local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
				local out, buffer, bits = {}, 0, 0
				for char in data:gmatch("[A-Za-z0-9+/]") do
					buffer = buffer * 64 + chars:find(char, 1, true) - 1
					bits = bits + 6
					if bits >= 8 then
						bits = bits - 8
						local byte = math.floor(buffer / 2 ^ bits)
						table.insert(out, string.char(byte))
						buffer = buffer - byte * 2 ^ bits
					end
				end
				return table.concat(out)
			end
			local ok, result = pcall(function()
				writefile("Ulqi_logo.png", decode(LOGO_DATA))
				return asset("Ulqi_logo.png")
			end)
			if gui.Parent and ok and result then
				titleLogo.Image = result
			end
		end)
		local morphShell = make("Frame", "MorphShell", gui, {
			Size = mainFrame.Size,
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = COLORS.glassPrimary,
			Visible = false,
			ClipsDescendants = true,
			ZIndex = 45,
		})
		applyGlass(
			morphShell,
			{ corner = CORNER.large, stroke = true, strokeColor = COLORS.borderGlow, strokeTransparency = 0.4 }
		)
		morphShell.UICorner:SetAttribute("FixedRadius", true)
		local wordmark = make("Frame", "Wordmark", morphShell, {
			Size = UDim2.fromOffset(180, 34),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.new(0.5, 0, 0.5, -8),
			BackgroundTransparency = 1,
			ZIndex = 46,
		})
		local wordScale = make("UIScale", "WordScale", wordmark)
		local letters = {}
		for index = 1, 4 do
			letters[index] = text(
				"Letter" .. index,
				wordmark,
				("ULQI"):sub(index, index),
				27,
				index <= 2 and COLORS.textWhite or COLORS.accentCyan,
				{
					Size = UDim2.fromOffset(30, 34),
					Position = UDim2.fromOffset(index * 30, 0),
					TextXAlignment = Enum.TextXAlignment.Center,
					Font = FONTS.Heading,
					ZIndex = 47,
				}
			)
		end
		local track = make("Frame", "RevealTrack", wordmark, {
			Size = UDim2.fromOffset(114, 2),
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.new(0.5, 0, 1, 5),
			BackgroundColor3 = COLORS.glassHover,
			ZIndex = 46,
		})
		applyGlass(track, { corner = CORNER.pill })
		local reveal = make(
			"Frame",
			"Reveal",
			track,
			{ Size = UDim2.fromScale(0, 1), BackgroundColor3 = COLORS.accentCyan, ZIndex = 47 }
		)
		applyGlass(reveal, { corner = CORNER.pill })
		local caption = text("Caption", wordmark, "CONTROL CENTER", 11, COLORS.textMuted, {
			Size = UDim2.fromOffset(180, 18),
			Position = UDim2.new(0, 0, 1, 12),
			TextXAlignment = Enum.TextXAlignment.Center,
			ZIndex = 46,
		})
		windowFade = { Frame = mainFrame }
		local windowVersion, brandVersion, hasPresented = 0, 0, false
		local function windowBounds()
			return mainFrame.AbsolutePosition - gui.AbsolutePosition, mainFrame.AbsoluteSize
		end
		local function startShell(position, size, corner)
			if tweens[morphShell] then
				tweens[morphShell]:Cancel()
			end
			morphShell.Size = UDim2.fromOffset(math.round(size.X), math.round(size.Y))
			morphShell.Position = UDim2.fromOffset(position.X + size.X / 2, position.Y + size.Y / 2)
			morphShell.UICorner.CornerRadius = UDim.new(0, corner)
			morphShell.BackgroundTransparency = 0
			morphShell.UIStroke.Transparency = 0.4
			wordmark.Visible = false
			morphShell.Visible = true
		end
		local function brandBounds(position, size)
			local vp = viewportSize()
			local width, height = math.min(232, vp.X - 24), 88
			return Vector2.new(
				math.clamp(position.X + (size.X - width) / 2, 12, vp.X - width - 12),
				math.clamp(position.Y + (size.Y - height) / 2, 12, vp.Y - height - 12)
			),
				Vector2.new(width, height)
		end
		local function revealBrand(version, stagger, duration)
			brandVersion = brandVersion + 1
			local brand = brandVersion
			for _, object in ipairs({ wordScale, caption, track, reveal }) do
				if tweens[object] then
					tweens[object]:Cancel()
				end
			end
			wordmark.Visible = true
			wordScale.Scale = 1
			caption.TextTransparency = 1
			track.BackgroundTransparency, reveal.BackgroundTransparency = 0, 0
			reveal.Size = UDim2.fromScale(0, 1)
			motion(reveal, { Size = UDim2.fromScale(1, 1) }, 0.3)
			for index, letter in ipairs(letters) do
				if tweens[letter] then
					tweens[letter]:Cancel()
				end
				letter.TextTransparency = 1
				letter.Position = UDim2.fromOffset(index * 30, 10)
				task.delay((index - 1) * stagger, function()
					if gui.Parent and version == windowVersion and brand == brandVersion and morphShell.Visible then
						motion(
							letter,
							{ TextTransparency = 0, Position = UDim2.fromOffset(index * 30, 0) },
							duration or 0.19,
							Enum.EasingStyle.Back
						)
					end
				end)
			end
			task.delay(0.1, function()
				if gui.Parent and version == windowVersion and brand == brandVersion then
					motion(caption, { TextTransparency = 0 }, 0.18)
				end
			end)
		end
		local function fadeBrand()
			brandVersion = brandVersion + 1
			motion(wordScale, { Scale = 0.9 }, 0.16)
			motion(caption, { TextTransparency = 1 }, 0.1)
			motion(track, { BackgroundTransparency = 1 }, 0.1)
			motion(reveal, { BackgroundTransparency = 1 }, 0.1)
			for index, letter in ipairs(letters) do
				motion(letter, { TextTransparency = 1, Position = UDim2.fromOffset(index * 30, -5) }, 0.15)
			end
		end
		local function minimizeUI(instant)
			instant = instant or not APPEARANCE.Motion
			closeDropdowns()
			closeSearch()
			dock.Collapse()
			windowVersion = windowVersion + 1
			local version = windowVersion
			resetPageFade(windowFade)
			resetBranding()
			if tweens[uiScale] then
				tweens[uiScale]:Cancel()
			end
			uiScale.Scale = responsiveScale
			if tweens[morphShell] then
				tweens[morphShell]:Cancel()
			end
			morphShell.Visible = false
			if instant then
				mainFrame.Visible, shadowFrame.Visible, restoreButton.Visible = false, false, true
				return
			end
			local position, size = windowBounds()
			local initial, initialSize = brandBounds(position, size)
			local target, targetSize = dock.Bounds()
			local landing, landingSize = brandBounds(target, targetSize)
			startShell(initial, initialSize, 24)
			morphShell:SetAttribute("Phase", "Brand")
			revealBrand(version, 0.026)
			motion(morphShell, {
				Position = UDim2.fromOffset(landing.X + landingSize.X / 2, landing.Y + landingSize.Y / 2),
			}, 0.32)
			restoreButton.Visible, shadowFrame.Visible = false, false
			fadePage(windowFade, 0, 1, 0.12)
			uiScale.Scale = responsiveScale
			task.delay(0.12, function()
				if not gui.Parent or version ~= windowVersion then
					return
				end
				mainFrame.Visible, shadowFrame.Visible = false, false
				resetPageFade(windowFade)
				uiScale.Scale = responsiveScale
			end)
			task.delay(0.4, function()
				if not gui.Parent or version ~= windowVersion then
					return
				end
				morphShell:SetAttribute("Phase", "Dock")
				fadeBrand()
				motion(morphShell.UICorner, { CornerRadius = UDim.new(0, dock.Radius(false)) }, 0.18)
				local tween = motion(morphShell, {
					Size = UDim2.fromOffset(targetSize.X, targetSize.Y),
					Position = UDim2.fromOffset(target.X + targetSize.X / 2, target.Y + targetSize.Y / 2),
				}, 0.18)
				tween.Completed:Once(function()
					if gui.Parent and version == windowVersion then
						morphShell.Visible = false
						restoreButton.Visible = true
					end
				end)
			end)
		end
		local function restoreUI(instant)
			instant = instant or not APPEARANCE.Motion
			windowVersion = windowVersion + 1
			local version, first = windowVersion, not hasPresented
			hasPresented = true
			resetPageFade(windowFade)
			resetBranding()
			if tweens[uiScale] then
				tweens[uiScale]:Cancel()
			end
			dock.Collapse()
			if tweens[morphShell] then
				tweens[morphShell]:Cancel()
			end
			uiScale.Scale = responsiveScale
			if instant then
				morphShell.Visible, mainFrame.Visible, shadowFrame.Visible, restoreButton.Visible =
					false, true, true, false
				return
			end
			local source, sourceSize = dock.Bounds()
			local position, size = windowBounds()
			local landing, landingSize = brandBounds(first and position or source, first and size or sourceSize)
			mainFrame.Visible, shadowFrame.Visible, restoreButton.Visible = false, false, false
			if first then
				source, sourceSize = landing, landingSize
			end
			startShell(source, sourceSize, first and 24 or dock.Radius(false))
			morphShell:SetAttribute("Phase", "Appear")
			if first then
				revealBrand(version, 0.026)
			else
				motion(morphShell, {
					Size = UDim2.fromOffset(landingSize.X, landingSize.Y),
					Position = UDim2.fromOffset(landing.X + landingSize.X / 2, landing.Y + landingSize.Y / 2),
				}, 0.14)
				task.delay(0.14, function()
					if gui.Parent and version == windowVersion then
						revealBrand(version, 0.01, 0.12)
					end
				end)
			end
			task.delay(first and 0.34 or 0.31, function()
				if not gui.Parent or version ~= windowVersion then
					return
				end
				fadeBrand()
				mainFrame.Visible, shadowFrame.Visible = true, true
				uiScale.Scale = responsiveScale
				fadePage(windowFade, 1, 0, 0.18)
				motion(morphShell.UIStroke, { Transparency = 1 }, 0.14)
				local tween = motion(morphShell, { BackgroundTransparency = 1 }, 0.18)
				tween.Completed:Once(function()
					if not gui.Parent or version ~= windowVersion then
						return
					end
					morphShell.Visible = false
					resetPageFade(windowFade)
				end)
			end)
		end

		minimizeButton.MouseButton1Click:Connect(function()
			minimizeUI(false)
		end)
		closeButton.MouseButton1Click:Connect(function()
			minimizeUI(false)
		end)
		dock.Restore.MouseButton1Click:Connect(function()
			restoreUI(false)
		end)

		local gesture
		local restoreWasDragged = false
		local function beginGesture(kind, input)
			if
				input.UserInputType ~= Enum.UserInputType.MouseButton1
				and input.UserInputType ~= Enum.UserInputType.Touch
			then
				return
			end
			gesture = {
				kind = kind,
				input = input,
				start = input.Position,
				position = (kind == "restore" and restoreButton or mainFrame).Position,
				size = mainFrame.Size,
				moved = false,
			}
			local target = kind == "restore" and restoreButton or mainFrame
			if tweens[target] then
				tweens[target]:Cancel()
			end
			if kind ~= "restore" then
				target:SetAttribute("DockX", nil)
				target:SetAttribute("DockY", nil)
			end
			if kind == "restore" then
				dock.SetDragging(true)
			end
			if kind ~= "restore" then
				closeDropdowns()
				closeSearch()
			end
		end
		topBar.InputBegan:Connect(function(input)
			beginGesture("window", input)
		end)
		resizeGrip.InputBegan:Connect(function(input)
			beginGesture("resize", input)
		end)
		restoreButton.InputBegan:Connect(function(input)
			beginGesture("restore", input)
		end)
		connect(UserInputService.InputChanged, function(input)
			if not gesture or (input.UserInputType ~= Enum.UserInputType.MouseMovement and input ~= gesture.input) then
				return
			end
			local delta = input.Position - gesture.start
			if delta.Magnitude > 5 and not gesture.moved then
				gesture.moved = true
				if gesture.kind == "restore" then
					dock.Detach()
					restoreButton:SetAttribute("DockX", nil)
					restoreButton:SetAttribute("DockY", nil)
				end
			end
			if gesture.kind == "resize" then
				local vp, scale = viewportSize(), responsiveScale
				mainFrame.Size = UDim2.fromOffset(
					math.clamp(
						gesture.size.X.Offset + delta.X / scale,
						math.min(360, (vp.X - 32) / scale),
						(vp.X - 32) / scale
					),
					math.clamp(
						gesture.size.Y.Offset + delta.Y / scale,
						math.min(360, (vp.Y - 32) / scale),
						(vp.Y - 32) / scale
					)
				)
				mainFrame.Position = gesture.position
					+ UDim2.fromOffset(
						(mainFrame.Size.X.Offset - gesture.size.X.Offset) * scale / 2,
						(mainFrame.Size.Y.Offset - gesture.size.Y.Offset) * scale / 2
					)
				isFullscreen = false
				fitWindow(false)
			else
				local target = gesture.kind == "restore" and restoreButton or mainFrame
				target.Position = gesture.position + UDim2.fromOffset(delta.X, delta.Y)
				if gesture.kind == "restore" then
					local vp = viewportSize()
					local x = target.Position.X.Scale * vp.X + target.Position.X.Offset
					local y = target.Position.Y.Scale * vp.Y + target.Position.Y.Offset
					local size, anchor = target.AbsoluteSize, target.AnchorPoint
					target.Position = UDim2.fromOffset(
						math.clamp(
							x,
							8 + size.X * anchor.X,
							math.max(8 + size.X * anchor.X, vp.X - size.X * (1 - anchor.X) - 8)
						),
						math.clamp(
							y,
							8 + size.Y * anchor.Y,
							math.max(8 + size.Y * anchor.Y, vp.Y - size.Y * (1 - anchor.Y) - 8)
						)
					)
				end
				if gesture.kind == "window" then
					fitWindow(false)
				end
			end
		end)
		connect(UserInputService.InputEnded, function(input)
			if not gesture or (input ~= gesture.input and input.UserInputType ~= Enum.UserInputType.MouseButton1) then
				return
			end
			local completed = gesture
			restoreWasDragged = completed.kind == "restore" and completed.moved
			gesture = nil
			if completed.kind == "restore" then
				dock.SetDragging(false)
			end
			if completed.moved then
				snapToEdges(completed.kind == "restore" and restoreButton or mainFrame)
			end
		end)
		restoreButton.MouseButton1Click:Connect(function()
			if not restoreWasDragged then
				restoreUI(false)
			end
			restoreWasDragged = false
		end)

		local function buildSearch()
			local mask = make("TextButton", "SearchDismiss", mainFrame, {
				Size = UDim2.fromScale(1, 1),
				Text = "",
				BackgroundColor3 = COLORS.shadow,
				BackgroundTransparency = 0.25,
				Visible = false,
				ZIndex = 600,
			})
			local panel = make("Frame", "SearchPanel", mainFrame, {
				Size = UDim2.new(1, -48, 0, 360),
				Position = UDim2.fromOffset(24, 76),
				BackgroundColor3 = COLORS.glassSurface,
				Visible = false,
				ZIndex = 601,
			})
			applyGlass(
				panel,
				{ corner = CORNER.large, stroke = true, strokeColor = COLORS.accentCyan, strokeTransparency = 0.5 }
			)
			icon(panel, "search", 20, UDim2.fromOffset(18, 19), COLORS.accentCyan)
			local input = make("TextBox", "SearchInput", panel, {
				Size = UDim2.new(1, -76, 0, 54),
				Position = UDim2.fromOffset(50, 0),
				BackgroundTransparency = 1,
				PlaceholderText = "Search features & workspaces...",
				PlaceholderColor3 = COLORS.textMuted,
				Text = "",
				TextColor3 = COLORS.textWhite,
				Font = FONTS.Body,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
				ClearTextOnFocus = false,
				ZIndex = 602,
			})
			local results = make("ScrollingFrame", "Results", panel, {
				Size = UDim2.new(1, -20, 1, -98),
				Position = UDim2.fromOffset(10, 58),
				BackgroundTransparency = 1,
				ScrollBarThickness = 2,
				ScrollBarImageColor3 = COLORS.accentMuted,
				CanvasSize = UDim2.new(),
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
				ZIndex = 602,
			})
			applyListLayout(results, 4)
			local hint = text("SearchHint", panel, "JUMP TO A FEATURE  /  ESC TO CLOSE", 9, COLORS.textMuted, {
				Size = UDim2.new(1, -36, 0, 24),
				Position = UDim2.new(0, 18, 1, -31),
				ZIndex = 602,
			})
			local function close()
				mask.Visible, panel.Visible = false, false
				input:ReleaseFocus()
			end
			local function buildResults()
				for _, child in ipairs(results:GetChildren()) do
					if child:IsA("GuiObject") then
						child:Destroy()
					end
				end
				local query = input.Text:lower()
				local count = 0
				local function result(label, name, frame)
					count = count + 1
					local button = make("TextButton", "Result", results, {
						Size = UDim2.new(1, -4, 0, 44),
						BackgroundColor3 = COLORS.glassCard,
						BackgroundTransparency = 0.3,
						Text = "",
						ZIndex = 603,
						LayoutOrder = count,
					})
					applyGlass(button, { corner = CORNER.small })
					icon(button, (tabDetails[name] or { "layers" })[1], 17, UDim2.fromOffset(12, 13), COLORS.accentCyan)
					text(
						"Label",
						button,
						label,
						12,
						COLORS.textPrimary,
						{ Size = UDim2.new(0.7, -40, 1, 0), Position = UDim2.fromOffset(40, 0), ZIndex = 604 }
					)
					text("Location", button, name, 10, COLORS.textMuted, {
						Size = UDim2.new(0.3, -14, 1, 0),
						Position = UDim2.new(0.7, 0, 0, 0),
						TextXAlignment = Enum.TextXAlignment.Right,
						ZIndex = 604,
					})
					button.MouseEnter:Connect(function()
						motion(button, { BackgroundTransparency = 0 })
					end)
					button.MouseLeave:Connect(function()
						motion(button, { BackgroundTransparency = 0.3 })
					end)
					button.MouseButton1Click:Connect(function()
						close()
						selectTab(name)
						if not frame then
							return
						end
						local ancestor = frame.Parent
						while ancestor and ancestor ~= mainFrame do
							if sectionOpeners[ancestor] then
								sectionOpeners[ancestor]()
							end
							ancestor = ancestor.Parent
						end
						task.delay(0.32, function()
							if not frame.Parent or activeTab ~= name then
								return
							end
							local scroll = tabs[name].Frame
							local y = frame.AbsolutePosition.Y
								- scroll.AbsolutePosition.Y
								+ scroll.CanvasPosition.Y
								- 30
							scroll.CanvasPosition = Vector2.new(0, math.max(0, y))
							local original = frame.BackgroundTransparency
							frame.BackgroundTransparency = 0
							motion(frame, { BackgroundTransparency = original }, 0.8)
						end)
					end)
				end
				for name in pairs(tabs) do
					if query == "" or name:lower():find(query, 1, true) then
						result(name, name)
					end
				end
				if query ~= "" then
					for _, frame in ipairs(contentArea:GetDescendants()) do
						local label = frame:GetAttribute("SearchLabel")
						if label and label:lower():find(query, 1, true) and count < 12 then
							for name, tab in pairs(tabs) do
								if tab.Frame:IsAncestorOf(frame) then
									result(label, name, frame)
									break
								end
							end
						end
					end
				end
				hint.Text = count == 0 and "NO MATCHES  /  TRY ANOTHER FEATURE" or count .. " RESULTS  /  ESC TO CLOSE"
			end
			input:GetPropertyChangedSignal("Text"):Connect(buildResults)
			mask.MouseButton1Click:Connect(close)
			local function open()
				closeDropdowns()
				local height = math.min(360, mainFrame.Size.Y.Offset - 104)
				panel.Size = UDim2.new(1, -48, 0, height)
				mask.Visible, panel.Visible = true, true
				panel.Position = UDim2.fromOffset(24, 86)
				motion(panel, { Position = UDim2.fromOffset(24, 76) }, 0.22)
				input.Text = ""
				buildResults()
				input:CaptureFocus()
			end
			searchButton.MouseButton1Click:Connect(open)
			return { Open = open, Close = close, Panel = panel, Input = input }
		end
		local search = buildSearch()
		closeSearch = search.Close
		local toggleKey = Enum.KeyCode.RightControl
		connect(UserInputService.InputBegan, function(input, processed)
			if UserInputService:GetFocusedTextBox() then
				if input.KeyCode == Enum.KeyCode.Escape then
					closeSearch()
					closeDropdowns()
				end
				return
			end
			if processed then
				return
			end
			if input.KeyCode == toggleKey then
				if mainFrame.Visible then
					minimizeUI(false)
				else
					restoreUI(false)
				end
			elseif input.KeyCode == Enum.KeyCode.Slash and mainFrame.Visible then
				search.Open()
			elseif input.KeyCode == Enum.KeyCode.Escape then
				closeDropdowns()
				closeSearch()
			end
		end)

		local function buildHome(parent)
			local hero = make("Frame", "WelcomeCard", parent, {
				Size = UDim2.new(1, 0, 0, 116),
				BackgroundColor3 = Color3.new(1, 1, 1),
				LayoutOrder = 0,
				ZIndex = 3,
			})
			applyGlass(
				hero,
				{ corner = CORNER.large, stroke = true, strokeColor = COLORS.borderGlow, strokeTransparency = 0.6 }
			)
			gradient(hero, COLORS.glassSurface, COLORS.glassSurface:Lerp(COLORS.accentViolet, 0.12), 20)
			local gameImage = make("ImageLabel", "GameThumbnail", hero, {
				Size = UDim2.fromOffset(72, 72),
				Position = UDim2.fromOffset(18, 22),
				Image = "rbxthumb://type=GameIcon&id=" .. tostring(game.GameId) .. "&w=150&h=150",
				BackgroundColor3 = COLORS.glassCard,
				ZIndex = 4,
			})
			applyGlass(
				gameImage,
				{ corner = CORNER.medium, stroke = true, strokeColor = COLORS.borderGlass, strokeTransparency = 0.65 }
			)
			text("Eyebrow", hero, "CURRENT EXPERIENCE", 11, COLORS.accentCyan, {
				Size = UDim2.new(1, -132, 0, 18),
				Position = UDim2.fromOffset(110, 17),
			})
			text("Greeting", hero, CONTEXT.Game, 22, COLORS.textWhite, {
				Size = UDim2.new(1, -132, 0, 42),
				Position = UDim2.fromOffset(110, 36),
				Font = FONTS.Heading,
			})
			local activity = text("Activity", hero, "Connecting to your session", 12, COLORS.textSecondary, {
				Size = UDim2.new(1, -132, 0, 20),
				Position = UDim2.fromOffset(110, 80),
			})
			local metricRow = make(
				"Frame",
				"SessionMetrics",
				parent,
				{ Size = UDim2.new(1, 0, 0, 84), BackgroundTransparency = 1, LayoutOrder = 1 }
			)
			local metrics = {}
			for index, info in ipairs({
				{ "activity", "FRAME RATE", COLORS.successGreen },
				{ "wifi", "LATENCY", COLORS.accentCyan },
				{ "clock", "SESSION", COLORS.accentViolet },
			}) do
				local card = make("Frame", "Metric" .. index, metricRow, {
					Size = UDim2.new(1 / 3, -7, 1, 0),
					Position = UDim2.new((index - 1) / 3, (index - 1) * 3.5, 0, 0),
					BackgroundColor3 = COLORS.glassCard,
					ZIndex = 3,
				})
				applyGlass(card, { stroke = true, strokeTransparency = 0.78 })
				icon(card, info[1], 15, UDim2.fromOffset(14, 13), info[3])
				local caption = text(
					"Label",
					card,
					info[2],
					8,
					COLORS.textMuted,
					{ Size = UDim2.new(1, -48, 0, 18), Position = UDim2.fromOffset(36, 11) }
				)
				local value = text(
					"Value",
					card,
					"--",
					24,
					COLORS.textWhite,
					{ Size = UDim2.new(1, -28, 0, 30), Position = UDim2.fromOffset(14, 36), Font = FONTS.Heading }
				)
				local track = make("Frame", "Track", card, {
					Size = UDim2.new(1, -28, 0, 3),
					Position = UDim2.new(0, 14, 1, -14),
					BackgroundColor3 = COLORS.glassHover,
					ZIndex = 4,
				})
				applyGlass(track, { corner = CORNER.pill })
				local fill = make(
					"Frame",
					"Fill",
					track,
					{ Size = UDim2.fromScale(0.7, 1), BackgroundColor3 = info[3], ZIndex = 5 }
				)
				applyGlass(fill, { corner = CORNER.pill })
				metrics[index] = { Value = value, Fill = fill, Caption = caption, Icon = card.Icon }
				card.MouseEnter:Connect(function()
					motion(card, { BackgroundColor3 = COLORS.glassHover })
					motion(card.UIStroke, {
						Transparency = 0.35,
						Color = ({ COLORS.successGreen, COLORS.accentCyan, COLORS.accentViolet })[index],
					})
				end)
				card.MouseLeave:Connect(function()
					motion(card, { BackgroundColor3 = COLORS.glassCard })
					motion(card.UIStroke, { Transparency = 0.78, Color = COLORS.borderGlass })
				end)
			end
			local shortcutHeader = text(
				"QuickAccessTitle",
				parent,
				"Jump back in",
				13,
				COLORS.textPrimary,
				{ Size = UDim2.new(1, 0, 0, 27), LayoutOrder = 2, Font = FONTS.Heading }
			)
			local shortcuts = make(
				"Frame",
				"QuickAccess",
				parent,
				{ Size = UDim2.new(1, 0, 0, 94), BackgroundTransparency = 1, LayoutOrder = 3 }
			)
			for index, info in ipairs({
				{ "Main", "zap", "Main features" },
				{ "Visuals", "eye", "ESP and visuals" },
				{ "Misc", "settings", "Make it yours" },
			}) do
				local button = make("TextButton", "Quick_" .. info[1], shortcuts, {
					Size = UDim2.new(1 / 3, -7, 1, 0),
					Position = UDim2.new((index - 1) / 3, (index - 1) * 3.5, 0, 0),
					BackgroundColor3 = COLORS.glassCard,
					Text = "",
					ZIndex = 3,
				})
				applyGlass(button, { stroke = true, strokeTransparency = 0.78 })
				local glyph = icon(
					button,
					info[2],
					21,
					UDim2.fromOffset(14, 14),
					index == 3 and COLORS.accentViolet or COLORS.accentCyan
				)
				text(
					"Title",
					button,
					info[1] == "Misc" and "Settings" or info[1],
					13,
					COLORS.textWhite,
					{ Size = UDim2.new(1, -28, 0, 22), Position = UDim2.fromOffset(14, 45), Font = FONTS.Heading }
				)
				local subtitle = text(
					"Subtitle",
					button,
					info[3],
					9,
					COLORS.textMuted,
					{ Size = UDim2.new(1, -28, 0, 18), Position = UDim2.fromOffset(14, 69) }
				)
				icon(button, "arrow", 15, UDim2.new(1, -30, 0, 16), COLORS.textMuted).Name = "Arrow"
				button.MouseEnter:Connect(function()
					motion(button, { BackgroundColor3 = COLORS.glassActive })
					motion(glyph, { Rotation = -8, Position = UDim2.fromOffset(14, 11) }, 0.22)
					motion(button.Arrow, { Position = UDim2.new(1, -26, 0, 16), ImageColor3 = COLORS.accentCyan })
				end)
				button.MouseLeave:Connect(function()
					motion(button, { BackgroundColor3 = COLORS.glassCard })
					motion(glyph, { Rotation = 0, Position = UDim2.fromOffset(14, 14) })
					motion(button.Arrow, { Position = UDim2.new(1, -30, 0, 16), ImageColor3 = COLORS.textMuted })
				end)
				button.MouseButton1Click:Connect(function()
					selectTab(info[1])
				end)
				buttonFeedback(button)
			end
			local tip = make("TextButton", "SearchFeatures", parent, {
				Size = UDim2.new(1, 0, 0, 48),
				Text = "",
				BackgroundColor3 = COLORS.glassSurface,
				LayoutOrder = 4,
				ZIndex = 3,
			})
			applyGlass(tip, { corner = CORNER.medium })
			icon(tip, "search", 17, UDim2.fromOffset(15, 15), COLORS.accentViolet)
			text(
				"Hint",
				tip,
				"Less searching. More doing.  /  Find any feature",
				11,
				COLORS.textSecondary,
				{ Size = UDim2.new(1, -78, 1, 0), Position = UDim2.fromOffset(43, 0) }
			)
			icon(tip, "right", 16, UDim2.new(1, -32, 0, 16))
			tip.MouseButton1Click:Connect(search.Open)
			local function responsive()
				local small = parent.AbsoluteSize.X < 400
				for index, metric in ipairs(metrics) do
					metric.Caption.Text = small and ({ "FPS", "PING", "TIME" })[index]
						or ({ "FRAME RATE", "LATENCY", "SESSION" })[index]
					metric.Caption.Position = UDim2.fromOffset(small and 32 or 36, 11)
					metric.Caption.Size = UDim2.new(1, small and -40 or -48, 0, 18)
					metric.Value.TextSize = small and 18 or 24
					metric.Value.Position = UDim2.fromOffset(small and 10 or 14, 36)
					metric.Value.Size = UDim2.new(1, small and -16 or -28, 0, 30)
				end
				for _, button in ipairs(shortcuts:GetChildren()) do
					if button:IsA("GuiButton") then
						button.Subtitle.Visible = not small
						button.Arrow.Visible = not small
						button.Title.TextSize = small and 11 or 13
						button.Title.Position = UDim2.fromOffset(small and 10 or 14, 45)
						button.Title.Size = UDim2.new(1, small and -20 or -28, 0, 22)
					end
				end
				local narrow = parent.AbsoluteSize.X < 400
				hero.Size = UDim2.new(1, 0, 0, narrow and 124 or 116)
				gameImage.Size = UDim2.fromOffset(narrow and 48 or 72, narrow and 48 or 72)
				gameImage.Position = UDim2.fromOffset(narrow and 14 or 18, narrow and 38 or 22)
				local inset = narrow and 76 or 110
				hero.Eyebrow.Position = UDim2.fromOffset(inset, 17)
				hero.Eyebrow.Size = UDim2.new(1, -inset - 16, 0, 18)
				hero.Greeting.Position = UDim2.fromOffset(inset, 36)
				hero.Greeting.Size = UDim2.new(1, -inset - 16, 0, 44)
				hero.Greeting.TextSize = narrow and 17 or 22
				hero.Greeting.TextWrapped = narrow
				hero.Activity.Position = UDim2.fromOffset(inset, narrow and 87 or 80)
				hero.Activity.Size = UDim2.new(1, -inset - 16, 0, 26)
				hero.Activity.TextSize = narrow and 11 or 12
				hero.Activity.TextWrapped = narrow
			end
			parent:GetPropertyChangedSignal("AbsoluteSize"):Connect(responsive)
			responsive()
			return { Metrics = metrics, Activity = activity }
		end

		local function createButtonRow(labelText, defaultButtonText, isDropdown)
			local row = Instance.new("Frame")
			row.Name = "DropdownRow_" .. tostring(labelText)
			row.Size = UDim2.new(1, 0, 0, 48)
			row.BackgroundColor3 = COLORS.glassCard
			row.BackgroundTransparency = 0
			row.BorderSizePixel = 0
			registerControl(row, labelText, isDropdown and "layers" or "arrow")

			applyGlass(row, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.85,
			})

			local label = Instance.new("TextLabel")
			label.Size = UDim2.new(0.51, -48, 1, 0)
			label.Position = UDim2.new(0, 42, 0, 0)
			label.BackgroundTransparency = 1
			label.Text = labelText
			label.TextColor3 = COLORS.textPrimary
			label.Font = FONTS.Body
			label.TextSize = 14
			label.TextXAlignment = Enum.TextXAlignment.Left
			label.TextTruncate = Enum.TextTruncate.AtEnd
			label.ClipsDescendants = true
			label.Parent = row

			local button = Instance.new("TextButton")
			button.Size = UDim2.new(0.45, -12, 0, 32)
			button.Position = UDim2.new(0.55, 0, 0.5, -16)
			button.BackgroundColor3 = COLORS.glassPrimary
			button.BackgroundTransparency = 0.2
			button.BorderSizePixel = 0
			button.Text = ""
			button.ZIndex = 3
			button.Active = true
			button.Selectable = true
			button.Parent = row

			local buttonCorner = Instance.new("UICorner")
			buttonCorner.CornerRadius = CORNER.small
			buttonCorner.Parent = button

			local buttonStroke = Instance.new("UIStroke")
			buttonStroke.Color = COLORS.borderGlass
			buttonStroke.Thickness = 1
			buttonStroke.Transparency = 0.72
			buttonStroke.Parent = button

			local hasDropdownArrow = (isDropdown == true)

			local btnTextLabel = Instance.new("TextLabel")
			btnTextLabel.Name = "ButtonText"
			btnTextLabel.Size = hasDropdownArrow and UDim2.new(1, -24, 1, 0) or UDim2.new(1, -12, 1, 0)
			btnTextLabel.Position = hasDropdownArrow and UDim2.new(0, 8, 0, 0) or UDim2.new(0, 6, 0, 0)
			btnTextLabel.BackgroundTransparency = 1
			btnTextLabel.Text = defaultButtonText or "Action"
			btnTextLabel.TextColor3 = COLORS.textWhite
			btnTextLabel.Font = FONTS.Heading
			btnTextLabel.TextSize = 12
			btnTextLabel.TextXAlignment = hasDropdownArrow and Enum.TextXAlignment.Left or Enum.TextXAlignment.Center
			btnTextLabel.TextTruncate = Enum.TextTruncate.AtEnd
			btnTextLabel.ZIndex = 4
			btnTextLabel.Parent = button

			if hasDropdownArrow then
				icon(button, "down", 14, UDim2.new(1, -20, 0.5, -7), COLORS.accentCyan).Name = "Arrow"
			end
			buttonFeedback(button)

			local rawButton = button
			local wrapper = {
				_raw = rawButton,
				MouseButton1Click = rawButton.MouseButton1Click,
				MouseButton1Down = rawButton.MouseButton1Down,
				MouseEnter = rawButton.MouseEnter,
				MouseLeave = rawButton.MouseLeave,
			}
			setmetatable(wrapper, {
				__index = function(_, k)
					if k == "Text" then
						return btnTextLabel.Text
					end
					local ok, val = pcall(function()
						return rawButton[k]
					end)
					if ok then
						if type(val) == "function" then
							return function(_, ...)
								return val(rawButton, ...)
							end
						end
						return val
					end
					return nil
				end,
				__newindex = function(_, k, v)
					if k == "Text" then
						btnTextLabel.Text = tostring(v)
					else
						pcall(function()
							rawButton[k] = v
						end)
					end
				end,
			})

			return row, wrapper
		end

		local function createDropdownMenu(options, defaultSelectedName, onUpdateCallback, isSingleSelect)
			options = options or {}
			local selectedMap = {}
			if isSingleSelect then
				selectedMap[defaultSelectedName or (options and options[1]) or "Select"] = true
			end

			local overlay = Instance.new("Frame")
			overlay.Size = UDim2.fromOffset(280, 300)
			overlay.Name = "DropdownOverlay"
			overlay.Position = UDim2.fromOffset(200, 150)
			overlay.BackgroundColor3 = COLORS.glassSurface
			overlay.BackgroundTransparency = 0
			overlay.BorderSizePixel = 0
			overlay.Visible = false
			overlay.ZIndex = 500
			overlay.Parent = mainFrame

			applyGlass(overlay, {
				corner = CORNER.medium,
				stroke = true,
				strokeColor = COLORS.borderGlow,
				strokeThickness = 1.5,
				strokeTransparency = TRANSPARENCY.borderGlow,
				gradient = true,
				gradientRotation = 145,
			})

			local searchBox = Instance.new("TextBox")
			searchBox.Name = "SearchBox"
			searchBox.ClearTextOnFocus = false
			searchBox.Size = UDim2.new(1, -20, 0, 34)
			applyPadding(searchBox, 10, 10, 0, 0)
			searchBox.Position = UDim2.new(0, 10, 0, 10)
			searchBox.BackgroundColor3 = COLORS.glassSurface
			searchBox.BackgroundTransparency = 0.25
			searchBox.Text = ""
			searchBox.PlaceholderText = "Search..."
			searchBox.PlaceholderColor3 = COLORS.textMuted
			searchBox.TextColor3 = COLORS.textWhite
			searchBox.Font = FONTS.Body
			searchBox.TextSize = 12
			searchBox.ZIndex = 501
			searchBox.Parent = overlay

			applyGlass(searchBox, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.85,
			})

			local scrollContainer = Instance.new("ScrollingFrame")
			scrollContainer.Size = UDim2.new(1, -16, 1, -56)
			scrollContainer.Position = UDim2.new(0, 8, 0, 48)
			scrollContainer.BackgroundTransparency = 1
			scrollContainer.BorderSizePixel = 0
			scrollContainer.ScrollBarThickness = 3
			scrollContainer.ScrollBarImageColor3 = COLORS.accentCyan
			scrollContainer.CanvasSize = UDim2.new(0, 0, 0, 0)
			scrollContainer.ZIndex = 501
			scrollContainer.Parent = overlay

			local scrollLayout = Instance.new("UIListLayout")
			scrollLayout.SortOrder = Enum.SortOrder.LayoutOrder
			scrollLayout.Padding = UDim.new(0, 4)
			scrollLayout.VerticalAlignment = Enum.VerticalAlignment.Top
			scrollLayout.Parent = scrollContainer

			applyPadding(scrollContainer, 4, 4, 4, 4)

			scrollLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
				scrollContainer.CanvasSize = UDim2.new(0, 0, 0, scrollLayout.AbsoluteContentSize.Y + 8)
			end)

			local optionRows = {}

			local function getSelectedList()
				local list = {}
				if isSingleSelect then
					for optName, isSel in pairs(selectedMap) do
						if isSel then
							table.insert(list, optName)
						end
					end
					if #list == 0 and defaultSelectedName then
						table.insert(list, defaultSelectedName)
					end
				else
					for _, optName in ipairs(options) do
						if selectedMap[optName] == true then
							table.insert(list, optName)
						end
					end
				end
				return list
			end

			local function updateSummary(skipCallback)
				local activeList = getSelectedList()
				local summaryText = ""
				if isSingleSelect then
					summaryText = activeList[1] or defaultSelectedName or (options and options[1]) or "Select"
				else
					if #activeList == 0 then
						summaryText = "None Selected"
					elseif #activeList == #options and #options > 1 then
						summaryText = "All Selected (" .. tostring(#options) .. ")"
					elseif #activeList <= 2 then
						summaryText = table.concat(activeList, ", ")
					else
						summaryText = string.format("%s, %s (+%d more)", activeList[1], activeList[2], #activeList - 2)
					end
				end

				if not skipCallback and onUpdateCallback then
					onUpdateCallback(summaryText, activeList, selectedMap)
				end
				return summaryText, activeList
			end

			local function buildOptionRows(optList)
				options = optList or options or {}
				searchBox.Text = ""
				for _, item in ipairs(optionRows) do
					if item.Card and item.Card.Parent then
						item.Card:Destroy()
					end
				end
				table.clear(optionRows)

				if isSingleSelect and #options <= 4 then
					searchBox.Visible = false
					scrollContainer.Position = UDim2.new(0, 8, 0, 10)
					scrollContainer.Size = UDim2.new(1, -16, 1, -20)
					overlay.Size = UDim2.fromOffset(280, #options * 42 + 20)
				else
					searchBox.Visible = true
					scrollContainer.Position = UDim2.new(0, 8, 0, 48)
					scrollContainer.Size = UDim2.new(1, -16, 1, -56)
					overlay.Size = UDim2.fromOffset(280, 300)
				end
				overlay:SetAttribute("PreferredHeight", overlay.Size.Y.Offset)

				for idx, name in ipairs(options) do
					local card = Instance.new("TextButton")
					card.Size = UDim2.new(1, 0, 0, 38)
					card.BackgroundColor3 = COLORS.glassActive
					card.BackgroundTransparency = (selectedMap[name] == true) and 0.15 or 1
					card.BorderSizePixel = 0
					card.Text = ""
					card.LayoutOrder = idx
					card.ZIndex = 502
					card.Parent = scrollContainer

					local cCorner = Instance.new("UICorner")
					cCorner.CornerRadius = CORNER.small
					cCorner.Parent = card

					local indicator = Instance.new("ImageLabel")
					indicator.Image = "rbxassetid://" .. ICONS.check
					indicator.ImageColor3 = COLORS.accentCyan
					indicator.BackgroundTransparency = 1
					indicator.Size = UDim2.fromOffset(16, 16)
					indicator.Position = UDim2.new(1, -24, 0.5, -8)
					indicator.BackgroundColor3 = COLORS.accentCyan
					indicator.BorderSizePixel = 0
					indicator.Visible = (selectedMap[name] == true)
					indicator.ZIndex = 503
					indicator.Parent = card

					local indCorner = Instance.new("UICorner")
					indCorner.CornerRadius = UDim.new(0, 2)
					indCorner.Parent = indicator

					local label = Instance.new("TextLabel")
					label.Size = UDim2.new(1, -20, 1, 0)
					label.Position = UDim2.new(0, 14, 0, 0)
					label.BackgroundTransparency = 1
					label.Text = name
					label.TextColor3 = (selectedMap[name] == true) and COLORS.textWhite or COLORS.textSecondary
					label.Font = (selectedMap[name] == true) and FONTS.Heading or FONTS.Body
					label.TextSize = 12
					label.TextXAlignment = Enum.TextXAlignment.Left
					label.TextTruncate = Enum.TextTruncate.AtEnd
					label.ClipsDescendants = true
					label.ZIndex = 503
					label.Parent = card

					table.insert(optionRows, { Name = name, Card = card, Indicator = indicator, Label = label })
					card.MouseEnter:Connect(function()
						motion(card, { BackgroundTransparency = selectedMap[name] and 0.15 or 0.45 })
					end)
					card.MouseLeave:Connect(function()
						motion(card, { BackgroundTransparency = selectedMap[name] and 0.15 or 1 })
					end)

					card.MouseButton1Click:Connect(function()
						if isSingleSelect then
							selectedMap = { [name] = true }
							for _, item in ipairs(optionRows) do
								local isThis = (item.Name == name)
								item.Card.BackgroundTransparency = isThis and 0.15 or 1
								item.Indicator.Visible = isThis
								item.Label.TextColor3 = isThis and COLORS.textWhite or COLORS.textSecondary
								item.Label.Font = isThis and FONTS.Heading or FONTS.Body
							end
							updateSummary(false)
							closeDropdowns()
						else
							selectedMap[name] = not selectedMap[name]
							local isSel = (selectedMap[name] == true)
							card.BackgroundTransparency = isSel and 0.15 or 1
							indicator.Visible = isSel
							label.TextColor3 = isSel and COLORS.textWhite or COLORS.textSecondary
							label.Font = isSel and FONTS.Heading or FONTS.Body
							updateSummary(false)
						end
					end)
				end
			end

			searchBox:GetPropertyChangedSignal("Text"):Connect(function()
				local filter = string.lower(searchBox.Text)
				for _, item in ipairs(optionRows) do
					if filter == "" or string.find(string.lower(item.Name), filter, 1, true) then
						item.Card.Visible = true
					else
						item.Card.Visible = false
					end
				end
			end)

			buildOptionRows(options)

			local function setSelectedList(inputVal, skipCallback)
				if isSingleSelect then
					selectedMap = { [tostring(inputVal)] = true }
				elseif type(inputVal) == "table" then
					if #inputVal > 0 then
						selectedMap = {}
						for _, name in ipairs(inputVal) do
							selectedMap[name] = true
						end
					else
						selectedMap = inputVal
					end
				end
				for _, item in ipairs(optionRows) do
					local isSel = (selectedMap[item.Name] == true)
					item.Card.BackgroundTransparency = isSel and 0.15 or 1
					item.Indicator.Visible = isSel
					item.Label.TextColor3 = isSel and COLORS.textWhite or COLORS.textSecondary
					item.Label.Font = isSel and FONTS.Heading or FONTS.Body
				end
				return updateSummary(skipCallback)
			end

			return overlay, setSelectedList, buildOptionRows
		end

		local function openDropdown(overlay, button)
			if activeOverlay == overlay then
				closeDropdowns()
				return
			end
			closeDropdowns()
			local scale = uiScale.Scale
			local width = math.min(280, mainFrame.Size.X.Offset - 32)
			local height = math.min(overlay:GetAttribute("PreferredHeight") or 300, mainFrame.Size.Y.Offset - 88)
			local relative = (button.AbsolutePosition - mainFrame.AbsolutePosition) / scale
			local x =
				math.clamp(relative.X + button.AbsoluteSize.X / scale - width, 16, mainFrame.Size.X.Offset - width - 16)
			local y = relative.Y + button.AbsoluteSize.Y / scale + 6
			if y + height > mainFrame.Size.Y.Offset - 16 then
				y = math.max(68, relative.Y - height - 6)
			end
			y = math.clamp(y, 68, math.max(68, mainFrame.Size.Y.Offset - height - 16))
			overlay.Size = UDim2.fromOffset(width, height)
			overlay.Position = UDim2.fromOffset(x, y + 6)
			activeOverlay = overlay
			activeTrigger = button
			refreshPageTheme(overlay)
			overlay.Visible, dropdownDismissArea.Visible = true, true
			motion(overlay, { Position = UDim2.fromOffset(x, y) }, 0.2)
			if button:FindFirstChild("Arrow") then
				motion(button.Arrow, { Rotation = 180 }, 0.2)
			end
		end

		local function createSingleDropdown(parent, labelText, options, defaultSelectedName, callback, layoutOrder)
			local currentVal = defaultSelectedName or (options and options[1]) or "Select"
			local row, btnWrapper = createButtonRow(labelText, currentVal, true)
			row.LayoutOrder = layoutOrder or 1
			row.Parent = parent

			local overlay, setSelectedList, rebuildOptions = createDropdownMenu(
				options,
				currentVal,
				function(summaryText, activeList, selectedMap)
					btnWrapper.Text = summaryText
					currentVal = summaryText
					if callback then
						task.spawn(callback, summaryText)
					end
				end,
				true
			)
			row.Destroying:Once(function()
				if activeOverlay == overlay then
					closeDropdowns()
				end
				overlay:Destroy()
			end)

			btnWrapper.MouseButton1Click:Connect(function()
				openDropdown(overlay, btnWrapper._raw)
			end)

			return {
				Frame = row,
				Button = btnWrapper,
				Set = function(v)
					currentVal = v
					btnWrapper.Text = tostring(v)
					setSelectedList(tostring(v), true)
				end,
				Refresh = function(newOptions, newDefault)
					currentVal = newDefault or currentVal or (newOptions and newOptions[1]) or "Select"
					btnWrapper.Text = tostring(currentVal)
					rebuildOptions(newOptions, tostring(currentVal))
					setSelectedList(tostring(currentVal), true)
				end,
				Get = function()
					return currentVal
				end,
			}
		end

		local function createMultiDropdown(parent, labelText, options, defaultSelectedMap, callback, layoutOrder)
			local row, btnWrapper = createButtonRow(labelText, "None Selected", true)
			row.LayoutOrder = layoutOrder or 1
			row.Parent = parent

			local currentMap = defaultSelectedMap or {}
			local overlay, setSelectedList, rebuildOptions = createDropdownMenu(
				options,
				"None",
				function(summaryText, activeList, selectedMap)
					btnWrapper.Text = summaryText
					currentMap = selectedMap
					if callback then
						task.spawn(callback, selectedMap, activeList)
					end
				end,
				false
			)
			row.Destroying:Once(function()
				if activeOverlay == overlay then
					closeDropdowns()
				end
				overlay:Destroy()
			end)

			if defaultSelectedMap then
				local sumText = setSelectedList(defaultSelectedMap, true)
				btnWrapper.Text = sumText
			end

			btnWrapper.MouseButton1Click:Connect(function()
				openDropdown(overlay, btnWrapper._raw)
			end)

			return {
				Frame = row,
				Button = btnWrapper,
				Set = function(newMap)
					currentMap = newMap or {}
					local sumText = setSelectedList(currentMap, true)
					btnWrapper.Text = sumText
				end,
				Refresh = function(newOptions, newDefaultMap)
					currentMap = newDefaultMap or currentMap or {}
					rebuildOptions(newOptions)
					local sumText = setSelectedList(currentMap, true)
					btnWrapper.Text = sumText
				end,
				Get = function()
					return currentMap
				end,
			}
		end

		local function createSection(parent, title, layoutOrder, defaultExpanded)
			local expanded = defaultExpanded == true
			local header = make("TextButton", "SectionHeader_" .. title, parent, {
				Size = UDim2.new(1, 0, 0, 52),
				BackgroundColor3 = COLORS.glassSurface,
				BackgroundTransparency = 0.04,
				Text = "",
				AutoButtonColor = false,
				LayoutOrder = (layoutOrder or 1) * 2 - 1,
				ZIndex = 3,
			})
			applyGlass(
				header,
				{ corner = CORNER.medium, stroke = true, strokeColor = COLORS.borderGlass, strokeTransparency = 0.84 }
			)
			local iconTile = make("Frame", "SectionIcon", header, {
				Size = UDim2.fromOffset(32, 32),
				Position = UDim2.fromOffset(10, 10),
				BackgroundColor3 = COLORS.glassActive,
				ZIndex = 4,
			})
			applyGlass(iconTile, { corner = CORNER.small })
			local glyph = icon(iconTile, "layers", 16, UDim2.fromOffset(8, 8), COLORS.accentCyan)
			glyph.ZIndex = 5
			local heading = text("HeaderTitle", header, title, 15, COLORS.textWhite, {
				Size = UDim2.new(1, -172, 1, 0),
				Position = UDim2.fromOffset(54, 0),
				Font = FONTS.Heading,
			})
			local countLabel = text("Count", header, "", 12, COLORS.textSecondary, {
				Size = UDim2.fromOffset(60, 24),
				Position = UDim2.new(1, -108, 0.5, -12),
				BackgroundColor3 = COLORS.glassCard,
				TextXAlignment = Enum.TextXAlignment.Center,
			})
			applyGlass(countLabel, { corner = CORNER.pill })
			local arrowTile = make("Frame", "CollapseControl", header, {
				Size = UDim2.fromOffset(28, 28),
				Position = UDim2.new(1, -38, 0.5, -14),
				BackgroundColor3 = COLORS.glassCard,
				ZIndex = 4,
			})
			applyGlass(arrowTile, { corner = CORNER.small })
			local arrow = icon(header, "down", 16, UDim2.new(1, -32, 0.5, -8), COLORS.textSecondary)
			arrow.ZIndex = 5
			arrow.Name = "Arrow"
			arrow.Rotation = expanded and 0 or -90
			local container = make("Frame", "Container", parent, {
				Size = UDim2.new(1, 0, 0, 0),
				BackgroundColor3 = COLORS.glassCard,
				LayoutOrder = (layoutOrder or 1) * 2,
				ClipsDescendants = true,
				Visible = expanded,
			})
			applyGlass(container, { stroke = true, strokeTransparency = 0.78 })
			local content = make("Frame", "Content", container, {
				Size = UDim2.new(1, -16, 0, 0),
				Position = UDim2.fromOffset(8, 8),
				BackgroundTransparency = 1,
			})
			local layout = applyListLayout(content, 4)
			local function updateHeight(animate)
				local height = layout.AbsoluteContentSize.Y
				content.Size = UDim2.new(1, -16, 0, height)
				container.Visible = true
				local target = UDim2.new(1, 0, 0, expanded and height + 16 or 0)
				header:SetAttribute("Expanded", expanded)
				if animate then
					local tween = motion(container, { Size = target }, expanded and 0.28 or 0.2)
					tween.Completed:Once(function(state)
						if state == Enum.PlaybackState.Completed and container.Parent and not expanded then
							container.Visible = false
						end
					end)
				else
					if tweens[container] then
						tweens[container]:Cancel()
					end
					container.Size, container.Visible = target, expanded
				end
				motion(arrow, { Rotation = expanded and 0 or -90 }, 0.2)
				local count = 0
				for _, child in ipairs(content:GetChildren()) do
					if child:IsA("GuiObject") then
						count = count + 1
					end
				end
				countLabel.Text = tostring(count) .. (count == 1 and " item" or " items")
			end
			local function fitHeading()
				countLabel.Visible = header.AbsoluteSize.X >= 330
				heading.Size = UDim2.new(1, countLabel.Visible and -172 or -102, 1, 0)
			end
			header:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitHeading)
			task.defer(fitHeading)
			sectionOpeners[content] = function()
				expanded = true
				updateHeight(false)
			end
			header.MouseButton1Click:Connect(function()
				expanded = not expanded
				updateHeight(true)
			end)
			header.MouseEnter:Connect(function()
				motion(header, { BackgroundColor3 = COLORS.glassHover, BackgroundTransparency = 0.02 })
				motion(arrowTile, { BackgroundColor3 = COLORS.glassActive })
				motion(arrow, { ImageColor3 = COLORS.accentCyan })
			end)
			header.MouseLeave:Connect(function()
				motion(header, { BackgroundColor3 = COLORS.glassSurface, BackgroundTransparency = 0.04 })
				motion(arrowTile, { BackgroundColor3 = COLORS.glassCard })
				motion(arrow, { ImageColor3 = COLORS.textSecondary })
			end)
			layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
				updateHeight(false)
			end)
			task.defer(function()
				if content.Parent then
					updateHeight(false)
				end
			end)
			return content
		end

		local function createToggle(parent, labelText, defaultState, callback, layoutOrder)
			defaultState = defaultState or false

			local card = Instance.new("Frame")
			card.Name = "ToggleCard_" .. tostring(labelText)
			local twoLine = tostring(labelText):find("\n", 1, true) ~= nil
			card.Size = UDim2.new(1, 0, 0, twoLine and 64 or 48)
			card.BackgroundColor3 = COLORS.glassCard
			card.BackgroundTransparency = TRANSPARENCY.glassCard
			card.BorderSizePixel = 0
			card.LayoutOrder = layoutOrder or 0
			card.ZIndex = 3
			card.Parent = parent
			registerControl(card, labelText, "power")

			applyGlass(card, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.82,
			})

			local titleLabel = Instance.new("TextLabel")
			titleLabel.Name = "Title"
			titleLabel.Size = UDim2.new(1, -108, 1, 0)
			titleLabel.Position = UDim2.new(0, 42, 0, 0)
			titleLabel.BackgroundTransparency = 1
			titleLabel.Text = labelText
			titleLabel.TextColor3 = COLORS.textPrimary
			titleLabel.Font = FONTS.Body
			titleLabel.TextSize = 14
			titleLabel.TextXAlignment = Enum.TextXAlignment.Left
			titleLabel.TextYAlignment = Enum.TextYAlignment.Center
			titleLabel.TextWrapped = true
			titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
			titleLabel.ZIndex = 4
			titleLabel.Parent = card

			local track = Instance.new("TextButton")
			track.Name = "SwitchTrack"
			track.Size = UDim2.new(0, 40, 0, 22)
			track.Position = UDim2.new(1, -54, 0.5, -11)
			track.BackgroundColor3 = defaultState and COLORS.toggleOn or COLORS.toggleOff
			track.BackgroundTransparency = 0.15
			track.BorderSizePixel = 0
			track.Text = ""
			track.AutoButtonColor = false
			track.ZIndex = 4
			track.Parent = card

			local trackCorner = Instance.new("UICorner")
			trackCorner.CornerRadius = CORNER.pill
			trackCorner.Parent = track

			local trackStroke = Instance.new("UIStroke")
			trackStroke.Color = COLORS.accentCyan
			trackStroke.Thickness = 1
			trackStroke.Transparency = defaultState and 0.4 or 0.8
			trackStroke.Parent = track

			local thumb = Instance.new("Frame")
			thumb.Name = "Thumb"
			thumb.Size = UDim2.new(0, 16, 0, 16)
			thumb.Position = defaultState and UDim2.new(1, -19, 0.5, -8) or UDim2.new(0, 3, 0.5, -8)
			thumb.BackgroundColor3 = COLORS.textWhite
			thumb.BorderSizePixel = 0
			thumb.ZIndex = 5
			thumb.Parent = track

			local thumbCorner = Instance.new("UICorner")
			thumbCorner.CornerRadius = CORNER.pill
			thumbCorner.Parent = thumb

			local fullClickBtn = Instance.new("TextButton")
			fullClickBtn.Name = "FullClick"
			fullClickBtn.Size = UDim2.new(1, 0, 1, 0)
			fullClickBtn.BackgroundTransparency = 1
			fullClickBtn.Text = ""
			fullClickBtn.ZIndex = 6
			fullClickBtn.Parent = card

			local state = defaultState
			card:SetAttribute("Enabled", state)
			card.ControlIcon.ImageColor3 = state and COLORS.accentCyan or COLORS.textMuted
			controlStates[card] = { Label = tostring(labelText), Enabled = state }
			refreshActivity()
			card.Destroying:Once(function()
				controlStates[card] = nil
				refreshActivity()
			end)

			local function setState(newState, triggerCallback)
				state = newState == true
				card:SetAttribute("Enabled", state)
				if controlStates[card] then
					controlStates[card].Enabled = state
				end
				motion(card.ControlIcon, { ImageColor3 = state and COLORS.accentCyan or COLORS.textMuted })
				refreshActivity()
				local targetThumbPos = state and UDim2.new(1, -19, 0.5, -8) or UDim2.new(0, 3, 0.5, -8)
				local targetBgColor = state and COLORS.toggleOn or COLORS.toggleOff
				local targetStrokeTrans = state and 0.4 or 0.8

				TweenService:Create(
					thumb,
					animationInfo(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
					{ Position = targetThumbPos }
				):Play()
				TweenService:Create(
					track,
					animationInfo(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
					{ BackgroundColor3 = targetBgColor }
				):Play()
				TweenService:Create(trackStroke, animationInfo(0.2), { Transparency = targetStrokeTrans }):Play()

				if triggerCallback and callback then
					task.spawn(callback, state)
				end
			end

			track.MouseButton1Click:Connect(function()
				setState(not state, true)
			end)
			fullClickBtn.MouseButton1Click:Connect(function()
				setState(not state, true)
			end)

			return {
				card = card,
				Frame = card,
				Set = function(v)
					setState(v, false)
				end,
				Get = function()
					return state
				end,
			}
		end

		local function createSlider(parent, title, minVal, maxVal, defaultVal, callback, layoutOrder, unit)
			unit = unit or ""
			minVal = tonumber(minVal) or 0
			maxVal = math.max(minVal, tonumber(maxVal) or 100)
			local rawDefault = tonumber(defaultVal) or minVal
			local fractional = minVal % 1 ~= 0 or maxVal % 1 ~= 0 or rawDefault % 1 ~= 0
			local step = fractional and 0.01 or 1
			local function normalize(value)
				return math.clamp(math.round((tonumber(value) or minVal) / step) * step, minVal, maxVal)
			end
			defaultVal = normalize(rawDefault)

			local card = Instance.new("Frame")
			card.Name = "SliderCard_" .. tostring(title)
			card.Size = UDim2.new(1, 0, 0, 68)
			card.BackgroundColor3 = COLORS.glassCard
			card.BackgroundTransparency = TRANSPARENCY.glassCard
			card.BorderSizePixel = 0
			card.LayoutOrder = layoutOrder or 0
			card.ZIndex = 3
			card.Parent = parent
			registerControl(card, title, "sliders")

			applyGlass(card, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.82,
			})

			local titleLabel = Instance.new("TextLabel")
			titleLabel.Name = "Title"
			titleLabel.Size = UDim2.new(1, -132, 0, 20)
			titleLabel.Position = UDim2.new(0, 42, 0, 6)
			titleLabel.BackgroundTransparency = 1
			titleLabel.Text = title
			titleLabel.TextColor3 = COLORS.textPrimary
			titleLabel.Font = FONTS.Body
			titleLabel.TextSize = 14
			titleLabel.TextXAlignment = Enum.TextXAlignment.Left
			titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
			titleLabel.ZIndex = 4
			titleLabel.Parent = card

			local valBadge = Instance.new("TextLabel")
			valBadge.Name = "ValueBadge"
			valBadge.Size = UDim2.new(0, 72, 0, 18)
			valBadge.Position = UDim2.new(1, -84, 0, 6)
			valBadge.BackgroundColor3 = COLORS.glassSurface
			valBadge.BackgroundTransparency = 0.3
			valBadge.Text = tostring(defaultVal) .. (unit ~= "" and (" " .. unit) or "")
			valBadge.TextColor3 = COLORS.accentCyan
			valBadge.Font = FONTS.Heading
			valBadge.TextSize = 12
			valBadge.TextXAlignment = Enum.TextXAlignment.Center
			valBadge.ZIndex = 4
			valBadge.Parent = card

			applyGlass(valBadge, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.85,
			})

			local sliderTrack = Instance.new("Frame")
			sliderTrack.Name = "Track"
			sliderTrack.Size = UDim2.new(1, -32, 0, 4)
			sliderTrack.Active = true
			sliderTrack.Position = UDim2.new(0, 16, 0, 48)
			sliderTrack.BackgroundColor3 = COLORS.toggleOff
			sliderTrack.BorderSizePixel = 0
			sliderTrack.ZIndex = 4
			sliderTrack.Parent = card

			local trCorner = Instance.new("UICorner")
			trCorner.CornerRadius = CORNER.pill
			trCorner.Parent = sliderTrack

			local initialRatio = math.clamp((defaultVal - minVal) / math.max(step, maxVal - minVal), 0, 1)

			local sliderFill = Instance.new("Frame")
			sliderFill.Name = "Fill"
			sliderFill.Size = UDim2.new(initialRatio, 0, 1, 0)
			sliderFill.BackgroundColor3 = COLORS.accentCyan
			sliderFill.BorderSizePixel = 0
			sliderFill.ZIndex = 5
			sliderFill.Parent = sliderTrack

			local fillCorner = Instance.new("UICorner")
			fillCorner.CornerRadius = CORNER.pill
			fillCorner.Parent = sliderFill

			local knob = Instance.new("Frame")
			knob.Name = "Knob"
			knob.Size = UDim2.fromOffset(12, 12)
			knob.AnchorPoint = Vector2.new(0.5, 0.5)
			knob.Position = UDim2.new(initialRatio, 0, 0.5, 0)
			knob.BackgroundColor3 = COLORS.textWhite
			knob.BorderSizePixel = 0
			knob.ZIndex = 6
			knob.Parent = sliderTrack
			applyGlass(knob, { corner = CORNER.pill })
			local hitTarget = Instance.new("TextButton")
			hitTarget.Name = "SliderHitTarget"
			hitTarget.Size = UDim2.new(1, 12, 0, 28)
			hitTarget.Position = UDim2.new(0, -6, 0.5, -14)
			hitTarget.BackgroundTransparency = 1
			hitTarget.Text = ""
			hitTarget.ZIndex = 7
			hitTarget.Parent = sliderTrack
			local currentVal = defaultVal
			local sliding = false

			local function updateFromPos(posX, triggerCallback)
				local absWidth = math.max(1, sliderTrack.AbsoluteSize.X)
				local absPos = sliderTrack.AbsolutePosition.X
				local ratio = math.clamp((posX - absPos) / absWidth, 0, 1)
				local rawVal = minVal + ratio * (maxVal - minVal)
				local nextVal = normalize(rawVal)
				local changed = nextVal ~= currentVal
				currentVal = nextVal
				ratio = (currentVal - minVal) / math.max(step, maxVal - minVal)
				sliderFill.Size = UDim2.new(ratio, 0, 1, 0)
				knob.Position = UDim2.new(ratio, 0, 0.5, 0)
				valBadge.Text = tostring(currentVal) .. (unit ~= "" and (" " .. unit) or "")
				if triggerCallback and changed and callback then
					task.spawn(callback, currentVal)
				end
			end

			hitTarget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					sliding = true
					updateFromPos(input.Position.X, true)
				end
			end)

			connect(UserInputService.InputEnded, function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					sliding = false
				end
			end, card)

			connect(UserInputService.InputChanged, function(input)
				if
					sliding
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					updateFromPos(input.Position.X, true)
				end
			end, card)

			return {
				card = card,
				Frame = card,
				Set = function(newVal)
					newVal = normalize(newVal)
					currentVal = newVal
					local ratio = (newVal - minVal) / math.max(step, maxVal - minVal)
					sliderFill.Size = UDim2.new(ratio, 0, 1, 0)
					knob.Position = UDim2.new(ratio, 0, 0.5, 0)
					valBadge.Text = tostring(newVal) .. (unit ~= "" and (" " .. unit) or "")
				end,
				Get = function()
					return currentVal
				end,
			}
		end

		local function createTextBox(parent, labelText, defaultText, placeholder, callback, layoutOrder, liveDelay)
			local card = Instance.new("Frame")
			card.Name = "TextboxCard_" .. tostring(labelText)
			card.Size = UDim2.new(1, 0, 0, 48)
			card.BackgroundColor3 = COLORS.glassCard
			card.BackgroundTransparency = TRANSPARENCY.glassCard
			card.BorderSizePixel = 0
			card.LayoutOrder = layoutOrder or 0
			card.ZIndex = 3
			card.Parent = parent
			registerControl(card, labelText, "edit")

			applyGlass(card, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.82,
			})

			local titleLabel = Instance.new("TextLabel")
			titleLabel.Name = "Title"
			titleLabel.Size = UDim2.new(0.51, -48, 1, 0)
			titleLabel.Position = UDim2.new(0, 42, 0, 0)
			titleLabel.BackgroundTransparency = 1
			titleLabel.Text = labelText
			titleLabel.TextColor3 = COLORS.textPrimary
			titleLabel.Font = FONTS.Body
			titleLabel.TextSize = 14
			titleLabel.TextXAlignment = Enum.TextXAlignment.Left
			titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
			titleLabel.ZIndex = 4
			titleLabel.Parent = card

			local box = Instance.new("TextBox")
			box.Name = "TextBox"
			box.Size = UDim2.new(0.45, -12, 0, 32)
			box.Position = UDim2.new(0.55, 0, 0.5, -16)
			box.BackgroundColor3 = COLORS.glassSurface
			box.BackgroundTransparency = 0.3
			box.PlaceholderText = placeholder or "Type here..."
			box.PlaceholderColor3 = COLORS.textMuted
			box.Text = tostring(defaultText or "")
			box.TextColor3 = COLORS.textWhite
			box.Font = FONTS.Body
			box.TextSize = 14
			box.ClearTextOnFocus = false
			box.TextTruncate = Enum.TextTruncate.AtEnd
			applyPadding(box, 8, 8, 0, 0)
			box.ZIndex = 4
			box.Parent = card

			applyGlass(box, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.85,
			})

			local boxStroke = box:FindFirstChildOfClass("UIStroke")
			local editVersion, pendingEdit = 0, false
			local observedText = box.Text
			local function submit()
				if callback and (not liveDelay or pendingEdit) then
					pendingEdit = false
					task.spawn(callback, box.Text)
				end
			end
			if liveDelay then
				box:GetPropertyChangedSignal("Text"):Connect(function()
					if box.Text == observedText then
						return
					end
					observedText = box.Text
					pendingEdit = true
					editVersion = editVersion + 1
					local version = editVersion
					task.delay(liveDelay, function()
						if box.Parent and version == editVersion then
							submit()
						end
					end)
				end)
			end

			box.Focused:Connect(function()
				if boxStroke then
					TweenService
						:Create(boxStroke, animationInfo(0.15), { Transparency = 0.2, Color = COLORS.accentCyan })
						:Play()
				end
				TweenService:Create(box, animationInfo(0.15), { BackgroundColor3 = COLORS.glassHover }):Play()
			end)

			box.FocusLost:Connect(function(enterPressed)
				if boxStroke then
					TweenService
						:Create(boxStroke, animationInfo(0.15), { Transparency = 0.85, Color = COLORS.borderGlass })
						:Play()
				end
				TweenService:Create(box, animationInfo(0.15), { BackgroundColor3 = COLORS.glassSurface }):Play()
				editVersion = editVersion + 1
				submit()
			end)

			return {
				card = card,
				Frame = card,
				Set = function(v)
					observedText = tostring(v)
					box.Text = observedText
					pendingEdit = false
					editVersion = editVersion + 1
				end,
				Get = function()
					return box.Text
				end,
			}
		end

		local function createButton(parent, arg2, arg3, arg4, arg5)
			local title, btnText, subtitle, callback, layoutOrder
			if type(arg3) == "function" then
				title = tostring(arg2)
				btnText = (#title <= 12) and title or "Execute"
				callback = arg3
				layoutOrder = arg4
			elseif type(arg4) == "function" then
				title = tostring(arg2)
				local arg3Str = tostring(arg3 or "Execute")
				if #arg3Str > 14 and arg3Str:find("%s") then
					subtitle = arg3Str
					if title:lower():find("teleport") then
						btnText = "Teleport"
					elseif title:lower():find("equip") then
						btnText = "Equip"
					elseif title:lower():find("sell") then
						btnText = "Sell"
					elseif title:lower():find("reset") then
						btnText = "Reset"
					elseif title:lower():find("buy") then
						btnText = "Buy"
					else
						btnText = "Action"
					end
				else
					btnText = arg3Str
				end
				callback = arg4
				layoutOrder = arg5
			else
				title = tostring(arg2)
				btnText = tostring(arg3 or "Execute")
				subtitle = tostring(arg4 or "")
				callback = arg5
			end

			local cardH = (subtitle and subtitle ~= "") and 62 or 48
			local card = Instance.new("Frame")
			card.Name = "ButtonCard_" .. title
			card.Size = UDim2.new(1, 0, 0, cardH)
			card.BackgroundColor3 = COLORS.glassCard
			card.BackgroundTransparency = TRANSPARENCY.glassCard
			card.BorderSizePixel = 0
			card.LayoutOrder = layoutOrder or 0
			card.ZIndex = 3
			card.Parent = parent
			registerControl(card, title, "zap")

			applyGlass(card, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.82,
			})

			local btnWidth = math.clamp(#btnText * 9 + 24, 75, 120)
			local titleLabel = Instance.new("TextLabel")
			titleLabel.Name = "Title"
			titleLabel.Size = UDim2.new(1, -(btnWidth + 58), 0, (subtitle and subtitle ~= "") and 20 or cardH)
			titleLabel.Position = UDim2.new(0, 42, 0, (subtitle and subtitle ~= "") and 9 or 0)
			titleLabel.BackgroundTransparency = 1
			titleLabel.Text = title
			titleLabel.TextColor3 = COLORS.textPrimary
			titleLabel.Font = FONTS.Body
			titleLabel.TextSize = 14
			titleLabel.TextXAlignment = Enum.TextXAlignment.Left
			titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
			titleLabel.ZIndex = 4
			titleLabel.Parent = card

			if subtitle and subtitle ~= "" then
				local subLabel = Instance.new("TextLabel")
				subLabel.Name = "Subtitle"
				subLabel.Size = UDim2.new(1, -(btnWidth + 58), 0, 15)
				subLabel.Position = UDim2.new(0, 42, 0, 33)
				subLabel.BackgroundTransparency = 1
				subLabel.Text = subtitle
				subLabel.TextColor3 = COLORS.textMuted
				subLabel.Font = FONTS.Regular
				subLabel.TextSize = 10
				subLabel.TextXAlignment = Enum.TextXAlignment.Left
				subLabel.TextTruncate = Enum.TextTruncate.AtEnd
				subLabel.ZIndex = 4
				subLabel.Parent = card
			end

			local actionBtn = Instance.new("TextButton")
			actionBtn.Name = "ActionBtn"
			actionBtn.Size = UDim2.new(0, btnWidth, 0, 30)
			actionBtn.Position = UDim2.new(1, -(btnWidth + 12), 0.5, -15)
			actionBtn.BackgroundColor3 = COLORS.accentCyan
			actionBtn.BackgroundTransparency = 0.15
			actionBtn.Text = btnText
			actionBtn.TextColor3 = Color3.fromRGB(10, 14, 26)
			actionBtn.Font = FONTS.Heading
			actionBtn.TextSize = 12
			actionBtn.AutoButtonColor = false
			actionBtn.ZIndex = 4
			actionBtn.Parent = card

			local btnCorner = Instance.new("UICorner")
			btnCorner.CornerRadius = CORNER.small
			btnCorner.Parent = actionBtn

			buttonFeedback(actionBtn)
			actionBtn.MouseButton1Click:Connect(function()
				TweenService:Create(actionBtn, animationInfo(0.1), { BackgroundTransparency = 0.4 }):Play()
				task.delay(0.1, function()
					if not actionBtn.Parent then
						return
					end
					TweenService:Create(actionBtn, animationInfo(0.1), { BackgroundTransparency = 0.15 }):Play()
				end)
				if callback then
					task.spawn(callback)
				end
			end)

			actionBtn.MouseEnter:Connect(function()
				TweenService:Create(actionBtn, animationInfo(0.15), { BackgroundColor3 = Color3.fromRGB(80, 225, 255) })
					:Play()
			end)
			actionBtn.MouseLeave:Connect(function()
				TweenService:Create(actionBtn, animationInfo(0.15), { BackgroundColor3 = COLORS.accentCyan }):Play()
			end)

			return {
				card = card,
				Frame = card,
				Button = actionBtn,
			}
		end

		local function createStatBox(parent, titleText, valueText, layoutOrder)
			local box = Instance.new("Frame")
			box.Name = "Stat_" .. tostring(titleText)
			box.Size = UDim2.new(1, 0, 0, 48)
			box.BackgroundColor3 = COLORS.glassCard
			box.BackgroundTransparency = TRANSPARENCY.glassCard
			box.BorderSizePixel = 0
			box.LayoutOrder = layoutOrder or 1
			box.ZIndex = 3
			box.Parent = parent

			applyGlass(box, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.82,
			})

			local tLabel = Instance.new("TextLabel")
			tLabel.Name = "Title"
			tLabel.Size = UDim2.new(0.55, 0, 1, 0)
			tLabel.Position = UDim2.new(0, 12, 0, 0)
			tLabel.BackgroundTransparency = 1
			tLabel.Text = tostring(titleText):upper()
			tLabel.TextColor3 = COLORS.textMuted
			tLabel.Font = FONTS.Heading
			tLabel.TextSize = 10
			tLabel.TextXAlignment = Enum.TextXAlignment.Left
			tLabel.ZIndex = 4
			tLabel.Parent = box

			local vLabel = Instance.new("TextLabel")
			vLabel.Name = "Value"
			vLabel.Size = UDim2.new(0.42, -12, 1, 0)
			vLabel.Position = UDim2.new(0.55, 0, 0, 0)
			vLabel.BackgroundTransparency = 1
			vLabel.Text = tostring(valueText or "0")
			vLabel.TextColor3 = COLORS.accentCyan
			vLabel.Font = FONTS.Heading
			vLabel.TextSize = 13
			vLabel.TextXAlignment = Enum.TextXAlignment.Right
			vLabel.ZIndex = 4
			vLabel.Parent = box

			return {
				card = box,
				Frame = box,
				Set = function(v)
					vLabel.Text = tostring(v)
				end,
				Get = function()
					return vLabel.Text
				end,
			}
		end

		local function createInfoBox(parent, titleText, valueText, layoutOrder)
			local box = Instance.new("Frame")
			box.Name = "Info_" .. tostring(titleText)
			box.Size = UDim2.new(1, 0, 0, 0)
			box.AutomaticSize = Enum.AutomaticSize.Y
			box.BackgroundColor3 = COLORS.glassCard
			box.BackgroundTransparency = TRANSPARENCY.glassCard
			box.BorderSizePixel = 0
			box.LayoutOrder = layoutOrder or 1
			box.ZIndex = 3
			box.Parent = parent

			applyGlass(box, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.82,
			})

			local pad = Instance.new("UIPadding")
			pad.PaddingLeft = UDim.new(0, 12)
			pad.PaddingRight = UDim.new(0, 12)
			pad.PaddingTop = UDim.new(0, 6)
			pad.PaddingBottom = UDim.new(0, 7)
			pad.Parent = box

			local list = Instance.new("UIListLayout")
			list.SortOrder = Enum.SortOrder.LayoutOrder
			list.Padding = UDim.new(0, 2)
			list.Parent = box

			local tLabel = Instance.new("TextLabel")
			tLabel.Name = "Title"
			tLabel.Size = UDim2.new(1, 0, 0, 18)
			tLabel.BackgroundTransparency = 1
			tLabel.Text = tostring(titleText)
			tLabel.TextColor3 = COLORS.textSecondary
			tLabel.Font = FONTS.Body
			tLabel.TextSize = 12
			tLabel.TextXAlignment = Enum.TextXAlignment.Left
			tLabel.LayoutOrder = 1
			tLabel.ZIndex = 4
			tLabel.Parent = box

			local vLabel = Instance.new("TextLabel")
			vLabel.Name = "Value"
			vLabel.Size = UDim2.new(1, 0, 0, 0)
			vLabel.AutomaticSize = Enum.AutomaticSize.Y
			vLabel.BackgroundTransparency = 1
			vLabel.Text = tostring(valueText or "-")
			vLabel.TextColor3 = COLORS.textPrimary
			vLabel.Font = FONTS.Body
			vLabel.TextSize = 14
			vLabel.TextWrapped = true
			vLabel.TextXAlignment = Enum.TextXAlignment.Left
			vLabel.TextYAlignment = Enum.TextYAlignment.Top
			vLabel.LayoutOrder = 2
			vLabel.ZIndex = 4
			vLabel.Parent = box

			return {
				card = box,
				Frame = box,
				Set = function(v)
					vLabel.Text = tostring(v)
				end,
				Get = function()
					return vLabel.Text
				end,
			}
		end

		local function createCardGrid(parent, layoutOrder, cellWidth)
			local holder = Instance.new("Frame")
			holder.Name = "CardGrid"
			holder.Size = UDim2.new(1, 0, 0, 0)
			holder.AutomaticSize = Enum.AutomaticSize.Y
			holder.BackgroundTransparency = 1
			holder.LayoutOrder = layoutOrder or 1
			holder.ZIndex = 3
			holder.Parent = parent

			local grid = Instance.new("UIGridLayout")
			grid.CellSize = UDim2.new(0, cellWidth or 84, 0, 108)
			grid.CellPadding = UDim2.new(0, 6, 0, 6)
			grid.SortOrder = Enum.SortOrder.LayoutOrder
			grid.HorizontalAlignment = Enum.HorizontalAlignment.Center
			grid.Parent = holder

			local cards = {}
			local api = { Frame = holder, card = holder }

			function api.Add(item, order)
				local card = Instance.new("Frame")
				card.Name = "Card_" .. tostring(item.key)
				card.BackgroundColor3 = COLORS.glassCard
				card.BackgroundTransparency = TRANSPARENCY.glassCard
				card.BorderSizePixel = 0
				card.LayoutOrder = order or (#holder:GetChildren())
				card.ZIndex = 3
				card.Parent = holder
				local stroke = applyGlass(card, {
					corner = CORNER.small,
					stroke = true,
					strokeColor = item.color or COLORS.borderGlass,
					strokeThickness = 1,
					strokeTransparency = 0.5,
				})

				local img = Instance.new("ImageLabel")
				img.Name = "Icon"
				img.Size = UDim2.new(0, 52, 0, 52)
				img.Position = UDim2.new(0.5, -26, 0, 6)
				img.BackgroundTransparency = 1
				img.Image = item.image or ""
				img.ScaleType = Enum.ScaleType.Fit
				img.ZIndex = 4
				img.Parent = card

				local badge = Instance.new("TextLabel")
				badge.Name = "Badge"
				badge.Size = UDim2.new(0, 18, 0, 18)
				badge.Position = UDim2.new(1, -21, 0, 3)
				badge.BackgroundColor3 = COLORS.successGreen or Color3.fromRGB(80, 220, 120)
				badge.BorderSizePixel = 0
				badge.Text = ""
				badge.TextColor3 = Color3.new(1, 1, 1)
				badge.Font = FONTS.Heading
				badge.TextSize = 12
				badge.ZIndex = 5
				badge.Parent = card
				local bc = Instance.new("UICorner")
				bc.CornerRadius = UDim.new(1, 0)
				bc.Parent = badge

				local name = Instance.new("TextLabel")
				name.Name = "Name"
				name.Size = UDim2.new(1, -6, 0, 28)
				name.Position = UDim2.new(0, 3, 0, 60)
				name.BackgroundTransparency = 1
				name.Text = tostring(item.name or item.key)
				name.TextColor3 = COLORS.textPrimary
				name.Font = FONTS.Heading
				name.TextSize = 10
				name.TextWrapped = true
				name.TextYAlignment = Enum.TextYAlignment.Top
				name.ZIndex = 4
				name.Parent = card

				local sub = Instance.new("TextLabel")
				sub.Name = "Sub"
				sub.Size = UDim2.new(1, -6, 0, 14)
				sub.Position = UDim2.new(0, 3, 1, -17)
				sub.BackgroundTransparency = 1
				sub.Text = tostring(item.sub or "")
				sub.TextColor3 = item.color or COLORS.textMuted
				sub.Font = FONTS.Body
				sub.TextSize = 9
				sub.TextTruncate = Enum.TextTruncate.AtEnd
				sub.ZIndex = 4
				sub.Parent = card

				cards[item.key] = { card = card, img = img, badge = badge, name = name, stroke = stroke }
				return cards[item.key]
			end

			function api.Set(key, state, subText)
				local c = cards[key]
				if not c then
					return
				end
				local owned = state == "owned"
				c.img.ImageColor3 = owned and Color3.new(1, 1, 1) or Color3.new(0, 0, 0)
				c.img.ImageTransparency = owned and 0 or 0.35
				c.badge.Visible = state ~= "missing"
				c.badge.Text = owned and "OK" or "X"
				c.badge.TextSize = owned and 8 or 11
				c.badge.BackgroundColor3 = owned and (COLORS.successGreen or Color3.fromRGB(80, 220, 120))
					or (COLORS.dangerRed or Color3.fromRGB(230, 70, 70))
				c.card.BackgroundTransparency = owned and TRANSPARENCY.glassCard
					or math.min(1, TRANSPARENCY.glassCard + 0.15)
				c.name.TextColor3 = owned and COLORS.textPrimary or COLORS.textMuted
				if subText then
					c.card.Sub.Text = subText
				end
			end

			function api.Filter(fn)
				for key, c in pairs(cards) do
					c.card.Visible = fn(key) ~= false
				end
			end

			return api
		end

		local function createDivider(parent, labelText, layoutOrder)
			local container = Instance.new("Frame")
			container.Name = "Divider_" .. (labelText or "Line")
			container.Size = UDim2.new(1, 0, 0, (labelText and labelText ~= "") and 24 or 12)
			container.BackgroundTransparency = 1
			container.LayoutOrder = layoutOrder or 1
			container.ZIndex = 2
			container.Parent = parent

			if labelText and labelText ~= "" then
				local lineLeft = Instance.new("Frame")
				lineLeft.Size = UDim2.new(0.5, -85, 0, 1)
				lineLeft.Position = UDim2.new(0, 4, 0.5, 0)
				lineLeft.BackgroundColor3 = COLORS.accentCyan
				lineLeft.BackgroundTransparency = 0.7
				lineLeft.BorderSizePixel = 0
				lineLeft.ZIndex = 3
				lineLeft.Parent = container

				local lineRight = Instance.new("Frame")
				lineRight.Size = UDim2.new(0.5, -85, 0, 1)
				lineRight.Position = UDim2.new(0.5, 81, 0.5, 0)
				lineRight.BackgroundColor3 = COLORS.accentCyan
				lineRight.BackgroundTransparency = 0.7
				lineRight.BorderSizePixel = 0
				lineRight.ZIndex = 3
				lineRight.Parent = container

				local tagLabel = Instance.new("TextLabel")
				tagLabel.Name = "Tag"
				tagLabel.Size = UDim2.new(0, 160, 0, 18)
				tagLabel.Position = UDim2.new(0.5, -80, 0.5, -9)
				tagLabel.BackgroundColor3 = Color3.fromRGB(20, 24, 46)
				tagLabel.BackgroundTransparency = 0.15
				tagLabel.BorderSizePixel = 0
				tagLabel.Text = string.upper(labelText)
				tagLabel.TextColor3 = COLORS.accentCyan
				tagLabel.Font = FONTS.Heading
				tagLabel.TextSize = 10
				tagLabel.TextXAlignment = Enum.TextXAlignment.Center
				tagLabel.ZIndex = 4
				tagLabel.Parent = container

				applyGlass(tagLabel, {
					corner = CORNER.small,
					stroke = true,
					strokeColor = COLORS.accentCyan,
					strokeThickness = 1,
					strokeTransparency = 0.82,
				})
			else
				local line = Instance.new("Frame")
				line.Size = UDim2.new(1, -8, 0, 1)
				line.Position = UDim2.new(0, 4, 0.5, 0)
				line.BackgroundColor3 = COLORS.borderGlass
				line.BackgroundTransparency = 0.65
				line.BorderSizePixel = 0
				line.ZIndex = 3
				line.Parent = container
			end

			return container
		end

		local function createLogConsole(parent, layoutOrder, height)
			local consoleCard = Instance.new("Frame")
			consoleCard.Name = "ActivityLogConsole"
			consoleCard.Size = UDim2.new(1, 0, 0, height or 140)
			consoleCard.BackgroundColor3 = COLORS.glassPrimary
			consoleCard.BackgroundTransparency = 0.15
			consoleCard.BorderSizePixel = 0
			consoleCard.LayoutOrder = layoutOrder or 1
			consoleCard.ZIndex = 2
			consoleCard.Parent = parent

			applyGlass(consoleCard, {
				corner = CORNER.small,
				stroke = true,
				strokeColor = COLORS.borderGlass,
				strokeThickness = 1,
				strokeTransparency = 0.7,
			})

			local scroll = Instance.new("ScrollingFrame")
			scroll.Name = "LogScroll"
			scroll.Size = UDim2.new(1, -16, 1, -16)
			scroll.Position = UDim2.new(0, 8, 0, 8)
			scroll.BackgroundTransparency = 1
			scroll.BorderSizePixel = 0
			scroll.ScrollBarThickness = 2
			scroll.ScrollBarImageColor3 = COLORS.accentCyan
			scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
			scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
			scroll.ZIndex = 3
			scroll.Parent = consoleCard

			local listLayout = applyListLayout(scroll, 3)
			applyPadding(scroll, 4, 4, 4, 4)

			local maxLogs = 50
			local logCount = 0

			local function logMessage(msg, color)
				logCount = logCount + 1
				local timeStr = os.date("%H:%M:%S")

				local logLabel = Instance.new("TextLabel")
				logLabel.Name = "Log_" .. logCount
				logLabel.Size = UDim2.new(1, 0, 0, 16)
				logLabel.BackgroundTransparency = 1
				logLabel.Text = string.format("[%s] %s", timeStr, msg)
				logLabel.TextColor3 = color or COLORS.textSecondary
				logLabel.Font = FONTS.Mono
				logLabel.TextSize = 12
				logLabel.TextXAlignment = Enum.TextXAlignment.Left
				logLabel.LayoutOrder = logCount
				logLabel.ZIndex = 4
				logLabel.Parent = scroll

				if logCount > maxLogs then
					local first = scroll:FindFirstChildOfClass("TextLabel")
					if first then
						first:Destroy()
					end
				end

				task.defer(function()
					scroll.CanvasPosition = Vector2.new(0, listLayout.AbsoluteContentSize.Y)
				end)
			end

			return {
				Frame = consoleCard,
				Log = logMessage,
				Clear = function()
					for _, child in ipairs(scroll:GetChildren()) do
						if child:IsA("TextLabel") then
							child:Destroy()
						end
					end
					logCount = 0
				end,
			}
		end

		local notifContainer = Instance.new("Frame")
		notifContainer.Name = "NotificationContainer"
		notifContainer.Size = UDim2.new(0, math.min(300, viewportSize().X - 32), 1, -40)
		notifContainer.AnchorPoint = Vector2.new(1, 0)
		notifContainer.Position = UDim2.new(1, -20, 0, 20)
		notifContainer.BackgroundTransparency = 1
		notifContainer.ZIndex = 1000
		notifContainer.Parent = gui

		local notifLayout = applyListLayout(notifContainer, 8, Enum.SortOrder.LayoutOrder)
		notifLayout.VerticalAlignment = Enum.VerticalAlignment.Top
		notifLayout.HorizontalAlignment = Enum.HorizontalAlignment.Right

		local function notify(title, message, color, duration)
			if not gui.Parent then
				return
			end
			color = color or COLORS.accentCyan
			duration = math.clamp(tonumber(duration) or 4, 1, 30)
			local existing = {}
			for _, child in ipairs(notifContainer:GetChildren()) do
				if child:IsA("Frame") then
					table.insert(existing, child)
				end
			end
			if #existing >= 3 then
				existing[1]:Destroy()
			end
			local slot = make("Frame", "ToastSlot", notifContainer, {
				Size = UDim2.new(1, 0, 0, 76),
				BackgroundTransparency = 1,
			})
			local toast = make("Frame", "Toast", slot, {
				Size = UDim2.fromScale(1, 1),
				Position = UDim2.fromOffset(20, 0),
				BackgroundColor3 = COLORS.glassSurface,
				ZIndex = 1001,
			})
			applyGlass(toast, { stroke = true, strokeColor = COLORS.borderGlass })
			make("Frame", "Accent", toast, {
				Size = UDim2.fromOffset(3, 28),
				Position = UDim2.fromOffset(0, 24),
				BackgroundColor3 = color,
				ZIndex = 1002,
			})
			text("Title", toast, tostring(title or "Ulqi"), 13, COLORS.textWhite, {
				Size = UDim2.new(1, -32, 0, 20),
				Position = UDim2.fromOffset(16, 10),
				ZIndex = 1002,
				Font = FONTS.Heading,
			})
			text("Message", toast, tostring(message or ""), 12, COLORS.textSecondary, {
				Size = UDim2.new(1, -32, 0, 34),
				Position = UDim2.fromOffset(16, 31),
				ZIndex = 1002,
				TextWrapped = true,
				TextYAlignment = Enum.TextYAlignment.Top,
			})
			TweenService:Create(toast, animationInfo(0.18), { Position = UDim2.new() }):Play()
			task.delay(duration, function()
				if slot.Parent then
					slot:Destroy()
				end
			end)
		end

		local function buildAppearance(parent, home)
			local defaults = table.clone(APPEARANCE)
			local baseline = table.clone(COLORS)
			local themes = {
				Ulqi = { Base = "0B0D16", Accent = "38CDF0", Secondary = "9B89FF" },
				Amethyst = { Base = "15101E", Accent = "B8A0FF", Secondary = "F18CB8" },
				Glacier = { Base = "0B151C", Accent = "7AE5DF", Secondary = "87AFFA" },
				Ember = { Base = "1B1212", Accent = "FFBF79", Secondary = "F58996" },
				Rose = { Base = "1B131C", Accent = "F5A8CA", Secondary = "C3ABFA" },
				Pearl = { Base = "EDF1F8", Accent = "516ACD", Secondary = "9861CC", Light = true },
			}
			local themeOrder = { "Ulqi", "Amethyst", "Glacier", "Ember", "Rose", "Pearl" }
			local fontSets = {
				["Builder Sans"] = {
					Body = Enum.Font.BuilderSansMedium,
					Heading = Enum.Font.BuilderSansBold,
					Regular = Enum.Font.BuilderSans,
				},
				Gotham = { Body = Enum.Font.GothamMedium, Heading = Enum.Font.GothamBold, Regular = Enum.Font.Gotham },
				["Source Sans"] = {
					Body = Enum.Font.SourceSansSemibold,
					Heading = Enum.Font.SourceSansBold,
					Regular = Enum.Font.SourceSans,
				},
			}
			local function hexColor(value)
				if type(value) ~= "string" then
					return nil
				end
				local digits = value:match("^#?(%x%x%x%x%x%x)$")
				if not digits then
					return nil
				end
				return Color3.fromRGB(
					tonumber(digits:sub(1, 2), 16),
					tonumber(digits:sub(3, 4), 16),
					tonumber(digits:sub(5, 6), 16)
				)
			end
			local function palette(state)
				local preset = themes[state.Theme]
				local colors = table.clone(baseline)
				local base = hexColor(state.Background) or hexColor(preset.Base)
				local accent = hexColor(state.Accent) or hexColor(preset.Accent)
				local secondary = hexColor(state.Secondary) or hexColor(preset.Secondary)
				local white = Color3.new(1, 1, 1)
				colors.glassPrimary = base
				colors.glassSurface = base:Lerp(white, preset.Light and 0.5 or 0.035)
				colors.glassCard = base:Lerp(white, preset.Light and 0.9 or 0.065)
				colors.glassHover = base:Lerp(accent, preset.Light and 0.12 or 0.18)
				colors.glassActive = base:Lerp(accent, preset.Light and 0.18 or 0.22)
				colors.accentCyan, colors.accentViolet = accent, secondary
				colors.accentBlend = accent:Lerp(secondary, 0.5)
				colors.accentGlow, colors.toggleOn = accent, accent
				colors.accentMuted = accent:Lerp(base, 0.65)
				colors.toggleOff = base:Lerp(preset.Light and Color3.new() or white, 0.17)
				colors.borderGlass = base:Lerp(preset.Light and Color3.new() or white, preset.Light and 0.25 or 0.22)
				colors.borderGlow = accent:Lerp(base, 0.45)
				if preset.Light then
					colors.textPrimary, colors.textWhite = Color3.fromRGB(30, 39, 57), Color3.fromRGB(22, 31, 48)
					colors.textSecondary, colors.textMuted = Color3.fromRGB(66, 79, 102), Color3.fromRGB(86, 101, 125)
					colors.successGreen, colors.dangerRed = Color3.fromRGB(25, 139, 104), Color3.fromRGB(205, 63, 84)
					colors.shadow = Color3.fromRGB(137, 149, 174)
				end
				return colors
			end
			local root = make("Frame", "Appearance", parent, {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
				LayoutOrder = -1000,
			})
			applyListLayout(root, 10)
			local backdrop = make(
				"Frame",
				"AmbientBackdrop",
				mainFrame,
				{ Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 0 }
			)
			applyGlass(backdrop, { corner = CORNER.large })
			local ambient = gradient(backdrop, COLORS.glassPrimary, COLORS.glassSurface, 25)
			local wallpaper = make("ImageLabel", "BackgroundImage", mainFrame, {
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				ScaleType = Enum.ScaleType.Crop,
				ImageTransparency = 0.76,
				Image = "",
				Visible = false,
				ZIndex = 0,
			})
			applyGlass(wallpaper, { corner = CORNER.large })
			local imageVeil = make("Frame", "BackgroundVeil", mainFrame, {
				Size = UDim2.fromScale(1, 1),
				BackgroundColor3 = COLORS.glassPrimary,
				BackgroundTransparency = 0.55,
				Visible = false,
				ZIndex = 0,
			})
			applyGlass(imageVeil, { corner = CORNER.large })
			sidebar.BackgroundColor3, sidebar.BackgroundTransparency = COLORS.glassSurface, 0.22
			applyGlass(sidebar, { corner = CORNER.large })

			local hero = make(
				"Frame",
				"AppearanceHeader",
				root,
				{ Size = UDim2.new(1, 0, 0, 125), BackgroundColor3 = Color3.new(1, 1, 1), LayoutOrder = -20 }
			)
			applyGlass(
				hero,
				{ corner = CORNER.large, stroke = true, strokeColor = COLORS.accentViolet, strokeTransparency = 0.65 }
			)
			local headerGradient = gradient(hero, COLORS.glassActive, COLORS.glassSurface)
			icon(hero, "sliders", 22, UDim2.fromOffset(18, 19), COLORS.accentCyan)
			text(
				"Title",
				hero,
				"Make it yours.",
				26,
				COLORS.textWhite,
				{ Size = UDim2.new(1, -76, 0, 35), Position = UDim2.fromOffset(53, 12), Font = FONTS.Heading }
			)
			text(
				"Description",
				hero,
				"A different atmosphere. The same Ulqi.",
				13,
				COLORS.textSecondary,
				{ Size = UDim2.new(1, -36, 0, 36), Position = UDim2.fromOffset(18, 51), TextWrapped = true }
			)
			local status = text(
				"SaveStatus",
				hero,
				"Changes preview instantly",
				11,
				COLORS.accentCyan,
				{ Size = UDim2.new(1, -36, 0, 22), Position = UDim2.fromOffset(18, 94) }
			)
			text(
				"ThemeHeading",
				root,
				"Choose your atmosphere",
				15,
				COLORS.textPrimary,
				{ Size = UDim2.new(1, 0, 0, 27), LayoutOrder = -10, Font = FONTS.Heading }
			)
			local grid = make(
				"Frame",
				"ThemeGallery",
				root,
				{ Size = UDim2.new(1, 0, 0, 224), BackgroundTransparency = 1, LayoutOrder = -9 }
			)
			local layout = make("UIGridLayout", "ThemeLayout", grid, {
				CellPadding = UDim2.fromOffset(10, 10),
				CellSize = UDim2.fromOffset(180, 104),
				SortOrder = Enum.SortOrder.LayoutOrder,
			})
			local controls, cards, colorRows = {}, {}, {}
			local appearanceChanged = make("BindableEvent", "AppearanceChanged", gui)
			local syncing, saveVersion, imageVersion = false, 0, 0
			local update, syncUI
			local function galleryLayout()
				local columns = grid.AbsoluteSize.X >= 480 and 3 or 2
				local width = math.floor((grid.AbsoluteSize.X - (columns - 1) * 10) / columns)
				layout.CellSize = UDim2.fromOffset(math.max(80, width), 104)
				layout.FillDirectionMaxCells = columns
				grid.Size = UDim2.new(1, 0, 0, math.ceil(#themeOrder / columns) * 114 - 10)
			end
			grid:GetPropertyChangedSignal("AbsoluteSize"):Connect(galleryLayout)
			for index, name in ipairs(themeOrder) do
				local preview = palette({ Theme = name, Accent = "", Secondary = "", Background = "" })
				local button = make("TextButton", "Theme_" .. name, grid, {
					Size = UDim2.fromOffset(180, 104),
					BackgroundColor3 = preview.glassSurface,
					Text = "",
					LayoutOrder = index,
				})
				button:SetAttribute("FixedPalette", true)
				applyGlass(button, {
					corner = CORNER.medium,
					stroke = true,
					strokeColor = preview.borderGlass,
					strokeTransparency = 0.35,
				})
				local scene = make("Frame", "Preview", button, {
					Size = UDim2.new(1, -16, 0, 54),
					Position = UDim2.fromOffset(8, 8),
					BackgroundColor3 = preview.glassPrimary,
				})
				applyGlass(scene, { corner = CORNER.small })
				make("Frame", "Rail", scene, {
					Size = UDim2.new(0, 15, 1, -12),
					Position = UDim2.fromOffset(6, 6),
					BackgroundColor3 = preview.glassCard,
				})
				local banner = make("Frame", "Banner", scene, {
					Size = UDim2.new(1, -34, 0, 17),
					Position = UDim2.fromOffset(27, 6),
					BackgroundColor3 = Color3.new(1, 1, 1),
				})
				applyGlass(banner, { corner = UDim.new(0, 4) })
				gradient(
					banner,
					preview.accentCyan:Lerp(preview.glassPrimary, 0.45),
					preview.accentViolet:Lerp(preview.glassPrimary, 0.45)
				)
				for cell = 1, 3 do
					local item = make("Frame", "Cell" .. cell, scene, {
						Size = UDim2.new(0.25, -6, 0, 14),
						Position = UDim2.new(0.17 + (cell - 1) * 0.26, 4, 0, 29),
						BackgroundColor3 = preview.glassCard,
					})
					applyGlass(item, { corner = UDim.new(0, 3) })
					make("Frame", "Accent", item, {
						Size = UDim2.new(0.6, 0, 0, 2),
						Position = UDim2.fromOffset(4, 7),
						BackgroundColor3 = cell == 2 and preview.accentViolet or preview.accentCyan,
					})
				end
				text(
					"Name",
					button,
					name,
					13,
					preview.textPrimary,
					{ Size = UDim2.new(1, -48, 0, 26), Position = UDim2.fromOffset(11, 69), Font = FONTS.Heading }
				)
				local check = icon(button, "check", 15, UDim2.new(1, -27, 0, 75), preview.accentCyan)
				check.Name = "SelectionMark"
				check.Visible = false
				button.MouseEnter:Connect(function()
					motion(button.UIStroke, { Color = preview.accentCyan, Transparency = 0 })
				end)
				button.MouseLeave:Connect(function()
					motion(button.UIStroke, { Transparency = APPEARANCE.Theme == name and 0 or 0.55 })
				end)
				button.MouseButton1Click:Connect(function()
					update({ Theme = name })
				end)
				buttonFeedback(button)
				cards[name] = button
			end
			galleryLayout()

			local lastImage, cachedImagePath = nil, nil
			gui.Destroying:Once(function()
				if cachedImagePath and delfile then
					pcall(delfile, cachedImagePath)
				end
			end)
			local function updateImage()
				wallpaper.ImageTransparency = 1 - APPEARANCE.ImageOpacity / 100
				local custom = APPEARANCE.Wallpaper == "Custom image" and APPEARANCE.Image ~= ""
				wallpaper.Visible, imageVeil.Visible = custom, custom
				if APPEARANCE.Image == lastImage then
					return
				end
				lastImage = APPEARANCE.Image
				imageVersion = imageVersion + 1
				local version, input = imageVersion, APPEARANCE.Image
				if input == "" then
					wallpaper.Image = ""
					wallpaper:SetAttribute("LoadState", "Empty")
					wallpaper:SetAttribute("LoadError", nil)
					return
				end
				local asset = input:match("^rbxassetid://(%d+)$")
					or input:match("^(%d+)$")
					or input:match("roblox%.com/asset/%?id=(%d+)")
				if asset then
					wallpaper.Image = "rbxassetid://" .. asset
					wallpaper:SetAttribute("LoadState", "Ready")
					wallpaper:SetAttribute("LoadError", nil)
					return
				end
				if (not getcustomasset and not getsynasset) or not writefile then
					wallpaper:SetAttribute("LoadState", "Error")
					wallpaper:SetAttribute("LoadError", "Custom file assets unavailable")
					status.Text = "Use a Roblox image ID on this client"
					return
				end
				task.spawn(function()
					wallpaper:SetAttribute("LoadState", "Loading")
					wallpaper:SetAttribute("LoadError", nil)
					local ok, result = pcall(function()
						local body = game:HttpGet(input)
						local png = body:byte(1) == 137 and body:sub(2, 4) == "PNG"
						local jpeg = body:byte(1) == 255 and body:byte(2) == 216 and body:byte(3) == 255
						local image = png or jpeg
						assert(image and #body <= 8 * 1024 * 1024, "Use a PNG or JPG image under 8 MB")
						if not gui.Parent or version ~= imageVersion then
							return nil
						end
						if makefolder then
							pcall(makefolder, "Ulqi")
						end
						local path = "Ulqi/appearance-background-"
							.. game:GetService("HttpService"):GenerateGUID(false)
							.. (png and ".png" or ".jpg")
						writefile(path, body)
						local asset = (getcustomasset or getsynasset)(path)
						local previous = cachedImagePath
						cachedImagePath = path
						if previous and delfile then
							pcall(delfile, previous)
						end
						return asset
					end)
					if not gui.Parent or version ~= imageVersion then
						return
					end
					if ok and result then
						wallpaper.Image = result
						wallpaper:SetAttribute("LoadState", "Ready")
					else
						lastImage = nil
						wallpaper:SetAttribute("LoadState", "Error")
						wallpaper:SetAttribute("LoadError", tostring(result))
						status.Text = "Image could not load. Try a Roblox image ID or a direct PNG/JPG URL."
					end
				end)
			end
			local hasApplied = false
			local themeWorkerRunning = false
			local function finishTheme(object, binding)
				local pending = binding.PendingChanges
				if not pending or not object.Parent then
					return
				end
				binding.PendingChanges = nil
				if pending.Colors then
					bindTheme(object, binding.PaletteRoles, binding.PaletteColors)
				end
				paintThemeObject(object, pending)
				binding.PaletteRoles, binding.PaletteColors = themeColorRoles, themePalette
			end
			refreshPageTheme = function(root)
				if themeBindings[root] then
					finishTheme(root, themeBindings[root])
				end
				for _, object in ipairs(root:GetDescendants()) do
					local binding = themeBindings[object]
					if binding then
						finishTheme(object, binding)
					end
				end
			end
			local function drainTheme()
				if themeWorkerRunning then
					return
				end
				themeWorkerRunning = true
				task.defer(function()
					repeat
						local more = false
						local deadline = os.clock() + 0.003
						for object, binding in pairs(themeBindings) do
							if binding.PendingChanges then
								finishTheme(object, binding)
								if os.clock() >= deadline then
									more = true
									break
								end
							end
						end
						if not more then
							break
						end
						task.wait()
					until not gui.Parent
					themeWorkerRunning = false
				end)
			end
			local function apply(previous, retryImage)
				previous = previous or {}
				local full = not hasApplied
				local colorsChanged = full
					or previous.Theme ~= APPEARANCE.Theme
					or previous.Accent ~= APPEARANCE.Accent
					or previous.Secondary ~= APPEARANCE.Secondary
					or previous.Background ~= APPEARANCE.Background
				local changes = {
					Colors = colorsChanged,
					Font = full or previous.Font ~= APPEARANCE.Font,
					Corner = full or previous.Roundness ~= APPEARANCE.Roundness,
					Opacity = full or previous.PanelOpacity ~= APPEARANCE.PanelOpacity,
				}
				if (colorsChanged or changes.Font or changes.Opacity) and windowFade then
					resetPageFade(windowFade)
				end
				if colorsChanged or changes.Font or changes.Opacity then
					for _, tab in pairs(tabs) do
						resetPageFade(tab)
					end
				end
				if full then
					for _, object in ipairs(gui:GetDescendants()) do
						bindTheme(object)
					end
				end
				if colorsChanged then
					for key, value in pairs(palette(APPEARANCE)) do
						COLORS[key] = value
					end
					refreshThemeColorRoles()
				end
				if changes.Font then
					for key, value in pairs(fontSets[APPEARANCE.Font]) do
						FONTS[key] = value
					end
				end
				if colorsChanged or changes.Font or changes.Corner or changes.Opacity then
					local visibility = {}
					for object, binding in pairs(themeBindings) do
						if
							(
								colorsChanged
								or (changes.Font and binding.Font)
								or (changes.Corner and binding.Corner ~= nil)
								or (
									changes.Opacity
									and binding.BackgroundColor3
									and binding.BaseTransparency
									and binding.BaseTransparency < 1
								)
							) and object.Parent
						then
							local pending = binding.PendingChanges or {}
							for key, enabled in pairs(changes) do
								if enabled then
									pending[key] = true
								end
							end
							binding.PendingChanges = pending
							local root = binding.VisibilityRoot
							if root and visibility[root] == nil then
								visibility[root] = root.Visible
							end
							if full or not root or visibility[root] or not colorsChanged then
								finishTheme(object, binding)
							end
						end
					end
					drainTheme()
				end
				if colorsChanged or full or previous.Wallpaper ~= APPEARANCE.Wallpaper then
					badge.BackgroundColor3, badge.TextColor3 = COLORS.glassSurface, COLORS.textSecondary
					ambient.Rotation = APPEARANCE.Wallpaper == "Aurora" and 135
						or (APPEARANCE.Wallpaper == "Dusk" and 0 or 25)
					local strength = APPEARANCE.Wallpaper == "Aurora" and 0.4 or 0.23
					ambient.Color = ColorSequence.new({
						ColorSequenceKeypoint.new(0, COLORS.glassPrimary:Lerp(COLORS.accentCyan, strength)),
						ColorSequenceKeypoint.new(0.5, COLORS.glassPrimary),
						ColorSequenceKeypoint.new(1, COLORS.glassPrimary:Lerp(COLORS.accentViolet, strength)),
					})
					backdrop.Visible = APPEARANCE.Wallpaper ~= "None"
					home.WelcomeCard.SurfaceGradient.Color = ColorSequence.new(
						COLORS.glassSurface:Lerp(COLORS.accentCyan, 0.1),
						COLORS.glassSurface:Lerp(COLORS.accentViolet, 0.14)
					)
					navHighlight.SurfaceGradient.Color =
						ColorSequence.new(COLORS.glassActive, COLORS.glassSurface:Lerp(COLORS.accentViolet, 0.12))
					headerGradient.Color =
						ColorSequence.new(COLORS.glassActive, COLORS.glassSurface:Lerp(COLORS.accentViolet, 0.12))
				end
				if
					retryImage
					or full
					or previous.Image ~= APPEARANCE.Image
					or previous.ImageOpacity ~= APPEARANCE.ImageOpacity
					or previous.Wallpaper ~= APPEARANCE.Wallpaper
				then
					updateImage()
				end
				if syncUI then
					syncUI()
				end
				appearanceChanged:Fire(table.clone(APPEARANCE))
				hasApplied = true
			end
			paintThemeObject = function(object, changes)
				changes = changes or { Colors = true, Font = true, Corner = true, Opacity = true }
				local binding = themeBindings[object]
				if not binding then
					return
				end
				if changes.Colors and object:IsA("UIGradient") and object.Name == "BrandGradient" then
					object.Color = ColorSequence.new(COLORS.accentCyan, COLORS.accentViolet)
				end
				if changes.Colors then
					for _, property in ipairs({
						"BackgroundColor3",
						"TextColor3",
						"PlaceholderColor3",
						"ImageColor3",
						"Color",
						"ScrollBarImageColor3",
					}) do
						if binding[property] then
							object[property] = COLORS[binding[property]]
						end
					end
				end
				if changes.Font and binding.Font then
					object.Font = FONTS[binding.Font]
				end
				if changes.Corner and binding.Corner ~= nil and not binding.FixedRadius then
					local radius = binding.Corner * APPEARANCE.Roundness / 16
					if binding.WindowCorner then
						radius = APPEARANCE.Roundness
					elseif binding.ShadowCorner then
						radius = APPEARANCE.Roundness + 6
					end
					object.CornerRadius = UDim.new(0, math.round(radius))
				end
				local token = binding.BackgroundColor3
				if
					changes.Opacity
					and token
					and binding.BaseTransparency
					and binding.BaseTransparency < 1
					and (
						token == "glassCard"
						or token == "glassSurface"
						or token == "glassHover"
						or token == "glassActive"
					)
				then
					object.BackgroundTransparency = 1 - (1 - binding.BaseTransparency) * APPEARANCE.PanelOpacity / 100
				end
				if
					changes.Opacity
					and binding.DockSurface
					and (
						object:GetAttribute("DockAttached")
						or (object.Name == "EdgeAttachment" and object.Parent:GetAttribute("DockAttached"))
					)
				then
					object.BackgroundTransparency = 0
				end
			end
			local function save()
				_G.UlqiAppearance_Config = table.clone(APPEARANCE)
				saveVersion = saveVersion + 1
				local version = saveVersion
				if wallpaper:GetAttribute("LoadState") ~= "Error" then
					status.Text = writefile and "Saving your appearance..." or "Saved for this session"
				end
				task.delay(0.35, function()
					if not gui.Parent or version ~= saveVersion then
						return
					end
					if not writefile then
						return
					end
					local ok = pcall(function()
						if makefolder then
							pcall(makefolder, "Ulqi")
						end
						writefile("Ulqi/UI-appearance.json", game:GetService("HttpService"):JSONEncode(APPEARANCE))
					end)
					if wallpaper:GetAttribute("LoadState") ~= "Error" then
						status.Text = ok and "Saved automatically on this device" or "Saved for this session"
					end
				end)
			end
			update = function(patch, persist)
				if type(patch) ~= "table" then
					return false, "Expected appearance settings"
				end
				local nextState = table.clone(APPEARANCE)
				if patch.Theme then
					if not themes[patch.Theme] then
						return false, "Unknown theme"
					end
					nextState.Theme, nextState.Accent, nextState.Secondary, nextState.Background =
						patch.Theme, "", "", ""
				end
				for key, value in pairs(patch) do
					if key == "Accent" or key == "Secondary" or key == "Background" then
						if value ~= "" and not hexColor(value) then
							return false, "Use a six-digit hex color"
						end
						nextState[key] = value == "" and "" or "#" .. hexColor(value):ToHex():upper()
					elseif key == "Font" then
						if not fontSets[value] then
							return false, "Unknown font"
						end
						nextState.Font = value
					elseif key == "Wallpaper" then
						if not table.find({ "Silk", "Aurora", "Dusk", "Custom image", "None" }, value) then
							return false, "Unknown background style"
						end
						nextState.Wallpaper = value
					elseif key == "Image" then
						if type(value) ~= "string" or #value > 2048 then
							return false, "Invalid image address"
						end
						if
							value ~= ""
							and not value:match("^%d+$")
							and not value:match("^rbxassetid://%d+$")
							and not value:match("^https?://")
						then
							return false, "Use an image ID or a direct image URL"
						end
						nextState.Image = value
						if value ~= "" and patch.Wallpaper == nil then
							nextState.Wallpaper = "Custom image"
						end
					elseif key == "ImageOpacity" or key == "PanelOpacity" or key == "Roundness" then
						if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then
							return false, "Invalid value"
						end
						local minimum = key == "Roundness" and 8 or (key == "PanelOpacity" and 50 or 0)
						nextState[key] = math.clamp(math.round(value), minimum, key == "Roundness" and 24 or 100)
					elseif key == "Motion" then
						if type(value) ~= "boolean" then
							return false, "Invalid animation preference"
						end
						nextState.Motion = value
					end
				end
				local previous = table.clone(APPEARANCE)
				local changed = not hasApplied
				for key, value in pairs(nextState) do
					if APPEARANCE[key] ~= value then
						changed = true
					end
				end
				local retryImage = patch.Image ~= nil and wallpaper:GetAttribute("LoadState") == "Error"
				if not changed and not retryImage then
					return true
				end
				if retryImage then
					lastImage = nil
				end
				for key, value in pairs(nextState) do
					APPEARANCE[key] = value
				end
				apply(previous, retryImage)
				if persist ~= false then
					save()
				end
				return true
			end

			local picker = { Key = "Accent", Hue = 0, Saturation = 1, Value = 1 }
			local mask = make("TextButton", "ColorPickerDismiss", mainFrame, {
				Size = UDim2.fromScale(1, 1),
				BackgroundColor3 = COLORS.shadow,
				BackgroundTransparency = 0.3,
				Text = "",
				Visible = false,
				ZIndex = 700,
			})
			local popup = make("Frame", "ColorPicker", mainFrame, {
				Size = UDim2.fromOffset(320, 290),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = COLORS.glassSurface,
				Visible = false,
				ZIndex = 701,
			})
			applyGlass(popup, { corner = CORNER.large, stroke = true, strokeColor = COLORS.borderGlow })
			local pickerTitle = text("Title", popup, "Accent color", 16, COLORS.textPrimary, {
				Size = UDim2.new(1, -32, 0, 28),
				Position = UDim2.fromOffset(16, 10),
				Font = FONTS.Heading,
				ZIndex = 702,
			})
			local square = make("TextButton", "SaturationValue", popup, {
				Size = UDim2.new(1, -68, 0, 168),
				Position = UDim2.fromOffset(16, 47),
				Text = "",
				BackgroundColor3 = Color3.new(1, 0, 0),
				ZIndex = 702,
			})
			square:SetAttribute("FixedPalette", true)
			local whiteLayer = make(
				"Frame",
				"White",
				square,
				{ Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 703 }
			)
			make("UIGradient", "WhiteFade", whiteLayer, { Transparency = NumberSequence.new(0, 1) })
			local blackLayer = make(
				"Frame",
				"Black",
				square,
				{ Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(), ZIndex = 704 }
			)
			make("UIGradient", "BlackFade", blackLayer, { Transparency = NumberSequence.new(1, 0), Rotation = 90 })
			local cursor = make("Frame", "Cursor", square, {
				Size = UDim2.fromOffset(12, 12),
				AnchorPoint = Vector2.new(0.5, 0.5),
				BackgroundTransparency = 1,
				ZIndex = 705,
			})
			applyGlass(cursor, {
				corner = CORNER.pill,
				stroke = true,
				strokeColor = Color3.new(1, 1, 1),
				strokeTransparency = 0,
				strokeThickness = 2,
			})
			local hue = make("TextButton", "Hue", popup, {
				Size = UDim2.fromOffset(20, 168),
				Position = UDim2.new(1, -36, 0, 47),
				BackgroundColor3 = Color3.new(1, 1, 1),
				Text = "",
				ZIndex = 702,
			})
			hue:SetAttribute("FixedPalette", true)
			local stops = {}
			for index = 0, 6 do
				table.insert(stops, ColorSequenceKeypoint.new(index / 6, Color3.fromHSV(index / 6, 1, 1)))
			end
			make("UIGradient", "HueGradient", hue, { Color = ColorSequence.new(stops), Rotation = 90 })
			local hueCursor = make("Frame", "HueCursor", hue, {
				Size = UDim2.new(1, 6, 0, 4),
				Position = UDim2.fromOffset(-3, 0),
				BackgroundColor3 = Color3.new(1, 1, 1),
				ZIndex = 703,
			})
			local hex = make("TextBox", "Hex", popup, {
				Size = UDim2.new(1, -126, 0, 36),
				Position = UDim2.fromOffset(16, 235),
				BackgroundColor3 = COLORS.glassCard,
				Text = "#38CDF0",
				TextSize = 14,
				Font = FONTS.Mono,
				TextColor3 = COLORS.textPrimary,
				ClearTextOnFocus = false,
				ZIndex = 702,
			})
			applyGlass(hex, { corner = CORNER.small })
			local applyButton = make("TextButton", "Apply", popup, {
				Size = UDim2.fromOffset(80, 36),
				Position = UDim2.new(1, -96, 0, 235),
				BackgroundColor3 = COLORS.accentCyan,
				Text = "Done",
				TextSize = 13,
				Font = FONTS.Heading,
				TextColor3 = COLORS.glassPrimary,
				ZIndex = 702,
			})
			applyGlass(applyButton, { corner = CORNER.small })
			buttonFeedback(applyButton)
			local function refreshPicker()
				picker.Syncing = true
				square.BackgroundColor3 = Color3.fromHSV(picker.Hue, 1, 1)
				cursor.Position = UDim2.fromScale(picker.Saturation, 1 - picker.Value)
				hueCursor.Position = UDim2.new(0, -3, picker.Hue, -2)
				hex.Text = "#" .. Color3.fromHSV(picker.Hue, picker.Saturation, picker.Value):ToHex():upper()
				picker.Syncing = false
			end
			local function previewColor()
				local value = hexColor(hex.Text)
				local key = ({ Accent = "accentCyan", Secondary = "accentViolet", Background = "glassPrimary" })[picker.Key]
				if value and value:ToHex() ~= COLORS[key]:ToHex() then
					update({ [picker.Key] = hex.Text })
				end
			end
			local function openPicker(key)
				closeDropdowns()
				picker.Key = key
				local value = palette(APPEARANCE)[({
					Accent = "accentCyan",
					Secondary = "accentViolet",
					Background = "glassPrimary",
				})[key]]
				picker.Hue, picker.Saturation, picker.Value = value:ToHSV()
				pickerTitle.Text = ({
					Accent = "Accent color",
					Secondary = "Secondary color",
					Background = "Background color",
				})[key]
				popup.Size = UDim2.fromOffset(math.min(320, mainFrame.Size.X.Offset - 32), 290)
				mask.Visible, popup.Visible = true, true
				refreshPicker()
			end
			local function closePicker()
				mask.Visible, popup.Visible = false, false
				picker.Drag = nil
			end
			local function sample(position)
				position = Vector2.new(position.X, position.Y) + gui.AbsolutePosition
				if picker.Drag == "Hue" then
					picker.Hue =
						math.clamp((position.Y - hue.AbsolutePosition.Y) / math.max(1, hue.AbsoluteSize.Y), 0, 1)
				else
					picker.Saturation =
						math.clamp((position.X - square.AbsolutePosition.X) / math.max(1, square.AbsoluteSize.X), 0, 1)
					picker.Value = 1
						- math.clamp(
							(position.Y - square.AbsolutePosition.Y) / math.max(1, square.AbsoluteSize.Y),
							0,
							1
						)
				end
				refreshPicker()
				previewColor()
			end
			for _, target in ipairs({ square, hue }) do
				target.InputBegan:Connect(function(input)
					if
						input.UserInputType == Enum.UserInputType.MouseButton1
						or input.UserInputType == Enum.UserInputType.Touch
					then
						picker.Drag = target.Name == "Hue" and "Hue" or "Square"
						picker.Input = input
						sample(input.Position)
					end
				end)
			end
			connect(UserInputService.InputChanged, function(input)
				if
					popup.Visible
					and picker.Drag
					and (input.UserInputType == Enum.UserInputType.MouseMovement or input == picker.Input)
				then
					sample(input.Position)
				end
			end)
			connect(UserInputService.InputEnded, function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					picker.Drag = nil
				end
			end)
			hex:GetPropertyChangedSignal("Text"):Connect(function()
				if not picker.Syncing and popup.Visible then
					previewColor()
				end
			end)
			hex.FocusLost:Connect(function()
				local value = hexColor(hex.Text)
				if value then
					picker.Hue, picker.Saturation, picker.Value = value:ToHSV()
				end
				refreshPicker()
			end)
			mask.MouseButton1Click:Connect(closePicker)
			applyButton.MouseButton1Click:Connect(function()
				update({ [picker.Key] = hex.Text })
				closePicker()
			end)

			local colorsSection = createSection(root, "Signature colors", 1, true)
			for index, info in ipairs({
				{ "Accent", "Accent color" },
				{ "Secondary", "Secondary color" },
				{ "Background", "Window color" },
			}) do
				local row = make(
					"Frame",
					"Color_" .. info[1],
					colorsSection,
					{ Size = UDim2.new(1, 0, 0, 48), BackgroundTransparency = 1, LayoutOrder = index }
				)
				registerControl(row, info[2], "sliders")
				text(
					"Label",
					row,
					info[2],
					13,
					COLORS.textPrimary,
					{ Size = UDim2.new(1, -160, 1, 0), Position = UDim2.fromOffset(42, 0) }
				)
				local button = make("TextButton", "Choose", row, {
					Size = UDim2.fromOffset(112, 32),
					Position = UDim2.new(1, -124, 0.5, -16),
					BackgroundColor3 = COLORS.glassPrimary,
					Text = "",
				})
				applyGlass(button, { corner = CORNER.small })
				local chip = make("Frame", "Swatch", button, {
					Size = UDim2.fromOffset(18, 18),
					Position = UDim2.fromOffset(7, 7),
					BackgroundColor3 = COLORS.accentCyan,
				})
				chip:SetAttribute("FixedPalette", true)
				applyGlass(chip, { corner = UDim.new(0, 5) })
				local value = text(
					"Hex",
					button,
					"",
					12,
					COLORS.textPrimary,
					{ Size = UDim2.fromOffset(78, 32), Position = UDim2.fromOffset(31, 0) }
				)
				button.MouseButton1Click:Connect(function()
					openPicker(info[1])
				end)
				buttonFeedback(button)
				colorRows[info[1]] = { Chip = chip, Value = value }
				local function resizeColorRow()
					local small = row.AbsoluteSize.X < 340
					row.Size = UDim2.new(1, 0, 0, small and 76 or 48)
					row.Label.Position = small and UDim2.fromOffset(42, 4) or UDim2.fromOffset(42, 0)
					row.Label.Size = small and UDim2.new(1, -54, 0, 24) or UDim2.new(1, -160, 1, 0)
					button.Position = small and UDim2.fromOffset(12, 36) or UDim2.new(1, -124, 0.5, -16)
					button.Size = small and UDim2.new(1, -24, 0, 32) or UDim2.fromOffset(112, 32)
				end
				row:GetPropertyChangedSignal("AbsoluteSize"):Connect(resizeColorRow)
				task.defer(resizeColorRow)
			end
			local backgroundSection = createSection(root, "Backdrop & materials", 2, true)
			local function change(key, value)
				if not syncing then
					local ok, reason = update({ [key] = value })
					if not ok then
						status.Text = reason
					end
				end
			end
			controls.Wallpaper = createSingleDropdown(
				backgroundSection,
				"Background style",
				{ "Silk", "Aurora", "Dusk", "Custom image", "None" },
				APPEARANCE.Wallpaper,
				function(value)
					change("Wallpaper", value)
				end,
				1
			)
			controls.Image = createTextBox(
				backgroundSection,
				"Image / asset ID",
				APPEARANCE.Image,
				"Image ID or PNG/JPG URL",
				function(value)
					change("Image", value)
				end,
				2,
				0.35
			)
			controls.ImageOpacity = createSlider(
				backgroundSection,
				"Image strength",
				0,
				100,
				APPEARANCE.ImageOpacity,
				function(value)
					change("ImageOpacity", value)
				end,
				3,
				"%"
			)
			controls.PanelOpacity = createSlider(
				backgroundSection,
				"Panel opacity",
				50,
				100,
				APPEARANCE.PanelOpacity,
				function(value)
					change("PanelOpacity", value)
				end,
				4,
				"%"
			)
			local detailsSection = createSection(root, "Finishing touches", 3, true)
			controls.Font = createSingleDropdown(
				detailsSection,
				"Typeface",
				{ "Builder Sans", "Gotham", "Source Sans" },
				APPEARANCE.Font,
				function(value)
					change("Font", value)
				end,
				1
			)
			controls.Roundness = createSlider(
				detailsSection,
				"Corner radius",
				8,
				24,
				APPEARANCE.Roundness,
				function(value)
					change("Roundness", value)
				end,
				2,
				"px"
			)
			controls.Motion = createToggle(detailsSection, "Interface animations", APPEARANCE.Motion, function(value)
				change("Motion", value)
			end, 3)
			controlStates[controls.Motion.Frame] = nil
			refreshActivity()
			createButton(detailsSection, "Restore original appearance", "Reset", function()
				update(defaults)
			end, 4)
			syncUI = function()
				syncing = true
				for name, button in pairs(cards) do
					button.SelectionMark.Visible = APPEARANCE.Theme == name
					button.UIStroke.Transparency = APPEARANCE.Theme == name and 0 or 0.55
				end
				for key, row in pairs(colorRows) do
					local value = COLORS[({
						Accent = "accentCyan",
						Secondary = "accentViolet",
						Background = "glassPrimary",
					})[key]]
					row.Chip.BackgroundColor3, row.Value.Text = value, "#" .. value:ToHex():upper()
				end
				for key, control in pairs(controls) do
					if
						control.Get() ~= APPEARANCE[key] and not (key == "Image" and control.Frame.TextBox:IsFocused())
					then
						control.Set(APPEARANCE[key])
					end
				end
				syncing = false
			end
			local saved = _G.UlqiAppearance_Config
			if not saved and readfile and isfile then
				pcall(function()
					if isfile("Ulqi/UI-appearance.json") then
						saved = game:GetService("HttpService"):JSONDecode(readfile("Ulqi/UI-appearance.json"))
					end
				end)
			end
			if not saved or not update(saved, false) then
				apply()
			end
			connect(gui.DescendantAdded, function(object)
				task.defer(function()
					if object.Parent then
						bindTheme(object)
						paintThemeObject(object)
					end
				end)
			end)
			connect(gui.DescendantRemoving, function(object)
				themeBindings[object] = nil
			end)
			status.Text = writefile and "Changes save automatically on this device" or "Changes save for this session"
			local shortcut = chrome("AppearanceButton", "sliders", -238)
			shortcut.Visible = not compact
			shortcut.MouseButton1Click:Connect(function()
				selectTab("Misc")
				parent.CanvasPosition = Vector2.zero
			end)
			return {
				Get = function()
					return table.clone(APPEARANCE)
				end,
				Set = update,
				Reset = function(persist)
					return update(defaults, persist)
				end,
				Themes = table.clone(themeOrder),
				Changed = appearanceChanged.Event,
				OpenColorPicker = openPicker,
				CloseColorPicker = closePicker,
			}
		end

		local tabHome = addTab("Home", 0)
		local tabMain = addTab("Main", 1)
		local tabVisuals = addTab("Visuals", 2)
		local tabPlayer = addTab("Player", 3)
		local tabMisc = addTab("Misc", 4)

		local home = buildHome(tabHome)
		local appearance = buildAppearance(tabMisc, tabHome)
		local sessionStarted = os.clock()
		local activeCount = 0
		refreshActivity = function()
			local labels = {}
			activeCount = 0
			for _, state in pairs(controlStates) do
				if state.Enabled then
					activeCount = activeCount + 1
					table.insert(labels, state.Label)
				end
			end
			table.sort(labels)
			local summary = activeCount == 0 and "No controls enabled" or table.concat(labels, ", ")
			footer.Text = activeCount == 0 and "ALL SYSTEMS READY"
				or string.format("%02d CONTROLS ENABLED", activeCount)
			home.Activity.Text = string.format(
				"%d / %d players  Â·  %d control%s active",
				#Players:GetPlayers(),
				Players.MaxPlayers,
				activeCount,
				activeCount == 1 and "" or "s"
			)
			dock.Activity.Text = summary
			dock.Metrics[3].Text = tostring(activeCount)
		end
		refreshActivity()
		connect(Players.PlayerAdded, function()
			task.defer(function()
				if gui.Parent then
					refreshActivity()
				end
			end)
		end)
		connect(Players.PlayerRemoving, function()
			task.defer(function()
				if gui.Parent then
					refreshActivity()
				end
			end)
		end)
		task.spawn(function()
			local ok, info = pcall(function()
				return game:GetService("MarketplaceService"):GetProductInfo(game.PlaceId)
			end)
			if not gui.Parent or not ok then
				return
			end
			CONTEXT.Game = tostring(info.Name):gsub("^%b[]%s*", "")
			badge.Text = CONTEXT.Game
			tabHome.WelcomeCard.Greeting.Text = CONTEXT.Game
		end)
		local fpsConnection
		local elapsed, frames = 0, 0
		fpsConnection = RunService.RenderStepped:Connect(function(dt)
			elapsed, frames = elapsed + dt, frames + 1
			if elapsed < 1 then
				return
			end
			local fps = math.floor(frames / elapsed + 0.5)
			local seconds = math.floor(os.clock() - sessionStarted)
			if not morphShell.Visible and not windowFade.Fade then
				rotateBranding(math.floor(seconds / 5) % 2 == 1)
			end
			local time = string.format("%02d:%02d", math.floor(seconds / 60), seconds % 60)
			local ping = 0
			pcall(function()
				ping = math.floor(player:GetNetworkPing() * 1000 + 0.5)
			end)
			if mainFrame.Visible then
				fpsBadge.Text = fps .. " FPS"
			end
			if activeTab == "Home" and mainFrame.Visible then
				home.Metrics[1].Value.Text = compact and tostring(fps) or fps .. " FPS"
				home.Metrics[2].Value.Text = compact and tostring(ping) or ping .. " ms"
				home.Metrics[3].Value.Text = time
				motion(home.Metrics[1].Fill, { Size = UDim2.fromScale(math.clamp(fps / 144, 0.05, 1), 1) }, 0.5)
				motion(home.Metrics[2].Fill, { Size = UDim2.fromScale(math.clamp(1 - ping / 500, 0.05, 1), 1) }, 0.5)
				motion(home.Metrics[3].Fill, { Size = UDim2.fromScale((seconds % 60) / 60, 1) }, 0.5)
			end
			if restoreButton.Visible then
				dock.Time.Text, dock.Fps.Text = time, fps .. " FPS"
				dock.Metrics[1].Text, dock.Metrics[2].Text = tostring(fps), ping .. "ms"
				dock.Workspace.Text = activeTab or "Home"
			end
			elapsed, frames = 0, 0
		end)
		gui.Destroying:Once(function()
			table.clear(themeBindings)
			fpsConnection:Disconnect()
			if cameraConnection then
				cameraConnection:Disconnect()
			end
			for _, tween in pairs(tweens) do
				tween:Cancel()
			end
			table.clear(tweens)
		end)
		selectTab("Home", true)
		restoreUI(false)

		local UI = {
			Gui = gui,
			MainFrame = mainFrame,
			ShadowFrame = shadowFrame,
			TopBar = topBar,
			TitleLogo = titleLogo,
			RestoreButton = restoreButton,
			MinimizeUI = minimizeUI,
			RestoreUI = restoreUI,
			Notify = notify,
			Tabs = {
				Home = tabHome,
				Main = tabMain,
				Visuals = tabVisuals,
				ESP = tabVisuals,
				Player = tabPlayer,
				Misc = tabMisc,
				Settings = tabMisc,
			},
			SetKeybind = function(name)
				local key = Enum.KeyCode[name]
				toggleKey = key

				local short = key.Name:gsub("^Right", "R"):gsub("^Left", "L"):gsub("Control$", "Ctrl"):upper()
				keyHint.Text = short .. "  Â·  MINI VIEW"
				return key.Name
			end,
			GetKeybind = function()
				return toggleKey.Name
			end,
			GetActiveTab = function()
				return activeTab
			end,
			AddTab = addTab,
			CreateSection = createSection,
			CreateCollapsibleSection = createSection,
			CreateToggle = createToggle,
			CreateSlider = createSlider,
			CreateButton = createButton,
			CreateButtonRow = createButtonRow,
			CreateDropdown = createSingleDropdown,
			CreateSingleDropdown = createSingleDropdown,
			CreateMultiDropdown = createMultiDropdown,
			CreateDropdownMenu = createDropdownMenu,
			CreateTextBox = createTextBox,
			CreateStatBox = createStatBox,
			CreateInfoBox = createInfoBox,
			CreateCardGrid = createCardGrid,
			CreateDivider = createDivider,
			CreateSubHeader = createDivider,
			CreateLogConsole = createLogConsole,
			CloseDropdowns = closeDropdowns,
			SelectTab = selectTab,
			Colors = COLORS,
			Appearance = appearance,
			MiniPanel = dock.Panel,
			Search = search.Open,
			Fonts = FONTS,
			SnapToEdges = function(target)
				return snapToEdges(target or (mainFrame.Visible and mainFrame or restoreButton))
			end,
			Destroy = function()
				if _G.Ulqi_Panel_UI and _G.Ulqi_Panel_UI.Gui == gui and _G.Ulqi_Panel_UI.Cleanup then
					_G.Ulqi_Panel_UI.Cleanup()
				end
				gui:Destroy()
				if _G.Ulqi_Panel_UI and _G.Ulqi_Panel_UI.Gui == gui then
					_G.Ulqi_Panel_UI = nil
				end
			end,
		}

		local guardedTables = setmetatable({}, { __mode = "k" })
		local function guardUIAccess(target)
			if guardedTables[target] then
				return target
			end
			guardedTables[target] = true
			for key, value in pairs(target) do
				if type(value) == "function" then
					local call = value
					target[key] = function(...)
						if setthreadidentity then
							setthreadidentity(8)
						end
						local results = table.pack(call(...))
						for index = 1, results.n do
							if type(results[index]) == "table" then
								guardUIAccess(results[index])
							end
						end
						return table.unpack(results, 1, results.n)
					end
				elseif type(value) == "table" and (key == "Logger" or key == "Appearance") then
					guardUIAccess(value)
				end
			end
			return target
		end
		guardUIAccess(UI)
		_G.Ulqi_Panel_UI = UI

		local cursorUnlock = make("TextButton", "CursorUnlock", gui, {
			Size = UDim2.fromOffset(1, 1),
			BackgroundTransparency = 1,
			Text = "",
			Modal = true,
			Visible = false,
			Active = false,
			AutoButtonColor = false,
			Selectable = false,
		})
		local savedIcon = nil
		local function syncCursor()
			local open = gui.Parent ~= nil and mainFrame.Visible
			cursorUnlock.Visible = open
			if open then
				if savedIcon == nil then
					savedIcon = UserInputService.MouseIconEnabled
				end
				if not UserInputService.MouseIconEnabled then
					UserInputService.MouseIconEnabled = true
				end
			elseif savedIcon ~= nil then
				UserInputService.MouseIconEnabled = savedIcon
				savedIcon = nil
			end
		end
		connect(mainFrame:GetPropertyChangedSignal("Visible"), syncCursor)

		connect(UserInputService:GetPropertyChangedSignal("MouseIconEnabled"), function()
			if cursorUnlock.Visible and not UserInputService.MouseIconEnabled then
				task.defer(function()
					if cursorUnlock.Visible then
						UserInputService.MouseIconEnabled = true
					end
				end)
			end
		end)
		gui.Destroying:Once(function()
			if savedIcon ~= nil then
				pcall(function()
					UserInputService.MouseIconEnabled = savedIcon
				end)
				savedIcon = nil
			end
		end)
		syncCursor()

		local cleaning = false
		UI.Cleanup = function()
			if cleaning then
				return
			end
			cleaning = true
			local host = _G.UlqiScript
			if host and type(host.Cleanup) == "function" and host.Cleanup ~= UI.Cleanup then
				pcall(host.Cleanup)
			end
			if _G.Ulqi_Panel_UI == UI then
				_G.Ulqi_Panel_UI = nil
			end
			if _G.UlqiPanel == UI then
				_G.UlqiPanel = nil
			end
			if gui.Parent then
				gui:Destroy()
			end
		end
		_G.Ulqi_Panel_Cleanup = UI.Cleanup
		_G.UlqiPanel = UI
		if _G.UlqiScript then
			_G.UlqiScript.UI = UI
			_G.UlqiScript.Tabs = UI.Tabs
			_G.UlqiScript.ScreenGui = gui
		end

		return UI
	end
	UI = _run()
end

-- ============================================================
-- Adapter: API lama (Library/Window/Tab/Section) -> panel VD (UI)
local Library = { Flags = {}, Setters = {}, Windows = {} }
local TAB_ORDER = {
	Main = 1, Combat = 2, Movement = 3, Teleport = 4, ESP = 5,
	Status = 6, Farm = 7, Potato = 8, Misc = 9,
}
local function registerFlag(flag, default, setter)
	if flag then
		Library.Flags[flag] = default
		Library.Setters[flag] = setter
	end
end

local Section = {}
Section.__index = Section
local function nextOrder(self)
	self._order = (self._order or 0) + 1
	return self._order
end
function Section:AddLabel(text, _height)
	return UI.CreateInfoBox(self._sec, "", tostring(text), nextOrder(self))
end
function Section:AddInfo(title, value)
	return UI.CreateInfoBox(self._sec, title, tostring(value), nextOrder(self))
end
function Section:AddToggle(o)
	local name = o.Name or "Toggle"
	if o.Description then name = name .. "\n" .. o.Description end
	local api = UI.CreateToggle(self._sec, name, o.Default == true,
		function(v)
			if o.Flag then Library.Flags[o.Flag] = v end
			if o.Callback then o.Callback(v) end
		end, nextOrder(self))
	registerFlag(o.Flag, o.Default == true, function(v)
		api.Set(v == true)
		if o.Flag then Library.Flags[o.Flag] = v == true end
		if o.Callback then o.Callback(v == true) end
	end)
	return api
end
function Section:AddSlider(o)
	local step = o.Step or 1
	local default = o.Default or o.Min or 0
	-- panel VD menentukan fractional dari min/max/default;
	-- geser default sedikit supaya slider step<1 tidak jadi integer
	local rawDefault = step < 1 and (default + 0.001) or default
	local function apply(v)
		v = math.clamp(math.round(v / step) * step, o.Min or 0, o.Max or 100)
		if o.Flag then Library.Flags[o.Flag] = v end
		if o.Callback then o.Callback(v) end
		return v
	end
	local api = UI.CreateSlider(self._sec, o.Name or "Slider",
		o.Min or 0, o.Max or 100, rawDefault,
		function(v) apply(v) end, nextOrder(self))
	registerFlag(o.Flag, default, function(v)
		if type(v) == "number" then api.Set(v) apply(v) end
	end)
	return api
end
function Section:AddButton(o)
	return UI.CreateButton(self._sec, o.Name or "Button",
		o.ButtonText or "Run", function()
			if o.Callback then o.Callback() end
		end, nextOrder(self))
end

local Tab = {}
Tab.__index = Tab
function Tab:AddSection(title, expanded)
	local sec = UI.CreateSection(self._frame, title,
		nextOrder(self), expanded ~= false)
	return setmetatable({ _sec = sec, _order = 0 }, Section)
end

local Window = {}
Window.__index = Window
function Window:AddTab(name)
	local frame = UI.Tabs[name]
	if not frame then
		frame = UI.AddTab(name, TAB_ORDER[name] or 10)
	end
	local btn = UI.Gui:FindFirstChild("Nav_" .. name, true)
		or (name == "ESP" and UI.Gui:FindFirstChild("Nav_Visuals", true))
	if btn then
		btn.LayoutOrder = TAB_ORDER[name] or 10
		local lbl = btn:FindFirstChild("NavLabel")
		if lbl then lbl.Text = name end
	end
	return setmetatable({ _frame = frame, _order = 0 }, Tab)
end
function Window:Notify(title, message, duration)
	UI.Notify(title, message, nil, duration or 3)
end
local windowDestroyed = false
function Window:Destroy()
	if windowDestroyed then return end
	windowDestroyed = true
	-- UI.Cleanup memanggil _G.UlqiScript.Cleanup (= unload) lalu
	-- menghancurkan panel; guard di atas mencegah rekursi unload.
	if UI.Cleanup then UI.Cleanup() end
end

function Library:CreateWindow(_opts)
	local self = setmetatable({ Gui = UI.Gui }, Window)
	-- tab bawaan VD yang tidak dipakai CoS disembunyikan
	for _, name in ipairs({ "Home", "Player" }) do
		local btn = UI.Gui:FindFirstChild("Nav_" .. name, true)
		if btn then btn.Visible = false end
	end
	UI.SelectTab("Main", true)
	table.insert(Library.Windows, self)
	return self
end

function Library:SaveConfig(name)
	if not writefile then return false end
	pcall(function()
		if makefolder and not isfolder("UlqiCoS") then
			makefolder("UlqiCoS")
		end
		writefile("UlqiCoS/" .. (name or "default") .. ".json",
			HttpService:JSONEncode(Library.Flags))
	end)
	return true
end
function Library:LoadConfig(name)
	if not (readfile and isfile) then return false end
	local path = "UlqiCoS/" .. (name or "default") .. ".json"
	if not isfile(path) then return false end
	local ok, data = pcall(function()
		return HttpService:JSONDecode(readfile(path))
	end)
	if not ok or type(data) ~= "table" then return false end
	for flag, v in pairs(data) do
		local setter = Library.Setters[flag]
		if setter then pcall(setter, v) end
	end
	return true
end

local Window = Library:CreateWindow({
	Title = "ulqi",
	Subtitle = "Creatures of Sonaria",
	ToggleKey = Enum.KeyCode.RightShift,
})
-- Urutan tab di sidebar (fitur mengisi tab-nya masing-masing)
local TAB = {}
for _, name in ipairs({
	"Main", "Combat", "Movement", "Teleport", "ESP",
	"Status", "Farm", "Potato", "Misc",
}) do
	TAB[name] = Window:AddTab(name)
end

local LogObj
local function logUi(message)
	print("[Features] " .. message)
	if LogObj then pcall(function() LogObj:Set(message) end) end
end

local pMain = TAB.Main:AddSection("Survival", true)
pMain:AddToggle({ Name = "Unlimited Stamina", Flag = "stamina",
	Callback = function(v) CFG.Features.Stamina = v logUi("stamina " .. tostring(v)) end })
pMain:AddToggle({ Name = "Unlimited Aggro effect (no animation)", Flag = "aggro",
	Callback = function(v)
		CFG.Features.Aggro = v
		if v then aggroActivate() else aggroRelease() end
		logUi("aggro " .. tostring(v))
	end })
AggroStatusObj = pMain:AddLabel("Aggro effect: not active yet")
pMain:AddLabel("Efek asli: damage x1.25, stamina regen x0.5. "
	.. "Stack naik selama pose dianggap aktif server; "
	.. "label di atas membaca ailment Aggression langsung.")
pMain:AddToggle({ Name = "Auto Sheltered (no shelter needed)", Flag = "sheltered",
	Callback = function(v)
		CFG.Features.Sheltered = v
		fire("Sheltered", v)
		logUi("sheltered " .. tostring(v))
	end })
pMain:AddToggle({ Name = "Infinite Oxygen (underwater)", Flag = "oxygen",
	Callback = function(v) CFG.Features.Oxygen = v logUi("oxygen " .. tostring(v)) end })
pMain:AddButton({ Name = "Instant Lobby (no 10s wait)", ButtonText = "Lobby", Callback = instantLobby })
pMain:AddToggle({ Name = "Auto Lobby HP rendah",
	Description = "Otomatis ke lobby saat HP di bawah ambang",
	Flag = "autoLobby",
	Callback = function(v) S.autoLobby = v end })
pMain:AddSlider({ Name = "Ambang HP auto lobby (%)", Min = 1, Max = 50,
	Default = 10, Flag = "autoLobbyPct",
	Callback = function(v) S.autoLobbyPct = v end })
pMain:AddLabel("Instant lobby melewati timer 10 detik client. Kalau baru kena hit, server tetap bisa anggap combat log.")

local pESP = TAB.ESP:AddSection("Vision", true)
pESP:AddToggle({ Name = "Mushroom ESP (shoom piles)", Flag = "mushroomEsp",
	Callback = function(v) CFG.Features.MushroomEsp = v end })
pESP:AddSlider({ Name = "Mushroom ESP distance", Min = 200, Max = 5000, Default = CFG.Features.EspDist, Flag = "espDist",
	Callback = function(v) CFG.Features.EspDist = v end })
pESP:AddToggle({ Name = "Keen Observer (all species)", Flag = "keen",
	Callback = function(v)
		CFG.Features.Keen = v
		if not v then keenClear() end
		logUi("keen observer " .. tostring(v))
	end })
pESP:AddSlider({ Name = "Keen Observer distance", Min = 50, Max = 2000, Default = CFG.Features.KeenDist, Flag = "keenDist",
	Callback = function(v)
		CFG.Features.KeenDist = v
		for _, entry in pairs(S.keenTracked) do
			entry.gui.MaxDistance = v
		end
	end })

local pTP = TAB.Teleport:AddSection("Travel", true)
pTP:AddToggle({ Name = "Tween (off = teleport Go, stops tween)",
	Flag = "tweenOn", Default = true, Callback = function(v)
		S.tweenOn = v
		if not v then
			S.tpToken = S.tpToken + 1 -- stop tween process now
			logUi("tween stopped")
		end
	end })
pTP:AddLabel("Tween khusus species terbang: takeoff asli, "
	.. "terbang pakai sayap ke tujuan, lalu mendarat. "
	.. "Species jalan/renang: Go = teleport biasa.")
pTP:AddSlider({ Name = "Tween speed", Min = 40, Max = 400, Default = CFG.Features.TweenSpeed, Flag = "tweenSpeed",
	Callback = function(v) CFG.Features.TweenSpeed = v end })
pTP:AddButton({ Name = "Save position", ButtonText = "Save", Callback = function()
	local root = getRoot()
	if root then
		S.savedPos = root.Position
		logUi("position saved")
	end
end })
pTP:AddButton({ Name = "Return to saved position", ButtonText = "Return", Callback = function()
	if S.savedPos then teleportTo(S.savedPos, "saved") else logUi("no saved position") end
end })
pTP:AddButton({ Name = "Nearest mushroom", ButtonText = "Go", Callback = function()
	local root = getRoot()
	local best, bestDist
	for _, entry in ipairs(shoomPiles()) do
		local distance = root and (root.Position - entry.pos).Magnitude or math.huge
		if not bestDist or distance < bestDist then best, bestDist = entry, distance end
	end
	if best then teleportTo(best.pos, best.label) else logUi("no mushroom streamed in") end
end })
pTP:AddLabel("Regions / shrines (live from map):")

local function addPlaceButtons(path)
	local list = childrenOf(path)
	table.sort(list, function(a, b) return a.Name < b.Name end)
	for _, inst in ipairs(list) do
		pTP:AddButton({ Name = inst.Name, ButtonText = "Go", Callback = function()
			local position = posOf(inst)
			if position then teleportTo(position + Vector3.new(0, 15, 0), inst.Name)
			else logUi("no position for " .. inst.Name) end
		end })
	end
end
addPlaceButtons("Interactions/Regions")
addPlaceButtons("Interactions/Subregions")
addPlaceButtons("Interactions/Warden Shrines")

----------------------------------------------------------------
-- 8. TAB COMBAT + POTATO
----------------------------------------------------------------
-- Hitbox: BiteHitboxUtils.GetBiteHitbox/GetWhipHitbox return
-- (CFrame, Size). Scaling Size makes bite/whip touch far more.
local hitboxOrig = nil
local function installHitbox()
    if hitboxOrig then return true end
    local ok, utils = pcall(function()
        return require(RS:WaitForChild("Sonar", 10))("BiteHitboxUtils")
    end)
    if not ok or not utils
        or type(utils.GetBiteHitbox) ~= "function"
        or type(utils.GetWhipHitbox) ~= "function" then
        logUi("hitbox: BiteHitboxUtils gagal load / API berubah")
        return false
    end
    hitboxOrig = { bite = utils.GetBiteHitbox, whip = utils.GetWhipHitbox }
    utils.GetBiteHitbox = function(...)
        local cf, size, type2 = hitboxOrig.bite(...)
        if S.hitbox and typeof(size) == "Vector3" then
            size = size * S.hitboxMult
        end
        return cf, size, type2
    end
    utils.GetWhipHitbox = function(...)
        local cf, size = hitboxOrig.whip(...)
        if S.hitbox and typeof(size) == "Vector3" then
            size = size * S.hitboxMult
        end
        return cf, size
    end
    logUi("hitbox hook installed")
    return true
end
local hitboxVisualOn = false
local function setHitboxVisual(on)
    hitboxVisualOn = on
    local cam = WS.CurrentCamera
    if not cam then return end
    for _, name in ipairs({ "HitPart", "WhipPart" }) do
        local part = cam:FindFirstChild(name)
        if part then part.Transparency = on and 0.65 or 1 end
    end
end
-- Part visual dibuat game saat serangan pertama/respawn, jadi
-- terapkan ulang berkala selama toggle nyala.
startLoop(1, function()
    if hitboxVisualOn then setHitboxVisual(true) end
end)

-- Potato: strip everything expensive, restore on toggle off.
local Lighting = game:GetService("Lighting")
local potatoSaved = setmetatable({}, { __mode = "k" }) -- weak: instance mati tidak ditahan
local potatoConn = nil
local potatoGen = 0
local potatoQualitySaved = nil
local function potatoSave(inst, prop)
    local entry = potatoSaved[inst]
    if not entry then entry = {} potatoSaved[inst] = entry end
    if entry[prop] == nil then
        local ok, v = pcall(function() return inst[prop] end)
        if ok then entry[prop] = v end
    end
end
local function potatoApply(inst)
    if inst:IsA("ParticleEmitter") or inst:IsA("Trail")
        or inst:IsA("Beam") or inst:IsA("Smoke") or inst:IsA("Fire")
        or inst:IsA("Sparkles") then
        if S.potatoFx then
            potatoSave(inst, "Enabled")
            inst.Enabled = false
        end
    elseif inst:IsA("BasePart") then
        if S.potatoMat then
            potatoSave(inst, "Material")
            potatoSave(inst, "Reflectance")
            potatoSave(inst, "CastShadow")
            inst.Material = Enum.Material.SmoothPlastic
            inst.Reflectance = 0
            inst.CastShadow = false
        end
    elseif inst:IsA("Decal") or inst:IsA("Texture") then
        if S.potatoTex then
            potatoSave(inst, "Transparency")
            inst.Transparency = 1
        end
    elseif inst:IsA("PostEffect") then
        potatoSave(inst, "Enabled")
        inst.Enabled = false
    end
end
local function potatoSweep()
    local gen = potatoGen
    local n = 0
    for _, inst in ipairs(WS:GetDescendants()) do
        if gen ~= potatoGen or not S.potato then return end
        potatoApply(inst)
        n = n + 1
        if n % 4000 == 0 then task.wait() end -- anti freeze
    end
    for _, inst in ipairs(Lighting:GetDescendants()) do
        if gen ~= potatoGen or not S.potato then return end
        potatoApply(inst)
    end
end
local function potatoRestoreAll()
    for inst, props in pairs(potatoSaved) do
        if inst.Parent then
            for prop, v in pairs(props) do
                pcall(function() inst[prop] = v end)
            end
        end
    end
    table.clear(potatoSaved)
end
-- Bioma ramai: creature pemain lain tetap kelihatan, tapi
-- rendernya dibuat murah (material polos, no shadow/partikel/
-- aksesoris/decal). Animasi tetap jalan.
local potatoCrowdDone = setmetatable({}, { __mode = "k" })
local function potatoCrowdSweep()
    local chars = WS:FindFirstChild("Characters")
    if not chars then return end
    for _, model in ipairs(chars:GetChildren()) do
        if model.Name ~= LP.Name
            and not model.Name:match("^NPC%-")
            and not potatoCrowdDone[model] then
            potatoCrowdDone[model] = true
            for _, inst in ipairs(model:GetDescendants()) do
                if inst:IsA("BasePart") then
                    local inAccessory = inst:FindFirstAncestorOfClass("Accessory")
                    potatoSave(inst, "Material")
                    potatoSave(inst, "Reflectance")
                    potatoSave(inst, "CastShadow")
                    inst.Material = Enum.Material.SmoothPlastic
                    inst.Reflectance = 0
                    inst.CastShadow = false
                    if inAccessory then
                        potatoSave(inst, "Transparency")
                        inst.Transparency = 1
                    end
                elseif inst:IsA("ParticleEmitter") or inst:IsA("Trail")
                    or inst:IsA("Beam") or inst:IsA("Smoke")
                    or inst:IsA("Fire") or inst:IsA("Sparkles") then
                    potatoSave(inst, "Enabled")
                    inst.Enabled = false
                elseif inst:IsA("Decal") or inst:IsA("Texture")
                    or inst:IsA("SurfaceAppearance") then
                    potatoSave(inst, "Transparency")
                    pcall(function() inst.Transparency = 1 end)
                end
            end
        end
    end
end
startLoop(2, function()
    if S.potato and S.potatoCrowd then potatoCrowdSweep() end
end)

local function setPotato(on)
    potatoGen = potatoGen + 1 -- batalkan sweep lama yang masih jalan
    S.potato = on
    if on then
        pcall(function()
            local gs = UserSettings():GetService("UserGameSettings")
            if potatoQualitySaved == nil then
                potatoQualitySaved = gs.SavedQualityLevel
            end
            gs.SavedQualityLevel = Enum.SavedQualitySetting.QualityLevel1
        end)
        pcall(function() settings().Rendering.QualityLevel = 1 end)
        potatoSave(Lighting, "GlobalShadows")
        Lighting.GlobalShadows = false
        potatoSave(Lighting, "FogEnd")
        potatoSave(Lighting, "FogStart")
        Lighting.FogStart = S.potatoFog * 0.5
        Lighting.FogEnd = S.potatoFog
        local terrain = WS:FindFirstChildOfClass("Terrain")
        if terrain then
            potatoSave(terrain, "Decoration")
            potatoSave(terrain, "WaterWaveSize")
            potatoSave(terrain, "WaterWaveSpeed")
            terrain.Decoration = false
            pcall(function() terrain.WaterWaveSize = 0 end)
            pcall(function() terrain.WaterWaveSpeed = 0 end)
        end
        task.spawn(potatoSweep)
        if potatoConn then potatoConn:Disconnect() end
        -- Antrean batch: burst streaming tidak membuat ribuan defer.
        local queue, queued = {}, false
        potatoConn = WS.DescendantAdded:Connect(function(inst)
            if not S.potato then return end
            queue[#queue + 1] = inst
            if queued then return end
            queued = true
            task.defer(function()
                queued = false
                local batch = queue
                queue = {}
                if S.potato then
                    for _, item in ipairs(batch) do
                        potatoApply(item)
                    end
                end
            end)
        end)
        conn(potatoConn)
        logUi("potato ON: grafik burik, semoga FPS naik")
    else
        if potatoConn then potatoConn:Disconnect() potatoConn = nil end
        table.clear(potatoCrowdDone)
        potatoRestoreAll()
        if potatoQualitySaved ~= nil then
            pcall(function()
                UserSettings():GetService("UserGameSettings")
                    .SavedQualityLevel = potatoQualitySaved
            end)
            potatoQualitySaved = nil
        end
        logUi("potato OFF: grafik direstore")
    end
end
-- Sub-toggle dimatikan saat master ON: restore semua lalu sweep
-- ulang dengan kategori baru (kategori yang mati ikut pulih).
local function potatoRefresh()
    if not S.potato then return end
    potatoGen = potatoGen + 1
    potatoRestoreAll()
    table.clear(potatoCrowdDone)
    -- Terapkan lagi setting global yang ikut ter-restore
    potatoSave(Lighting, "GlobalShadows")
    Lighting.GlobalShadows = false
    potatoSave(Lighting, "FogEnd")
    potatoSave(Lighting, "FogStart")
    Lighting.FogStart = S.potatoFog * 0.5
    Lighting.FogEnd = S.potatoFog
    task.spawn(potatoSweep)
    if S.potatoCrowd then task.spawn(potatoCrowdSweep) end
end

local pCombat = TAB.Combat:AddSection("Hitbox Attack", true)
pCombat:AddToggle({ Name = "Hitbox Attack (bite + whip)", Flag = "hitbox",
    Callback = function(v)
        S.hitbox = v
        if v then task.spawn(installHitbox) end
        logUi("hitbox " .. tostring(v) .. " x" .. S.hitboxMult)
    end })
pCombat:AddSlider({ Name = "Hitbox size multiplier",
	Min = 1, Max = 25,
    Default = 3, Flag = "hitboxMult",
    Callback = function(v) S.hitboxMult = v end })
pCombat:AddToggle({ Name = "Show hitbox (merah=bite, hijau=whip)",
    Flag = "hitboxVisual",
    Callback = function(v) setHitboxVisual(v) end })
pCombat:AddSlider({ Name = "Attack speed bite x",
	Description = "Bite cooldown dibagi multiplier ini",
	Min = 1, Max = 10, Default = 1, Step = 0.5, Flag = "biteSpeed",
	Callback = function(v) S.biteSpeed = v end })
pCombat:AddLabel("Multiplier 2-3 sudah kerasa. Di atas 5 gampang "
    .. "kelihatan tidak wajar, hati-hati.")

local pPotato = TAB.Potato:AddSection("Device Kentang", true)
pPotato:AddToggle({ Name = "Potato Mode (master)", Flag = "potato",
    Callback = function(v) setPotato(v) end })
pPotato:AddToggle({ Name = "Matikan partikel/trail/beam", Flag = "potatoFx",
    Default = true, Callback = function(v)
        S.potatoFx = v
        potatoRefresh()
    end })
pPotato:AddToggle({ Name = "Material polos + no shadow", Flag = "potatoMat",
    Default = true, Callback = function(v)
        S.potatoMat = v
        potatoRefresh()
    end })
pPotato:AddToggle({ Name = "Sembunyikan decal/texture", Flag = "potatoTex",
    Default = false, Callback = function(v)
        S.potatoTex = v
        potatoRefresh()
    end })
pPotato:AddToggle({ Name = "Ringankan creature pemain lain",
    Description = "Tetap kelihatan, tapi material polos tanpa shadow/partikel/aksesoris",
    Flag = "potatoCrowd", Default = true, Callback = function(v)
        S.potatoCrowd = v
        if S.potato then
            if v then task.spawn(potatoCrowdSweep)
            else potatoRefresh() end
        end
    end })
pPotato:AddSlider({ Name = "Jarak pandang / fog (stud)", Min = 100,
    Max = 2000, Default = 300, Flag = "potatoFog",
    Callback = function(v)
        S.potatoFog = v
        if S.potato then
            Lighting.FogStart = v * 0.5
            Lighting.FogEnd = v
        end
    end })
pPotato:AddSlider({ Name = "FPS cap", Min = 20, Max = 120, Default = 60,
    Flag = "fpsCap", Callback = function(v)
        if setfpscap then pcall(setfpscap, v) end
    end })
pPotato:AddLabel("Potato: quality level 1, shadow mati, post-effect "
    .. "mati, rumput terrain mati, partikel mati. Toggle off = restore.")


----------------------------------------------------------------
-- 9. TAB FARM / EVENT / AUTO QUEST
----------------------------------------------------------------
local function candyCanes()
	local out = {}
	local root = resolvePath("Interactions/Winter2026CandyCanePickups")
	if not root then return out end
	for _, folder in ipairs(root:GetChildren()) do
		local pos = folder:GetAttribute("Position")
		if typeof(pos) ~= "Vector3" then pos = posOf(folder) end
		if pos then
			table.insert(out, { id = folder.Name, pos = pos,
				label = "Candy Cane #" .. folder.Name })
		end
	end
	return out
end
local function nearestEntry(list)
	local root = getRoot()
	if not root then return nil, nil end
	local best, bestD
	for _, e in ipairs(list) do
		local d = (root.Position - e.pos).Magnitude
		if not bestD or d < bestD then best, bestD = e, d end
	end
	return best, bestD
end
-- Ingat semua pile yang pernah ter-stream: pile jauh belum ada di
-- workspace, tapi posisinya tetap bisa dituju dari ingatan ini.
local shoomSweepIdx = 0

local function shoomTargets()
	local out = {}
	for key, e in pairs(shoomKnown) do
		if not (shoomDone[key]
			and os.clock() - shoomDone[key] < 600) then
			out[#out + 1] = e
		end
	end
	return out
end

-- Kunci target farm: teleport hanya kalau target berubah, sudah
-- sampai, atau timeout. Tanpa ini loop 0,5 detik me-restart tween
-- ke target yang sama terus-menerus dan tidak pernah sampai.
local farmLockKey, farmLockAt = nil, 0
local function farmGo(key, pos, label)
	local now = os.clock()
	if farmLockKey == key and now - farmLockAt < 10 then
		return
	end
	farmLockKey, farmLockAt = key, now
	teleportTo(pos, label)
end
local function farmUnlock()
	farmLockKey = nil
end

-- Tidak ada target dikenal: keliling region untuk menemukan pile.
-- Satu region per 12 detik, bukan tiap tick.
local shoomSweepAt = 0
local function shoomSweep()
	if os.clock() - shoomSweepAt < 12 then return end
	local regions = childrenOf("Interactions/Regions")
	if #regions == 0 then return end
	shoomSweepAt = os.clock()
	shoomSweepIdx = shoomSweepIdx % #regions + 1
	local region = regions[shoomSweepIdx]
	local position = posOf(region)
	if position then
		logUi("auto shoom: sweep ke " .. region.Name)
		farmGo("sweep:" .. region.Name,
			position + Vector3.new(0, 15, 0), region.Name)
	end
end

-- Claim sekali per sesi untuk reward harian; misi diantre satu-satu
-- dan diingat supaya tidak dikirim berulang tiap siklus.
local claimedOnce = {}
local claimedMissions = {}
local claimBusy = false
local function claimAll()
	if claimBusy then return end
	claimBusy = true
	task.spawn(function()
		local ok, err = pcall(function()
			if not claimedOnce.daily then
				claimedOnce.daily = true
				fire("ClaimDailyLoginRemote")
				fire("ClaimAdventCalendarRemote")
			end
			for _, name in ipairs({ "ClaimUpdateRewardRemote",
				"BattlepassClaimAllTiers",
				"ClaimPendingReferralRewardsRemote" }) do
				local remote = getRemote(name)
				if remote then
					pcall(function() remote:InvokeServer() end)
					task.wait(0.3)
				end
			end
			local data = LP:FindFirstChild("PlayerGui")
				and LP.PlayerGui:FindFirstChild("PlayerDataGui")
				and LP.PlayerGui.PlayerDataGui:FindFirstChild("Data")
			local missions = data and data:FindFirstChild("Missions")
			local claim = getRemote("ClaimMissionRemote")
			local n = 0
			if missions and claim then
				for _, cat in ipairs(missions:GetChildren()) do
					for _, mis in ipairs(cat:GetChildren()) do
						local key = cat.Name .. "/" .. mis.Name
						local claimed = mis:FindFirstChild("Claimed")
						local amount = mis:FindFirstChild("Amount", true)
						local target = mis:FindFirstChild("TargetAmount", true)
						if not claimedMissions[key]
							and not (claimed and claimed.Value)
							and amount and target
							and type(amount.Value) == "number"
							and type(target.Value) == "number"
							and target.Value > 0
							and amount.Value >= target.Value then
							claimedMissions[key] = true
							n = n + 1
							pcall(function()
								claim:InvokeServer(cat.Name, mis.Name)
							end)
							task.wait(0.3) -- antre, bukan paralel semua
						end
					end
				end
			end
			logUi("claims sent (" .. n .. " missions)")
		end)
		if not ok then log("Loop", "claimAll error: " .. tostring(err)) end
		claimBusy = false
	end)
end

local candyFired = {} -- [id] = waktu fire terakhir
local shoomFailAt = {} -- [key] = waktu gagal, cooldown pendek
startLoop(0.5, function()
	if S.autoCandy then
		local root = getRoot()
		if root then
			local canes = candyCanes() -- hitung sekali per tick
			local grabbed = 0
			for _, e in ipairs(canes) do
				local d = (root.Position - e.pos).Magnitude
				if d <= 45
					and os.clock() - (candyFired[e.id] or 0) > 20 then
					candyFired[e.id] = os.clock()
					fire("Winter2026CollectCandyCane", e.id)
					grabbed = grabbed + 1
				end
			end
			if grabbed > 0 then
				logUi("candy cane grabbed x" .. grabbed)
				farmUnlock()
			else
				local best = nearestEntry(canes)
				if best then
					farmGo("candy:" .. best.id, best.pos, best.label)
				end
			end
		end
	end
	if S.autoShoom then
		shoomPiles() -- refresh ingatan pile yang ter-stream
		local root = getRoot()
		local remote = getRemote("ShoomPileCollected")
		if root and remote then
			local grabbed = 0
			for _, e in ipairs(shoomTargets()) do
				local d = (root.Position - e.pos).Magnitude
				local key = tostring(e.region) .. "/" .. tostring(e.id)
				if d <= 45
					and os.clock() - (shoomFailAt[key] or 0) > 10 then
					-- Tandai selesai hanya setelah server menjawab
					-- sukses; gagal = cooldown 10 detik, bukan 600.
					shoomFailAt[key] = os.clock()
					task.spawn(function()
						local ok, success = pcall(function()
							return remote:InvokeServer(
								e.region, e.id, e.isEvent)
						end)
						if ok and success then
							shoomDone[key] = os.clock()
							logUi("shoom grabbed: " .. e.label)
						end
					end)
					grabbed = grabbed + 1
				end
			end
			if grabbed == 0 then
				local best = nearestEntry(shoomTargets())
				if best then
					farmGo("shoom:" .. tostring(best.region)
						.. "/" .. tostring(best.id),
						best.pos, best.label)
				else
					shoomSweep()
				end
			else
				farmUnlock()
			end
		end
	end
	if S.autoCurrency then
		local spawns = childrenOf("Interactions/CurrencySpawns")
		local root = getRoot()
		if root then
			local best, bestD
			for _, m in ipairs(spawns) do
				local p = posOf(m)
				if p then
					local d = (root.Position - p).Magnitude
					if not bestD or d < bestD then best, bestD = m, d end
				end
			end
			if best and best.Parent then
				if bestD > 25 then
					-- Tanpa task.wait memblokir loop farm lain
					farmGo("currency:" .. best.Name,
						posOf(best), "currency")
				else
					fire("CollectCurrencySpawn", best.Name)
					farmUnlock()
				end
			end
		end
	end
end)
startLoop(30, function()
	if S.autoQuest then claimAll() end
end)

local pFarm = TAB.Farm:AddSection("Auto Farm / Event / Quest", true)
pFarm:AddToggle({ Name = "Auto Candy Cane (Winter event)", Flag = "autoCandy",
	Callback = function(v) S.autoCandy = v end })
pFarm:AddToggle({ Name = "Auto Shoom (mushroom)", Flag = "autoShoom",
	Callback = function(v) S.autoShoom = v end })
pFarm:AddToggle({ Name = "Auto Currency spawns", Flag = "autoCurrency",
	Callback = function(v) S.autoCurrency = v end })
pFarm:AddToggle({ Name = "Auto Quest claim (cek tiap 30 detik, claim sekali)", Flag = "autoQuest",
	Callback = function(v)
		S.autoQuest = v
		if v then claimAll() end
	end })
pFarm:AddButton({ Name = "Claim all rewards + missions sekarang",
	ButtonText = "Claim", Callback = claimAll })
pFarm:AddButton({ Name = "Teleport ke candy cane terdekat",
	ButtonText = "Go", Callback = function()
		local best = nearestEntry(candyCanes())
		if best then teleportTo(best.pos, best.label)
		else logUi("no candy cane streamed in") end
	end })
pFarm:AddLabel("Farm pakai smart tween (naik-meluncur-turun), "
	.. "jadi tidak nyangkut di pohon/tebing.")


----------------------------------------------------------------
-- 10. UNLIMITED LAYDOWN + REMOTE AUTO EAT/DRINK
----------------------------------------------------------------
-- Resting = health regen x1.5 while server thinks you are laying
-- (CharacterData Lay/Sit, replicated via Lay remote). Run the real
-- Lay once, kill its animation, keep re-asserting Lay(true) so the
-- effect stays while you move normally.
local LayStatusObj
local function restingActive()
	local char = ownCharacter()
	if char and char.CharacterData then
		local ok, v = pcall(function()
			return char.CharacterData:IsResting()
		end)
		if ok then return v == true end
	end
	return false
end
local function layActivate()
	local char = ownCharacter()
	if char then
		char.Laying = true
		char._lastLay = tick() - 10
		pcall(function() char:SetControlLock(0) end)
		pcall(function() char.Actions:SetState("Lay", true) end)
		pcall(function() char.CharacterData:Set("Lay", true) end)
	end
	fire("Lay", true)
	fire("StateAilment", "Resting")
end
local layFailCount, layNextTryAt = 0, 0
startLoop(1, function()
	local resting = restingActive()
	if S.laydown and not resting and os.clock() >= layNextTryAt then
		layActivate()
		layFailCount = layFailCount + 1
		-- Backoff: kalau server terus menolak, jangan spam tiap detik
		layNextTryAt = os.clock() + math.min(1 + layFailCount, 10)
	elseif resting then
		layFailCount = 0
	end
	if LayStatusObj then
		pcall(function()
			LayStatusObj:Set(resting
				and "Laydown: ON (server anggap tiduran)"
				or "Laydown: off")
		end)
	end
end)
local function layRelease()
	fire("Lay", false)
	local char = ownCharacter()
	if char then
		pcall(function()
			char.Laying = false
			char.CharacterData:Set("Lay", false)
			char:SetControlLock(0)
		end)
	end
	layFailCount = 0
end

-- Remote eat/drink: fire at nearest food/lake from wherever you
-- are, no travelling. Server may enforce range; nearest streamed
-- target gives the best chance.
local function nearestFolderEntry(path, filter)
	local root = getRoot()
	if not root then return nil, nil end
	local best, bestD
	for _, m in ipairs(childrenOf(path)) do
		if not filter or filter(m) then
			local p = posOf(m)
			if p then
				local d = (root.Position - p).Magnitude
				if not bestD or d < bestD then best, bestD = m, d end
			end
		end
	end
	return best, bestD
end
-- Eat/drink/mud: server cek jarak, kunjungan teleport kilat
local visiting = false
local function visitResource(entry, dist, remoteName, label)
	if not entry then return end
	if dist and dist <= 40 then
		fire(remoteName, entry)
		logUi(label .. " (" .. math.floor(dist) .. " studs)")
		return
	end
	if visiting then return end
	local root = getRoot()
	local target = posOf(entry)
	if not root or not target then return end
	visiting = true
	task.spawn(function()
		-- pcall + reset flag selalu: error di tengah (respawn/mati)
		-- tidak boleh mematikan Auto Eat/Drink/Mud selamanya.
		local home = root.CFrame
		local ok, err = pcall(function()
			AC.grace()
			root.CFrame = CFrame.new(target + Vector3.new(0, 4, 0))
				* (home - home.Position)
			root.AssemblyLinearVelocity = Vector3.zero
			task.wait(0.3)
			fire(remoteName, entry)
			task.wait(0.15)
		end)
		-- Pulang hanya kalau root masih karakter yang sama
		if root.Parent and getRoot() == root then
			AC.grace()
			pcall(function()
				root.CFrame = home
				root.AssemblyLinearVelocity = Vector3.zero
			end)
		end
		visiting = false
		if ok then
			logUi(label .. " visit kilat ("
				.. math.floor(dist or 0) .. " studs)")
		else
			log("Loop", label .. " visit error: " .. tostring(err))
		end
	end)
end
-- Nilai slot aktif + appetite, buat skip kunjungan saat kenyang/penuh
local function slotStat(name)
	local settings = LP:FindFirstChild("Settings")
	local slotValue = settings and settings:FindFirstChild("Slot")
	local slot = slotValue and slotValue.Value
	local value = slot and slot:FindFirstChild(name)
	return value and value.Value or nil
end
local function appetiteOf()
	local char = ownCharacter()
	local cd = char and char.CharacterData
	if cd then
		local ok, v = pcall(function()
			return cd:GetWithModifiers("Appetite")
		end)
		if ok and type(v) == "number" and v > 0 then return v end
	end
	return nil
end
local cachedFoodData, cachedCreatureInfo
local visitRotation = 0
startLoop(1.6, function()
	visitRotation = visitRotation + 1
	local appetite = appetiteOf()
	local foodFull = appetite and slotStat("Food")
		and slotStat("Food") >= appetite
	local waterFull = appetite and slotStat("Water")
		and slotStat("Water") >= appetite
	-- Rotasi prioritas supaya eat tidak selalu merebut slot
	-- kunjungan dari drink/mud.
	local order = visitRotation % 3
	if S.autoEatRemote and (S.eatSatiatedOnly or not foodFull) and order ~= 2 then
		local char = ownCharacter()
		local cd = char and char.CharacterData
		local myDiet = cd and cd:GetCached("FoodType")
		if not cachedFoodData and Sonar then
			pcall(function()
				cachedFoodData = Sonar("Constants").FoodData
			end)
		end
		if not cachedCreatureInfo and Sonar then
			pcall(function()
				cachedCreatureInfo = Sonar("CreatureInfoService")
			end)
		end
		local foodData, creatureInfo = cachedFoodData, cachedCreatureInfo
		local food, d = nearestFolderEntry("Interactions/Food",
			function(m)
				if m:GetAttribute("Held")
					or m:GetAttribute("Rotten") then
					return false
				end
				local fd = foodData
					and foodData[m:GetAttribute("FoodDataName")]
				-- Satiated-only is strict: unknown food never
				-- passes, even if diet/data failed to load.
				if S.eatSatiatedOnly then
					if not fd or fd.Ailment ~= "Satiated" then
						return false
					end
				end
				if not fd or not fd.Diet then
					return not S.eatSatiatedOnly
				end
				-- Use the game's own diet check (handles
				-- Omnivore food, Photovore/Photocarni,
				-- Geovore/Nectarvore and ExtraDiets).
				if creatureInfo and cd then
					local ok, can = pcall(function()
						return creatureInfo.CanEatFoodDiet(
							cd.Species, fd.Diet,
							fd.ExtraDiets, cd.Morph)
					end)
					if ok then return can == true end
				end
				if fd.Diet == "All" then return true end
				if not myDiet then return true end
				if fd.ExtraDiets and fd.ExtraDiets[myDiet] then
					return true
				end
				if myDiet == "Photovore" then
					return fd.Diet == "Herbivore"
				end
				if myDiet == "Photocarni" then
					return fd.Diet == "Carnivore"
						or fd.Diet == "Omnivore"
				end
				if myDiet == "Nectarvore"
					or myDiet == "Geovore" then
					return fd.Diet == myDiet
				end
				return myDiet == "Omnivore"
					or fd.Diet == "Omnivore"
					or fd.Diet == myDiet
			end)
		visitResource(food, d, "Food", "eat")
	end
	if S.autoMud and order == 2 then
		local mud, d = nearestFolderEntry("Interactions/Mud")
		visitResource(mud, d, "Mud", "mud")
	end
	if S.autoDrinkRemote and not waterFull and order ~= 0 then
		local lake, d = nearestFolderEntry("Interactions/Lakes",
			function(m)
				return not m:GetAttribute("Sickly")
					and not m:GetAttribute("IsPoisoned")
					and not m:GetAttribute("CorruptedWater")
			end)
		visitResource(lake, d, "DrinkRemote", "drink")
	end
end)

pMain:AddToggle({ Name = "Unlimited Laydown",
	Flag = "laydown", Callback = function(v)
		S.laydown = v
		if v then layActivate() else layRelease() end
		logUi("laydown " .. tostring(v))
	end })
LayStatusObj = pMain:AddLabel("Laydown: off")

pMain:AddToggle({ Name = "Auto Eat (di mana pun)",
	Flag = "autoEatRemote",
	Callback = function(v) S.autoEatRemote = v end })
pMain:AddToggle({ Name = "Auto Eat hanya buff Satiated",
	Description = "Cuma makanan Satiated (daging pemain mati dll), bukan carcass spawn",
	Flag = "eatSatiatedOnly", Default = true,
	Callback = function(v) S.eatSatiatedOnly = v end })
pMain:AddToggle({ Name = "Auto Drink (di mana pun)",
	Flag = "autoDrinkRemote",
	Callback = function(v) S.autoDrinkRemote = v end })
pMain:AddToggle({ Name = "Auto Mud (di mana pun)",
	Description = "Roll mud otomatis, efek Muddy tanpa ke pile-nya",
	Flag = "autoMud",
	Callback = function(v) S.autoMud = v end })


----------------------------------------------------------------
-- 11. TAB MOVEMENT (speed) + STATUS MODIFIER HOOK
----------------------------------------------------------------
-- Game reads Speed/SprintSpeed via CharacterData:GetWithModifiers.
-- Wrap it once per character and scale the result; ambush uses
-- sprint speed while Ambushing, so it gets its own multiplier.
-- Status injection v2: atribut model ditimpa replikasi server,
-- jadi modifier diterapkan langsung di wrapper GetWithModifiers
-- memakai OnGet asli dari AilmentData game.
local ailmentData = nil
task.spawn(function()
	local ok, mod = pcall(function()
		return require(RS:WaitForChild("Storage"):WaitForChild("Creatures")
			:WaitForChild("Abilities"):WaitForChild("AilmentData"))
	end)
	if ok then ailmentData = mod end
	logUi("AilmentData " .. (ok and "loaded" or "FAILED"))
end)

-- Peta stat -> daftar def status aktif, dibangun ulang hanya saat
-- toggle/stack berubah (bukan di setiap GetWithModifiers).
local statusMap = {}
local statusMapDirty = true
local function rebuildStatusMap()
	statusMap = {}
	if ailmentData and S.status then
		for name, on in pairs(S.status) do
			if on then
				local def = ailmentData[name]
				if def and def.OnGet and def.AilmentTargets then
					for _, target in ipairs(def.AilmentTargets) do
						statusMap[target] = statusMap[target] or {}
						table.insert(statusMap[target], def)
					end
				end
			end
		end
	end
	statusMapDirty = false
end
local function applyStatusModifiers(stat, value)
	if type(value) ~= "number" then return value end
	if statusMapDirty then rebuildStatusMap() end
	local defs = statusMap[stat]
	if not defs then return value end
	local stackCount = S.statusStack or 1
	local char = ownCharacter()
	local cd = char and char.CharacterData
	for _, def in ipairs(defs) do
		-- OnGet game mengabaikan argumen stack dan mengalikan
		-- multiplier tetap, jadi loop ini = multiplier^stack
		-- (memang itu maksud slider "Status stack x").
		for _ = 1, stackCount do
			local ok, v = pcall(def.OnGet, stat, value, stackCount, cd, stat)
			if ok and type(v) == "number" then
				value = v
			else
				break
			end
		end
	end
	return value
end

local speedHookedFor = nil
local speedHookOrig = nil
local function installSpeedHook()
	local char = ownCharacter()
	if not char or not char.CharacterData then return end
	if speedHookedFor == char then return end
	local data = char.CharacterData
	local orig = data.GetWithModifiers
	if type(orig) ~= "function" then
		logUi("speed hook: GetWithModifiers tidak ditemukan")
		return
	end
	speedHookedFor = char
	speedHookOrig = { data = data, fn = orig }
	data.GetWithModifiers = function(self, stat, ...)
		local v = applyStatusModifiers(stat, orig(self, stat, ...))
		if stat == "BiteCooldown" and type(v) == "number"
			and S.biteSpeed and S.biteSpeed > 1 then
			v = v / S.biteSpeed
		end
		if type(v) == "number" and S.speedOn then
			if stat == "Speed" then
				return v * S.walkMult
			elseif stat == "SprintSpeed" then
				local c = ownCharacter()
				return v * ((c and c.Ambushing)
					and S.ambushMult or S.runMult)
			end
		end
		return v
	end
	logUi("speed hook installed")
end
local function restoreSpeedHook()
	if speedHookOrig then
		pcall(function()
			speedHookOrig.data.GetWithModifiers = speedHookOrig.fn
		end)
		speedHookOrig = nil
	end
	speedHookedFor = nil
end
startLoop(2, function()
	-- Hanya pasang kalau ada fitur yang membutuhkannya
	if S.speedOn or S.biteSpeed > 1
		or (S.status and next(S.status)) then
		installSpeedHook()
	end
end)

local pSpeed = TAB.Movement:AddSection("Speed", true)
pSpeed:AddToggle({ Name = "Speed multiplier", Flag = "speedOn",
	Callback = function(v)
		S.speedOn = v
		if v then installSpeedHook() end
	end })
pSpeed:AddSlider({ Name = "Walk speed x", Min = 1, Max = 5, Default = 1,
	Step = 0.1, Flag = "walkMult",
	Callback = function(v) S.walkMult = v end })
pSpeed:AddSlider({ Name = "Run (sprint) speed x", Min = 1, Max = 5,
	Default = 1, Step = 0.1, Flag = "runMult",
	Callback = function(v) S.runMult = v end })
pSpeed:AddSlider({ Name = "Ambush speed x", Min = 1, Max = 5, Default = 1,
	Step = 0.1, Flag = "ambushMult",
	Callback = function(v) S.ambushMult = v end })
-- Unlimited Aerial Boost: hook tracker-nya langsung, charges
-- selalu ada dan cooldown selalu 0, pencet terus-terusan
local aerialHookedFor = nil
local aerialOrig = nil
local aerialLogAt = 0
local SoundService = game:GetService("SoundService")
local function restoreAerial()
	if aerialOrig then
		local t = aerialOrig.tracker
		pcall(function()
			t.TryUse = aerialOrig.TryUse
			t.HasCharge = aerialOrig.HasCharge
			t.GetTimeLeft = aerialOrig.GetTimeLeft
			t.GetCharges = aerialOrig.GetCharges
			t._maxCharges = aerialOrig.maxCharges
		end)
		aerialOrig = nil
	end
	aerialHookedFor = nil
end
-- Suara yang dibisukan selama toggle nyala, spesifik saja:
-- AbilityRefresh = ding penanda cooldown selesai (SoundService.Effects),
-- AerialSound/FlapSound/_flightDiveLoopSound dari creature sendiri.
-- Volume asli disimpan dan dikembalikan pas toggle mati/unload.
local aerialMuted = {}
local function aerialMute(snd)
	if snd and snd:IsA("Sound") then
		if aerialMuted[snd] == nil then
			aerialMuted[snd] = snd.Volume
		end
		snd.Volume = 0
		if snd.Looped and snd.IsPlaying then snd:Stop() end
	elseif snd then -- AerialSound kadang bukan Sound langsung
		for _, d in ipairs(snd:GetDescendants()) do
			aerialMute(d)
		end
	end
end
local function aerialRestore()
	for snd, vol in pairs(aerialMuted) do
		pcall(function() snd.Volume = vol end)
	end
	aerialMuted = {}
	-- pulihkan grup Effects kalau versi lama sempat meng-nol-kannya
	local effects = SoundService:FindFirstChild("Effects")
	if effects and effects.Volume == 0 then effects.Volume = 1 end
	restoreAerial()
end
startLoop(0.25, function()
	if not S.aerialBoost then
		if next(aerialMuted) or aerialOrig then aerialRestore() end
		return
	end
	local char = ownCharacter()
	local effects = SoundService:FindFirstChild("Effects")
	if effects then aerialMute(effects:FindFirstChild("AbilityRefresh")) end
	if char then
		aerialMute(char._flightDiveLoopSound)
		aerialMute(char.AerialSound)
		aerialMute(char.FlapSound)
	end
	local tracker = char and char.AerialChargesTracker
	if not tracker then
		if os.clock() - (aerialLogAt or 0) > 5 then
			aerialLogAt = os.clock()
			log("Features", "aerial: char=" .. tostring(char ~= nil)
				.. " tracker=" .. tostring(tracker ~= nil)
				.. " canFly=" .. tostring(char and char.CanFly))
		end
		return
	end
	tracker._cooldown = 0
	tracker._cooldownEndTick = nil
	if tracker._isChargeCount then
		tracker._maxCharges = math.max(tracker._maxCharges or 1, 99)
		tracker._charges = tracker._maxCharges
	end
	if aerialHookedFor ~= tracker then
		restoreAerial()
		aerialHookedFor = tracker
		aerialOrig = {
			tracker = tracker,
			TryUse = tracker.TryUse,
			HasCharge = tracker.HasCharge,
			GetTimeLeft = tracker.GetTimeLeft,
			GetCharges = tracker.GetCharges,
			maxCharges = tracker._maxCharges,
		}
		tracker.TryUse = function() return true end
		tracker.HasCharge = function() return true end
		tracker.GetTimeLeft = function() return 0 end
		tracker.GetCharges = function() return 99, 99 end
		log("Features", "aerial boost hook installed")
	end
end)
local abilityCdOrig = setmetatable({}, { __mode = "k" })
local function restoreAbilityCd()
	for ability, orig in pairs(abilityCdOrig) do
		pcall(function()
			ability.Cooldown = orig.cd
			if ability.Data and orig.dataCd ~= nil then
				ability.Data.Cooldown = orig.dataCd
			end
		end)
	end
	table.clear(abilityCdOrig)
end
startLoop(0.5, function()
	if not S.abilityNoCd then
		if next(abilityCdOrig) then restoreAbilityCd() end
		return
	end
	local char = ownCharacter()
	if char and char.Abilities then
		for _, ability in pairs(char.Abilities) do
			if abilityCdOrig[ability] == nil then
				abilityCdOrig[ability] = {
					cd = ability.Cooldown,
					dataCd = ability.Data and ability.Data.Cooldown,
				}
			end
			ability.Cooldown = 0
			if ability.Data then ability.Data.Cooldown = 0 end
		end
	end
end)
-- Unlimited Breath: fuel + self-damage diatur SERVER (loop _updateRegenAndCapacity
-- hanya jalan di server), jadi tidak bisa dimatikan dari client. Satu-satunya
-- jalur asli: berhenti sebelum fuel negatif (sebelum HP tersedot), tunggu fuel
-- pulih, lalu nyalakan lagi otomatis. Hanya lanjut kalau breath memang sedang
-- dipakai user; matikan toggle untuk membatalkan siklusnya.
local breathResume, breathLastFuel, breathFuelStableAt, breathRetryAt = false, nil, 0, 0
startLoop(0.1, function()
	if not S.unlimitedBreath then breathResume = false return end
	local char = ownCharacter()
	local breath = char and char.Breath
	if not breath or not breath.BreathData or breath.AutoFire then return end
	-- bersihkan mutasi versi lama (Capacity 9999 / Cooldown 0 / noop) di sesi ini
	if breath.BreathData.Cooldown == 0 then breath.BreathData.Cooldown = nil end
	if rawget(breath, "_updateRegenAndCapacity") then breath._updateRegenAndCapacity = nil end
	breath.NextUseAfterCooldown = 0
	breath.NextRecastAfterCooldown = 0
	local fuel = char.CharacterData and char.CharacterData:Get("BreathFuel")
	if type(fuel) ~= "number" or fuel > 20 then return end -- >20 = sisa mask versi lama, tunggu replikasi server
	local cap = breath.BreathData.Capacity or 10
	if breath.Firing then
		breathResume = false -- stop manual oleh user tidak akan dinyalakan lagi
		if fuel <= 0.2 then
			breathResume = true
			pcall(function() breath:Stop() end)
			breathLastFuel, breathFuelStableAt = fuel, os.clock()
			log("Features", "breath stop sebelum fuel negatif (fuel " .. string.format("%.1f", fuel) .. "), nunggu pulih")
		end
	elseif breathResume then
		if breathLastFuel == nil or math.abs(fuel - breathLastFuel) > 0.01 then
			breathLastFuel, breathFuelStableAt = fuel, os.clock()
		end
		local penuh = fuel >= math.max(1, cap * 0.35)
			or (fuel >= 2 and os.clock() - breathFuelStableAt > 2.5) -- plateau = fuel mentok capacity asli
		if penuh and os.clock() >= breathRetryAt then
			if cap > 20 then breath.BreathData.Capacity = fuel end -- pulihkan capacity yang dimutasi versi lama
			breathRetryAt = os.clock() + 0.3
			log("Features", "breath lanjut lagi (fuel " .. string.format("%.1f", fuel) .. ")")
			pcall(function() breath:Fire() end)
		end
	end
end)
local noFogConns = {}
local noFogSaved = setmetatable({}, { __mode = "k" })
local function noFogSave(inst, prop)
	local entry = noFogSaved[inst]
	if not entry then entry = {} noFogSaved[inst] = entry end
	if entry[prop] == nil then
		local ok, v = pcall(function() return inst[prop] end)
		if ok then entry[prop] = v end
	end
end
local function applyNoFog()
	local lighting = Lighting
	noFogSave(lighting, "FogStart")
	noFogSave(lighting, "FogEnd")
	lighting.FogStart = 100000
	lighting.FogEnd = 100000
	for _, obj in ipairs(lighting:GetChildren()) do
		if obj:IsA("Atmosphere") then
			noFogSave(obj, "Density") noFogSave(obj, "Haze")
			noFogSave(obj, "Color") noFogSave(obj, "Decay")
			obj.Density = 0
			obj.Haze = 0
			obj.Color = Color3.new(1, 1, 1)
			obj.Decay = Color3.new(1, 1, 1)
		elseif obj:IsA("ColorCorrectionEffect") then
			noFogSave(obj, "TintColor") noFogSave(obj, "Saturation")
			noFogSave(obj, "Contrast") noFogSave(obj, "Brightness")
			obj.TintColor = Color3.new(1, 1, 1)
			obj.Saturation = 0
			obj.Contrast = 0
			obj.Brightness = 0
		end
	end
	pcall(function()
		local terrain = WS.Terrain
		noFogSave(terrain, "WaterTransparency")
		noFogSave(terrain, "WaterReflectance")
		noFogSave(terrain, "WaterColor")
		noFogSave(terrain, "WaterWaveSize")
		noFogSave(terrain, "WaterWaveSpeed")
		terrain.WaterTransparency = 1
		terrain.WaterReflectance = 0
		terrain.WaterColor = Color3.new(1, 1, 1)
		terrain.WaterWaveSize = 0
		terrain.WaterWaveSpeed = 0
	end)
	for _, obj in ipairs(WS:GetChildren()) do
		if obj.Name == "OceanTileAnimatedLOD" then
			for _, part in ipairs(obj:GetDescendants()) do
				if part:IsA("BasePart") then
					noFogSave(part, "Transparency")
					noFogSave(part, "Reflectance")
					part.Transparency = math.max(part.Transparency, 0.85)
					part.Reflectance = 0
				end
			end
		end
	end
	local lakes = WS:FindFirstChild("Interactions")
		and WS.Interactions:FindFirstChild("Lakes")
	if lakes then
		for _, part in ipairs(lakes:GetDescendants()) do
			if part:IsA("BasePart") then
				noFogSave(part, "Transparency")
				noFogSave(part, "Reflectance")
				part.Transparency = math.max(part.Transparency, 0.85)
				part.Reflectance = 0
			end
		end
	end
end
local function restoreNoFog()
	for inst, props in pairs(noFogSaved) do
		if inst.Parent then
			for prop, v in pairs(props) do
				pcall(function() inst[prop] = v end)
			end
		end
	end
	table.clear(noFogSaved)
end
local function setNoFog(on)
	for _, c in ipairs(noFogConns) do c:Disconnect() end
	noFogConns = {}
	if not on then
		restoreNoFog()
		return
	end
	applyNoFog()
	local lighting = Lighting
	local function track(c)
		noFogConns[#noFogConns + 1] = conn(c)
	end
	track(WS.Terrain:GetPropertyChangedSignal("WaterColor"):Connect(
		function()
			if S.noFog then
				WS.Terrain.WaterColor = Color3.new(1, 1, 1)
				WS.Terrain.WaterTransparency = 1
			end
		end))
	for _, prop in ipairs({ "FogStart", "FogEnd" }) do
		track(lighting:GetPropertyChangedSignal(prop):Connect(function()
			if S.noFog and lighting[prop] < 100000 then
				lighting[prop] = 100000
			end
		end))
	end
	for _, obj in ipairs(lighting:GetChildren()) do
		if obj:IsA("ColorCorrectionEffect") then
			track(obj:GetPropertyChangedSignal("TintColor"):Connect(
				function()
					if S.noFog then
						obj.TintColor = Color3.new(1, 1, 1)
					end
				end))
		end
		if obj:IsA("Atmosphere") then
			track(obj:GetPropertyChangedSignal("Density"):Connect(
				function()
					if S.noFog and obj.Density > 0 then
						obj.Density = 0
						obj.Haze = 0
					end
				end))
		end
	end
end
pPotato:AddToggle({ Name = "No Fog + Air Jernih",
	Description = "Kabut hilang, pandangan di air jelas",
	Flag = "noFog",
	Callback = function(v) S.noFog = v setNoFog(v) end })
pMain:AddToggle({ Name = "Unlimited Breath",
	Description = "Stop sebelum HP tersedot, lanjut otomatis pas fuel pulih",
	Flag = "unlimitedBreath",
	Callback = function(v) S.unlimitedBreath = v end })
local killAuraNextAt = 0
startLoop(0.25, function()
	if not S.killAura or os.clock() < killAuraNextAt then return end
	local root = getRoot()
	if not root then return end
	-- Ikuti bite cooldown asli spesies (dibagi biteSpeed kalau aktif)
	local cooldown = 1.5
	local char = ownCharacter()
	local cd = char and char.CharacterData
	if cd then
		local ok, v = pcall(function()
			return cd:GetWithModifiers("BiteCooldown")
		end)
		if ok and type(v) == "number" and v > 0 then
			cooldown = math.clamp(v, 0.3, 3)
		end
	end
	killAuraNextAt = os.clock() + cooldown
	local targets = {}
	local chars = WS:FindFirstChild("Characters")
	if not chars then return end
	for _, model in ipairs(chars:GetChildren()) do
		if model.Name ~= LP.Name
			and not model.Name:match("^NPC%-") then
			-- Game mengirim EntityRoot (PrimaryPart), bukan HRP mentah
			local targetRoot = model.PrimaryPart
				or model:FindFirstChild("HumanoidRootPart")
			if targetRoot
				and (targetRoot.Position - root.Position).Magnitude
					<= S.killAuraRadius then
				targets[#targets + 1] = targetRoot
			end
		end
	end
	if #targets > 0 then
		fire("CharactersDamageRemote", targets, false)
	end
end)
pCombat:AddToggle({ Name = "Kill Aura",
	Description = "Bite otomatis semua creature dalam radius",
	Flag = "killAura",
	Callback = function(v) S.killAura = v end })
pCombat:AddSlider({ Name = "Kill Aura radius (stud)",
	Min = 10, Max = 200, Default = 30, Flag = "killAuraRadius",
	Callback = function(v) S.killAuraRadius = v end })
pCombat:AddToggle({ Name = "Ability tanpa cooldown",
	Description = "Cooldown semua ability aktif jadi 0",
	Flag = "abilityNoCd",
	Callback = function(v) S.abilityNoCd = v end })
pSpeed:AddToggle({ Name = "Unlimited Aerial Boost",
	Description = "Charges penuh + cooldown 0, pencet aerial boost terus-terusan",
	Flag = "aerialBoost",
	Callback = function(v) S.aerialBoost = v end })
pSpeed:AddLabel("Multiplier dari stat asli species. x1.5-2 masih "
	.. "masuk akal; lebih dari itu gampang ketahuan anti-exploit.")


----------------------------------------------------------------
-- 12. TAB STATUS TANPA KONDISI
----------------------------------------------------------------
-- Modifier status diterapkan di wrapper GetWithModifiers (7e)
-- memakai OnGet asli AilmentData, tanpa memenuhi kondisinya
-- (mis. Migration tanpa area migrasi). Efek client-side aktif;
-- efek murni server (growth/regen/damage) belum tentu ikut.
local STATUS_LIST = {
	{ "SpeedBlitz", "Speed Blitz", "Speed semua mode + stamina regen naik" },
	{ "Windstorm", "Windstorm", "Stamina regen + speed naik" },
	{ "MintyFresh", "Minty Fresh", "Stamina regen + speed naik" },
	{ "AgileSwimmer", "Agile Swimmer", "Oxygen, stamina & swim speed naik" },
	{ "Enriched", "Enriched", "Stamina & stamina regen naik" },
	{ "StaminaBoost", "Stamina Boost", "Stamina regen naik" },
	{ "SonicWings", "Sonic Wings", "Flier bisa hover tanpa stamina" },
	{ "HideInfo", "Hide Info", "Anti bau + anti Keen Observer" },
	{ "HideScent", "Hide Scent", "Tidak tercium pemain lain" },
}
S.status = S.status or {}

local function ownAilments()
	local model = ownModel()
	return model and model:FindFirstChild("Ailments")
end


local pStatus = TAB.Status:AddSection("Status tanpa kondisi", true)
pStatus:AddLabel("Hanya status berefek asli (client-side). "
	.. "Yang visual/server sudah dihapus.")
pStatus:AddSlider({ Name = "Status stack x", Min = 1, Max = 10,
	Default = 1, Flag = "statusStack",
	Callback = function(v)
		S.statusStack = v
		statusMapDirty = true
	end })
for _, entry in ipairs(STATUS_LIST) do
	local name, label, desc = entry[1], entry[2], entry[3]
	pStatus:AddToggle({ Name = label, Description = desc,
		Flag = "status_" .. name,
		Callback = function(v)
			S.status[name] = v or nil
			statusMapDirty = true
			local folder = ownAilments()
			if folder then
				folder:SetAttribute(name, v and 1 or nil)
			end
			-- Tidak fire StateAilment: server menolak status tanpa
			-- kondisi dan panggilan itu hanya tercatat.
			logUi("status " .. name .. " " .. (v and "ON" or "OFF"))
		end })
end


-- Attribute ailment hilang saat model baru (respawn): pasang ulang
startLoop(3, function()
	if not (S.status and next(S.status)) then return end
	local folder = ownAilments()
	if not folder then return end
	for name, on in pairs(S.status) do
		if on and folder:GetAttribute(name) == nil then
			folder:SetAttribute(name, 1)
		end
	end
end)

local pMisc = TAB.Misc:AddSection("Config & Script", true)
pMisc:AddToggle({ Name = "Anti AFK", Flag = "antiAfk",
	Callback = function(v) S.antiAfk = v end })
----------------------------------------------------------------
-- TEST HOOK: probe semua jalur sekaligus, hasil di panel
----------------------------------------------------------------
local pTest = TAB.Misc:AddSection("Test Hook / Fungsi", true)
local testResult = pTest:AddLabel("Tekan Run Test, hasil muncul di sini.", 260)
local function probe(name, fn)
	local ok, res = pcall(fn)
	return name .. ": " .. (ok and tostring(res)
		or ("ERROR " .. tostring(res)))
end
pTest:AddButton({ Name = "Run Test (semua probe)", ButtonText = "Run",
	Callback = function()
		local lines = {}
		local char = ownCharacter()
		lines[#lines + 1] = probe("Sonar", function()
			return Sonar ~= nil end)
		lines[#lines + 1] = probe("ownCharacter", function()
			return char ~= nil end)
		lines[#lines + 1] = probe("CanFly/CanGlide", function()
			return tostring(char.CanFly) .. "/"
				.. tostring(char.CanGlide) end)
		lines[#lines + 1] = probe("Flying", function()
			return char.Flying end)
		lines[#lines + 1] = probe("AerialTracker", function()
			return char.AerialChargesTracker ~= nil end)
		lines[#lines + 1] = probe("Aerial cooldown", function()
			local t = char.AerialChargesTracker
			return t:GetTimeLeft() end)
		lines[#lines + 1] = probe("Aerial charges", function()
			local t = char.AerialChargesTracker
			local a, b = t:GetCharges()
			return a .. "/" .. b end)
		lines[#lines + 1] = probe("TryAerial ada", function()
			return type(char.TryAerial) end)
		lines[#lines + 1] = probe("HP ratio", function()
			return char.CharacterData:GetHealthRatio() end)
		lines[#lines + 1] = probe("HP/MaxHP", function()
			local d = char.CharacterData
			return d:GetWithModifiers("Health") .. "/"
				.. d:GetWithModifiers("MaxHealth") end)
		lines[#lines + 1] = probe("SaveSelection Return", function()
			return type(Sonar("SaveSelectionClient").Return) end)
		lines[#lines + 1] = probe("AilmentData", function()
			return ailmentData ~= nil end)
		lines[#lines + 1] = probe("Speed hook", function()
			return speedHookedFor ~= nil end)
		lines[#lines + 1] = probe("Lighting", function()
			local names = {}
			for _, o in ipairs(game:GetService("Lighting")
				:GetChildren()) do
				names[#names + 1] = o.ClassName .. ":" .. o.Name
			end
			return table.concat(names, ", ") end)
		lines[#lines + 1] = probe("Camera fx", function()
			local names = {}
			for _, o in ipairs(WS.CurrentCamera:GetChildren()) do
				names[#names + 1] = o.ClassName .. ":" .. o.Name
			end
			return table.concat(names, ", ") end)
		lines[#lines + 1] = probe("Root", function()
			return getRoot() ~= nil end)
		local text = table.concat(lines, "\n")
		testResult:Set(text)
		print("[ulqi test]\n" .. text)
		Window:Notify("ulqi", "Test selesai, lihat tab Misc", 3)
	end })
pTest:AddButton({ Name = "Test Aerial Boost sekarang",
	ButtonText = "Boost",
	Callback = function()
		local char = ownCharacter()
		local ok, res = pcall(function() return char:TryAerial() end)
		testResult:Set("TryAerial: " .. tostring(ok and res or res)
			.. " (harus Flying dulu)")
	end })


LogObj = pMisc:AddLabel("log ready")
pMisc:AddButton({ Name = "Save Config", ButtonText = "Save",
	Callback = function() Library:SaveConfig("cos_features") end })
pMisc:AddButton({ Name = "Load Config", ButtonText = "Load",
	Callback = function() Library:LoadConfig("cos_features") end })
pMisc:AddButton({ Name = "Unload", ButtonText = "Unload", Callback = function()
	if genv.__CoS_Unload then genv.__CoS_Unload() end
end })

conn(LP.Idled:Connect(function()
	if S.antiAfk then
		local virtualUser = game:GetService("VirtualUser")
		pcall(function()
			virtualUser:CaptureController()
			virtualUser:ClickButton2(Vector2.new())
		end)
	end
end))


----------------------------------------------------------------
-- 12b. FITUR BARU DARI PETA REMOTE
----------------------------------------------------------------
S.autoHideScent = false
S.autoCall = false
S.callType = 1
S.autoToken = false
S.autoCompleteMission = false
S.espFood = false
S.espWater = false
S.espCandy = false
S.espCurrency = false
S.convertAmount = 100
S.tokenAmount = 1

-- Aksi creature: HideScent / Call / Breath / Sit
local pAksi = TAB.Main:AddSection("Aksi Creature", true)
pAksi:AddToggle({ Name = "Auto Hide Scent (tiap 30 detik)",
	Flag = "autoHideScent",
	Callback = function(v)
		S.autoHideScent = v
		if v then fire("HideScent") end
	end })
startLoop(30, function()
	if S.autoHideScent then fire("HideScent") end
end)
pAksi:AddToggle({ Name = "Auto Call (tiap 5 detik)", Flag = "autoCall",
	Callback = function(v) S.autoCall = v end })
pAksi:AddSlider({ Name = "Tipe call (1-4)", Min = 1, Max = 4,
	Default = 1, Step = 1, Flag = "callType",
	Callback = function(v) S.callType = math.floor(v) end })
startLoop(5, function()
	if S.autoCall then fire("Call", S.callType) end
end)
pAksi:AddButton({ Name = "Breath ON", ButtonText = "Fire",
	Callback = function() fire("BreathToggle", true) end })
pAksi:AddButton({ Name = "Breath OFF", ButtonText = "Stop",
	Callback = function() fire("BreathToggle", false) end })
pAksi:AddButton({ Name = "Sit", ButtonText = "Sit",
	Callback = function() fire("Sit", true) end })

-- Spawn slot langsung (SpawnRemote/DespawnRemote/StoreActiveCreature)
local pSpawn = TAB.Teleport:AddSection("Spawn Slot", true)
for i = 1, 6 do
	local slotName = "Slot" .. i
	pSpawn:AddButton({ Name = "Spawn " .. slotName, ButtonText = "Spawn",
		Callback = function()
			local remote = getRemote("SpawnRemote")
			if remote then
				task.spawn(function()
					local ok, res = pcall(function()
						return remote:InvokeServer(slotName)
					end)
					logUi("spawn " .. slotName .. ": "
						.. tostring(ok and res or res))
				end)
			end
		end })
end
pSpawn:AddButton({ Name = "Despawn (ke menu)", ButtonText = "Despawn",
	Callback = function()
		local remote = getRemote("DespawnRemote")
		if remote then
			task.spawn(function()
				pcall(function() remote:InvokeServer() end)
			end)
		end
	end })
pSpawn:AddButton({ Name = "Store creature aktif", ButtonText = "Store",
	Callback = function()
		local settings = LP:FindFirstChild("Settings")
		local slotValue = settings and settings:FindFirstChild("Slot")
		local slot = slotValue and slotValue.Value
		local remote = getRemote("StoreActiveCreatureRemote")
		if remote and slot then
			task.spawn(function()
				local ok, res = pcall(function()
					return remote:InvokeServer(slot.Name)
				end)
				logUi("store " .. slot.Name .. ": "
					.. tostring(ok and res or res))
			end)
		else
			logUi("store: tidak ada slot aktif")
		end
	end })

-- Ekonomi: convert shooms + pakai token (BulkUseTokenRemote)
local pEko = TAB.Farm:AddSection("Ekonomi & Token", true)
pEko:AddSlider({ Name = "Jumlah convert Shooms", Min = 10, Max = 10000,
	Default = 100, Step = 10, Flag = "convertAmount",
	Callback = function(v) S.convertAmount = math.floor(v) end })
pEko:AddButton({ Name = "Convert Shooms", ButtonText = "Convert",
	Callback = function()
		local remote = getRemote("ConvertShoomsRemote")
		if remote then
			task.spawn(function()
				local ok, res = pcall(function()
					return remote:InvokeServer(S.convertAmount)
				end)
				logUi("convert " .. S.convertAmount .. " shooms: "
					.. tostring(ok and res or res))
			end)
		end
	end })
pEko:AddSlider({ Name = "Jumlah token dipakai", Min = 1, Max = 50,
	Default = 1, Step = 1, Flag = "tokenAmount",
	Callback = function(v) S.tokenAmount = math.floor(v) end })
local TOKEN_LIST = {
	"FullGrowToken", "PartialGrowToken", "CreatureReviveToken",
	"ChangeCreatureColorsToken", "RandomStoredCreatureToken",
	"FreeSpinToken", "GlimmerChanceToken", "GlimmerForceToken",
	"ExplorerGachaToken", "MasterGachaToken", "SessionGachaToken",
	"CreatureSlotToken", "FullMissionUnlockToken",
	"PartialMissionUnlockToken",
}
for _, tokenName in ipairs(TOKEN_LIST) do
	pEko:AddButton({ Name = "Pakai " .. tokenName, ButtonText = "Use",
		Callback = function()
			local remote = getRemote("BulkUseTokenRemote")
			if remote then
				task.spawn(function()
					local ok, res = pcall(function()
						return remote:InvokeServer(
							tokenName, S.tokenAmount)
					end)
					logUi("token " .. tokenName .. " x"
						.. S.tokenAmount .. ": "
						.. tostring(ok and res or res))
				end)
			end
		end })
end
pEko:AddLabel("Token yang tidak kamu punya akan ditolak server. "
	.. "Cek stok di inventory dulu sebelum pakai banyak.")

-- Auto token spawn: server mengirim SpawnTokenRemote {nama, posisi},
-- pickup = GetSpawnedTokenRemote:InvokeServer() tanpa argumen.
local tokenSpawnPos, tokenSpawnName = nil, nil
conn((getRemote("SpawnTokenRemote", 10)
	or Instance.new("RemoteEvent")).OnClientEvent:Connect(
	function(data)
		if type(data) == "table" and typeof(data[2]) == "Vector3" then
			tokenSpawnName, tokenSpawnPos = data[1], data[2]
			logUi("token spawn: " .. tostring(data[1]))
			if S.autoToken then
				farmGo("token", tokenSpawnPos, "token spawn")
			end
		end
	end))
startLoop(1, function()
	if not S.autoToken or not tokenSpawnPos then return end
	local root = getRoot()
	if root and (root.Position - tokenSpawnPos).Magnitude <= 35 then
		local remote = getRemote("GetSpawnedTokenRemote")
		if remote then
			task.spawn(function()
				local ok, res = pcall(function()
					return remote:InvokeServer()
				end)
				if ok and res then
					logUi("token diambil: " .. tostring(tokenSpawnName))
					tokenSpawnPos, tokenSpawnName = nil, nil
					farmUnlock()
				end
			end)
		end
	end
end)
pFarm:AddToggle({ Name = "Auto Token Spawn pickup", Flag = "autoToken",
	Description = "Teleport ke token yang spawn lalu ambil otomatis",
	Callback = function(v)
		S.autoToken = v
		if v and tokenSpawnPos then
			farmGo("token", tokenSpawnPos, "token spawn")
		end
	end })

-- Auto complete mission: coba selesaikan lalu claim (server validasi)
pFarm:AddToggle({ Name = "Auto Complete Mission", Flag = "autoComplete",
	Description = "Coba CompleteMissionRemote sebelum claim; yang belum memenuhi syarat ditolak server",
	Callback = function(v) S.autoCompleteMission = v end })
startLoop(45, function()
	if not S.autoCompleteMission then return end
	local data = LP:FindFirstChild("PlayerGui")
		and LP.PlayerGui:FindFirstChild("PlayerDataGui")
		and LP.PlayerGui.PlayerDataGui:FindFirstChild("Data")
	local missions = data and data:FindFirstChild("Missions")
	local complete = getRemote("CompleteMissionRemote")
	if not (missions and complete) then return end
	for _, cat in ipairs(missions:GetChildren()) do
		for _, mis in ipairs(cat:GetChildren()) do
			local claimed = mis:FindFirstChild("Claimed")
			if not (claimed and claimed.Value) then
				pcall(function()
					complete:InvokeServer(cat.Name, mis.Name)
				end)
				task.wait(0.4)
			end
		end
	end
	claimAll()
end)

-- Winter event buttons
local pWinter = TAB.Farm:AddSection("Winter Event", true)
pWinter:AddButton({ Name = "Claim hadiah pohon Natal",
	ButtonText = "Claim", Callback = function()
		local remote = getRemote("Winter2026ClaimTreeRewards")
		if remote then
			task.spawn(function()
				local ok, res = pcall(function()
					return remote:InvokeServer()
				end)
				logUi("tree rewards: " .. tostring(ok and res or res))
			end)
		end
	end })
pWinter:AddButton({ Name = "Ambil snowballs", ButtonText = "Take",
	Callback = function()
		local remote = getRemote("Winter2026TakeSnowballs")
		if remote then
			task.spawn(function()
				local ok, res = pcall(function()
					return remote:InvokeServer()
				end)
				logUi("snowballs: " .. tostring(ok and res or res))
			end)
		end
	end })

-- ESP tambahan: food / water / candy / currency (pooling)
local extraEspPool = {}
local function renderExtraEsp(kind, entries, color)
	local root = getRoot()
	local seen = {}
	local shown = 0
	for _, entry in ipairs(entries) do
		if shown >= 100 then break end
		local distance = root
			and (root.Position - entry.pos).Magnitude or math.huge
		if distance <= CFG.Features.EspDist then
			shown = shown + 1
			local key = kind .. ":" .. entry.key
			seen[key] = true
			local pooled = extraEspPool[key]
			if not pooled then
				local bb = Instance.new("BillboardGui")
				bb.Size = UDim2.new(0, 150, 0, 32)
				bb.AlwaysOnTop = true
				bb.Parent = EspFolder
				local lbl = Instance.new("TextLabel")
				lbl.Size = UDim2.new(1, 0, 1, 0)
				lbl.BackgroundTransparency = 1
				lbl.TextColor3 = color
				lbl.Font = Enum.Font.GothamBold
				lbl.TextSize = 12
				lbl.TextStrokeTransparency = 0.4
				lbl.Parent = bb
				pooled = { bb = bb, lbl = lbl }
				extraEspPool[key] = pooled
			end
			pooled.bb.MaxDistance = CFG.Features.EspDist
			pooled.bb.Adornee = entry.inst
				and (entry.inst:IsA("BasePart") and entry.inst
					or entry.inst:FindFirstChildWhichIsA("BasePart", true))
			pooled.bb.Enabled = pooled.bb.Adornee ~= nil
			pooled.lbl.Text = entry.label .. "\n"
				.. math.floor(distance) .. " stud"
		end
	end
	for key, pooled in pairs(extraEspPool) do
		if key:sub(1, #kind + 1) == kind .. ":" and not seen[key] then
			pooled.bb.Enabled = false
		end
	end
end
local function folderEntries(path, label)
	local out = {}
	for _, inst in ipairs(childrenOf(path)) do
		local pos = posOf(inst)
		if pos then
			out[#out + 1] = {
				inst = inst, pos = pos,
				key = inst.Name .. tostring(pos),
				label = label,
			}
		end
	end
	return out
end
startLoop(1.5, function()
	if S.espFood then
		renderExtraEsp("food",
			folderEntries("Interactions/Food", "Food"),
			Color3.fromRGB(140, 255, 140))
	else
		renderExtraEsp("food", {}, Color3.new(1, 1, 1))
	end
	if S.espWater then
		renderExtraEsp("water",
			folderEntries("Interactions/Lakes", "Water"),
			Color3.fromRGB(120, 200, 255))
	else
		renderExtraEsp("water", {}, Color3.new(1, 1, 1))
	end
	if S.espCandy then
		local entries = {}
		for _, e in ipairs(candyCanes()) do
			entries[#entries + 1] = {
				inst = nil, pos = e.pos, key = e.id, label = e.label,
			}
		end
		-- candy tidak punya instance adornee: pakai part penanda
		for _, entry in ipairs(entries) do
			local folder = resolvePath(
				"Interactions/Winter2026CandyCanePickups")
			entry.inst = folder and folder:FindFirstChild(entry.key)
		end
		renderExtraEsp("candy", entries, Color3.fromRGB(255, 120, 160))
	else
		renderExtraEsp("candy", {}, Color3.new(1, 1, 1))
	end
	if S.espCurrency then
		renderExtraEsp("currency",
			folderEntries("Interactions/CurrencySpawns", "Currency"),
			Color3.fromRGB(255, 230, 120))
	else
		renderExtraEsp("currency", {}, Color3.new(1, 1, 1))
	end
end)
local pEsp2 = TAB.ESP:AddSection("ESP Tambahan", true)
pEsp2:AddToggle({ Name = "Food ESP", Flag = "espFood",
	Callback = function(v) S.espFood = v end })
pEsp2:AddToggle({ Name = "Water ESP", Flag = "espWater",
	Callback = function(v) S.espWater = v end })
pEsp2:AddToggle({ Name = "Candy Cane ESP", Flag = "espCandy",
	Callback = function(v) S.espCandy = v end })
pEsp2:AddToggle({ Name = "Currency ESP", Flag = "espCurrency",
	Callback = function(v) S.espCurrency = v end })

----------------------------------------------------------------
-- 13. UNLOAD
----------------------------------------------------------------
local function unload()
	RUNNING = false
	S.tpToken = S.tpToken + 1
	aggroToken = aggroToken + 1

	-- Setiap langkah di-pcall: satu error tidak menghentikan sisanya.
	local steps = {
		function() AC.disable() end,
		function() aggroRelease() end,
		function() layRelease() end,
		function() fire("Sheltered", false) end,
		function() keenClear() end,
		function() aerialRestore() end,
		function() restoreAbilityCd() end,
		function() restoreSpeedHook() end,
		function()
			-- Kembalikan hook hitbox ke fungsi asli game
			if hitboxOrig then
				local utils = Sonar and Sonar("BiteHitboxUtils")
				if utils then
					utils.GetBiteHitbox = hitboxOrig.bite
					utils.GetWhipHitbox = hitboxOrig.whip
				end
				hitboxOrig = nil
			end
			S.hitbox = false
		end,
		function() setHitboxVisual(false) end,
		function() if S.potato then setPotato(false) end end,
		function()
			if S.noFog then
				S.noFog = false
				setNoFog(false)
			end
		end,
		function()
			if setfpscap then pcall(setfpscap, 60) end
		end,
		function()
			-- Reset state fitur supaya tidak ada yang tertinggal aktif
			S.killAura = false
			S.aerialBoost = false
			S.abilityNoCd = false
			S.unlimitedBreath = false
			S.laydown = false
			S.autoEatRemote = false
			S.autoDrinkRemote = false
			S.autoMud = false
			S.autoCandy = false
			S.autoShoom = false
			S.autoCurrency = false
			S.autoQuest = false
			S.speedOn = false
			S.autoHideScent = false
			S.autoCall = false
			S.autoToken = false
			S.autoCompleteMission = false
			S.espFood = false
			S.espWater = false
			S.espCandy = false
			S.espCurrency = false
			S.status = {}
			statusMapDirty = true
			CFG.Features.Keen = false
			CFG.Features.MushroomEsp = false
			CFG.Features.Aggro = false
			CFG.Features.Sheltered = false
			CFG.Features.Stamina = false
			CFG.Features.Oxygen = false
		end,
	}
	for _, step in ipairs(steps) do
		pcall(step)
	end

	for _, c in ipairs(Conns) do pcall(function() c:Disconnect() end) end
	table.clear(Conns)
	pcall(function() Overlay:Destroy() end)
	pcall(function() Window:Destroy() end)

	genv.__CoS_Unload = nil
	print("[CoS] unloaded")
end
genv.__CoS_Unload = unload
_G.UlqiScript.Cleanup = unload

----------------------------------------------------------------
-- 14. BOOTSTRAP
----------------------------------------------------------------
pcall(AC.enable)
pcall(function() Window:Notify("ulqi", "Features loaded", 3) end)
logUi("loaded")
