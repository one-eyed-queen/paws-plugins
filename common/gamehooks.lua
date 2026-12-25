-- name: gamehooks
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: runs your own script when a game starts and stops

-- ~/.config/SLSsteam/gamehooks.sh gets three arguments: start or stop, the appid, the game's name

Events = Events or { handlers = {} }
if GameHooks then return end
GameHooks = {}

local function call(event, game)
	local script = Events.dir .. "/gamehooks.sh"
	if Events.read(script) then Events.run("bash", script, event, game.id, game.name) end
end

GameHooks.started = function(game) call("start", game) end
GameHooks.stopped = function(game) call("stop", game) end

Events.handlers[#Events.handlers + 1] = GameHooks
