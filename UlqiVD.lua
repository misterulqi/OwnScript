-- ulqi VD loader (server-gated)
-- This file contains NO payload. It asks the backend to validate your key,
-- receives the script encrypted for this session only, decrypts in memory,
-- and runs it. Host this file on GitHub OwnScript; updates happen server-side.

local CONFIG = {
	API_BASE = "https://ulqi-vd.ulqi.workers.dev", -- <-- set after deploy
	KEY_FILE = "ulqi_vd_key.txt",
	TITLE = "ulqi",
}

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local player = Players.LocalPlayer

-- ---------------------------------------------------------------------------
-- Executor shims
-- ---------------------------------------------------------------------------

local function httpRequest(opts)
	local fn = (syn and syn.request) or request or http_request
		or (fluxus and fluxus.request)
	if not fn then
		return nil, "executor tidak mendukung HTTP request"
	end
	local ok, res = pcall(fn, opts)
	if not ok then
		return nil, tostring(res)
	end
	return res
end

local function getHWID()
	local fn = gethwid or get_hwid or (getgenv and getgenv().gethwid)
	if fn then
		local ok, hwid = pcall(fn)
		if ok and type(hwid) == "string" and #hwid > 0 then
			return hwid
		end
	end
	-- Weaker fallback: binds to the Roblox account instead of the device.
	return "uid-" .. tostring(player.UserId)
end

local function readSavedKey()
	if readfile and isfile and isfile(CONFIG.KEY_FILE) then
		local ok, data = pcall(readfile, CONFIG.KEY_FILE)
		if ok and type(data) == "string" then
			return (data:gsub("%s+", ""))
		end
	end
	return ""
end

local function saveKey(key)
	if writefile then
		pcall(writefile, CONFIG.KEY_FILE, key)
	end
end

-- ---------------------------------------------------------------------------
-- Crypto mirror of worker.js — DO NOT change one side without the other.
-- xorshift32 keystream, 4 bytes per step, little-endian.
-- ---------------------------------------------------------------------------

local bxor, lshift, rshift = bit32.bxor, bit32.lshift, bit32.rshift

local function xorshift32(x)
	x = bxor(x, lshift(x, 13))
	x = bxor(x, rshift(x, 17))
	x = bxor(x, lshift(x, 5))
	return x
end

local function maskHash(text)
	local h = 2166136261
	for i = 1, #text do
		h = xorshift32(bxor(h, string.byte(text, i)))
	end
	return xorshift32(h)
end

local B64 = {}
do
	local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	for i = 1, #alphabet do
		B64[string.byte(alphabet, i)] = i - 1
	end
end

local function b64decode(data)
	local out = {}
	local buf, bits = 0, 0
	local chunk = {}
	for i = 1, #data do
		local v = B64[string.byte(data, i)]
		if v then
			buf = buf * 64 + v
			bits += 6
			if bits >= 8 then
				bits -= 8
				local byte = math.floor(buf / 2 ^ bits) % 256
				chunk[#chunk + 1] = string.char(byte)
				buf = buf % 2 ^ bits
				if #chunk >= 8192 then
					out[#out + 1] = table.concat(chunk)
					chunk = {}
				end
			end
		end
	end
	out[#out + 1] = table.concat(chunk)
	return table.concat(out)
end

local function applyKeystream(data, seed)
	local state = seed
	if state == 0 then
		state = 0x9E3779B9
	end
	local out = {}
	local n = #data
	local i = 1
	while i <= n do
		local j = math.min(i + 2047, n)
		local bytes = { string.byte(data, i, j) }
		for k = 1, #bytes do
			if (k - 1) % 4 == 0 then
				state = xorshift32(state)
			end
			local shift = ((k - 1) % 4) * 8
			local ks = math.floor(state / 2 ^ shift) % 256
			bytes[k] = bxor(bytes[k], ks)
		end
		out[#out + 1] = string.char(table.unpack(bytes))
		i = j + 1
	end
	return table.concat(out)
end

-- ---------------------------------------------------------------------------
-- Redeem
-- ---------------------------------------------------------------------------

local ERRORS = {
	invalid_key = "Key tidak valid.",
	expired = "Key sudah kedaluwarsa.",
	revoked = "Key sudah dicabut.",
	hwid_mismatch = "Key sudah terikat ke perangkat lain. Minta reset HWID ke admin.",
	rate_limited = "Terlalu banyak percobaan. Tunggu beberapa menit.",
	no_payload = "Script belum tersedia di server. Coba lagi nanti.",
	bad_request = "Permintaan tidak valid.",
}

local function redeem(key)
	local res, reqErr = httpRequest({
		Url = CONFIG.API_BASE .. "/v1/redeem",
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json" },
		Body = HttpService:JSONEncode({
			key = key,
			hwid = getHWID(),
			userId = player.UserId,
			placeId = game.PlaceId,
		}),
	})
	if not res then
		return nil, "Gagal menghubungi server: " .. tostring(reqErr)
	end
	local body = res.Body or res.body or ""
	local ok, data = pcall(HttpService.JSONDecode, HttpService, body)
	if not ok or type(data) ~= "table" then
		return nil, "Respons server tidak valid."
	end
	if not data.ok then
		return nil, ERRORS[data.error] or ("Error: " .. tostring(data.error))
	end
	-- Session expiry (with generous clock-skew grace; server already gated issue).
	if type(data.exp) == "number" and os.time() > data.exp + 600 then
		return nil, "Sesi kedaluwarsa, coba lagi."
	end
	local seed = bxor(data.maskedSeed, maskHash(key .. "\0" .. getHWID() .. "\0" .. data.nonce))
	local plain = applyKeystream(b64decode(data.data), seed)
	return plain, data.version
end

-- ---------------------------------------------------------------------------
-- Key panel (simple, mobile-friendly)
-- ---------------------------------------------------------------------------

local guiParent
do
	local ok, hui = pcall(gethui)
	if ok and hui then
		guiParent = hui
	else
		guiParent = player:WaitForChild("PlayerGui")
	end
end

local gui = Instance.new("ScreenGui")
gui.Name = "ulqi_key_panel"
gui.ResetOnSpawn = false
gui.Parent = guiParent

local frame = Instance.new("Frame")
frame.AnchorPoint = Vector2.new(0.5, 0.5)
frame.Position = UDim2.fromScale(0.5, 0.5)
frame.Size = UDim2.fromOffset(320, 200)
frame.BackgroundColor3 = Color3.fromRGB(18, 18, 24)
frame.BorderSizePixel = 0
frame.Parent = gui
Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 12)

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, 0, 0, 44)
title.BackgroundTransparency = 1
title.Font = Enum.Font.GothamBold
title.TextSize = 24
title.TextColor3 = Color3.fromRGB(255, 255, 255)
title.Text = CONFIG.TITLE
title.Parent = frame

local box = Instance.new("TextBox")
box.Position = UDim2.new(0, 16, 0, 56)
box.Size = UDim2.new(1, -32, 0, 42)
box.BackgroundColor3 = Color3.fromRGB(30, 30, 40)
box.BorderSizePixel = 0
box.Font = Enum.Font.Gotham
box.TextSize = 15
box.TextColor3 = Color3.fromRGB(255, 255, 255)
box.PlaceholderText = "Masukkan key (ULQI-XXXX-XXXX-XXXX-XXXX)"
box.Text = readSavedKey()
box.ClearTextOnFocus = false
box.Parent = frame
Instance.new("UICorner", box).CornerRadius = UDim.new(0, 8)

local status = Instance.new("TextLabel")
status.Position = UDim2.new(0, 16, 0, 104)
status.Size = UDim2.new(1, -32, 0, 36)
status.BackgroundTransparency = 1
status.Font = Enum.Font.Gotham
status.TextSize = 13
status.TextWrapped = true
status.TextColor3 = Color3.fromRGB(180, 180, 200)
status.Text = ""
status.Parent = frame

local button = Instance.new("TextButton")
button.Position = UDim2.new(0, 16, 1, -52)
button.Size = UDim2.new(1, -32, 0, 38)
button.BackgroundColor3 = Color3.fromRGB(90, 70, 220)
button.BorderSizePixel = 0
button.Font = Enum.Font.GothamBold
button.TextSize = 16
button.TextColor3 = Color3.fromRGB(255, 255, 255)
button.Text = "Jalankan"
button.Parent = frame
Instance.new("UICorner", button).CornerRadius = UDim.new(0, 8)

local busy = false
local function attempt()
	if busy then
		return
	end
	local key = (box.Text:gsub("%s+", "")):upper()
	if #key == 0 then
		status.Text = "Isi key dulu."
		return
	end
	busy = true
	button.Text = "Memvalidasi..."
	status.Text = ""
	task.spawn(function()
		local plain, info = redeem(key)
		if not plain then
			busy = false
			button.Text = "Jalankan"
			status.Text = info
			return
		end
		saveKey(key)
		status.Text = "Berhasil, memuat script" .. (info and (" v" .. info) or "") .. "..."
		local chunk, loadErr = loadstring(plain)
		if not chunk then
			busy = false
			button.Text = "Jalankan"
			status.Text = "Script gagal dimuat: " .. tostring(loadErr)
			return
		end
		gui:Destroy()
		local ok, runErr = pcall(chunk)
		if not ok then
			warn("[ulqi] script error:", runErr)
		end
	end)
end

button.MouseButton1Click:Connect(attempt)

-- Auto-attempt when a saved key exists.
if #box.Text > 0 then
	attempt()
end
