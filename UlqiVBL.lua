-- Ulqi VBL: Auto Spike + Anti Too Low + Auto Tilt, satu panel KochiUI
-- Auto Spike: bola masuk jangkauan pas kamu di udara -> spike frame itu juga.
-- Anti Too Low: spike ditahan sampai torso lewat garis aman (rumus game:
--   torso.Y <= lerp(puncakNet, lantai, jarakKeNet/16) = TOO LOW).
-- Auto Tilt: arah pukulan dipaksa ke ujung back line lawan (penanda merah).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local LocalPlayer = Players.LocalPlayer
local Camera = workspace.CurrentCamera

local state = getgenv and getgenv() or _G
state.__AutoTilt = state.__AutoTilt or { enabled = false, target = nil, setting = false, cornerMode = 'Auto' }
local S = state.__AutoTilt

local Knit = require(ReplicatedStorage.Packages.Knit)
local BallService = Knit.GetService("BallService")

local Handlers = nil
pcall(function()
	Handlers = require(ReplicatedFirst.Controllers.GameController.Handlers)
end)

-- Penanda target
local marker = workspace:FindFirstChild("AutoTiltMarker")
if not marker then
	marker = Instance.new("Part")
	marker.Name = "AutoTiltMarker"
	marker.Size = Vector3.new(2, 0.2, 2)
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanTouch = false
	marker.CanQuery = false
	marker.Material = Enum.Material.Neon
	marker.Color = Color3.fromRGB(255, 40, 40)
	marker.Transparency = 0.35
	marker.Parent = workspace
end
marker.Transparency = S.target and 0.35 or 1
if S.target then
	marker.Position = S.target + Vector3.new(0, 0.2, 0)
end


-- Deteksi lapangan: gabungan bounds part lantai/zona di Workspace/Map
local boundsCache, boundsCacheAt = nil, 0
local function courtBounds()
	if boundsCache and os.clock() - boundsCacheAt < 5 then
		return boundsCache
	end
	local map = workspace:FindFirstChild("Map")
	if not map then return nil end
	local minV, maxV = nil, nil
	local function include(part)
		local cf, size = part.CFrame, part.Size
		for _, sx in { -0.5, 0.5 } do
			for _, sz in { -0.5, 0.5 } do
				local corner = cf:PointToWorldSpace(Vector3.new(size.X * sx, 0, size.Z * sz))
				if not minV then
					minV, maxV = corner, corner
				else
					minV = Vector3.new(math.min(minV.X, corner.X), 0, math.min(minV.Z, corner.Z))
					maxV = Vector3.new(math.max(maxV.X, corner.X), 0, math.max(maxV.Z, corner.Z))
				end
			end
		end
	end
	if not netPart then
		for _, inst in ipairs(workspace:GetDescendants()) do
			if inst:IsA("BasePart") and inst.Name == "Net Part" then
				netPart = inst
				break
			end
		end
	end
	local zones = map:FindFirstChild("Zones")
	if zones then
		for _, part in zones:GetDescendants() do
			if part:IsA("BasePart") then include(part) end
		end
	end
	if not minV then
		for _, part in map:GetDescendants() do
			if part:IsA("BasePart") and part.Size.Y <= 2 and part.Size.X >= 20 and part.Size.Z >= 20 then
				include(part)
			end
		end
	end
	if not minV then return nil end
	return minV, maxV
end

local function netPosition()
	local map = workspace:FindFirstChild("Map")
	if not map then return nil end
	for _, inst in map:GetDescendants() do
		if inst:IsA("BasePart") and string.find(string.lower(inst.Name), "net") then
			return inst.Position
		end
	end
	return nil
end

-- Pojok belakang lapangan lawan. Kiri/kanan dilihat dari arah hadap net.
local function cornerTarget()
	local character = LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local minV, maxV = courtBounds()
	if not root or not minV then return nil end
	local center = (minV + maxV) / 2
	local size = maxV - minV
	local longIsX = size.X >= size.Z
	local net = netPosition() or center
	-- sisi lawan: arah dari karakter ke net diteruskan ke ujung seberang
	local toNet = net - root.Position
	local inset = 1 -- 1 stud di dalam pojok pertemuan back line (garis hijau) dan side line
	local far, left, right
	if longIsX then
		local dir = toNet.X >= 0 and 1 or -1
		far = dir > 0 and (maxV.X - inset) or (minV.X + inset)
		-- menghadap dir X, kiri adalah -dir Z... disederhanakan pakai tanda dir
		left = Vector3.new(far, root.Position.Y, dir > 0 and (minV.Z + inset) or (maxV.Z - inset))
		right = Vector3.new(far, root.Position.Y, dir > 0 and (maxV.Z - inset) or (minV.Z + inset))
	else
		local dir = toNet.Z >= 0 and 1 or -1
		far = dir > 0 and (maxV.Z - inset) or (minV.Z + inset)
		left = Vector3.new(dir > 0 and (maxV.X - inset) or (minV.X + inset), root.Position.Y, far)
		right = Vector3.new(dir > 0 and (minV.X + inset) or (maxV.X - inset), root.Position.Y, far)
	end
	if S.cornerMode == "Kiri" then return left end
	if S.cornerMode == "Kanan" then return right end
	-- Auto: pojok yang paling jauh dari pemain lawan terdekat
	local function nearestOpponentDistance(point)
		local best = math.huge
		for _, player in Players:GetPlayers() do
			if player ~= LocalPlayer and player.Team ~= LocalPlayer.Team
				and player.Character and player.Character:FindFirstChild("HumanoidRootPart") then
				local d = (player.Character.HumanoidRootPart.Position - point).Magnitude
				if d < best then best = d end
			end
		end
		return best
	end
	return nearestOpponentDistance(left) >= nearestOpponentDistance(right) and left or right
end


-- Assist: target aman di dalam lapangan lawan, menyesuaikan posisi badan.
-- Kedalaman 65% ke arah back line (inset jauh dari garis), lateral mengikuti
-- posisi badan tapi dijepit 6 stud di dalam side line, jadi badan di dekat
-- garis pun arah tilt-nya masuk ke dalam, bukan keluar.
S.assist = S.assist or false
local function assistTarget()
	local character = LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local minV, maxV = courtBounds()
	if not root or not minV then return nil end
	local center = (minV + maxV) / 2
	local size = maxV - minV
	local net = netPosition() or center
	local insetSide, depthFrac = 6, 0.65
	if size.X >= size.Z then
		local dir = (net.X - root.Position.X) >= 0 and 1 or -1
		local farX = dir > 0 and maxV.X or minV.X
		local targetX = net.X + (farX - net.X) * depthFrac
		local targetZ = math.clamp(root.Position.Z, minV.Z + insetSide, maxV.Z - insetSide)
		return Vector3.new(targetX, root.Position.Y, targetZ)
	else
		local dir = (net.Z - root.Position.Z) >= 0 and 1 or -1
		local farZ = dir > 0 and maxV.Z or minV.Z
		local targetZ = net.Z + (farZ - net.Z) * depthFrac
		local targetX = math.clamp(root.Position.X, minV.X + insetSide, maxV.X - insetSide)
		return Vector3.new(targetX, root.Position.Y, targetZ)
	end
end

local function desiredTilt()
	if not S.enabled and not S.assist then
		return nil
	end
	if not S.target then
		return nil
	end
	local character = LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root then
		return nil
	end
	local delta = S.target - root.Position
	delta = Vector3.new(delta.X, 0, delta.Z)
	if delta.Magnitude < 1 then
		return Vector3.new(0, 1, 0)
	end
	-- Format sama seperti game: arah gerak horizontal + (0,1,0)
	return delta.Unit + Vector3.new(0, 1, 0)
end

-- Catatan: remote Knit mengirim argumen ter-serialize (string), jadi
-- TiltDirection tidak bisa diganti di level InvokeServer. Jalur yang benar:
-- paksa Handlers.Values.TiltDirection tiap frame (nilai itu yang dipakai
-- Orchestrator pas membangun payload Interact) + kirim UpdateTilt lewat Knit.

-- Paksa Values.TiltDirection tiap frame, menang dari _handleTilt game
RunService.RenderStepped:Connect(function()
	local tilt = desiredTilt()
	if tilt and Handlers and Handlers.Values then
		Handlers.Values.TiltDirection = tilt
	end
end)


-- Netralkan visual miring badan (lean joint) saat auto tilt/assist aktif,
-- arah bola tetap dari TiltDirection yang dipaksa di atas.
RunService:BindToRenderStep("UlqiVBLNoLean", Enum.RenderPriority.Last.Value, function()
	if not (S.enabled or S.assist) then return end
	pcall(function()
		local character = LocalPlayer.Character
		if character and Handlers and Handlers.Values
			and Handlers.Values.JumpDefaultC0 then
			for _, inst in ipairs(character:GetDescendants()) do
				if inst:IsA("Motor6D")
					and (inst.Name == "RootJoint" or inst.Name == "Waist") then
					inst.C0 = Handlers.Values.JumpDefaultC0
				end
			end
		end
	end)
end)

RunService.Heartbeat:Connect(function()
	local tilt = desiredTilt()
	if tilt and Handlers and Handlers.Values then
		Handlers.Values.TiltDirection = tilt
	end
end)

-- Loop pendukung: penanda + kirim UpdateTilt berkala lewat Knit
task.spawn(function()
	while true do
		task.wait(0.13 + math.random() * 0.06)
		local corner = S.assist and assistTarget() or cornerTarget()
		if corner then
			S.target = corner
			marker.Position = corner + Vector3.new(0, 0.2, 0)
			marker.Transparency = (S.showMarker == false) and 1 or 0.35
		end
		local tilt = desiredTilt()
		if tilt then
			if Handlers and Handlers.Values then
				Handlers.Values.TiltDirection = tilt
			end
			pcall(function()
				BallService:UpdateTilt(tilt)
			end)
		end
	end
end)


-- ===== Anti Too Low + Auto Spike =====
S.antiTooLow = S.antiTooLow ~= false
S.autoSpike = S.autoSpike or false
S.margin = math.max(S.margin or 1.5, 1.5)
S.spikeRange = S.spikeRange or 7
S.heldCount = S.heldCount or 0
S.autoSpikeCount = S.autoSpikeCount or 0

local netPart, courtY, courtCacheAt = nil, nil, 0
local function refreshNet()
	if netPart and courtY and os.clock() - courtCacheAt < 5 then return end
	courtCacheAt = os.clock()
	local map = workspace:FindFirstChild("Map")
	if not map then return end
	for _, folderName in ipairs({ "BallCollideOnly", "BallNoCollide" }) do
		local folder = map:FindFirstChild(folderName)
		local net = folder and folder:FindFirstChild("Net Part")
		if net and net:IsA("BasePart") then netPart = net break end
	end
	if not netPart then
		for _, inst in ipairs(workspace:GetDescendants()) do
			if inst:IsA("BasePart") and inst.Name == "Net Part" then
				netPart = inst
				break
			end
		end
	end
	local zones = map:FindFirstChild("Zones")
	if zones then
		for _, part in ipairs(zones:GetDescendants()) do
			if part:IsA("BasePart") and part.Size.X > 10 and part.Size.Z > 10 then
				courtY = part.Position.Y + part.Size.Y / 2
				break
			end
		end
	end
end

local function torsoPart()
	local character = LocalPlayer.Character
	return character and (character:FindFirstChild("UpperTorso")
		or character:FindFirstChild("Torso")
		or character:FindFirstChild("HumanoidRootPart"))
end

local function isTooLowNow()
	refreshNet()
	if not netPart then return false end
	local torso = torsoPart()
	if not torso then return false end
	local dist
	if netPart.Size.X >= netPart.Size.Z then
		dist = math.abs(netPart.Position.Z - torso.Position.Z)
	else
		dist = math.abs(netPart.Position.X - torso.Position.X)
	end
	if dist >= 24 then return false end
	local netTopY = netPart.Position.Y + netPart.Size.Y / 2
	-- v2: syarat penuh setinggi puncak net (bukan garis miring Ikasama,
	-- itu aturan khusus style, bukan aturan WeakHit umum di server),
	-- plus bola terdekat juga harus sudah di atas puncak net.
	S.debugTorsoY, S.debugNetTopY = torso.Position.Y, netTopY
	if torso.Position.Y <= netTopY + S.margin then
		return true, torso
	end
	for _, inst in ipairs(workspace:GetChildren()) do
		if inst:IsA("BasePart") and inst.Name:sub(1, 12) == "CLIENT_BALL_"
			and (inst.Position - torso.Position).Magnitude <= 12 then
			S.debugBallY = inst.Position.Y
			if inst.Position.Y <= netTopY then
				return true, torso
			end
		end
	end
	return false, torso
end

local registry = nil
pcall(function()
	registry = require(ReplicatedFirst.Controllers.GameController.Actions
		.Binding.Registry.DoMove)
end)
if registry and not S.wrapped then
	S.originalOnMove = registry.onMoveRequest
	registry.onMoveRequest = function(request)
		if request.ActionName == "Spike" then
			S.lastSpikeState = tostring(request.InputState)
			print("[UlqiVBL] Spike request:", request.InputState,
				"assist", S.assist, "tooLow", isTooLowNow())
			local tilt = desiredTilt()
			if tilt and Handlers and Handlers.Values then
				Handlers.Values.TiltDirection = tilt
			end
		end
		if S.antiTooLow and request.ActionName == "Spike"
			and request.InputState == Enum.UserInputState.Begin
			and isTooLowNow() then
			S.heldCount += 1
			task.spawn(function()
				local started = os.clock()
				local safe = false
				while os.clock() - started < 0.6 do
					task.wait(0.02)
					local tooLow, torso = isTooLowNow()
					if not tooLow then safe = true break end
					if torso and torso.AssemblyLinearVelocity.Y < -2 then break end
				end
				if safe then
					S.originalOnMove(request)
				elseif S.activityLog then
					S.activityLog("Spike dibatalkan: masih too low")
				end
			end)
			return Enum.ContextActionResult.Sink
		end
		return S.originalOnMove(request)
	end
	S.wrapped = true
end

-- Daftar bola client (di-refresh berkala, bukan scan tiap frame)
local balls, ballsAt = {}, 0
local function refreshBalls()
	if os.clock() - ballsAt < 0.5 then return end
	ballsAt = os.clock()
	balls = {}
	for _, inst in ipairs(workspace:GetChildren()) do
		if inst:IsA("BasePart") and inst.Name:sub(1, 12) == "CLIENT_BALL_" then
			balls[#balls + 1] = inst
		end
	end
end

local lastAutoSpike = 0
RunService.Heartbeat:Connect(function()
	if not S.autoSpike or not registry then return end
	if os.clock() - lastAutoSpike < 0.8 then return end
	local character = LocalPlayer.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local torso = torsoPart()
	if not humanoid or not torso then return end
	if humanoid.FloorMaterial ~= Enum.Material.Air then return end
	refreshBalls()
	for _, ball in ipairs(balls) do
		if ball.Parent and (ball.Position - torso.Position).Magnitude <= S.spikeRange then
			lastAutoSpike = os.clock()
			S.autoSpikeCount += 1
			registry.onMoveRequest({
				ActionName = "Spike",
				IsAerial = true,
				InputState = Enum.UserInputState.Begin,
				Input = { UserInputType = Enum.UserInputType.MouseButton1 },
				Metadata = {},
			})
			break
		end
	end
end)


-- ===== Hitbox Expander =====
-- Ukuran hitbox dari ReplicatedStorage/Assets/HitboxesNew/.../Assemblies/
-- <Move>/Part.Size lewat Tools.Hitbox; kalikan Size + kosongkan cache.
S.hitboxMult = S.hitboxMult or 1
S.hitboxOriginals = S.hitboxOriginals or {}
local function applyHitbox()
	local root = ReplicatedStorage:FindFirstChild("Assets")
		and ReplicatedStorage.Assets:FindFirstChild("HitboxesNew")
	if not root then
		warn("[UlqiVBL] HitboxesNew tidak ketemu")
		return 0
	end
	local count = 0
	for _, inst in ipairs(root:GetDescendants()) do
		if inst:IsA("BasePart") and inst.Name == "Part" then
			local parent = inst.Parent
			if parent and parent.Parent and parent.Parent.Name == "Assemblies" then
				if not S.hitboxOriginals[inst] then
					S.hitboxOriginals[inst] = inst.Size
				end
				inst.Size = S.hitboxOriginals[inst] * S.hitboxMult
				count += 1
			end
		end
	end
	local ok, HitboxTool = pcall(function()
		return require(ReplicatedStorage.Tools.Hitbox)
	end)
	if ok and type(HitboxTool) == "table" then
		HitboxTool.Hitboxes = {}
		HitboxTool.All = nil
	end
	print(("[UlqiVBL] Hitbox %.2fx ke %d hitbox."):format(S.hitboxMult, count))
	return count
end


-- ===== FPS Booster + MS Stabilizer =====
-- FPS: matikan bayangan, efek post, partikel, decal; turunkan kualitas render.
-- MS: ping asli ditentukan jaringan + server, tidak bisa dipalsukan dari
-- client. Yang bisa distabilkan: frametime (kunci FPS) + beban render/physics
-- diturunkan, jadi ms yang naik-turun karena HP kepanasan/frame drop hilang.
S.fpsBoost = S.fpsBoost or false
S.msStabilizer = S.msStabilizer or false
local Lighting = game:GetService("Lighting")
local savedLighting = nil
local function applyFpsBoost(on)
	if on then
		if not savedLighting then
			savedLighting = {
				GlobalShadows = Lighting.GlobalShadows,
				FogEnd = Lighting.FogEnd,
				Brightness = Lighting.Brightness,
			}
		end
		Lighting.GlobalShadows = false
		Lighting.FogEnd = 9e9
		for _, inst in ipairs(Lighting:GetChildren()) do
			if inst:IsA("PostEffect") then inst.Enabled = false end
		end
		pcall(function()
			settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
		end)
		for _, inst in ipairs(workspace:GetDescendants()) do
			if inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") then
				inst.Enabled = false
			elseif inst:IsA("Decal") or inst:IsA("Texture") then
				inst.Transparency = 1
			elseif inst:IsA("BasePart") then
				inst.CastShadow = false
			end
		end
		local terrain = workspace:FindFirstChildOfClass("Terrain")
		if terrain then
			terrain.WaterWaveSize = 0
			terrain.WaterWaveSpeed = 0
			terrain.WaterReflectance = 0
			terrain.WaterTransparency = 1
		end
	else
		if savedLighting then
			Lighting.GlobalShadows = savedLighting.GlobalShadows
			Lighting.FogEnd = savedLighting.FogEnd
		end
		pcall(function()
			settings().Rendering.QualityLevel = Enum.QualityLevel.Automatic
		end)
		for _, inst in ipairs(workspace:GetDescendants()) do
			if inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") then
				inst.Enabled = true
			elseif inst:IsA("Decal") or inst:IsA("Texture") then
				inst.Transparency = 0
			end
		end
	end
end
local function applyMsStabilizer(on)
	-- Kunci frametime stabil; FPS yang liar bikin input terasa delay
	-- walaupun ping jaringan sama.
	if setfpscap then
		pcall(setfpscap, on and 60 or 240)
	end
	if on and not S.fpsBoost then
		applyFpsBoost(true)
	end
end


-- ===== Redeem Code =====
-- Jalur dump: CodeService:Redeem(code):expect() -> ok, pesan. Level 15+.
local CodeService = Knit.GetService("CodeService")
local CODES = {
	-- Konsensus beberapa sumber, masih aktif
	"DAILY_RETURNS",        -- 5 Lucky Style Spins
	"ENCHO_IS_BACK",        -- 5 Lucky Style Spins
	"BYE_2026",             -- 5 Lucky Ability Spins
	"HURRY_BEFORE_ITS_GONE",-- 67 Yen
	"NEW_YEAR_SLOT",        -- 1 Style Slot (kedaluwarsa 14:00 WIB)
	"DEMOCHI",              -- 1 Yen (dari Discord resmi 1 Jan)
	"SPIN_INTO_2027",       -- 5 Lucky Style Spins
	"OK_I_LIED",            -- 1 Lucky Style Spin
	"OK_FINE_REAL_SPINS",   -- 25 Style Spins
	"FREE_POWER_UP",        -- Mushroom
	"1_YEN",                -- 1 Lucky Style Spin
	"PLEASE_DONT_BE_MAD",   -- 1 Lucky Style Spin
	"LAST_ONE_I_SWEAR",     -- 1 Lucky Style Spin
	"LIFE_CHANGING_MONEY",  -- 1 Yen
	"/CLAIM",               -- Coal
	"SERVERS_ARE_SUFFERING",
	-- Mungkin masih aktif, dicoba sekalian
	"YOU_BROKE_CLANS",
	"STOP_GIVING_ME_COAL_MAN",
	"ROLL_FASTER",
	"SOLD_OUT_AGAIN",
	"COAL_MAN_OR_BUST",
	"SO_MANY_STYLES",
	"ONE_HUNDRED_SPINS",
	"UPDATE_101",
	"MERRY_CHRISTMAS",
	"LEAD_FEET_IS_BACK",
	"UPDATE_100",
	"GOOD_LUCK_SPINNING",
	"PLEASE_GIMME_AKARI",
	"FREE",
}
S.redeemRunning = false
local function redeemAll(label, logLabel)
	if S.redeemRunning then return end
	S.redeemRunning = true
	local okCount, failCount = 0, 0
	local logLines = {}
	local function pushLog(line)
		logLines[#logLines + 1] = line
		if logLabel then
			local from = math.max(1, #logLines - 11)
			logLabel:Set(table.concat(logLines, "\n", from, #logLines))
		end
	end
	for i, code in ipairs(CODES) do
		if label then label:Set(("Redeem %d/%d: %s"):format(i, #CODES, code)) end
		local ok, success, message = pcall(function()
			return CodeService:Redeem(code):expect()
		end)
		if ok and success then
			okCount += 1
			print(("[Redeem] BERHASIL %s -> %s"):format(code, tostring(message)))
			pushLog("OK   " .. code)
			if S.activityLog then S.activityLog("Redeem berhasil: " .. code) end
		else
			failCount += 1
			print(("[Redeem] gagal %s -> %s"):format(code, tostring(ok and message or success)))
			pushLog("FAIL " .. code .. " (" .. tostring(ok and message or success) .. ")")
		end
		task.wait(1 + math.random())
	end
	S.redeemRunning = false
	local summary = ("Selesai: %d berhasil, %d gagal/sudah dipakai"):format(okCount, failCount)
	print("[Redeem] " .. summary)
	if label then label:Set(summary) end
	pushLog(summary)
	if S.activityLog then S.activityLog("Redeem " .. summary) end
end


-- ===== Rarity helper =====
local RARITY_NAMES = { [-2] = "Evo", [-1] = "Ultra", [0] = "Secret",
	[1] = "Godly", [2] = "Legendary", [3] = "Epic", [4] = "Rare",
	[5] = "Common", [6] = "Coal" }
local function rarityOf(mode, id)
	local ok, data = pcall(function()
		local folder = ReplicatedStorage.Content[mode]
		local module = folder and folder:FindFirstChild(id)
		return module and require(module)
	end)
	if ok and data and data.Rarity ~= nil then return data.Rarity end
	return nil
end

-- ===== Auto Skip Spin =====
-- Dari dump: StyleController.Spin/AbilityController.Spin memutar SpinTween
-- pada SpinIndexIntValue sampai akhir SpinArray; tombol Skip resmi terkunci
-- perk CanSkip. Auto skip: begitu spinning, lompatkan index ke akhir array,
-- animasi roda langsung selesai (hasil server sudah ditentukan sebelum
-- animasi, jadi hasil tidak berubah). Berlaku spin biasa + lucky, style +
-- ability.
S.autoSkipSpin = S.autoSkipSpin or false
task.spawn(function()
	local controllers = {}
	while true do
		task.wait(0.1)
		if S.autoSkipSpin then
			if #controllers == 0 then
				for _, entry in ipairs({
					{ "StyleController", "Style" },
					{ "AbilityController", "Ability" },
				}) do
					local ok, ctrl = pcall(function()
						return Knit.GetController(entry[1])
					end)
					if ok and ctrl then
						controllers[#controllers + 1] = { ctrl = ctrl, mode = entry[2] }
					end
				end
			end
			for _, entry in ipairs(controllers) do
				local ctrl = entry.ctrl
				pcall(function()
					if ctrl.IsSpinning and ctrl.IsSpinning()
						and ctrl.SpinArray and ctrl.SpinIndexIntValue then
						local arr = ctrl.SpinArray()
						if arr and #arr > 0
							and ctrl.SpinIndexIntValue.Value < #arr then
							if S.activityLog then
								S.activityLog("Auto skip: " .. entry.mode
									.. " hasil " .. tostring(arr[#arr]))
							end
							if ctrl.SpinTween then ctrl.SpinTween:Cancel() end
							ctrl.SpinIndexIntValue.Value = #arr
							ctrl.IsSpinning(false)
						end
					end
				end)
			end
		end
	end
end)




-- ===== Config (Misc) =====
local HttpService = game:GetService("HttpService")
local CONFIG_FILE = "UlqiVBL_config.json"
local AUTOLOAD_FILE = "UlqiVBL_autoload.txt"
local CONFIG_KEYS = { "assist", "autoSpike", "spikeRange", "antiTooLow",
	"margin", "enabled", "cornerMode", "showMarker", "hitboxMult",
	"fpsBoost", "msStabilizer", "autoSkipSpin" }
local function saveConfig()
	local data = {}
	for _, key in ipairs(CONFIG_KEYS) do data[key] = S[key] end
	local ok, err = pcall(function()
		writefile(CONFIG_FILE, HttpService:JSONEncode(data))
	end)
	print("[UlqiVBL] Save config:", ok and "berhasil" or err)
	return ok
end
local function loadConfig()
	local ok, data = pcall(function()
		return HttpService:JSONDecode(readfile(CONFIG_FILE))
	end)
	if not ok or type(data) ~= "table" then return false end
	for _, key in ipairs(CONFIG_KEYS) do
		if data[key] ~= nil then S[key] = data[key] end
	end
	return true
end
local function deleteConfig()
	local ok = pcall(function() delfile(CONFIG_FILE) end)
	print("[UlqiVBL] Delete config:", ok)
	return ok
end
S.autoLoadConfig = false
pcall(function()
	S.autoLoadConfig = isfile(AUTOLOAD_FILE) and readfile(AUTOLOAD_FILE) == "1"
end)
if S.autoLoadConfig then
	loadConfig()
end


-- ===== Activity Log =====
S.activityLines = S.activityLines or {}
local function activityLog(message)
	local line = ("[%s] %s"):format(os.date("%H:%M:%S"), message)
	S.activityLines[#S.activityLines + 1] = line
	if #S.activityLines > 60 then table.remove(S.activityLines, 1) end
	if S.activityLabel then
		local from = math.max(1, #S.activityLines - 13)
		S.activityLabel:Set(table.concat(S.activityLines, "\n", from, #S.activityLines))
	end
	print("[UlqiVBL] " .. line)
end
S.activityLog = activityLog

-- ===== Panel KochiUI =====
local UI_URL = "https://raw.githubusercontent.com/kochidevv/KochiUI/refs/heads/main/KochiUI.lua"
local okLoad, Library = pcall(function()
	return loadstring(game:HttpGet(UI_URL))()
end)
if not okLoad or type(Library) ~= "table" then
	warn("[UlqiVBL] KochiUI gagal load:", Library)
	return
end
	local ulqiLogo = nil
	do
		local asset = getcustomasset or getsynasset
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
		if asset and writefile then
			local ok, result = pcall(function()
				writefile("Ulqi_logo.png", decode(LOGO_DATA))
				return asset("Ulqi_logo.png")
			end)
			if ok and result and result ~= "" then ulqiLogo = result end
		end
	end

local Window = Library:CreateWindow({
	Name = "UlqiVBLSlim",
	Title = "Ulqi",
	Subtitle = "Volleyball Legends",
	Logo = ulqiLogo or false,
	Size = UDim2.fromOffset(760, 500),
	Footer = "Slim",
	CollapsibleSections = false,
})
if Window.SetStatus then Window:SetStatus("ulqi @ slim") end

local Tab = Window:AddTab({ Name = "Main", Icon = "home" })
Tab:AddSection("ASSIST")
Tab:AddToggle({
	Name = "Assist (Anti Out + Anti Too Low)",
	Description = "Tilt otomatis ke titik aman di lapangan lawan sesuai posisi badanmu, spike ditahan sampai di atas net",
	Default = S.assist,
	Callback = function(v)
		S.assist = v
		if v then S.antiTooLow = true end
	end,
})
Tab:AddSection("AUTO SPIKE")
Tab:AddToggle({
	Name = "Auto Spike",
	Description = "Spike otomatis begitu bola masuk jangkauan pas kamu di udara",
	Default = S.autoSpike,
	Callback = function(v) S.autoSpike = v end,
})
Tab:AddSlider({
	Name = "Jangkauan Auto Spike (stud)",
	Description = "Jarak bola ke badan buat memicu spike",
	Min = 4, Max = 12, Step = 0.5,
	Default = S.spikeRange,
	Callback = function(v) S.spikeRange = v end,
})
Tab:AddSection("ANTI TOO LOW")
Tab:AddToggle({
	Name = "Anti Too Low",
	Description = "Spike ditahan sampai ketinggian torso aman",
	Default = S.antiTooLow,
	Callback = function(v) S.antiTooLow = v end,
})
Tab:AddSlider({
	Name = "Margin Aman (stud)",
	Min = 0, Max = 2, Step = 0.1,
	Default = S.margin,
	Callback = function(v) S.margin = v end,
})
Tab:AddSection("AUTO TILT KE UJUNG BACK LINE")
Tab:AddToggle({
	Name = "Auto Tilt",
	Description = "Arah bola dipaksa ke ujung garis belakang lawan",
	Default = S.enabled,
	Callback = function(v) S.enabled = v end,
})
Tab:AddDropdown({
	Name = "Target Pojok",
	Description = "Auto = pojok terjauh dari lawan terdekat",
	Options = { "Auto", "Kiri", "Kanan" },
	Default = S.cornerMode,
	Callback = function(v)
		if type(v) == "string" then S.cornerMode = v end
	end,
})
Tab:AddToggle({
	Name = "Tampilkan Penanda",
	Description = "Penanda merah di pojok target",
	Default = true,
	Callback = function(v)
		S.showMarker = v
		marker.Transparency = v and 0.35 or 1
	end,
})
Tab:AddSection("HITBOX")
Tab:AddInput({
	Name = "Pengali Hitbox Manual",
	Description = "Ketik angka, contoh 1.25 atau 1.5, lalu Enter",
	Default = tostring(S.hitboxMult),
	Placeholder = "1.5",
	Callback = function(v)
		local n = tonumber(v)
		if n then
			S.hitboxMult = math.clamp(n, 1, 3)
			applyHitbox()
			if S.hitboxSlider then S.hitboxSlider:Set(S.hitboxMult) end
			if S.activityLog then
				S.activityLog("Hitbox manual: " .. S.hitboxMult .. "x")
			end
		end
	end,
})

Tab:AddButton({
	Name = "Hitbox -0.05",
	Callback = function()
		S.hitboxMult = math.clamp(math.floor((S.hitboxMult - 0.05) * 100 + 0.5) / 100, 1, 3)
		applyHitbox()
		if S.hitboxSlider then S.hitboxSlider:Set(S.hitboxMult) end
		if S.activityLog then S.activityLog("Hitbox: " .. S.hitboxMult .. "x") end
	end,
})
Tab:AddButton({
	Name = "Hitbox +0.05",
	Callback = function()
		S.hitboxMult = math.clamp(math.floor((S.hitboxMult + 0.05) * 100 + 0.5) / 100, 1, 3)
		applyHitbox()
		if S.hitboxSlider then S.hitboxSlider:Set(S.hitboxMult) end
		if S.activityLog then S.activityLog("Hitbox: " .. S.hitboxMult .. "x") end
	end,
})
S.hitboxSlider = Tab:AddSlider({
	Name = "Pengali Hitbox",
	Description = "1 = normal. Mulai 1.5, kegedean bisa ditolak server",
	Min = 1, Max = 3, Step = 0.05,
	Default = S.hitboxMult,
	Callback = function(v)
		S.hitboxMult = v
		applyHitbox()
	end,
})
local statusLabel = Tab:AddLabel("Status: -")
task.spawn(function()
	while statusLabel do
		task.wait(0.5)
		statusLabel:Set(("Zona: %s | torso %.1f / net %.1f / bola %s | ditahan %d"):format(
			isTooLowNow() and "TOO LOW" or "AMAN",
			S.debugTorsoY or 0, S.debugNetTopY or 0,
			S.debugBallY and ("%.1f"):format(S.debugBallY) or "-",
			S.heldCount) .. " | spike: " .. (S.lastSpikeState or "-") .. " | assist: " .. tostring(S.assist))
	end
end)

local MiscTab = Window:AddTab({ Name = "Misc", Icon = "home" })
MiscTab:AddSection("CONFIG")
local miscLabel = MiscTab:AddLabel("Config: " .. CONFIG_FILE)
MiscTab:AddButton({
	Name = "Save Config",
	Callback = function()
		miscLabel:Set(saveConfig() and "Config tersimpan." or "Save config gagal.")
	end,
})
MiscTab:AddButton({
	Name = "Load Config",
	Callback = function()
		miscLabel:Set(loadConfig() and "Config dimuat. Execute ulang biar toggle panel ikut berubah." or "Config tidak ketemu.")
	end,
})
MiscTab:AddButton({
	Name = "Delete Config",
	Callback = function()
		miscLabel:Set(deleteConfig() and "Config dihapus." or "Delete config gagal.")
	end,
})
MiscTab:AddToggle({
	Name = "Auto Load Config",
	Description = "Config otomatis dimuat tiap script di-execute",
	Default = S.autoLoadConfig,
	Callback = function(v)
		S.autoLoadConfig = v
		pcall(function() writefile(AUTOLOAD_FILE, v and "1" or "0") end)
	end,
})
MiscTab:AddSection("SCRIPT")
MiscTab:AddButton({
	Name = "Unload Script",
	Callback = function()
		-- Dialog konfirmasi Yes/No
		local playerGui = LocalPlayer:WaitForChild("PlayerGui")
		local screen = Instance.new("ScreenGui")
		screen.Name = "UlqiVBLConfirm"
		screen.ResetOnSpawn = false
		screen.DisplayOrder = 1000000
		screen.Parent = playerGui
		local dim = Instance.new("TextButton")
		dim.Size = UDim2.fromScale(1, 1)
		dim.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
		dim.BackgroundTransparency = 0.45
		dim.Text = ""
		dim.AutoButtonColor = false
		dim.Parent = screen
		local box = Instance.new("Frame")
		box.AnchorPoint = Vector2.new(0.5, 0.5)
		box.Position = UDim2.fromScale(0.5, 0.5)
		box.Size = UDim2.fromOffset(300, 150)
		box.BackgroundColor3 = Color3.fromRGB(24, 26, 34)
		box.BorderSizePixel = 0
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
		title.Text = "Apakah kamu yakin mau unload script?"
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
			b.Parent = box
			local c = Instance.new("UICorner")
			c.CornerRadius = UDim.new(0, 10)
			c.Parent = b
			b.MouseButton1Click:Connect(fn)
		end
		makeBtn("Yes", 16, Color3.fromRGB(235, 45, 55), function()
			-- Matikan semua fitur + restore data yang diubah
			S.assist = false
			S.enabled = false
			S.autoSpike = false
			S.antiTooLow = false
			S.autoSkipSpin = false
			S.hitboxMult = 1
			applyHitbox()
			applyFpsBoost(false)
			applyMsStabilizer(false)
			if Handlers and Handlers.Values then
				Handlers.Values.TiltDirection = Vector3.new(0, 1, 0)
			end
			pcall(function() BallService:UpdateTilt(Vector3.new(0, 1, 0)) end)
			if S.wrapped and S.originalOnMove then
				local ok, reg = pcall(function()
					return require(ReplicatedFirst.Controllers.GameController
						.Actions.Binding.Registry.DoMove)
				end)
				if ok and reg then reg.onMoveRequest = S.originalOnMove end
				S.wrapped = false
			end
			if marker then marker:Destroy() end
			screen:Destroy()
			if Window.Destroy then pcall(function() Window:Destroy() end) end
			if Window.Gui then pcall(function() Window.Gui:Destroy() end) end
			print("[UlqiVBL] Unloaded, semua fitur mati dan data direstore.")
		end)
		makeBtn("No", 156, Color3.fromRGB(52, 58, 72), function()
			screen:Destroy()
		end)
	end,
})
MiscTab:AddSection("FPS & MS")
MiscTab:AddToggle({
	Name = "FPS Booster",
	Description = "Matikan bayangan, partikel, decal, efek; render paling ringan",
	Default = S.fpsBoost,
	Callback = function(v)
		S.fpsBoost = v
		applyFpsBoost(v)
	end,
})
MiscTab:AddToggle({
	Name = "MS Stabilizer",
	Description = "Kunci frametime 60 FPS + ringankan beban, biar ms tidak naik-turun karena frame drop",
	Default = S.msStabilizer,
	Callback = function(v)
		S.msStabilizer = v
		applyMsStabilizer(v)
	end,
})
local perfLabel = MiscTab:AddLabel("FPS: - | Ping: -")
task.spawn(function()
	local frames, last = 0, os.clock()
	RunService.RenderStepped:Connect(function() frames += 1 end)
	while perfLabel do
		task.wait(1)
		local now = os.clock()
		local fps = math.floor(frames / (now - last) + 0.5)
		frames, last = 0, now
		local ping = "-"
		pcall(function()
			local stats = game:GetService("Stats")
			ping = ("%.0f ms"):format(stats.Network.ServerStatsItem["Data Ping"]:GetValue())
		end)
		perfLabel:Set(("FPS: %d | Ping: %s"):format(fps, ping))
	end
end)

local SpinTab = Window:AddTab({ Name = "Spin", Icon = "home" })
local CodesTab = SpinTab
CodesTab:AddSection("REDEEM CODE")
local redeemLabel = CodesTab:AddLabel("Siap. Syarat level 15+.")
local redeemLog = CodesTab:AddLabel("Log redeem akan muncul di sini.")
CodesTab:AddButton({
	Name = "Redeem Semua Kode",
	Callback = function()
		task.spawn(redeemAll, redeemLabel, redeemLog)
	end,
})

SpinTab:AddSection("AUTO SKIP SPIN")
SpinTab:AddToggle({
	Name = "Auto Skip Spin",
	Description = "Animasi roda spin langsung dilompat ke hasil, style + ability, biasa + lucky",
	Default = S.autoSkipSpin,
	Callback = function(v)
			S.autoSkipSpin = v
			if S.activityLog then
				S.activityLog("Auto Skip Spin " .. (v and "ON" or "OFF"))
			end
		end,
})




MiscTab:AddSection("ACTIVITY LOG")
S.activityLabel = MiscTab:AddLabel("Belum ada aktivitas.")
activityLog("Ulqi VBL loaded")
print("[UlqiVBL] Panel siap: Auto Spike + Anti Too Low + Auto Tilt + Hitbox.")
