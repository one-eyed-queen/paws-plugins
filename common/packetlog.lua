-- name: packetlog
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: for plugin authors, logs the shape of steam's messages without their content

-- cache/packetlog.txt, one line per message: time, < received or > sent, message number, service, bytes, fields.
-- a field is its number and type: v number, 4 and 8 fixed size, s12 text or nested message with 12 bytes

Events = Events or { handlers = {} }
if PacketLog then return end
PacketLog = {}

local ffi = require("ffi")

local LIMIT = 5 * 1024 * 1024 -- then the log moves to packetlog.old.txt
local TYPES = { [0] = "v", [1] = "8", [5] = "4" }

local function write(arrow, message)
	local p, service, fields = message.p, "-", {}
	Events.eachField(p, 8, message.body, function(field, wire, _, start, stop)
		if field == 12 and wire == 2 then service = ffi.string(p + start, stop - start) end
	end)
	local clean = Events.eachField(p, message.body, message.size, function(field, wire, _, start, stop)
		fields[#fields + 1] = field .. ":" .. (TYPES[wire] or "s" .. stop - start)
	end)
	if not PacketLog.file then
		PacketLog.file = io.open(Events.dir .. "/cache/packetlog.txt", "ab")
		if not PacketLog.file then return end
		PacketLog.file:setvbuf("line")
	end
	PacketLog.file:write(string.format("%d %s %d %s %d %s\n", os.time(), arrow, message.kind, service,
		message.size - message.body, clean and table.concat(fields, " ") or "not protobuf"))
	if PacketLog.file:seek("end") > LIMIT then
		PacketLog.file:close()
		PacketLog.file = nil
		os.rename(Events.dir .. "/cache/packetlog.txt", Events.dir .. "/cache/packetlog.old.txt")
	end
end

PacketLog.received = function(message) write("<", message) end
PacketLog.sent = function(message) write(">", message) end

Events.handlers[#Events.handlers + 1] = PacketLog
