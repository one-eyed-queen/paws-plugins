-- name: breaktime
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: reminds you to take a break every 2 hours of playing

-- `BreakHours: 1.5` in config.yaml changes how often

Events = Events or { handlers = {} }
if BreakTime then return end
BreakTime = {}

local PAUSE = 600 -- this long without a game counts as a break

BreakTime.started = function(game)
	if not BreakTime.since or (BreakTime.stoppedAt and game.started - BreakTime.stoppedAt >= PAUSE) then
		BreakTime.since, BreakTime.told = game.started, 0
	end
	BreakTime.stoppedAt = nil
end

BreakTime.stopped = function()
	if not next(Events.games) then BreakTime.stoppedAt = os.time() end
end

BreakTime.tick = function(now)
	if not next(Events.games) then return end
	local every = tonumber(Events.setting("BreakHours")) or 2
	if every <= 0 then return end
	local hours = (now - BreakTime.since) / 3600
	local due = math.floor(hours / every)
	if due <= BreakTime.told then return end
	BreakTime.told = due
	log.notify(string.format("you've been playing for %.4g hours, time for a break", due * every))
end

Events.handlers[#Events.handlers + 1] = BreakTime
