-- AlchemyLedger: every WoW Forever alchemy recipe in one sortable list, with
-- what a craft costs, what it sells for after the AH cut, the profit, and
-- where the recipe comes from. /alch
--
-- It holds no data of its own:
--   * Recipes, reagents, trainers, recipe scrolls, vendors, quests and drops
--     come from Crafter's Journal (_G.CraftersJournal.Data), which is built
--     from the Forever client and QuestieDB and kept up to date by its author.
--   * Prices come from Goonberg Terminal's crafting engine
--     (GoonbergTerminal.Crafting:Evaluate: cheaper of vendor and AH for each
--     reagent, the market's AH cut, sold per day), so the numbers match /goon2.
--     Without Goonberg, Auctionator's last scan stands in (5% cut, no sales).
-- Unlike /goon2 it lists recipes you don't know yet, which is the point: what
-- is worth learning, and where to go to learn it.

local PROFESSION = "Alchemy"
local ALCHEMY_SPELL = 2259
local VISIBLE_ROWS = 20
local ROW_HEIGHT = 20

local floor, format = math.floor, string.format
local CItem = C_Item or {}

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function ItemInfo(id)
	local f = CItem.GetItemInfo or GetItemInfo
	if f then return f(id) end
end

local function ItemName(id)
	local name = ItemInfo(id)
	if not name and CItem.GetItemNameByID then name = CItem.GetItemNameByID(id) end
	if not name and CItem.RequestLoadItemDataByID then CItem.RequestLoadItemDataByID(id) end
	return name
end

local function ItemIcon(id)
	local f = CItem.GetItemIconByID or GetItemIcon
	return f and f(id) or 134400
end

-- 12g 34s / 5s 20c / 8c; color = a hex color for the whole string (profit)
local function Money(c, color)
	if not c then return "|cff808080?|r" end
	c = floor(c + 0.5)
	local neg = c < 0
	if neg then c = -c end
	local g, s, cp = floor(c / 10000), floor(c % 10000 / 100), c % 100
	local t
	if color then
		if g > 0 then t = s > 0 and format("%dg %ds", g, s) or format("%dg", g)
		elseif s > 0 then t = cp > 0 and format("%ds %dc", s, cp) or format("%ds", s)
		else t = format("%dc", cp) end
		return "|cff" .. color .. (neg and "-" or "") .. t .. "|r"
	end
	local G, S, C = "|cffffd700g|r", "|cffc7c7cfs|r", "|cffeda55fc|r"
	if g > 0 then t = s > 0 and format("%d%s %d%s", g, G, s, S) or format("%d%s", g, G)
	elseif s > 0 then t = cp > 0 and format("%d%s %d%s", s, S, cp, C) or format("%d%s", s, S)
	else t = format("%d%s", cp, C) end
	return (neg and "-" or "") .. t
end

local function CJData()
	local cj = _G.CraftersJournal
	return cj and cj.Data
end

local playerFaction -- "A" / "H"
local function Usable(fac)
	return fac == nil or fac == "" or fac == playerFaction
end

local function NPC(id)
	local D = CJData()
	return D and D.NPCs and D.NPCs[id]
end

local function ZoneName(mapID)
	local info = mapID and C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
	return info and info.name or "?"
end

-- "Name (Zone 41.8, 67.2)"
local function NPCText(id)
	local n = NPC(id)
	if not n then return "NPC " .. id end
	if n[4] then return format("%s (%s %.1f, %.1f)", n[1], ZoneName(n[3]), n[4] * 100, n[5] * 100) end
	return format("%s (%s)", n[1], ZoneName(n[3]))
end

local function Pin(id)
	local n = NPC(id)
	if n and n[3] and n[4] then return { map = n[3], x = n[4], y = n[5], name = n[1] } end
end

local function FactionName(id)
	if C_Reputation and C_Reputation.GetFactionDataByID then
		local d = C_Reputation.GetFactionDataByID(id)
		if d and d.name then return d.name end
	end
	if GetFactionInfoByID then
		local name = GetFactionInfoByID(id)
		if name then return name end
	end
	return "faction " .. id
end

local function Standing(level)
	return _G["FACTION_STANDING_LABEL" .. level] or ("rank " .. level)
end

local function IsKnown(spellID)
	if C_SpellBook and C_SpellBook.IsSpellKnown then
		local ok, known = pcall(C_SpellBook.IsSpellKnown, spellID)
		if ok and known then return true end
	end
	if IsPlayerSpell then
		local ok, known = pcall(IsPlayerSpell, spellID)
		if ok and known then return true end
	end
	-- Goonberg remembers what each profession window showed
	local G = _G.GoonbergTerminal
	if G and G.Crafting and G.Crafting.CharData then
		local ok, data = pcall(G.Crafting.CharData, G.Crafting)
		if ok and type(data) == "table" then
			for _, list in pairs(data) do
				if type(list) == "table" and list[spellID] then return true end
			end
		end
	end
	return false
end

local function AlchemySkill()
	if not (GetNumSkillLines and GetSkillLineInfo) then return nil end
	local want = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(ALCHEMY_SPELL))
		or (GetSpellInfo and GetSpellInfo(ALCHEMY_SPELL)) or PROFESSION
	local ok, n = pcall(GetNumSkillLines)
	if not ok then return nil end
	for i = 1, n or 0 do
		local name, header, _, rank = GetSkillLineInfo(i)
		if not header and (name == want or name == PROFESSION) then return rank end
	end
end

-- ---------------------------------------------------------------------------
-- Prices
-- ---------------------------------------------------------------------------

local function AuctionatorPrice(id)
	local api = Auctionator and Auctionator.API and Auctionator.API.v1
	if not (api and api.GetAuctionPriceByItemID) then return nil end
	local ok, p = pcall(api.GetAuctionPriceByItemID, "AlchemyLedger", id)
	return ok and p or nil
end

local function AHPrice(id)
	local G = _G.GoonbergTerminal
	if G and G.Price then
		local ok, p = pcall(G.Price, G, id)
		if ok and p and p > 0 then return p end
	end
	return AuctionatorPrice(id)
end

local function VendorPrice(id)
	local G = _G.GoonbergTerminal
	if G and G.Crafting and G.Crafting.VendorPrice then
		local ok, p = pcall(G.Crafting.VendorPrice, G.Crafting, id)
		if ok and p then return p end
	end
	local D = CJData()
	return D and D.VendorPrices and D.VendorPrices[id]
end

local function PriceSourceName()
	local G = _G.GoonbergTerminal
	if G and G.Crafting and G.Crafting.Evaluate then return "Goonberg Terminal" end
	if Auctionator and Auctionator.API then return "Auctionator" end
end

-- cost / sell / profit / margin / soldPerDay / reagents for one craft
local function Evaluate(rec)
	local res = { reagents = {} }
	local made = rec.out[2] or 1
	local G = _G.GoonbergTerminal
	if G and G.Crafting and G.Crafting.Evaluate then
		local flat = {}
		for _, r in ipairs(rec.r) do
			flat[#flat + 1] = r[1]
			flat[#flat + 1] = r[2]
		end
		local ok, e = pcall(G.Crafting.Evaluate, G.Crafting, { r = flat, o = rec.out[1], n = made })
		if ok and type(e) == "table" then
			res.via = "Goonberg"
			res.missing = e.missing or 0
			res.cost = res.missing == 0 and e.cost or nil
			res.sell = e.sell
			res.soldPerDay = e.soldPerDay
			for i, g in ipairs(e.reagents or {}) do
				res.reagents[i] = { id = g.id, qty = g.qty, price = g.price, src = g.how == "TSM" and "TSM" or g.src }
			end
		end
	end
	if not res.via then
		local cost, missing = 0, 0
		for i, r in ipairs(rec.r) do
			local v, ah = VendorPrice(r[1]), AuctionatorPrice(r[1])
			local p, src
			if v and (not ah or v <= ah) then p, src = v, "vendor" elseif ah then p, src = ah, "ah" end
			res.reagents[i] = { id = r[1], qty = r[2], price = p, src = src }
			if p then cost = cost + p * r[2] else missing = missing + 1 end
		end
		res.missing = missing
		res.cost = missing == 0 and cost or nil
		local unit = AuctionatorPrice(rec.out[1])
		if unit then res.sell = unit * made * 0.95 end
	end
	-- Bind on pickup: never on the AH, only worth what a vendor pays
	if rec.bop then
		local sellPrice = select(11, ItemInfo(rec.out[1]))
		res.sell = sellPrice and sellPrice > 0 and sellPrice * made or nil
		res.soldPerDay = nil
	end
	if res.cost and res.sell then
		res.profit = res.sell - res.cost
		if res.cost > 0 then res.margin = res.profit / res.cost * 100 end
	end
	return res
end

-- ---------------------------------------------------------------------------
-- Where a recipe comes from
-- ---------------------------------------------------------------------------

-- short text for the list, learn cost (copper or nil), tooltip lines, map pin
local function Describe(rec)
	local D = CJData()
	local lines = {}
	local function add(text, r, g, b) lines[#lines + 1] = { text, r or 1, g or 1, b or 1 } end

	if rec.basic then
		add("Learned when you take up Alchemy.")
		return "Starts known", 0, lines
	end

	if rec.fee or rec.trainer then
		local pin
		add(format("Alchemy trainer, from skill %d%s", rec.train or 0, rec.fee and (" for " .. Money(rec.fee)) or ""))
		if rec.tr then
			add("Only these trainers teach it:")
			for _, id in ipairs(rec.tr) do
				local n = NPC(id)
				if n and Usable(n[2]) then
					add("  " .. NPCText(id))
					pin = pin or Pin(id)
				end
			end
		end
		local unlock = rec.unlock and rec.unlock[playerFaction]
		if unlock and (unlock.name or unlock.q) then
			local giver = unlock.npc and NPC(unlock.npc)
			add(format("Needs the quest %s first%s", unlock.name or ("#" .. unlock.q), giver and (" (" .. giver[1] .. ")") or ""), 1, 0.82, 0)
		end
		if rec.trainer and not rec.fee then add("New in Forever: trainers teach it once it would be yellow.", 0.7, 0.7, 0.7) end
		return "Trainer", rec.fee, lines, pin
	end

	if not rec.scroll then
		add("No source on record.", 0.7, 0.7, 0.7)
		return "Unknown", nil, lines
	end

	local src = D and D.ItemSources and D.ItemSources[rec.scroll] or {}
	local short, cost, pin, costVia
	add("Recipe item: " .. (ItemName(rec.scroll) or ("item " .. rec.scroll)), 0.6, 0.8, 1)

	if rec.favor then
		short = "Merchant's Favor"
		add(format("Bought with %d Merchant's Favor at your faction's camp%s", rec.favor,
			rec.favorRep and (", needs " .. Standing(rec.favorRep)) or ""))
	end

	local vendors, others = {}, {}
	for _, id in ipairs(src.v or {}) do
		local n = NPC(id)
		if n and Usable(n[2]) then vendors[#vendors + 1] = id elseif n then others[#others + 1] = id end
	end
	if #vendors > 0 then
		local first = NPC(vendors[1])
		if not rec.favor then
			short = "Vendor: " .. first[1] .. (#vendors > 1 and format(" +%d", #vendors - 1) or "")
			cost = rec.scrollPrice
		end
		add(format("Sold by%s%s:", rec.scrollPrice and not rec.favor and (" (" .. Money(rec.scrollPrice) .. ")") or "",
			src.lim and ", limited stock" or ""))
		for i = 1, math.min(#vendors, 5) do add("  " .. NPCText(vendors[i])) end
		if #vendors > 5 then add(format("  and %d more", #vendors - 5)) end
		pin = Pin(vendors[1])
	elseif #others > 0 and not rec.favor then
		add("Only the other faction's vendors sell it (" .. NPC(others[1])[1] .. "): buy it on the AH.", 1, 0.5, 0.5)
		short = "Other faction (AH)"
	end

	for _, q in ipairs(src.q or {}) do
		local Q = D.Quests and D.Quests[q]
		if Q and Usable(Q[2]) then
			add(format("Quest: %s (level %d)", Q[1], Q[3] or 0))
			local giver = Q[4] and Q[4][1]
			if giver then
				add("  from " .. NPCText(giver))
				pin = pin or Pin(giver)
			end
			short = short or ("Quest: " .. Q[1])
		end
	end

	if src.d and #src.d > 0 then
		-- Any of these NPCs can be missing from the CraftersJournal data, the
		-- first one included: label and pin from the first one that's known.
		local names, first = {}, nil
		for i = 1, math.min(#src.d, 4) do
			local n = NPC(src.d[i])
			if n then
				names[#names + 1] = format("%s (%s)", n[1], ZoneName(n[3]))
				first = first or src.d[i]
			end
		end
		if first then
			add("Drops from: " .. table.concat(names, ", ") .. (#src.d > 4 and ", ..." or ""))
			short = short or ("Drop: " .. NPC(first)[1])
			pin = pin or Pin(first)
		end
	end
	if src.w then
		add(format("World drop (%d kinds of mob%s)", src.w, src.wl and format(", levels %d-%d", src.wl[1], src.wl[2]) or ""))
		short = short or (src.wl and format("World drop %d-%d", src.wl[1], src.wl[2]) or "World drop")
	end
	if src.o then
		add(format("Found in %d kinds of chest or object", src.o))
		short = short or "Chest"
	end
	if rec.rep then
		add(format("Needs %s with %s to learn", Standing(rec.rep[2]), FactionName(rec.rep[1])), 1, 0.5, 0.5)
	end

	local ah = AHPrice(rec.scroll)
	if ah then
		add("On the AH: " .. Money(ah))
		if not cost and not rec.favor then cost, costVia = ah, "ah" end
	end
	return short or (ah and "AH only" or "Unknown"), cost, lines, pin, costVia
end

-- ---------------------------------------------------------------------------
-- Rows
-- ---------------------------------------------------------------------------

local rows, shown = {}, {}
local sortKey, sortDesc = "profit", true
local filter = { text = "", profitable = false, hideKnown = false }
local skill

local function Build()
	wipe(rows)
	local D = CJData()
	local list = D and D[PROFESSION] and D[PROFESSION].recipes
	if not list then return false end
	playerFaction = UnitFactionGroup("player") == "Horde" and "H" or "A"
	skill = AlchemySkill()
	for id, rec in pairs(list) do
		if rec.out and rec.r and (not rec.faction or rec.faction == playerFaction) then
			local e = Evaluate(rec)
			local short, learnCost, lines, pin, learnVia = Describe(rec)
			rows[#rows + 1] = {
				id = id, rec = rec, name = rec.name, known = IsKnown(id), e = e,
				source = short, learnCost = learnCost, learnVia = learnVia, lines = lines, pin = pin,
			}
		end
	end
	return true
end

local function SortValue(row, key)
	if key == "name" then return row.name end
	if key == "skill" then return row.rec.train or 0 end
	if key == "source" then return row.source end
	if key == "learn" then return row.learnCost end
	if key == "spd" then return row.e.soldPerDay end
	return row.e[key]
end

local function Refilter()
	wipe(shown)
	local needle = filter.text:lower()
	for _, row in ipairs(rows) do
		local ok = true
		if filter.profitable and not (row.e.profit and row.e.profit > 0) then ok = false end
		if filter.hideKnown and row.known then ok = false end
		if ok and needle ~= "" and not (row.name:lower():find(needle, 1, true) or row.source:lower():find(needle, 1, true)) then
			ok = false
		end
		if ok then shown[#shown + 1] = row end
	end
	table.sort(shown, function(a, b)
		local x, y = SortValue(a, sortKey), SortValue(b, sortKey)
		if x == nil and y == nil then return a.name < b.name end
		if x == nil then return false end -- unknowns last either way
		if y == nil then return true end
		if x == y then return a.name < b.name end
		if sortDesc then return x > y end
		return x < y
	end)
end

-- ---------------------------------------------------------------------------
-- Window
-- ---------------------------------------------------------------------------

local COLS = {
	{ key = "name", title = "Recipe", w = 200, justify = "LEFT" },
	{ key = "skill", title = "Skill", w = 40 },
	{ key = "cost", title = "Cost", w = 76 },
	{ key = "sell", title = "Sells for", w = 76 },
	{ key = "profit", title = "Profit", w = 76 },
	{ key = "margin", title = "Margin", w = 52 },
	{ key = "spd", title = "Sold/day", w = 54 },
	{ key = "learn", title = "Recipe cost", w = 76 },
	{ key = "source", title = "How to get it", w = 180, justify = "LEFT" },
}
local DESC_FIRST = { profit = true, margin = true, spd = true, sell = true }
local LEFT_PAD = 34 -- known tick + icon

local frame, rowFrames, bar, status, offset = nil, {}, nil, nil, 0

local function SkillColor(rec)
	if not skill then return "ffffff" end
	if skill < (rec.train or 0) then return "ff4040" end
	local t = rec.t
	if not t then return "ffffff" end
	if skill < t[2] then return "ff8040" end
	if skill < t[3] then return "ffff00" end
	if skill < t[4] then return "40c040" end
	return "808080"
end

local function SetPin(row)
	local p = row.pin
	if not p then return print("|cff33ff99AlchemyLedger|r: no location on record for " .. row.name) end
	local ok = pcall(function()
		C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(p.map, p.x, p.y))
		if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then C_SuperTrack.SetSuperTrackedUserWaypoint(true) end
	end)
	if ok then
		print(format("|cff33ff99AlchemyLedger|r: map pin on %s, %s %.1f, %.1f", p.name, ZoneName(p.map), p.x * 100, p.y * 100))
	else
		print(format("|cff33ff99AlchemyLedger|r: %s is at %s %.1f, %.1f", p.name, ZoneName(p.map), p.x * 100, p.y * 100))
	end
end

local function ShowTooltip(owner, row)
	local rec, e = row.rec, row.e
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	local q = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[rec.oq or 1]
	GameTooltip:AddLine(row.name, q and q.r or 1, q and q.g or 1, q and q.b or 1)
	if row.known then GameTooltip:AddLine("You know this recipe", 0.3, 1, 0.3) end
	if rec.t then
		GameTooltip:AddLine(format("Learn at %d  ·  |cffffff00%d|r |cff40c040%d|r |cff808080%d|r", rec.train or 0, rec.t[2], rec.t[3], rec.t[4]), 0.9, 0.9, 0.9)
	end
	if (rec.out[2] or 1) > 1 then GameTooltip:AddLine(format("Makes %d", rec.out[2]), 0.9, 0.9, 0.9) end

	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("Reagents", 1, 0.82, 0)
	for _, g in ipairs(e.reagents) do
		local tag = g.src == "vendor" and " |cff9d9d9d(vendor)|r" or g.src == "TSM" and " |cff9d9d9d(TSM)|r" or ""
		GameTooltip:AddDoubleLine(format("%dx %s", g.qty, ItemName(g.id) or ("item " .. g.id)),
			g.price and (Money(g.price * g.qty) .. tag) or "|cffff4040no price|r", 1, 1, 1, 1, 1, 1)
	end
	GameTooltip:AddDoubleLine("Cost", Money(e.cost), 1, 0.82, 0, 1, 1, 1)
	GameTooltip:AddDoubleLine(rec.bop and "Vendor pays (bind on pickup)" or "Sells for, after AH cut", Money(e.sell), 1, 0.82, 0, 1, 1, 1)
	if e.profit then
		GameTooltip:AddDoubleLine("Profit", Money(e.profit, e.profit >= 0 and "40ff40" or "ff4040") ..
			(e.margin and format("  (%d%%)", floor(e.margin + 0.5)) or ""), 1, 0.82, 0, 1, 1, 1)
	elseif e.missing and e.missing > 0 then
		GameTooltip:AddLine("Some reagents have no recent price: scan the AH.", 1, 0.5, 0.5)
	elseif not e.sell then
		GameTooltip:AddLine("Not seen on the AH recently.", 1, 0.5, 0.5)
	end
	if e.soldPerDay then GameTooltip:AddDoubleLine("Sells per day", format("%.1f", e.soldPerDay), 1, 0.82, 0, 1, 1, 1) end

	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("How to get it", 1, 0.82, 0)
	for _, l in ipairs(row.lines) do GameTooltip:AddLine(l[1], l[2], l[3], l[4], true) end
	if not row.known and row.learnCost and row.learnCost > 0 and e.profit and e.profit > 0 then
		GameTooltip:AddLine(format("Pays for itself after %d crafts", math.ceil(row.learnCost / e.profit)), 0.3, 1, 0.3)
	end
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("Click: map pin to the source  ·  Shift-click: link the potion", 0.6, 0.6, 0.6)
	GameTooltip:Show()
end

local function RenderRows()
	for i = 1, VISIBLE_ROWS do
		local f, row = rowFrames[i], shown[i + offset]
		f.row = row
		if not row then
			f:Hide()
		else
			local rec, e = row.rec, row.e
			f.known:SetShown(row.known)
			f.icon:SetTexture(ItemIcon(rec.out[1]))
			local q = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[rec.oq or 1]
			f.cells.name:SetText((q and q.hex or "|cffffffff") .. row.name .. "|r")
			f.cells.skill:SetText("|cff" .. SkillColor(rec) .. (rec.train or "-") .. "|r")
			f.cells.cost:SetText(e.cost and Money(e.cost) or (e.missing and e.missing > 0 and "|cff808080no price|r" or Money(nil)))
			f.cells.sell:SetText(Money(e.sell) .. (rec.bop and " |cff9d9d9dv|r" or ""))
			f.cells.profit:SetText(e.profit and Money(e.profit, e.profit >= 0 and "40ff40" or "ff4040") or "|cff808080-|r")
			f.cells.margin:SetText(e.margin and format("%d%%", floor(e.margin + 0.5)) or "|cff808080-|r")
			f.cells.spd:SetText(e.soldPerDay and format("%.1f", e.soldPerDay) or "|cff808080-|r")
			local learn
			if rec.basic then learn = "|cff9d9d9dfree|r"
			elseif rec.favor then learn = format("|cffa335ee%d Favor|r", rec.favor)
			elseif row.learnCost then learn = Money(row.learnCost) .. (row.learnVia == "ah" and " |cff9d9d9dAH|r" or "")
			else learn = "|cff808080?|r" end
			f.cells.learn:SetText(learn)
			f.cells.source:SetText(row.source)
			f:Show()
			if GameTooltip:IsOwned(f) then ShowTooltip(f, row) end
		end
	end
end

local function Render()
	Refilter()
	local maxOffset = math.max(0, #shown - VISIBLE_ROWS)
	if offset > maxOffset then offset = maxOffset end
	bar:SetMinMaxValues(0, maxOffset)
	bar:SetShown(maxOffset > 0)
	if floor(bar:GetValue() + 0.5) ~= offset then bar:SetValue(offset) end
	RenderRows()
	for _, h in ipairs(frame.headers) do
		local arrow = h.key == sortKey and (sortDesc and " v" or " ^") or ""
		h.text:SetText(h.title .. arrow)
	end
	local profitable = 0
	for _, row in ipairs(rows) do if row.e.profit and row.e.profit > 0 then profitable = profitable + 1 end end
	local via = PriceSourceName()
	status:SetText(format("%d of %d recipes  ·  %d profitable  ·  your Alchemy: %s  ·  prices: %s",
		#shown, #rows, profitable, skill or "-", via or "|cffff4040none (install Goonberg Terminal or Auctionator)|r"))
end

local function Refresh()
	if not Build() then
		status:SetText("|cffff4040Crafter's Journal isn't loaded: AlchemyLedger reads its recipe data.|r")
		return
	end
	Render()
end

local function CreateWindow()
	local ok, f = pcall(CreateFrame, "Frame", "AlchemyLedgerFrame", UIParent, "BasicFrameTemplateWithInset")
	if not ok then
		f = CreateFrame("Frame", "AlchemyLedgerFrame", UIParent, "BackdropTemplate")
		f:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 32, edgeSize = 32, insets = { left = 8, right = 8, top = 8, bottom = 8 } })
		local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT", -4, -4)
	end
	frame = f
	local width = LEFT_PAD + 24
	for _, c in ipairs(COLS) do width = width + c.w end
	f:SetSize(width, 112 + VISIBLE_ROWS * ROW_HEIGHT)
	f:SetPoint("CENTER")
	f:SetFrameStrata("HIGH")
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local p, _, rp, x, y = self:GetPoint()
		AlchemyLedgerDB.pos = { p, rp, x, y }
	end)
	f:SetClampedToScreen(true)
	tinsert(UISpecialFrames, "AlchemyLedgerFrame")
	if AlchemyLedgerDB.pos then
		local p = AlchemyLedgerDB.pos
		f:ClearAllPoints()
		f:SetPoint(p[1], UIParent, p[2], p[3], p[4])
	end

	local title = f.TitleText
	if not title then
		title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		if f.TitleBg then title:SetPoint("CENTER", f.TitleBg, "CENTER", 0, 0) else title:SetPoint("TOP", 0, -14) end
	end
	title:SetText("AlchemyLedger: every alchemy recipe, its profit, and where to learn it")

	-- filters
	local search = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
	search:SetSize(180, 20)
	search:SetPoint("TOPLEFT", 20, -32)
	search:SetAutoFocus(false)
	search:SetScript("OnTextChanged", function(self)
		filter.text = self:GetText() or ""
		offset = 0
		Render()
	end)
	search:SetScript("OnEscapePressed", search.ClearFocus)
	local hint = search:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	hint:SetPoint("LEFT", 4, 0)
	hint:SetText("Search recipe or source")
	search:HookScript("OnTextChanged", function(self) hint:SetShown(self:GetText() == "") end)

	local function Check(label, key, anchor)
		local cb = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
		cb:SetSize(24, 24)
		cb:SetPoint("LEFT", anchor, "RIGHT", 12, 0)
		local fs = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		fs:SetPoint("LEFT", cb, "RIGHT", 0, 1)
		fs:SetText(label)
		cb:SetChecked(filter[key])
		cb:SetScript("OnClick", function(self)
			filter[key] = self:GetChecked() and true or false
			AlchemyLedgerDB[key] = filter[key]
			offset = 0
			Render()
		end)
		return fs
	end
	local a = Check("Profitable only", "profitable", search)
	Check("Hide recipes I know", "hideKnown", a)

	local refresh = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	refresh:SetSize(110, 22)
	refresh:SetPoint("TOPRIGHT", -16, -31)
	refresh:SetText("Refresh prices")
	refresh:SetScript("OnClick", Refresh)

	-- header
	f.headers = {}
	local x = 12 + LEFT_PAD
	for _, c in ipairs(COLS) do
		local h = CreateFrame("Button", nil, f)
		h:SetSize(c.w - 6, 18)
		h:SetPoint("TOPLEFT", x, -60)
		h.text = h:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		h.text:SetAllPoints()
		h.text:SetJustifyH(c.justify or "RIGHT")
		h.key, h.title = c.key, c.title
		h:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		h:SetScript("OnClick", function()
			if sortKey == c.key then sortDesc = not sortDesc
			else sortKey, sortDesc = c.key, DESC_FIRST[c.key] or false end
			Render()
		end)
		f.headers[#f.headers + 1] = h
		x = x + c.w
	end

	-- rows
	local list = CreateFrame("Frame", nil, f)
	list:SetPoint("TOPLEFT", 12, -80)
	list:SetSize(width - 36, VISIBLE_ROWS * ROW_HEIGHT)
	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		local _, max = bar:GetMinMaxValues()
		offset = math.max(0, math.min(max, offset - delta * 3))
		bar:SetValue(offset)
		RenderRows()
	end)
	for i = 1, VISIBLE_ROWS do
		local r = CreateFrame("Button", nil, list)
		r:SetSize(width - 36, ROW_HEIGHT)
		r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
		r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		if i % 2 == 0 then
			local stripe = r:CreateTexture(nil, "BACKGROUND")
			stripe:SetAllPoints()
			stripe:SetColorTexture(1, 1, 1, 0.04)
		end
		r.known = r:CreateTexture(nil, "ARTWORK")
		r.known:SetSize(14, 14)
		r.known:SetPoint("LEFT", 2, 0)
		r.known:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
		r.icon = r:CreateTexture(nil, "ARTWORK")
		r.icon:SetSize(16, 16)
		r.icon:SetPoint("LEFT", 16, 0)
		r.cells = {}
		local cx = LEFT_PAD
		for _, c in ipairs(COLS) do
			local fs = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			fs:SetSize(c.w - 6, ROW_HEIGHT)
			fs:SetPoint("LEFT", cx, 0)
			fs:SetJustifyH(c.justify or "RIGHT")
			fs:SetWordWrap(false)
			r.cells[c.key] = fs
			cx = cx + c.w
		end
		r:RegisterForClicks("LeftButtonUp")
		r:SetScript("OnClick", function(self)
			if not self.row then return end
			if IsModifiedClick("CHATLINK") then
				local _, link = ItemInfo(self.row.rec.out[1])
				if link then ChatEdit_InsertLink(link) end
			else
				SetPin(self.row)
			end
		end)
		r:SetScript("OnEnter", function(self) if self.row then ShowTooltip(self, self.row) end end)
		r:SetScript("OnLeave", function() GameTooltip:Hide() end)
		rowFrames[i] = r
	end

	bar = CreateFrame("Slider", nil, f)
	bar:SetOrientation("VERTICAL")
	bar:SetWidth(14)
	bar:SetPoint("TOPRIGHT", -12, -80)
	bar:SetPoint("BOTTOMRIGHT", -12, 32)
	local track = bar:CreateTexture(nil, "BACKGROUND")
	track:SetAllPoints()
	track:SetColorTexture(0, 0, 0, 0.35)
	bar:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
	bar:GetThumbTexture():SetSize(18, 24)
	bar:SetValueStep(1)
	bar:SetObeyStepOnDrag(true)
	bar:SetMinMaxValues(0, 0)
	bar:SetValue(0)
	bar:SetScript("OnValueChanged", function(_, v)
		local o = floor(v + 0.5)
		if o ~= offset then
			offset = o
			RenderRows()
		end
	end)

	status = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	status:SetPoint("BOTTOMLEFT", 18, 14)
	status:SetPoint("BOTTOMRIGHT", -18, 14)
	status:SetJustifyH("LEFT")

	-- prices come in as the AH is scanned; recompute when the window reopens
	f:SetScript("OnShow", Refresh)
	f:Hide()
end

function AlchemyLedger_Toggle()
	if not frame then CreateWindow() end
	frame:SetShown(not frame:IsShown())
end

-- item names (reagents, recipe scrolls) arrive from the server a moment after
-- first asked for: redraw once they settle
local pendingRedraw = false
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("GET_ITEM_INFO_RECEIVED")
events:SetScript("OnEvent", function(_, event, arg, success)
	if event == "ADDON_LOADED" and arg == "AlchemyLedger" then
		AlchemyLedgerDB = AlchemyLedgerDB or {}
		filter.profitable = AlchemyLedgerDB.profitable or false
		filter.hideKnown = AlchemyLedgerDB.hideKnown or false
	elseif event == "GET_ITEM_INFO_RECEIVED" and success ~= false and frame and frame:IsShown() and not pendingRedraw then
		-- success is false for an item the server doesn't know: nothing new to
		-- draw, and redrawing would ask for it again (and get false again)
		pendingRedraw = true
		C_Timer.After(0.5, function()
			pendingRedraw = false
			if frame:IsShown() then
				-- source text holds scroll names; rebuild it cheaply by refreshing
				Refresh()
			end
		end)
	end
end)

SLASH_ALCHEMYLEDGER1 = "/alch"
SLASH_ALCHEMYLEDGER2 = "/alchemyledger"
SlashCmdList.ALCHEMYLEDGER = AlchemyLedger_Toggle
