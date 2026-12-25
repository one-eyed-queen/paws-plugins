-- name: downloaddone
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: tells you when a download finished, and can put the pc to sleep after the last one

-- `DownloadDone: sleep` in config.yaml turns the sleep on

Events = Events or { handlers = {} }
if DownloadDone then return end
DownloadDone = { active = {} }

local GRACE = 60 -- seconds between the last download and sleep

-- steam writes every step of a download to this log. only what's added while steam runs counts
local function newLines()
	local file = io.open(Events.home .. "/.steam/steam/logs/content_log.txt", "rb")
	if not file then return "" end
	local size = file:seek("end")
	local from = DownloadDone.position or size
	if from > size then from = 0 end
	file:seek("set", from)
	-- a line steam is still writing waits for the next round
	local text = (file:read("*a") or ""):match("^.*\n") or ""
	file:close()
	DownloadDone.position = from + #text
	return text
end

DownloadDone.tick = function(now)
	local finished = {}
	for line in newLines():gmatch("[^\r\n]+") do
		local app, state = line:match("AppID (%d+) state changed : (.*)")
		if app then
			local busy = state:find("Update Queued") or state:find("Update Running") or state:find("Update Started")
			DownloadDone.active[app] = busy and not state:find("(Suspended)", 1, true) and true or nil
		end
		app = tonumber(line:match("AppID (%d+) finished update"))
		if app then finished[#finished + 1] = not Events.isHidden(app) and Events.nameOf(app) or "a game" end
	end
	if #finished > 0 then
		log.notify("finished downloading " .. table.concat(finished, ", "))
		DownloadDone.sleepAt = Events.setting("DownloadDone") == "sleep" and now + GRACE or nil
	end
	if not DownloadDone.sleepAt then return end
	if next(Events.games) then
		DownloadDone.sleepAt = nil
	elseif next(DownloadDone.active) then
		DownloadDone.sleepAt, DownloadDone.told = now + GRACE, false
	elseif now >= DownloadDone.sleepAt then
		DownloadDone.sleepAt = nil
		Events.run("systemctl", "suspend")
	elseif not DownloadDone.told then
		DownloadDone.told = true
		log.notify("downloads are done, going to sleep in a minute. start a game to stay awake")
	end
	if not DownloadDone.sleepAt then DownloadDone.told = false end
end

Events.handlers[#Events.handlers + 1] = DownloadDone
