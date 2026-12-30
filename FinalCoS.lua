----------------------------------------------------------------
-- ulqi | Creatures of Sonaria
-- Single-file hub (Delta, Android). Panel KochiUI (Steal & Defend).
--
-- Struktur:
--   1  Services        2  Config
--   3  State           4  Helper          5  Anti-Cheat Control
--   6  Game modules + fitur inti (tween/ESP/keen/loop)
--   7  UI KochiUI      8  Combat+Potato   9  Farm/Event/Quest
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
	potatoLights = true, potatoMute = true, potatoStream = true,
	potatoHideFar = true, potatoHideDist = 250,
	potatoAnim = true, potatoNameplate = true, potatoFov = 60,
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
			local base = data:GetAttribute("s")
				or data:GetAttribute("Speed")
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
	-- Nama attribute di model terkompresi: Speed="s", SprintSpeed="ss"
	local base = data:GetAttribute("s") or data:GetAttribute("Speed")
	local sprint = data:GetAttribute("ss")
		or data:GetAttribute("SprintSpeed")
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

-- Tombol pintu (Return) di HUD: overlay tak terlihat di atasnya
-- supaya pencet pintu langsung Instant Lobby, tanpa timer 10
-- detik dan tanpa pesan "Menuing interrupted".
S.doorInstant = true
S.doorOverlays = {}
local function hookDoorButton(btn)
	if not (btn:IsA("GuiButton") and btn.Name == "Return") then
		return
	end
	if not btn:FindFirstAncestor("HUDGui") then return end
	if btn:FindFirstChild("UlqiDoorOverlay") then return end
	local overlay = Instance.new("TextButton")
	overlay.Name = "UlqiDoorOverlay"
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundTransparency = 1
	overlay.Text = ""
	overlay.AutoButtonColor = false
	overlay.ZIndex = 999
	overlay.Active = true
	overlay.Visible = S.doorInstant
	overlay.Parent = btn
	overlay.MouseButton1Click:Connect(function()
		if S.doorInstant then instantLobby() end
	end)
	S.doorOverlays[#S.doorOverlays + 1] = overlay
end
S.applyDoorInstant = function()
	for _, overlay in ipairs(S.doorOverlays) do
		if overlay.Parent then
			overlay.Visible = S.doorInstant
		end
	end
end
task.spawn(function()
	local pg = LP:WaitForChild("PlayerGui", 30)
	if not pg then return end
	for _, inst in ipairs(pg:GetDescendants()) do
		hookDoorButton(inst)
	end
	conn(pg.DescendantAdded:Connect(hookDoorButton))
end)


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
----------------------------------------------------------------
-- 7. UI LIBRARY (panel KochiUI dari Steal & Defend + adapter)
----------------------------------------------------------------
-- Panel yang sama dengan Ulqi SAD Slim: KochiUI, logo Ulqi,
-- HUD snap ke ujung layar, drag khusus jari pertama, dan
-- konfirmasi Yes/No sebelum close. Adapter di bawah menjaga API
-- lama (Tab:AddSection, Section:AddToggle/Slider/Button/Label,
-- Library:SaveConfig/LoadConfig) supaya kode fitur tidak berubah.
local KochiLib = nil
do
	local UI_URL = "https://raw.githubusercontent.com/kochidevv/KochiUI/refs/heads/main/KochiUI.lua"
	local okLoad, lib = pcall(function()
		return loadstring(game:HttpGet(UI_URL))()
	end)
	if okLoad and type(lib) == "table" then
		KochiLib = lib
	else
		warn("[ulqi CoS] KochiUI gagal load, fitur jalan tanpa panel:", lib)
	end
end

local function loadUlqiLogo()
	local asset = getcustomasset or getsynasset
	if not (asset and writefile) then return nil end
	local ulqiLogo = nil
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
	if ok and result and result ~= "" then ulqiLogo = result end
	return ulqiLogo
end

local Library = { Flags = {}, Setters = {}, Windows = {} }
local function registerFlag(flag, default, setter)
	if flag then
		Library.Flags[flag] = default
		Library.Setters[flag] = setter
	end
end

-- Objek dummy kalau KochiUI gagal load: fitur tetap jalan dari config
local function dummyObj()
	return setmetatable({}, { __index = function()
		return function() return dummyObj() end
	end })
end

local Section = {}
Section.__index = Section
function Section:AddLabel(text, _height)
	if not self._tab then
		return { Set = function() end }
	end
	local ok, obj = pcall(function()
		return self._tab:AddLabel(tostring(text))
	end)
	if ok and obj then return obj end
	return { Set = function() end }
end
function Section:AddInfo(title, value)
	return self:AddLabel(tostring(title) .. ": " .. tostring(value))
end
function Section:AddToggle(o)
	local default = o.Default == true
	local obj = nil
	if self._tab then
		local ok, res = pcall(function()
			return self._tab:AddToggle({
				Name = o.Name or "Toggle",
				Description = o.Description,
				Default = default,
				Callback = function(v)
					if o.Flag then Library.Flags[o.Flag] = v end
					if o.Callback then o.Callback(v) end
				end,
			})
		end)
		if ok then obj = res end
	end
	registerFlag(o.Flag, default, function(v)
		if obj and obj.Set then pcall(function() obj:Set(v == true) end) end
		if o.Flag then Library.Flags[o.Flag] = v == true end
		if o.Callback then o.Callback(v == true) end
	end)
	return obj or dummyObj()
end
function Section:AddSlider(o)
	local step = o.Step or 1
	local default = o.Default or o.Min or 0
	local obj = nil
	local function apply(v)
		v = math.clamp(math.round(v / step) * step, o.Min or 0, o.Max or 100)
		if o.Flag then Library.Flags[o.Flag] = v end
		if o.Callback then o.Callback(v) end
		return v
	end
	local inputObj = nil
	local function fmtNum(v)
		if v == math.floor(v) then return tostring(math.floor(v)) end
		return string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
	end
	if self._tab then
		local ok, res = pcall(function()
			return self._tab:AddSlider({
				Name = o.Name or "Slider",
				Description = o.Description,
				Min = o.Min or 0, Max = o.Max or 100, Step = step,
				Default = default,
				Callback = function(v)
					local applied = apply(v)
					if inputObj then
						pcall(function()
							inputObj:Set(fmtNum(applied))
						end)
					end
				end,
			})
		end)
		if ok then obj = res end
		-- Opsi input angka di bawah setiap slider
		local okIn, resIn = pcall(function()
			return self._tab:AddInput({
				Name = "Input: " .. (o.Name or "Slider"),
				Description = "Ketik angka "
					.. fmtNum(o.Min or 0) .. "-"
					.. fmtNum(o.Max or 100) .. " lalu Enter",
				Default = fmtNum(default),
				Placeholder = fmtNum(default),
				Callback = function(text)
					local v = tonumber(text)
					if not v then
						if inputObj then
							pcall(function()
								inputObj:Set(fmtNum(
									Library.Flags[o.Flag]
									or default))
							end)
						end
						return
					end
					v = math.clamp(v, o.Min or 0, o.Max or 100)
					if obj and obj.Set then
						pcall(function() obj:Set(v) end)
					else
						apply(v)
					end
				end,
			})
		end)
		if okIn then inputObj = resIn end
	end
	registerFlag(o.Flag, default, function(v)
		if type(v) == "number" then
			if obj and obj.Set then pcall(function() obj:Set(v) end) end
			apply(v)
		end
	end)
	return obj or dummyObj()
end
function Section:AddButton(o)
	if self._tab then
		local ok, res = pcall(function()
			return self._tab:AddButton({
				Name = o.Name or "Button",
				Description = o.Description,
				Callback = function()
					if o.Callback then o.Callback() end
				end,
			})
		end)
		if ok then return res end
	end
	return dummyObj()
end

local Tab = {}
Tab.__index = Tab
function Tab:AddSection(title, _expanded)
	if self._tab then
		pcall(function()
			self._tab:AddSection(string.upper(tostring(title)))
		end)
	end
	return setmetatable({ _tab = self._tab }, Section)
end

-- Hanya ikon yang terbukti ada di KochiUI (dipakai panel SAD);
-- ikon invalid bisa membuat AddTab error dan tab jadi dummy.
local TAB_ICONS = {
	Main = "home", Combat = "sword", Movement = "list",
	Teleport = "list", ESP = "eye", Status = "eye",
	Farm = "list", Potato = "gear", Misc = "gear",
}
local Window = {}
Window.__index = Window
function Window:AddTab(name)
	local kochiTab = nil
	if self._window then
		local ok, res = pcall(function()
			return self._window:AddTab({
				Name = name,
				Icon = TAB_ICONS[name] or "home",
			})
		end)
		if ok then kochiTab = res end
	end
	return setmetatable({ _tab = kochiTab }, Tab)
end
function Window:Notify(title, message, duration)
	if KochiLib then
		local ok = pcall(function()
			KochiLib:Notify({ Title = title, Content = message,
				Duration = duration or 3 })
		end)
		if ok then return end
	end
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", {
			Title = title, Text = message, Duration = duration or 3,
		})
	end)
end
local windowDestroyed = false
function Window:Destroy()
	if windowDestroyed then return end
	windowDestroyed = true
	if self._window then
		pcall(function()
			if self._window.Destroy then
				self._window:Destroy()
			elseif self._window.Gui then
				self._window.Gui:Destroy()
			end
		end)
	end
end

local function confirmClose()
	-- Dialog Yes/No di ScreenGui sendiri lapisan paling depan,
	-- tidak ketutup panel Kochi (persis panel Steal & Defend).
	if genv.__CoS_ConfirmGui then return end
	local parent = nil
	pcall(function() parent = gethui() end)
	if not parent then
		local ok, core = pcall(function()
			return game:GetService("CoreGui")
		end)
		parent = ok and core or LP:WaitForChild("PlayerGui")
	end
	local screen = Instance.new("ScreenGui")
	screen.Name = "UlqiConfirm"
	screen.ResetOnSpawn = false
	screen.DisplayOrder = 1000000
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Parent = parent
	genv.__CoS_ConfirmGui = screen
	local dim = Instance.new("TextButton")
	dim.Name = "UlqiConfirmClose"
	dim.Size = UDim2.fromScale(1, 1)
	dim.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	dim.BackgroundTransparency = 0.45
	dim.Text = ""
	dim.AutoButtonColor = false
	dim.ZIndex = 900
	dim.Parent = screen
	local box = Instance.new("Frame")
	box.AnchorPoint = Vector2.new(0.5, 0.5)
	box.Position = UDim2.fromScale(0.5, 0.5)
	box.Size = UDim2.fromOffset(300, 150)
	box.BackgroundColor3 = Color3.fromRGB(24, 26, 34)
	box.BorderSizePixel = 0
	box.ZIndex = 901
	box.Parent = dim
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 14)
	corner.Parent = box
	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -24, 0, 64)
	title.Position = UDim2.fromOffset(12, 14)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.BuilderSansBold
	title.TextSize = 18
	title.TextColor3 = Color3.fromRGB(245, 248, 255)
	title.TextWrapped = true
	title.Text = "Close script?"
	title.ZIndex = 902
	title.Parent = box
	local function makeBtn(text, x, color, fn)
		local b = Instance.new("TextButton")
		b.Position = UDim2.fromOffset(x, 92)
		b.Size = UDim2.fromOffset(128, 42)
		b.BackgroundColor3 = color
		b.Font = Enum.Font.BuilderSansBold
		b.TextSize = 17
		b.TextColor3 = Color3.fromRGB(255, 255, 255)
		b.Text = text
		b.ZIndex = 902
		b.Parent = box
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 10)
		c.Parent = b
		b.MouseButton1Click:Connect(fn)
	end
	makeBtn("Yes", 16, Color3.fromRGB(235, 45, 55), function()
		genv.__CoS_ConfirmGui = nil
		screen:Destroy()
		if genv.__CoS_Unload then genv.__CoS_Unload() end
	end)
	makeBtn("No", 156, Color3.fromRGB(52, 58, 72), function()
		screen:Destroy()
		genv.__CoS_ConfirmGui = nil
	end)
end

local function installHudFix(kochiWindow)
	-- HUD kecil: habis digeser nempel ke ujung layar terdekat,
	-- drag hanya mengikuti jari pertama (fix analog ikut menyeret).
	if not (kochiWindow and kochiWindow._hud) then return end
	local hud = kochiWindow._hud
	local function snapHud()
		if not hud.Parent then return end
		local cam = workspace.CurrentCamera
		local vp = cam and cam.ViewportSize or Vector2.new(1000, 700)
		local size = hud.AbsoluteSize
		local pos = hud.AbsolutePosition
		local center = pos + size / 2
		local margin = 8
		local dists = {
			{ d = center.X, x = margin + size.X / 2, y = center.Y },
			{ d = vp.X - center.X, x = vp.X - margin - size.X / 2, y = center.Y },
			{ d = center.Y, x = center.X, y = margin + size.Y / 2 },
			{ d = vp.Y - center.Y, x = center.X, y = vp.Y - margin - size.Y / 2 },
		}
		table.sort(dists, function(a, b) return a.d < b.d end)
		local target = dists[1]
		local tx = math.clamp(target.x, margin + size.X / 2,
			vp.X - margin - size.X / 2)
		local ty = math.clamp(target.y, margin + size.Y / 2,
			vp.Y - margin - size.Y / 2)
		local curOffset = Vector2.new(
			hud.Position.X.Scale * vp.X + hud.Position.X.Offset
				- hud.AnchorPoint.X * size.X,
			hud.Position.Y.Scale * vp.Y + hud.Position.Y.Offset
				- hud.AnchorPoint.Y * size.Y)
		local inset = pos - curOffset
		local destTopLeft = Vector2.new(tx - size.X / 2, ty - size.Y / 2)
		local destOffset = destTopLeft - inset
			+ Vector2.new(hud.AnchorPoint.X * size.X,
				hud.AnchorPoint.Y * size.Y)
		TweenService:Create(hud, TweenInfo.new(0.25,
			Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Position = UDim2.fromOffset(destOffset.X, destOffset.Y),
		}):Play()
	end
	local dragInput, dragStartPos, dragStartTouch, dragMoved
	hud.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			if dragInput then return end
			dragInput = input
			dragStartPos = hud.Position
			dragStartTouch = input.Position
			dragMoved = false
			local c
			c = input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					c:Disconnect()
					dragInput = nil
					if dragMoved then task.delay(0.05, snapHud) end
				end
			end)
		end
	end)
	conn(UIS.InputChanged:Connect(function(m)
		if not dragInput then return end
		if m.UserInputType ~= Enum.UserInputType.MouseMovement
			and m.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if m ~= dragInput
			and m.UserInputType == Enum.UserInputType.Touch then
			local d = dragInput.Position - dragStartTouch
			if dragMoved then
				hud.Position = UDim2.new(dragStartPos.X.Scale,
					dragStartPos.X.Offset + d.X,
					dragStartPos.Y.Scale,
					dragStartPos.Y.Offset + d.Y)
			else
				hud.Position = dragStartPos
			end
			return
		end
		local d = m.Position - dragStartTouch
		if not dragMoved and d.Magnitude < 10 then
			hud.Position = dragStartPos
			return
		end
		dragMoved = true
		hud.Position = UDim2.new(dragStartPos.X.Scale,
			dragStartPos.X.Offset + d.X,
			dragStartPos.Y.Scale,
			dragStartPos.Y.Offset + d.Y)
	end))
end

function Library:CreateWindow(opts)
	opts = opts or {}
	local kochiWindow = nil
	if KochiLib then
		local ok, res = pcall(function()
			return KochiLib:CreateWindow({
				Name = "UlqiCoS",
				Title = "Ulqi",
				Subtitle = opts.Subtitle or "Creatures of Sonaria",
				Logo = loadUlqiLogo() or false,
				Size = UDim2.fromOffset(760, 500),
				Footer = "CoS",
				CollapsibleSections = false,
			})
		end)
		if ok then kochiWindow = res end
	end
	local self = setmetatable({
		_window = kochiWindow,
		Gui = kochiWindow and kochiWindow.Gui,
	}, Window)
	if kochiWindow then
		pcall(function() kochiWindow:SetStatus("ulqi @ cos") end)
		installHudFix(kochiWindow)
		if kochiWindow.Gui then
			kochiWindow.Gui.Destroying:Connect(function()
				if RUNNING and genv.__CoS_Unload then
					task.defer(genv.__CoS_Unload)
				end
			end)
			-- tombol X panel Kochi ditimpa overlay konfirmasi
			for _, inst in ipairs(kochiWindow.Gui:GetDescendants()) do
				if inst:IsA("TextButton") and inst.Text == ""
					and inst.Position.X.Scale == 1
					and inst.Position.X.Offset >= -40
					and inst.Position.X.Offset <= -10
					and inst.Position.Y.Scale == 0.5 then
					inst.Active = false
					local overlay = Instance.new("TextButton")
					overlay.Name = "UlqiCloseOverlay"
					-- Area sentuh diperbesar biar gampang di-tap
					overlay.Size = UDim2.fromOffset(48, 48)
					overlay.AnchorPoint = inst.AnchorPoint
					overlay.Position = inst.Position
					overlay.BackgroundTransparency = 1
					overlay.Text = ""
					overlay.ZIndex = 999
					overlay.Active = true
					overlay.AutoButtonColor = false
					overlay.Parent = inst.Parent
					overlay.MouseButton1Click:Connect(confirmClose)
					break
				end
			end
		end
	end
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
pMain:AddToggle({ Name = "Tombol pintu = Instant Lobby",
	Description = "Pencet tombol pintu di kanan layar langsung ke menu, tanpa nunggu 10 detik",
	Flag = "doorInstant", Default = true,
	Callback = function(v)
		S.doorInstant = v
		if S.applyDoorInstant then S.applyDoorInstant() end
	end })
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

S.placeButtonsSeen = {}
local function addPlaceButtons(path)
	local list = childrenOf(path)
	table.sort(list, function(a, b) return a.Name < b.Name end)
	for _, inst in ipairs(list) do
		if S.placeButtonsSeen[path .. "/" .. inst.Name] then continue end
		S.placeButtonsSeen[path .. "/" .. inst.Name] = true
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
pTP:AddButton({ Name = "Refresh daftar tempat", ButtonText = "Refresh",
	Description = "Map streaming: wilayah jauh baru muncul setelah kamu dekat. Pencet ini untuk menambah yang baru ter-stream.",
	Callback = function()
		addPlaceButtons("Interactions/Regions")
		addPlaceButtons("Interactions/Subregions")
		addPlaceButtons("Interactions/Warden Shrines")
		logUi("daftar tempat di-refresh")
	end })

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
-- Potato lite: JANGAN ganti material semua part dunia, itu
-- menghancurkan batching render dan malah menurunkan FPS.
-- Yang dimatikan hanya FX (partikel/trail/beam) + post effect,
-- dicek lewat ClassName (murah) bukan rantai IsA.
S.potatoFxClasses = {
    ParticleEmitter = true, Trail = true, Beam = true,
    Smoke = true, Fire = true, Sparkles = true,
}
S.potatoLightClasses = {
    PointLight = true, SpotLight = true, SurfaceLight = true,
}
local function potatoApply(inst)
    local cn = inst.ClassName
    if S.potatoFx and S.potatoFxClasses[cn] then
        potatoSave(inst, "Enabled")
        inst.Enabled = false
    elseif S.potatoLights and S.potatoLightClasses[cn] then
        -- Lampu dinamis itu mahal di GPU mobile
        potatoSave(inst, "Enabled")
        inst.Enabled = false
    elseif S.potatoNameplate and cn == "BillboardGui" then
        potatoSave(inst, "Enabled")
        inst.Enabled = false
    elseif S.potatoMute and cn == "Sound" then
        potatoSave(inst, "Volume")
        inst.Volume = 0
    elseif S.potatoTex and (cn == "Decal" or cn == "Texture") then
        potatoSave(inst, "Transparency")
        inst.Transparency = 1
    end
end
local function potatoSweep()
    -- Sweep terbatas: post effect Lighting + FX di folder yang
    -- relevan saja, bukan seluruh dunia (GetDescendants dunia
    -- streaming = puluhan ribu instance, sumber FPS drop).
    local gen = potatoGen
    for _, inst in ipairs(Lighting:GetDescendants()) do
        if inst:IsA("PostEffect") then
            potatoSave(inst, "Enabled")
            inst.Enabled = false
        end
    end
    local n = 0
    for _, folderName in ipairs({ "Characters", "Interactions",
        "Event" }) do
        local folder = WS:FindFirstChild(folderName)
        if folder then
            for _, inst in ipairs(folder:GetDescendants()) do
                if gen ~= potatoGen or not S.potato then return end
                potatoApply(inst)
                n = n + 1
                if n % 2000 == 0 then task.wait() end
            end
        end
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
                if S.potatoFxClasses[inst.ClassName] then
                    potatoSave(inst, "Enabled")
                    inst.Enabled = false
                elseif inst.ClassName == "Decal"
                    or inst.ClassName == "Texture"
                    or inst.ClassName == "SurfaceAppearance" then
                    potatoSave(inst, "Transparency")
                    pcall(function() inst.Transparency = 1 end)
                elseif inst:IsA("BasePart") then
                    -- Shadow saja yang dimatikan; material tidak
                    -- disentuh supaya batching render tetap utuh.
                    potatoSave(inst, "CastShadow")
                    inst.CastShadow = false
                    if S.potatoMat and inst:FindFirstAncestorOfClass(
                        "Accessory") then
                        potatoSave(inst, "Transparency")
                        inst.Transparency = 1
                    end
                end
            end
        end
    end
end
startLoop(5, function()
    if S.potato and S.potatoCrowd then potatoCrowdSweep() end
end)
S.potatoHidden = setmetatable({}, { __mode = "k" })
S.potatoAnimDone = setmetatable({}, { __mode = "k" })
startLoop(3, function()
    if not (S.potato and S.potatoAnim) then return end
    local chars = WS:FindFirstChild("Characters")
    if not chars then return end
    for _, model in ipairs(chars:GetChildren()) do
        if model.Name == LP.Name or S.potatoAnimDone[model] then
            continue
        end
        S.potatoAnimDone[model] = true
        for _, inst in ipairs(model:GetDescendants()) do
            if inst.ClassName == "Animator" then
                -- Animasi creature lain dievaluasi jarang-jarang
                pcall(function()
                    potatoSave(inst, "EvaluationThrottled")
                    inst.EvaluationThrottled = true
                end)
            elseif inst:IsA("BasePart") then
                -- Fisika lokal: creature lain tidak perlu tabrakan
                potatoSave(inst, "CanCollide")
                potatoSave(inst, "CanTouch")
                inst.CanCollide = false
                inst.CanTouch = false
            end
        end
    end
end)
startLoop(2, function()
    if not (S.potato and S.potatoHideFar) then return end
    local root = getRoot()
    local chars = WS:FindFirstChild("Characters")
    if not (root and chars) then return end
    for _, model in ipairs(chars:GetChildren()) do
        if model.Name == LP.Name then continue end
        local part = model.PrimaryPart
            or model:FindFirstChild("HumanoidRootPart")
        if not part then continue end
        local far = (part.Position - root.Position).Magnitude
            > S.potatoHideDist
        if far ~= (S.potatoHidden[model] == true) then
            S.potatoHidden[model] = far or nil
            for _, inst in ipairs(model:GetDescendants()) do
                if inst:IsA("BasePart") then
                    inst.LocalTransparencyModifier = far and 1 or 0
                end
            end
        end
    end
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
        -- Lighting paling murah: tanpa pantulan environment,
        -- atmosphere dan bintang dimatikan.
        for _, prop in ipairs({ "EnvironmentDiffuseScale",
            "EnvironmentSpecularScale" }) do
            potatoSave(Lighting, prop)
            pcall(function() Lighting[prop] = 0 end)
        end
        for _, inst in ipairs(Lighting:GetChildren()) do
            if inst.ClassName == "Atmosphere" then
                potatoSave(inst, "Density")
                potatoSave(inst, "Haze")
                pcall(function()
                    inst.Density = 0
                    inst.Haze = 0
                end)
            elseif inst.ClassName == "Sky" then
                potatoSave(inst, "CelestialBodiesShown")
                potatoSave(inst, "StarCount")
                pcall(function()
                    inst.CelestialBodiesShown = false
                    inst.StarCount = 0
                end)
            end
        end
        if S.potatoStream then
            -- Streaming radius pendek: dunia jauh tidak dimuat,
            -- ini penghemat terbesar di device kentang.
            potatoSave(WS, "StreamingTargetRadius")
            potatoSave(WS, "StreamingMinRadius")
            pcall(function()
                WS.StreamingTargetRadius = 300
                WS.StreamingMinRadius = 200
            end)
        end
        pcall(function()
            potatoSave(Lighting, "Technology")
            Lighting.Technology = Enum.Technology.Compatibility
        end)
        local cam = WS.CurrentCamera
        if cam then
            potatoSave(cam, "FieldOfView")
            cam.FieldOfView = S.potatoFov
        end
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
            -- Saring murah: streaming memicu ribuan event, yang
            -- bukan FX/decal langsung dibuang tanpa antre.
            local cn = inst.ClassName
            if not (S.potatoFxClasses[cn]
                or S.potatoLightClasses[cn] or cn == "Sound"
                or cn == "BillboardGui"
                or cn == "Decal" or cn == "Texture") then
                return
            end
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
        table.clear(S.potatoAnimDone)
        for model in pairs(S.potatoHidden) do
            if model.Parent then
                for _, inst in ipairs(model:GetDescendants()) do
                    if inst:IsA("BasePart") then
                        inst.LocalTransparencyModifier = 0
                    end
                end
            end
        end
        table.clear(S.potatoHidden)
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
pPotato:AddToggle({ Name = "Sembunyikan aksesoris creature lain", Flag = "potatoMat",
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
pPotato:AddToggle({ Name = "Matikan semua lampu dunia",
    Description = "PointLight/SpotLight/SurfaceLight mati, hemat GPU",
    Flag = "potatoLights", Default = true, Callback = function(v)
        S.potatoLights = v
        potatoRefresh()
    end })
pPotato:AddToggle({ Name = "Matikan suara dunia",
    Flag = "potatoMute", Default = true, Callback = function(v)
        S.potatoMute = v
        potatoRefresh()
    end })
pPotato:AddToggle({ Name = "Streaming radius pendek",
    Description = "Dunia jauh tidak dimuat (450 stud), penghemat terbesar",
    Flag = "potatoStream", Default = true, Callback = function(v)
        S.potatoStream = v
        if S.potato then setPotato(true) end
    end })
pPotato:AddToggle({ Name = "Sembunyikan creature jauh",
    Flag = "potatoHideFar", Default = true, Callback = function(v)
        S.potatoHideFar = v
        if not v then
            for model in pairs(S.potatoHidden) do
                if model.Parent then
                    for _, inst in ipairs(model:GetDescendants()) do
                        if inst:IsA("BasePart") then
                            inst.LocalTransparencyModifier = 0
                        end
                    end
                end
            end
            table.clear(S.potatoHidden)
        end
    end })
pPotato:AddSlider({ Name = "Jarak sembunyi creature (stud)",
    Min = 100, Max = 1000, Default = 250, Flag = "potatoHideDist",
    Callback = function(v) S.potatoHideDist = v end })
pPotato:AddToggle({ Name = "Throttle animasi + fisika creature lain",
    Description = "Hemat CPU: animasi jarang dievaluasi, tabrakan lokal mati",
    Flag = "potatoAnim", Default = true, Callback = function(v)
        S.potatoAnim = v
        potatoRefresh()
    end })
pPotato:AddToggle({ Name = "Matikan nameplate dunia",
    Flag = "potatoNameplate", Default = true, Callback = function(v)
        S.potatoNameplate = v
        potatoRefresh()
    end })
pPotato:AddSlider({ Name = "FOV kamera (kecil = ringan)",
    Min = 40, Max = 90, Default = 60, Flag = "potatoFov",
    Callback = function(v)
        S.potatoFov = v
        if S.potato and WS.CurrentCamera then
            WS.CurrentCamera.FieldOfView = v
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
pPotato:AddLabel("Potato maksimal: quality 1, shadow/lampu/partikel/"
    .. "post-effect/suara mati, streaming pendek, creature jauh "
    .. "disembunyikan. Toggle off = semua direstore.")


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
-- Seperti Aggro: yang dikirim ke server cuma state-nya, animasi
-- dan kunci gerakan di client dimatikan. char.Laying tetap false
-- (bebas bergerak, tidak ada animasi tiduran), tapi
-- _updateSitLayData game dinetralkan di karakter ini supaya tidak
-- membatalkan Lay(true) yang kita kirim ke server.
S.layLockedChar = nil
local function layActivate()
	local char = ownCharacter()
	if char then
		if char ~= S.layLockedChar then
			S.layLockedChar = char
			char._updateSitLayData = function() end
		end
		char.Laying = false
		pcall(function() char:SetControlLock(0) end)
		pcall(function()
			local track = char.AnimationTracks
				and char.AnimationTracks["Lay"]
			if track then track:Stop(0) end
		end)
		pcall(function() char.CharacterData:Set("Lay", true) end)
	end
	fire("Lay", true)
	fire("StateAilment", "Resting")
end
local layFailCount, layNextTryAt, layAssertAt = 0, 0, 0
-- Server hanya menerima Lay(true) saat karakter diam. Supaya
-- aktivasi bisa sambil bergerak: rem sesaat otomatis. Kecepatan
-- disimpan, dinolkan sebentar, Lay dikirim, kecepatan
-- dikembalikan. Sesudah aktif, bergerak bebas tidak
-- membatalkannya. Kalau gagal, rem berikutnya lebih lama.
S.layActivating = false
local function layActivateMoving()
	if S.layActivating then return end
	S.layActivating = true
	task.spawn(function()
		local root = getRoot()
		local freeze = math.min(0.25 + layFailCount * 0.25, 1)
		local savedVel
		if root and root.AssemblyLinearVelocity.Magnitude >= 5 then
			savedVel = root.AssemblyLinearVelocity
			root.AssemblyLinearVelocity = Vector3.zero
			task.wait(freeze)
		end
		if S.laydown then layActivate() end
		if savedVel and root and root.Parent
			and getRoot() == root then
			root.AssemblyLinearVelocity = savedVel
		end
		S.layActivating = false
	end)
end
startLoop(0.5, function()
	local resting = restingActive()
	if S.laydown then
		if not resting and os.clock() >= layNextTryAt then
			layActivateMoving()
			layFailCount = layFailCount + 1
			-- Backoff: kalau server terus menolak, jangan spam
			layNextTryAt = os.clock()
				+ math.min(1 + layFailCount, 10)
			layAssertAt = os.clock() + 3
		elseif resting and os.clock() >= layAssertAt then
			-- Re-assert berkala tanpa rem: state sudah aktif,
			-- ini cuma menjaga server tidak membatalkannya.
			layActivate()
			layAssertAt = os.clock() + 3
		end
	end
	if resting then layFailCount = 0 end
	if LayStatusObj then
		pcall(function()
			LayStatusObj:Set(resting
				and "Laydown: ON (server anggap tiduran, bebas gerak)"
				or S.laydown
					and "Laydown: mengaktifkan (rem sesaat otomatis)..."
					or "Laydown: off")
		end)
	end
end)
local function layRelease()
	fire("Lay", false)
	local char = S.layLockedChar or ownCharacter()
	if char then
		pcall(function()
			char._updateSitLayData = nil
			char.Laying = false
			char.CharacterData:Set("Lay", false)
			char:SetControlLock(0)
		end)
	end
	S.layLockedChar = nil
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
-- (remote saja terbukti tidak diterima server).
local visiting = false
local function visitResource(entry, dist, remoteName, label, burst)
	if not entry then return end
	burst = burst or 1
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
		-- Burst: sekali teleport, makan/minum berkali-kali baru
		-- pulang, supaya bar cepat penuh.
		local home = root.CFrame
		local ok, err = pcall(function()
			AC.grace()
			root.CFrame = CFrame.new(target + Vector3.new(0, 4, 0))
				* (home - home.Position)
			root.AssemblyLinearVelocity = Vector3.zero
			task.wait(0.2)
			for i = 1, burst do
				fire(remoteName, entry)
				if i < burst then task.wait(0.3) end
			end
			task.wait(0.1)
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
startLoop(0.8, function()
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
		visitResource(food, d, "Food", "eat", 3)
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
		visitResource(lake, d, "DrinkRemote", "drink", 3)
	end
end)

pMain:AddToggle({ Name = "Unlimited Laydown (tanpa animasi)",
	Flag = "laydown", Callback = function(v)
		S.laydown = v
		if not v then layRelease() end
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
	Description = "Server mengecek jarak gigitan asli; radius besar tidak menambah damage",
	Min = 10, Max = 40, Default = 30, Flag = "killAuraRadius",
	Callback = function(v) S.killAuraRadius = v end })
pCombat:AddToggle({ Name = "Ability tanpa cooldown (client)",
	Description = "Cooldown lokal jadi 0; server tetap memakai cooldown aslinya",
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
	S.allowMissionToken = false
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
-- BreathToggle saja cuma pemberitahuan ke server; beam + hit
-- detection dijalankan objek Breath client, jadi panggil itu.
S.breathSet = function(on)
	local char = ownCharacter()
	local breath = char and char.Breath
	if breath and breath.Fire and breath.Stop then
		local ok, err = pcall(function()
			if on then breath:Fire() else breath:Stop() end
		end)
		logUi("breath " .. (on and "ON" or "OFF")
			.. (ok and "" or (": " .. tostring(err))))
	else
		fire("BreathToggle", on)
		logUi("breath: objek Breath tidak ketemu, kirim remote saja")
	end
end
pAksi:AddButton({ Name = "Breath ON", ButtonText = "Fire",
	Callback = function() S.breathSet(true) end })
pAksi:AddButton({ Name = "Breath OFF", ButtonText = "Stop",
	Callback = function() S.breathSet(false) end })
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

-- Auto complete mission: CompleteMissionRemote MEMAKAI
-- FullMissionUnlockToken (cek HasEnoughOfItem di MissionsGui).
-- Tanpa izin eksplisit di bawah, loop ini tidak menyentuh remote
-- itu sama sekali supaya token tidak terbakar diam-diam.
pFarm:AddToggle({ Name = "Izinkan pakai FullMissionUnlockToken",
	Flag = "allowMissionToken",
	Description = "WAJIB nyala untuk Auto Complete. Setiap misi yang di-complete membakar 1 token.",
	Callback = function(v) S.allowMissionToken = v end })
pFarm:AddToggle({ Name = "Auto Complete Mission", Flag = "autoComplete",
	Description = "Complete semua misi belum-claim tiap 45 detik, membakar FullMissionUnlockToken per misi",
	Callback = function(v) S.autoCompleteMission = v end })
startLoop(45, function()
	if not S.autoCompleteMission then return end
	if not S.allowMissionToken then
		logUi("auto complete: izin token mati, tidak ada token dibakar")
		return
	end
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
pWinter:AddButton({ Name = "Ambil snowballs (pile terdekat)",
	ButtonText = "Take",
	Description = "Teleport ke snow pile terdekat lalu ambil, seperti jalur asli game",
	Callback = function()
		local remote = getRemote("Winter2026TakeSnowballs")
		local root = getRoot()
		if not (remote and root) then return end
		local cs = game:GetService("CollectionService")
		local best, bestPos, bestDist
		for _, folder in ipairs(cs:GetTagged("Winter2026SnowPile")) do
			local pos = folder:GetAttribute("Position")
			if typeof(pos) ~= "Vector3" then pos = posOf(folder) end
			if pos then
				local d = (root.Position - pos).Magnitude
				if not bestDist or d < bestDist then
					best, bestPos, bestDist = folder, pos, d
				end
			end
		end
		if not best then
			logUi("snowballs: tidak ada snow pile ter-stream di dekatmu")
			return
		end
		task.spawn(function()
			if bestDist > 40 then
				teleportTo(bestPos + Vector3.new(0, 5, 0), "snow pile")
				task.wait(0.4)
			end
			local ok, res, refill = pcall(function()
				return remote:InvokeServer(best.Name)
			end)
			logUi("snowballs dari " .. best.Name .. ": "
				.. tostring(ok and res or res)
				.. (type(refill) == "number"
					and (" (refill s/d " .. math.floor(refill) .. ")")
					or ""))
		end)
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
	-- Panel hilang seketika; restore berat jalan sesudahnya
	pcall(function() Window:Destroy() end)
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
