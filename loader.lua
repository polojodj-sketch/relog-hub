--[[
	mystrix loader — no key
	paste in executor:
	  loadstring(game:HttpGet("https://raw.githubusercontent.com/ummarxfarooq/mystrix-hub/refs/heads/main/loader.lua"))()

	change REPO / BRANCH / TARGET below to match your repo.
	the actual script lives in relog.lua so only this line is visible in the executor.
]]

local REPO = "polojodj-sketch/relog-hub"
local BRANCH = "main"
local TARGET = "relog.lua"
local MARKER = "relog — ROB RUSH executor script"

if getgenv and getgenv().relogLoaded then
	print("[relog] already loaded")
	return
end

local function notify(text)
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", {
			Title = "relog",
			Text = text,
			Duration = 4,
		})
	end)
	print("[relog] " .. text)
end

local stamp = os.time()
local urls = {
	("https://raw.githubusercontent.com/%s/%s/%s?t=%d"):format(REPO, BRANCH, TARGET, stamp),
	("https://raw.githubusercontent.com/%s/refs/heads/%s/%s?t=%d"):format(REPO, BRANCH, TARGET, stamp),
	("https://cdn.jsdelivr.net/gh/%s@%s/%s?t=%d"):format(REPO, BRANCH, TARGET, stamp),
}

local function fetch(url)
	local ok, body = pcall(function()
		return game:HttpGet(url)
	end)
	if ok and type(body) == "string" and #body > 200 then
		return body
	end
	if syn and syn.request then
		local ok3, res = pcall(syn.request, { Url = url, Method = "GET" })
		if ok3 and type(res) == "table" and type(res.Body) == "string" and #res.Body > 200 then
			return res.Body
		end
	end
	local env = getfenv and getfenv() or nil
	local httpGet = env and rawget(env, "HttpGet") or nil
	if httpGet then
		local ok2, body2 = pcall(httpGet, url)
		if ok2 and type(body2) == "string" and #body2 > 200 then
			return body2
		end
	end
	return nil
end

local src = nil
for _, url in ipairs(urls) do
	src = fetch(url)
	if src and src:find(MARKER, 1, true) then
		break
	end
	src = nil
end

if not src then
	notify("failed to download (raw/jsdelivr unreachable)")
	return
end

local chunk, compileErr = loadstring(src, "relog")
if not chunk then
	notify("compile error: " .. tostring(compileErr))
	return
end

local ok, runErr = pcall(chunk)
if not ok then
	notify("runtime error: " .. tostring(runErr))
	return
end

if getgenv then
	getgenv().relogLoaded = true
end
