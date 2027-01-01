-- CarrotClock: puts Carrot on a Stick on when you mount, puts your trinket
-- back when you get off, and times how much riding it has saved you.
--
-- Time saved: the carrot adds 3% of base run speed (7 yd/s) to mount speed,
-- additive with the mount's own bonus, so it is worth BONUS yd/s. Every
-- tick spent riding at speed s with it on covers ground that would have
-- taken s / (s - BONUS) as long without it; the difference is the saving.
-- Speed comes from GetUnitSpeed, so stopping, walking and slows count right
-- (when the client hides it as a secret value, from distance moved instead).
--
-- Gear can't change in combat; a swap then waits for combat to end.
--
-- Totals are SavedVariables, so WoW writes them out on logout, /reload and a
-- normal exit. A crash or a killed game loses whatever was ridden since the
-- last of those.

local CARROT = 11122
local RUN_SPEED = 7
local BONUS = RUN_SPEED * 0.03
local MAX_SPEED = 60 -- yd/s; well past the fastest mount
local TICK = 0.25
local RETRY = 1.5 -- seconds between swap attempts while one is pending

-- Forever runs the modern client, where these item calls live in C_Item
-- (the old globals are gone); fall back to the globals elsewhere.
local C = C_Item or {}
local EquipItem = C.EquipItemByName or EquipItemByName
local GetItemSpell = C.GetItemSpell or GetItemSpell
local function GetItemCount(item)
	return (C.GetItemCount or _G.GetItemCount)(item) or 0
end

local db, char
local session = { saved = 0, ridden = 0, yards = 0 }
local ride -- the current ride's numbers, while mounted
local lastTry, lastTick = 0, 0
local warnedNoCarrot = false

local function say(text)
	DEFAULT_CHAT_FRAME:AddMessage("|cffff9933CarrotClock|r: " .. text)
end

local function fmtTime(sec)
	if sec < 60 then
		return string.format("%.1fs", sec)
	end
	local h, m, s = math.floor(sec / 3600), math.floor(sec % 3600 / 60), math.floor(sec % 60)
	if h > 0 then
		return string.format("%dh %dm %ds", h, m, s)
	end
	return string.format("%dm %ds", m, s)
end

local function fmtYards(y)
	local n = math.floor(y + 0.5)
	return (BreakUpLargeNumbers and BreakUpLargeNumbers(n) or tostring(n)) .. " yds"
end

local function newTotals()
	return { saved = 0, ridden = 0, yards = 0 }
end

-- Trinket slot the carrot is in, or nil.
local function wearing()
	for _, slot in ipairs({ 13, 14 }) do
		if GetInventoryItemID("player", slot) == CARROT then
			return slot
		end
	end
end

local function riding()
	return IsMounted() and not UnitOnTaxi("player")
end

local function busy()
	return InCombatLockdown() or UnitAffectingCombat("player") or UnitIsDeadOrGhost("player") or GetCursorInfo()
end

-- Which trinket gives way: an empty slot, else a passive trinket (worth
-- nothing on a mount), else one whose use is on cooldown, else slot 14.
local function pickSlot()
	if char.slot then
		return char.slot
	end
	local best, bestScore = 14, 0
	for _, slot in ipairs({ 14, 13 }) do
		local id = GetInventoryItemID("player", slot)
		local score = 1
		if not id then
			score = 4
		elseif not GetItemSpell(id) then
			score = 3
		else
			local start, duration = GetInventoryItemCooldown("player", slot)
			if start and start > 0 and duration > 1.5 then
				score = 2
			end
		end
		if score > bestScore then
			best, bestScore = slot, score
		end
	end
	return best
end

local function putInBag()
	local freeSlots = (C_Container and C_Container.GetContainerNumFreeSlots) or GetContainerNumFreeSlots
	local toInv = (C_Container and C_Container.ContainerIDToInventoryID) or ContainerIDToInventoryID
	for bag = 0, 4 do
		local free, family = freeSlots(bag)
		if free and free > 0 and (family == nil or family == 0) then
			if bag == 0 then
				PutItemInBackpack()
			else
				PutItemInBag(toInv(bag))
			end
			return true
		end
	end
end

local function putOn()
	local slot = pickSlot()
	char.prev = { slot = slot, item = GetInventoryItemID("player", slot) or false }
	EquipItem(CARROT, slot)
end

local function takeOff()
	local prev = char.prev
	if GetInventoryItemID("player", prev.slot) ~= CARROT then
		char.prev = nil -- it's off (or was moved by hand): done
		return
	end
	if prev.item then
		if GetItemCount(prev.item) > 0 then
			EquipItem(prev.item, prev.slot)
		else
			say("your old trinket isn't in your bags any more, leaving the carrot on")
			char.prev = nil
		end
	else
		PickupInventoryItem(prev.slot)
		if not putInBag() then
			ClearCursor()
			say("bags are full, leaving the carrot on")
			char.prev = nil
		end
	end
end

local function swap()
	if not char or busy() then
		return
	end
	local now = GetTime()
	if now - lastTry < RETRY then
		return
	end
	local want = db.enabled and riding()
	if want and not wearing() then
		if GetItemCount(CARROT) > 0 then
			lastTry = now
			putOn()
		elseif not warnedNoCarrot then
			warnedNoCarrot = true
			say("no Carrot on a Stick in your bags")
		end
	elseif not want and char.prev then
		lastTry = now
		takeOff()
	end
end

local function add(t, saved, dt, yards)
	t.saved = t.saved + saved
	t.ridden = t.ridden + dt
	t.yards = t.yards + yards
end

local function endRide()
	if ride and not db.quiet and ride.saved >= 0.5 then
		say(string.format("ride over: %s on the carrot saved %s", fmtTime(ride.ridden), fmtTime(ride.saved)))
	end
	ride = nil
end

-- The client can hand addons a "secret" value in place of a number (a
-- Blizzard restriction): it can't be compared or used in maths, and trying
-- raises a Lua error. GetUnitSpeed returns one at times, so a secret speed
-- falls back to the distance moved since the last tick, and a secret
-- position too skips the tick: better a few seconds untallied than a guess.
local issecret = _G.issecretvalue or function()
	return false
end
local lastX, lastY, lastMap

local function readable(...)
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if v == nil or issecret(v) then
			return false
		end
	end
	return true
end

local function currentSpeed(dt)
	local y, x, _, map
	if UnitPosition then
		y, x, _, map = UnitPosition("player")
	end
	local px, py, pmap = lastX, lastY, lastMap
	if readable(x, y, map) then
		lastX, lastY, lastMap = x, y, map
	else
		lastX, lastY, lastMap = nil, nil, nil
	end
	local speed = GetUnitSpeed("player")
	if readable(speed) then
		return speed
	end
	if lastX and px and pmap == lastMap and dt > 0 then
		local dx, dy = lastX - px, lastY - py
		local moved = math.sqrt(dx * dx + dy * dy) / dt
		if moved < MAX_SPEED then -- faster than any mount: a teleport, not a ride
			return moved
		end
	end
end

local function clock(dt)
	if not riding() then
		lastX = nil
		endRide()
		return
	end
	ride = ride or newTotals()
	if not wearing() then
		lastX = nil
		return
	end
	local speed = currentSpeed(dt)
	if not speed or speed <= RUN_SPEED then
		return -- standing, walking or slowed: no mount speed to speak of
	end
	local saved = dt * BONUS / (speed - BONUS)
	local yards = speed * dt
	for _, t in ipairs({ ride, session, char.total, db.total }) do
		add(t, saved, dt, yards)
	end
end

local function line(label, t)
	return string.format(
		"  %s: saved |cffffff00%s|r over %s riding (%s)",
		label,
		fmtTime(t.saved),
		fmtTime(t.ridden),
		fmtYards(t.yards)
	)
end

local function status()
	say(string.format(
		"%s, slot %s%s",
		db.enabled and "|cff00ff00on|r" or "|cffff0000off|r",
		char.slot and tostring(char.slot) or "auto",
		db.quiet and ", quiet" or ""
	))
	-- The all-time totals are the saved ones; lead with them so a fresh login
	-- doesn't look like a reset.
	DEFAULT_CHAT_FRAME:AddMessage(line("All time, all characters", db.total))
	DEFAULT_CHAT_FRAME:AddMessage(line("All time, " .. UnitName("player"), char.total))
	DEFAULT_CHAT_FRAME:AddMessage(line("Since login", session))
	if ride then
		DEFAULT_CHAT_FRAME:AddMessage(line("This ride", ride))
	end
end

local function help()
	say("commands")
	DEFAULT_CHAT_FRAME:AddMessage("  /carrot - time saved so far")
	DEFAULT_CHAT_FRAME:AddMessage("  /carrot on | off - swap on mount, or don't")
	DEFAULT_CHAT_FRAME:AddMessage("  /carrot slot 13 | 14 | auto - which trinket gives way")
	DEFAULT_CHAT_FRAME:AddMessage("  /carrot quiet - toggle the end-of-ride message")
	DEFAULT_CHAT_FRAME:AddMessage("  /carrot reset - zero this character's and the account totals")
end

SLASH_CARROTCLOCK1 = "/carrot"
SLASH_CARROTCLOCK2 = "/carrotclock"
SlashCmdList.CARROTCLOCK = function(input)
	local cmd, arg = strtrim(input or ""):lower():match("^(%S*)%s*(.-)$")
	if cmd == "" then
		status()
	elseif cmd == "on" or cmd == "off" then
		db.enabled = cmd == "on"
		lastTry = 0
		say(db.enabled and "on" or "off")
		swap()
	elseif cmd == "slot" and (arg == "13" or arg == "14" or arg == "auto") then
		char.slot = tonumber(arg)
		say("slot " .. arg)
	elseif cmd == "quiet" then
		db.quiet = not db.quiet
		say(db.quiet and "end-of-ride message off" or "end-of-ride message on")
	elseif cmd == "reset" then
		char.total, db.total = newTotals(), newTotals()
		session = newTotals()
		say("totals reset")
	else
		help()
	end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_MOUNT_DISPLAY_CHANGED")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function(_, event, name)
	if event == "ADDON_LOADED" then
		if name ~= "CarrotClock" then
			return
		end
		CarrotClockDB = CarrotClockDB or {}
		CarrotClockChar = CarrotClockChar or {}
		db, char = CarrotClockDB, CarrotClockChar
		if db.enabled == nil then
			db.enabled = true
		end
		db.total = db.total or newTotals()
		char.total = char.total or newTotals()
	elseif event == "PLAYER_LOGIN" then
		lastTick = GetTime()
		if not db.quiet and db.total.saved >= 0.5 then
			say(string.format(
				"%s saved so far (%s on this character). /carrot for more",
				fmtTime(db.total.saved),
				fmtTime(char.total.saved)
			))
		end
		C_Timer.NewTicker(TICK, function()
			local now = GetTime()
			-- Cap the step so a loading screen or a hitch isn't counted as riding.
			clock(math.min(now - lastTick, 1))
			lastTick = now
			swap()
		end)
	else
		-- Mounted, dismounted, left combat or zoned: try a swap right away.
		lastTry = 0
		swap()
	end
end)
