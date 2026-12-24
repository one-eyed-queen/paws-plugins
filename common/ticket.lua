-- name: ticket
-- author: one-eyed-queen
-- version: 2026.12.24
-- desc: ownership ticket for apps whose own request fails

Ticket = Ticket or {}
if Ticket.setup then return end
Ticket.setup = true

local ffi = require("ffi")
ffi.cdef[[
void* malloc(int);
void free(void*);
void* place_lua_hook(const int, const void*);
typedef uint32_t(*GetTicket_t)(void*, uint32_t, uint8_t*, uint32_t, uint32_t*, uint32_t*, uint32_t*, uint32_t*);
]]

local userMap = VFTableInfo_t("14IClientUserMap", "GetAppOwnershipTicketExtendedData")
if not userMap:init() then log.warn("ticket: IClientUserMap not found"); return end
local userTable = VFTableInfo_t("5CUser", "GetAppOwnershipTicketExtendedData", userMap.index, 0)
if not userTable:init() then log.warn("ticket: CUser not found"); return end

Ticket.withLock = function(fallback, action)
	local ok, mutex = pcall(LuaMutex)
	if not ok then return fallback() end
	local done, value = pcall(action)
	if not done then value = fallback() end
	pcall(function() mutex:unlock() end)
	return value
end

Ticket.onGetTicket = ffi.cast("GetTicket_t", function(user, app, ticket, capacity, appOffset, steamIdOffset, signatureOffset, signatureSize)
	local written = 0
	return Ticket.withLock(function() return written end, function()
		written = Ticket.getTicket(user, app, ticket, capacity, appOffset, steamIdOffset, signatureOffset, signatureSize)
		if written > 0 then return written end
		local size = Ticket.getTicket(user, 7, ticket, capacity, appOffset, steamIdOffset, signatureOffset, signatureSize)
		if size <= 0 or size > 0x10000 or size + 5 > capacity then return written end
		local at = tonumber(signatureOffset[0]) or 0
		if at < 0 or at > size + 1 then return written end
		local bytes = {}
		for i = 0, size do bytes[i] = ticket[i] end
		local appBox = ffi.cast("uint32_t*", ffi.C.malloc(4))
		if appBox == nil then return written end
		appBox[0] = app
		local appBytes = ffi.cast("uint8_t*", appBox)
		for i = 3, 0, -1 do bytes[at + i + 4] = bytes[at + i] end
		for i = 0, 3 do bytes[at + i] = appBytes[i] end
		ffi.C.free(appBox)
		for i = 0, size + 4 do ticket[i] = bytes[i] end
		appOffset[0] = signatureOffset[0]
		signatureOffset[0] = signatureOffset[0] + 4
		return size + 4
	end)
end)

Ticket.hook = LuaHook("GetTicket", userTable.ptr)
Ticket.getTicket = ffi.cast("GetTicket_t", ffi.C.place_lua_hook(Ticket.hook.index, Ticket.onGetTicket))
log.notify("ticket: loaded")
