-- WritBroker: plans Craftsman's Writs (to a rep target) and Merchant's Favor
-- crates (to a Favor target) at what buying them really costs, then buys the
-- list at the auction house, a click per purchase.
--
-- "Really costs": every unit is bought cheapest first up the auction house's
-- listings, from a full copy of them (Depth.lua), and a plan is priced as one
-- shopping trip, so ten writs that each want 20 Copper Bars don't all get the
-- cheapest 20. What's in your bags (and bought, still in the mail) is used
-- first, for free.
--
-- WritPath stays installed: its writ and crate lists (WritPath_Writs,
-- WritPath_Crates), its rep-with-bonuses and level checks, and its route and
-- guide arrow (the Route button) are used from it, not copied.
--
-- Files: Core (this: shared helpers, saved data, recipes), Depth (market
-- depth), Plan (the two planners), Buyer (the AH panel), UI (/wb window).

local ADDON, WB = ...
_G.WritBroker = WB

local fmt, floor = string.format, math.floor
WB.fmt = fmt

-- ---------------------------------------------------------------------------
-- Text
-- ---------------------------------------------------------------------------

local COLORS = {
	gold = "ffffd100", white = "ffffffff", grey = "ffaaaaaa", green = "ff20ff20",
	red = "ffff5050", orange = "ffff9933", blue = "ff4fc3f7",
}
function WB.col(c, s) return "|c" .. (COLORS[c] or c) .. tostring(s) .. "|r" end
local col = WB.col

function WB.Print(msg)
	DEFAULT_CHAT_FRAME:AddMessage(col("blue", "WritBroker") .. ": " .. msg)
end

-- 12g 34s / 56s 7c / 8c
function WB.Coins(c)
	if not c then return "?" end
	c = floor(math.abs(c) + 0.5)
	local g, s, cp = floor(c / 10000), floor(c % 10000 / 100), c % 100
	if g > 0 then return s > 0 and fmt("%dg %02ds", g, s) or fmt("%dg", g) end
	if s > 0 then return cp > 0 and fmt("%ds %02dc", s, cp) or fmt("%ds", s) end
	return fmt("%dc", cp)
end

function WB.ItemName(id)
	if not id then return "?" end
	local n = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
	if not n and GetItemInfo then n = GetItemInfo(id) end
	if not n and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
	return n or ("item " .. id)
end

function WB.Ago(t)
	if not t then return "never" end
	local s = time() - t
	if s < 90 then return "just now" end
	if s < 5400 then return fmt("%d min ago", floor(s / 60 + 0.5)) end
	if s < 129600 then return fmt("%d h ago", floor(s / 3600 + 0.5)) end
	return fmt("%d days ago", floor(s / 86400 + 0.5))
end

-- ---------------------------------------------------------------------------
-- What you have: bags, plus what was bought and is still in the mail
-- ---------------------------------------------------------------------------

function WB.Have(id)
	if WritPath_Owned then return WritPath_Owned(id) or 0 end
	if WritPath_BagCount then return WritPath_BagCount(id) or 0 end
	return (C_Item and C_Item.GetItemCount and C_Item.GetItemCount(id)) or 0
end

-- ---------------------------------------------------------------------------
-- Writs and their rewards
-- ---------------------------------------------------------------------------

WB.TIERS = { "Journeyman", "Expert", "Artisan" }
local POUCH_MAX = { Journeyman = 10000, Expert = 25000, Artisan = 60000 } -- "up to" 1g / 2g 50s / 6g
-- Coin Pouches before this changed with the writ patch; only later ones count
local POUCH_SINCE = 1796774400 -- 2026-12-09 00:00 UTC

function WB.Done(q)
	return C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(q) or false
end

-- the writs left to do (each writ once, ever) that you're high enough for:
-- { id = writ item, w = WritPath's entry, rep = with your bonuses }
function WB.WritsLeft()
	local out = {}
	for id, w in pairs(WritPath_Writs or {}) do
		if w.q and w.req and not WB.Done(w.q) and not (WritPath_TooLow and WritPath_TooLow(w.tier)) then
			local rep = WritPath_RepFor and WritPath_RepFor(w.tier)
			if rep then out[#out + 1] = { id = id, w = w, rep = rep } end
		end
	end
	table.sort(out, function(a, b) return a.id < b.id end)
	return out
end

-- the gold a writ's Coin Pouch pays: the average of those WritPath has logged
-- since the patch, else the patch notes' maximum. Also how many it's from.
local pouchCache, pouchAt = {}, -100
function WB.Pouch(tier)
	if GetTime() - pouchAt > 60 then wipe(pouchCache); pouchAt = GetTime() end
	if pouchCache[tier] then return pouchCache[tier][1], pouchCache[tier][2] end
	local log = type(WritPathMoney) == "table" and WritPathMoney.log
	local sum, n = 0, 0
	if type(log) == "table" then
		for _, e in ipairs(log) do
			if e.tier == tier and e.paid and not e.est and (e.t or 0) >= POUCH_SINCE then
				sum, n = sum + e.paid + (e.questMoney or 0), n + 1
			end
		end
	end
	local v = n > 0 and sum / n or (POUCH_MAX[tier] or 0)
	pouchCache[tier] = { v, n }
	return v, n
end

-- ---------------------------------------------------------------------------
-- Recipes: what a writ's item is made from, for the ones you know
-- ---------------------------------------------------------------------------

-- vendor prices of common reagents that aren't bought on the auction house
-- (from Inri's WritMaster, MIT licence)
WB.VENDOR = {
	[2320] = 10, [2321] = 100, [4291] = 300, [8343] = 400, [14341] = 500,     -- threads
	[3371] = 4, [3372] = 40, [8925] = 200, [18256] = 2000,                    -- vials
	[2880] = 100, [3466] = 200, [4289] = 50, [2324] = 25, [3857] = 500,       -- flux, salt, bleach, coal
	[6260] = 50, [2604] = 50, [4340] = 35, [2325] = 250, [6261] = 1000,       -- dyes
	[4342] = 2500, [4341] = 500, [2605] = 100, [10290] = 2500,
	[159] = 5, [17038] = 1000,
}

local writItems -- [item a writ asks for] = true
local function WritItems()
	if writItems then return writItems end
	writItems = {}
	for _, w in pairs(WritPath_Writs or {}) do
		if w.req then writItems[w.req] = true end
	end
	return writItems
end

-- the recipe for an item, when this character knows it: made per craft, { {reagent, count}, ... }
function WB.Recipe(id)
	if not (WB.char and WB.char.known[id]) then return nil end
	local r = WB.db.recipes[id]
	if r and r[2] and r[2][1] then return r[1] or 1, r[2] end
end

local function ScanTradeSkill()
	local want, found = WritItems(), 0
	local recipes, known = WB.db.recipes, WB.char.known
	if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeSchematic then
		local ok, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
		if ok and type(ids) == "table" and #ids > 0 then
			for _, rid in ipairs(ids) do
				local okS, sch = pcall(C_TradeSkillUI.GetRecipeSchematic, rid, false)
				local out = okS and type(sch) == "table" and sch.outputItemID
				if out and want[out] then
					local reagents = {}
					for _, slot in ipairs(sch.reagentSlotSchematics or {}) do
						local first = slot.reagents and slot.reagents[1]
						local basic = slot.reagentType == nil or slot.reagentType == 1
						if basic and first and first.itemID then
							reagents[#reagents + 1] = { first.itemID, slot.quantityRequired or 1 }
						end
					end
					recipes[out] = { sch.quantityMin or 1, reagents }
					local okI, info = pcall(C_TradeSkillUI.GetRecipeInfo, rid)
					if okI and type(info) == "table" and info.learned then
						known[out] = true
						found = found + 1
					end
				end
			end
			return found
		end
	end
	if GetNumTradeSkills and GetTradeSkillItemLink then
		for i = 1, (GetNumTradeSkills() or 0) do
			local _, kind = GetTradeSkillInfo(i)
			if kind ~= "header" and kind ~= "subheader" then
				local link = GetTradeSkillItemLink(i)
				local id = link and tonumber(link:match("item:(%d+)"))
				if id and want[id] then
					local reagents = {}
					for j = 1, (GetTradeSkillNumReagents(i) or 0) do
						local _, _, count = GetTradeSkillReagentInfo(i, j)
						local rl = GetTradeSkillReagentItemLink(i, j)
						local rid = rl and tonumber(rl:match("item:(%d+)"))
						if rid then reagents[#reagents + 1] = { rid, count or 1 } end
					end
					recipes[id] = { (GetTradeSkillNumMade and GetTradeSkillNumMade(i)) or 1, reagents }
					known[id] = true
					found = found + 1
				end
			end
		end
	end
	return found
end

-- WritMaster has already learned this character's recipes: take them over
local function ImportWritMaster()
	local adb, cdb = _G.InriWritMasterDB, _G.InriWritMasterCharDB
	local n = 0
	if type(adb) == "table" and type(adb.recipes) == "table" then
		for id, r in pairs(adb.recipes) do
			if WB.db.recipes[id] == nil and type(r) == "table" then WB.db.recipes[id] = r end
		end
	end
	if type(cdb) == "table" and type(cdb.known) == "table" then
		for id, v in pairs(cdb.known) do
			if v and not WB.char.known[id] then WB.char.known[id] = true; n = n + 1 end
		end
	end
	return n
end

-- ---------------------------------------------------------------------------
-- Saved data and events
-- ---------------------------------------------------------------------------

WB.callbacks = {}
function WB.On(name, fn) WB.callbacks[name] = WB.callbacks[name] or {}; table.insert(WB.callbacks[name], fn) end
function WB.Fire(name, ...)
	for _, fn in ipairs(WB.callbacks[name] or {}) do
		local ok, err = pcall(fn, ...)
		if not ok then geterrorhandler()(err) end
	end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("TRADE_SKILL_SHOW")
pcall(ev.RegisterEvent, ev, "TRADE_SKILL_LIST_UPDATE")
pcall(ev.RegisterEvent, ev, "TRADE_SKILL_UPDATE")
local scanQueued = false
ev:SetScript("OnEvent", function(_, event, a1)
	if event == "ADDON_LOADED" and a1 == ADDON then
		WritBrokerDB = WritBrokerDB or {}
		WritBrokerChar = WritBrokerChar or {}
		WB.db, WB.char = WritBrokerDB, WritBrokerChar
		WB.db.recipes = WB.db.recipes or {}
		WB.db.settings = WB.db.settings or {}
		local s = WB.db.settings
		if s.perk == nil then s.perk = 3 end     -- Performance Bonus rank: 5% a rank that a crate pays double
		if s.buffer == nil then s.buffer = 5 end -- % extra printed Favor so bad luck on the doubles doesn't leave you short
		WB.char.known = WB.char.known or {}
		WB.Fire("Loaded")
	elseif event == "PLAYER_LOGIN" then
		local n = ImportWritMaster()
		if n > 0 then WB.Print(fmt("Took %d recipes you know over from WritMaster.", n)) end
	elseif event:find("^TRADE_SKILL") and WB.char then
		if scanQueued then return end
		scanQueued = true
		C_Timer.After(0.5, function()
			scanQueued = false
			local before = 0
			for _ in pairs(WB.char.known) do before = before + 1 end
			local ok, n = pcall(ScanTradeSkill)
			local after = 0
			for _ in pairs(WB.char.known) do after = after + 1 end
			if ok and after > before then
				WB.Print(fmt("Learned %d writ recipes you know: plans now craft them when that's cheaper.", after - before))
			end
		end)
	end
end)
