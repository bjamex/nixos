-- WritReturns: an add-on to Inri's WritMaster (/writ), so it survives that
-- addon's CurseForge updates instead of being a patch to it.
--
-- In WritMaster's Writs tab it
--   * ticks the writs this character turned in since the daily reset (a green
--     check and "(today)"); writs done before that keep WritMaster's "(done)".
--     Today's turn-ins are logged from the moment this addon is loaded (plus
--     WritPath's turn-in log); ones from earlier today show as "(done)".
--   * reprices the Writ, Item, Net cost and Rep/gold columns at what buying it
--     all really costs (see "Market depth" below), with the Coin Pouch you
--     actually get taken off instead of WritMaster's "up to" maximum. Sorting
--     by Net cost or Rep/gold uses those numbers. In Net cost, an orange "!"
--     means the AH has fewer listed than you need, a grey "?" that some units
--     are past the price levels the scan kept (so it's at least that much).
--   * sets every writ's rep to the post-patch values (175 / 225 / 300), or to
--     what you actually got for that tier once you have turned one in (it
--     reads the "Reputation with ... increased by N" message, so racial and
--     other bonuses are included). WritMaster's own Rep and Rep/gold columns
--     use those numbers too.
--   * adds an "Expected return" block to each writ's tooltip.
--   * sends WritMaster's Shop list to WritPath's auction house buy panel (a
--     click per purchase, cheapest first, with its price cap) instead of an
--     Auctionator shopping list: the Shop list button, or /wr buy. /wr shop
--     puts the button back on Auctionator.
--   * sends the Route button (and /writ route) to WritPath's planner, which
--     routes the writs you can hand in now with its flights, boats and roads;
--     Start route there hands over to its guide. /wr route puts it back.
-- Pouch gold: the average of the Coin Pouches WritPath has matched since this
-- addon was installed (WritPathMoney, account-wide); until there is one for a
-- tier, the patch notes' maximum is used.
--
-- Market depth: WritMaster prices n of an item at n times the single cheapest
-- listing (Auctionator's lowest price), however few are listed at that price,
-- and every writ as if it were the only thing you're buying. Here each unit is
-- bought cheapest first up the auction house's listings: Goonberg's live
-- listings while you look at the item in its ladder, else its last full scan
-- (the 10 cheapest price levels and how many are listed in all), else
-- WritPath's scan, else WritMaster's price. Today's plan is priced as one
-- shopping trip: planned crates take their crate and filling first, then the
-- planned writs in list order, each starting where the one before stopped;
-- every other writ is priced as an extra on top of the plan. What's already in
-- your bags is valued at the cheapest listing, as WritMaster does.
--
-- It hooks WritMaster through its global (_G.InriWritMaster) and its list
-- widget's SetColumns/SetData, so a WritMaster update that renames the
-- "Requested item" column or those methods turns this addon off quietly
-- rather than breaking it. /wr prints today's turn-ins and what has been
-- learned.

local ADDON = ...
local WM = _G.InriWritMaster
if type(WM) ~= "table" or type(WM.H) ~= "table" then return end
local H = WM.H
local col = H.col
local fmt, floor, abs, min, max = string.format, math.floor, math.abs, math.min, math.max
local huge = math.huge

local PATCH_REP = { J = 175, E = 225, A = 300 }
local POUCH_MAX = { J = 10000, E = 25000, A = 60000 } -- "up to" 1g / 2g 50s / 6g
local TIER_LONG = { J = "Journeyman", E = "Expert", A = "Artisan" }
local TODAY_ICON = "|TInterface\\RaidFrame\\ReadyCheck-Ready:13|t"
local GOLD = 10000

local db, cdb

local function Print(msg)
	DEFAULT_CHAT_FRAME:AddMessage(col("gold", "WritReturns") .. ": " .. msg)
end

-- 2g50s / 80s / 35c, no colour codes (the caller colours it)
local function Coins(c)
	c = floor(abs(c) + 0.5)
	local g, s, cp = floor(c / 10000), floor(c % 10000 / 100), c % 100
	if g > 0 then return s > 0 and fmt("%dg%02ds", g, s) or fmt("%dg", g) end
	if s > 0 then return fmt("%ds", s) end
	return fmt("%dc", cp)
end

local function Signed(c)
	if c >= 0 then return col("green", "+" .. Coins(c)) end
	return col("red", "-" .. Coins(c))
end

-- ---------------------------------------------------------------------------
-- Today, rep and pouch figures
-- ---------------------------------------------------------------------------

local function TodayStart()
	local s
	if C_DateAndTime and C_DateAndTime.GetSecondsUntilDailyReset then
		local ok, v = pcall(C_DateAndTime.GetSecondsUntilDailyReset)
		if ok then s = v end
	end
	if not s and GetQuestResetTime then s = GetQuestResetTime() end
	if s and s > 0 then return time() + s - 86400 end
	local d = date("*t")
	return time() - (d.hour * 3600 + d.min * 60 + d.sec)
end

-- when this character last turned writ q in (ours, else WritPath's log)
local function TurnedInAt(q)
	local t = cdb and cdb.turnins[q]
	if t then return t end
	local log = type(WritPathMoney) == "table" and WritPathMoney.log
	if type(log) ~= "table" then return nil end
	for i = #log, 1, -1 do
		local e = log[i]
		if e.q == q and e.turnedIn then return e.t end
	end
end

local function IsToday(q)
	local t = TurnedInAt(q)
	-- WritPath's log is account-wide: only trust it when the server agrees
	-- this character has the quest done
	return t and t >= TodayStart() and (cdb.turnins[q] or H.IsDoneToday(q)) and true or false
end

local function Rep(tier)
	local r = cdb and cdb.rep[tier]
	if r then return r, true end
	return PATCH_REP[tier], false
end

-- average Coin Pouch for a tier since install, and how many it is based on
local function Pouch(tier)
	local log = type(WritPathMoney) == "table" and WritPathMoney.log
	local sum, n = 0, 0
	if type(log) == "table" then
		for _, e in ipairs(log) do
			if e.tier == TIER_LONG[tier] and e.paid and (e.t or 0) >= db.since then
				sum, n = sum + e.paid + (e.questMoney or 0), n + 1
			end
		end
	end
	if n > 0 then return sum / n, n end
	return POUCH_MAX[tier], 0
end

local function ApplyRep()
	for t in pairs(PATCH_REP) do
		WM.TIER_REP[t] = (Rep(t))
	end
	for _, w in ipairs(WM.WRITS) do
		if PATCH_REP[w.t] then w.r = (Rep(w.t)) end
	end
end

-- ---------------------------------------------------------------------------
-- Market depth: what buying it all really costs
-- ---------------------------------------------------------------------------

-- an item's listings, cheapest first, as { {price, qty}, ... }; then how many
-- are listed in all (nil when unknown), when that was seen, where from, and a
-- lowest price for when only that is known (no levels)
local function Levels(id)
	local gt = _G.GoonbergTerminal
	if type(gt) == "table" and type(gt.Market) == "function" and gt.db then
		-- the live listings, while you're looking at the item in Goonberg's ladder
		local lad = gt.Ladder
		if type(lad) == "table" and type(lad.Live) == "function" then
			local ok, live = pcall(lad.Live, lad, id)
			if ok and type(live) == "table" and type(live.levels) == "table" then
				local out = {}
				for _, l in ipairs(live.levels) do
					local q = (l.qty or 0) - (l.own or 0)
					if l.price and q > 0 then out[#out + 1] = { l.price, q } end
				end
				if out[1] then return out, nil, time(), "the AH right now" end
			end
		end
		local ok, m = pcall(gt.Market, gt, "home")
		local it = ok and type(m) == "table" and type(m.items) == "table" and m.items[id]
		if type(it) == "table" then
			if type(it.d) == "table" and it.d[2] then
				local out = {}
				for i = 1, #it.d - 1, 2 do out[#out + 1] = { it.d[i], it.d[i + 1] } end
				-- a guildmate's newer scan has changed the count since: it isn't this depth's
				local stale = it.dt and it.seen and it.dt < it.seen
				return out, (not stale) and it.qty or nil, it.dt, "Goonberg's scan"
			end
			-- a guildmate's scan carries the lowest price and the count, no depth
			if it.min and (it.qty or 0) > 0 then
				return {}, it.qty, it.seen, "Goonberg (no depth)", it.min
			end
		end
	end
	local wp = type(WritPathPrices) == "table" and WritPathPrices
	local e = wp and type(wp.items) == "table" and wp.items[id]
	if type(e) == "table" and type(e.l) == "table" and e.l[1] then
		-- a summary scan has one line per item: its lowest price and how many are listed
		if wp.kind == "summary" then return {}, e.l[1][2], wp.t, "WritPath (no depth)", e.l[1][1] end
		local out = {}
		for _, x in ipairs(e.l) do out[#out + 1] = { x[1], x[2] } end
		return out, nil, wp.t, "WritPath's scan"
	end
end

-- n of an item bought cheapest first, after the first `from` (taken by what
-- the plan buys before it). Returns the cost; how many of the n are priced past
-- the levels the scan kept (at the dearest one seen, so at least that); how
-- many more than are listed; the dearest unit price paid; where the prices are
-- from and when. nil when there's no price at all.
local function Walk(id, from, n)
	if n <= 0 then return 0, 0, 0, 0 end
	local vendor = WM.VENDOR_REAGENTS and WM.VENDOR_REAGENTS[id]
	if vendor then return vendor * n, 0, 0, vendor, "vendor" end
	local levels, listed, t, src, low = Levels(id)
	if not levels then
		local p = WM.AHPrice(id)
		if not p then return nil end
		return p * n, n, 0, p, "WritMaster (no depth)"
	end
	local skip, left, cost, top, seen = from, n, 0, low, 0
	for _, l in ipairs(levels) do
		local p, q = l[1], l[2]
		seen, top = seen + q, p
		local s = min(skip, q)
		skip, q = skip - s, q - s
		local take = min(q, left)
		cost, left = cost + take * p, left - take
		if left == 0 then return cost, 0, 0, p, src, t end
	end
	if not top then return nil end
	local avail = max(0, (listed or seen) - from - (n - left))
	local past = min(left, avail)
	return cost + left * top, past, left - past, top, src, t
end

local function Take(claims, id, n)
	if n > 0 then claims[id] = (claims[id] or 0) + n end
end

-- one part of a writ: n bought on top of `claims`, plus `have` from your bags
-- (valued at the cheapest listing)
local function Part(claims, id, n, have)
	local c, past, short, top, src, t = Walk(id, claims[id] or 0, n)
	local hc = (have or 0) > 0 and Walk(id, 0, have) or 0
	if not c then return nil end
	return { id = id, n = n, have = have or 0, buy = c, cost = c + (hc or 0), past = past, short = short, top = top, src = src, t = t }
end

-- what a writ costs on top of `claims`: the named writ (else a sealed one, a
-- random order) and its item, from the AH or as the reagents when you know the
-- recipe and that's cheaper (or WritMaster's Craft filter is on). With commit,
-- what it buys is added to claims. nil when nothing about it has a price.
local function WritCost(w, claims, commit)
	local r = { parts = {}, past = 0, short = 0 }
	local ownWrit = (WM.owned[w.w] or 0) > 0
	local wp = ownWrit and Part(claims, w.w, 0, 1) or Part(claims, w.w, 1)
	r.writSrc = "AH: named writ"
	if not wp and WM.SEALED[w.t] then
		local s = WM.SEALED[w.t]
		wp = ownWrit and Part(claims, s, 0, 1) or Part(claims, s, 1)
		r.writSrc = "AH: sealed writ (random order)"
	end

	local qty = w.n or 1
	local have = min(WM.owned[w.i] or 0, qty)
	local missing = qty - have
	local ah = Part(claims, w.i, missing, have)
	local craft
	local rec = WM.db and WM.db.recipes and WM.db.recipes[w.i]
	if WM.cdb and WM.cdb.known and WM.cdb.known[w.i] and rec and rec[2] then
		local crafts = math.ceil(missing / max(1, rec[1] or 1))
		local haveCost = have > 0 and Walk(w.i, 0, have) or 0
		craft = { cost = haveCost or 0, parts = {} }
		for _, rg in ipairs(rec[2]) do
			local p = Part(claims, rg[1], rg[2] * crafts)
			if not p then craft = nil; break end
			craft.cost = craft.cost + p.cost
			craft.parts[#craft.parts + 1] = p
		end
	end
	local useCraft = craft and (not ah or (WM.db.settings and WM.db.settings.craftOnly) or craft.cost < ah.cost)

	local parts = r.parts
	if wp then parts[1] = wp; r.writ = wp.cost end
	if useCraft then
		r.item, r.itemSrc = craft.cost, "craft"
		for _, p in ipairs(craft.parts) do parts[#parts + 1] = p end
	elseif ah then
		r.item, r.itemSrc = ah.cost, "AH"
		parts[#parts + 1] = ah
	end
	if not (r.writ or r.item) then return nil end
	r.total = (r.writ or 0) + (r.item or 0)
	for _, p in ipairs(parts) do
		r.past, r.short = r.past + p.past, r.short + p.short
		if commit then Take(claims, p.id, p.n) end
	end
	return r
end

-- today's plan priced as one shopping trip (see the top of the file), cached
-- for a second: a redraw prices every row
local priced = { at = -1 }
local function Priced()
	if GetTime() - priced.at < 1 then return priced end
	local claims, byQuest = {}, {}
	local cplan = WM.CratePlan and WM.CratePlan() or {}
	for _, c in ipairs(WM.CRATES or {}) do
		local k = cplan[c.id] and WM.CrateCount(c.id) or 0
		if k > 0 then
			local o = H.EvalCrate(c).opt or c.opts[1]
			Take(claims, c.id, k - (WM.owned[c.id] or 0))
			if o then Take(claims, o[1], o[2] * k - (WM.owned[o[1]] or 0)) end
		end
	end
	local plan = WM.Plan()
	for _, w in ipairs(WM.WRITS) do
		if plan[w.q] and not H.IsDoneToday(w.q) then byQuest[w.q] = WritCost(w, claims, true) end
	end
	priced = { at = GetTime(), claims = claims, byQuest = byQuest }
	return priced
end

local function CostFor(w)
	local p = Priced()
	if p.byQuest[w.q] then return p.byQuest[w.q], true end
	return WritCost(w, p.claims, false), false
end

local function Ago(t)
	if not t then return "" end
	local s = time() - t
	if s < 90 then return "just now" end
	if s < 5400 then return fmt("%d min ago", floor(s / 60 + 0.5)) end
	if s < 129600 then return fmt("%d h ago", floor(s / 3600 + 0.5)) end
	return fmt("%d days ago", floor(s / 86400 + 0.5))
end

-- WritMaster's row (from its EvalWrit) with our costs and pouch put in, so its
-- own cells, tooltip and Rep/gold colours show them
local function Reprice(e)
	local w = e.w
	local r, planned = CostFor(w)
	e.wr, e.wrPlanned = r, planned
	if not r then return end
	e.writCost, e.writSrc = r.writ, r.writSrc
	e.itemCost, e.itemSrc = r.item, r.itemSrc
	e.total = r.total
	e.complete = r.writ ~= nil and r.item ~= nil and r.short == 0
	e.reward = (Pouch(w.t))
	e.net = e.total - e.reward
	e.cpr = e.net / w.r
	e.eff = e.net > 0 and (w.r / (e.net / GOLD)) or huge
	if not e.complete and e.net <= 0 then e.eff = nil end
end

-- ---------------------------------------------------------------------------
-- Writs tab: cells, tooltip, sort
-- ---------------------------------------------------------------------------

local DONE = col("grey", " (done)")

local function ExtendCells(e, cells, netAt)
	local q = e.w.q
	if IsToday(q) then
		local name = cells[1] or ""
		local i = name:find(DONE, 1, true)
		if i then name = name:sub(1, i - 1) .. name:sub(i + #DONE) end
		cells[1] = name .. col("green", " (today)")
		cells[2] = TODAY_ICON
	end
	local r = e.wr
	if netAt and r and not e.done and cells[netAt] then
		if r.short > 0 then
			cells[netAt] = cells[netAt] .. col("orange", "!")
		elseif r.past > 0 then
			cells[netAt] = cells[netAt] .. col("grey", "?")
		end
	end
end

local function TooltipExtra(e)
	local w = e.w
	local rep, seen = Rep(w.t)
	local gold, n = Pouch(w.t)
	local r = e.wr
	GameTooltip:AddLine(" ")
	if r then
		local src, t
		for _, p in ipairs(r.parts) do
			if p.t and (not t or p.t < t) then src, t = p.src, p.t end
			src = src or p.src
		end
		GameTooltip:AddDoubleLine(col("gold", "Buying it"), col("grey", (src or "") .. (t and ("  " .. Ago(t)) or "")))
		for _, p in ipairs(r.parts) do
			local label = H.ItemName(p.id) or ("item " .. p.id)
			if p.n > 0 then
				local each = p.n > 1 and fmt("  %d at %s avg", p.n, Coins(p.buy / p.n)) or (" x" .. p.n)
				label = label .. col("grey", each)
			end
			if p.have > 0 then label = label .. col("green", fmt("  (have %d)", p.have)) end
			local flag = p.short > 0 and col("orange", " !") or (p.past > 0 and col("grey", " ?") or "")
			GameTooltip:AddDoubleLine("  " .. label, Coins(p.cost) .. flag, 1, 1, 1, 1, 1, 1)
		end
		for _, p in ipairs(r.parts) do
			local name = H.ItemName(p.id) or ("item " .. p.id)
			if p.short > 0 then
				GameTooltip:AddLine(col("orange", fmt("! %s: %d more than are listed (priced at the dearest one).", name, p.short)), 1, 1, 1, true)
			elseif p.past > 0 then
				GameTooltip:AddLine(col("grey", fmt("? %s: %d past the scan's cheapest price levels, so at least this.", name, p.past)), 1, 1, 1, true)
			end
		end
		GameTooltip:AddLine(col("grey", e.wrPlanned and "On today's plan: the plan's crates and the writs above it buy first."
			or "Priced on top of today's plan (what it buys goes first)."), 1, 1, 1, true)
		GameTooltip:AddLine(" ")
	end
	GameTooltip:AddLine(col("gold", "Expected return"))
	GameTooltip:AddDoubleLine("Reputation", rep .. col("grey", seen and "  (what you got last time)" or "  (patch notes)"))
	if n > 0 then
		GameTooltip:AddDoubleLine("Coin Pouch", Coins(gold) .. col("grey", fmt("  (average of %d)", n)))
	else
		GameTooltip:AddDoubleLine("Coin Pouch", "up to " .. Coins(gold) .. col("grey", "  (none logged yet)"))
	end
	if e.total then
		GameTooltip:AddDoubleLine("Cost (writ + item)", Coins(e.total) .. (e.complete and "" or col("grey", "  partial")))
		local net = gold - e.total
		GameTooltip:AddDoubleLine("Net gold", Signed(net))
		if net < 0 then
			GameTooltip:AddDoubleLine(col("grey", "  you pay per rep"), Coins(-net / rep))
		end
	else
		GameTooltip:AddDoubleLine("Cost (writ + item)", col("grey", "no prices yet"))
	end
	local t = TurnedInAt(w.q)
	if IsToday(w.q) then
		GameTooltip:AddLine(col("green", "Turned in today at " .. date("%H:%M", t)))
	elseif H.IsDoneToday(w.q) then
		GameTooltip:AddLine(col("grey", "Already completed" .. (t and (" on " .. date("%d %b", t)) or "") .. "."))
	end
	GameTooltip:Show()
end

-- WritMaster sorted the rows on its own prices before handing them over:
-- rank Rep/gold colours and sort again (its order) on ours
local function Resort(data)
	local effs = {}
	for _, e in ipairs(data) do
		if e.complete and e.eff and e.eff ~= huge and not e.done then effs[#effs + 1] = e.eff end
	end
	table.sort(effs)
	for _, e in ipairs(data) do
		e.pct = nil
		if e.eff == huge then e.pct = 1
		elseif e.complete and e.eff and #effs > 1 then
			local below = 0
			for _, v in ipairs(effs) do if v < e.eff then below = below + 1 else break end end
			e.pct = below / (#effs - 1)
		end
	end
	local s = WM.db and WM.db.settings
	local key, asc = s and s.sort, s and s.sortAsc or false
	if key ~= "eff" and key ~= "total" then return end
	local function rank(e) return e.total == nil and 2 or (e.complete and 0 or 1) end
	table.sort(data, function(a, b)
		local ra, rb = rank(a), rank(b)
		if ra ~= rb then return ra < rb end
		-- Each branch compares strictly (never true for both a,b and b,a), or
		-- table.sort raises "invalid order function" on ties.
		if a.cpr and b.cpr then
			if key == "eff" then
				if a.cpr ~= b.cpr then return (a.cpr < b.cpr) ~= asc end
			elseif a.net ~= b.net then
				if asc then return a.net < b.net end
				return a.net > b.net
			end
		end
		return a.w.q < b.w.q
	end)
end

local installed = false

local function Install()
	local UI = H.UI
	local L = UI and UI.list
	if installed or not (L and L.SetColumns and L.SetData) then return false end
	installed = true
	local origCols, origData = L.SetColumns, L.SetData
	local wrappedCells, wrappedTips = {}, {}

	function L:SetColumns(cols, ...)
		self.wrWrits, self.wrNet = nil, nil
		if type(cols) == "table" and cols[1] and cols[1].title == "Requested item" then
			self.wrWrits = true
			for i, c in ipairs(cols) do
				if c.title == "Net cost" then self.wrNet = i end
			end
		end
		return origCols(self, cols, ...)
	end

	function L:SetData(data)
		if self.wrWrits and type(data) == "table" then
			priced.at = -1 -- reprice: the plan or prices may have changed
			for _, e in ipairs(data) do
				if type(e) == "table" and e.w then Reprice(e) end
			end
			Resort(data)
			local cf = self.cellFn
			if cf and not wrappedCells[cf] then
				local f = function(e)
					local cells = cf(e)
					if type(cells) == "table" and type(e) == "table" and e.w then
						ExtendCells(e, cells, L.wrNet)
					end
					return cells
				end
				wrappedCells[f] = true
				self.cellFn = f
			end
			local tf = UI.tooltipFn
			if tf and not wrappedTips[tf] then
				local f = function(row, e)
					tf(row, e)
					if type(e) == "table" and e.w then TooltipExtra(e) end
				end
				wrappedTips[f] = true
				UI.tooltipFn = f
			end
		end
		return origData(self, data)
	end
	return true
end

-- WritMaster builds its window on first open; wrap the list then and redraw
hooksecurefunc(WM, "ShowTab", function(_, i)
	if Install() then WM:ShowTab(i) end
end)

local function Refresh()
	if WM.QueueRefresh then WM:QueueRefresh() end
end

-- ---------------------------------------------------------------------------
-- Learning: turn-ins and the rep they gave
-- ---------------------------------------------------------------------------

local pending -- { tier, at }: a writ just turned in, waiting for its rep message
local lastGain -- { amount, at }: a rep message for the camp, waiting for its turn-in

local function CampName()
	local camp = WM.CAMP and WM.CAMP[H.PlayerFaction()]
	return camp and camp.name
end

local function Learn(tier, amount)
	if not (tier and amount and amount > 0) then return end
	if cdb.rep[tier] ~= amount then
		cdb.rep[tier] = amount
		ApplyRep()
		Refresh()
	end
end

local function Today()
	local start, rows, rep = TodayStart(), {}, 0
	for q, t in pairs(cdb.turnins) do
		local w = WM.byQuest[q]
		if w and t >= start then
			rows[#rows + 1] = { w = w, t = t }
			rep = rep + (Rep(w.t))
		end
	end
	table.sort(rows, function(a, b) return a.t < b.t end)
	return rows, rep
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("QUEST_TURNED_IN")
ev:RegisterEvent("CHAT_MSG_COMBAT_FACTION_CHANGE")
ev:SetScript("OnEvent", function(_, event, a1, _, a3)
	if event == "ADDON_LOADED" and a1 == ADDON then
		WritReturnsDB = WritReturnsDB or {}
		WritReturnsChar = WritReturnsChar or {}
		db, cdb = WritReturnsDB, WritReturnsChar
		db.since = db.since or time()
		cdb.turnins = cdb.turnins or {}
		cdb.rep = cdb.rep or {}
		ApplyRep()
	elseif event == "PLAYER_LOGIN" then
		ApplyRep() -- again, in case WritMaster reset its data at login
	elseif event == "QUEST_TURNED_IN" then
		local w = WM.byQuest[a1]
		if not w then return end
		cdb.turnins[a1] = time()
		if lastGain and GetTime() - lastGain.at < 3 then
			Learn(w.t, lastGain.amount)
			lastGain = nil
		else
			pending = { tier = w.t, at = GetTime() }
		end
		Refresh()
	elseif event == "CHAT_MSG_COMBAT_FACTION_CHANGE" then
		local name = CampName()
		if not (name and a1 and a1:find(name, 1, true)) then return end
		local amount = tonumber(a1:match("by (%d+)") or a1:match("(%d+)"))
		if not amount then return end
		if pending and GetTime() - pending.at < 3 then
			Learn(pending.tier, amount)
			pending = nil
		else
			lastGain = { amount = amount, at = GetTime() }
		end
	end
end)

-- ---------------------------------------------------------------------------
-- Shop list -> WritPath's buy panel
-- ---------------------------------------------------------------------------

-- what WritMaster's Shop list would put on the Auctionator list, worked out
-- the same way: the planned writs (or, with no plan, the writs in your bags)
-- not done yet; each one's named writ if you don't have it, and its item, or
-- the AH reagents for it when crafting is cheaper; planned crates and their
-- fill. Returns { [item id] = quantity }, fallback names, and the writ count.
local function Needed()
	H.ScanBags()
	local need, names, writs = {}, {}, 0
	local function want(id, q) need[id] = (need[id] or 0) + q end
	local plan, cplan = WM.Plan(), WM.CratePlan and WM.CratePlan() or {}
	local usePlan = next(plan) ~= nil or next(cplan) ~= nil
	for _, w in ipairs(WM.WRITS) do
		local ownWrit = (WM.owned[w.w] or 0) > 0
		if not H.IsDoneToday(w.q) and ((usePlan and plan[w.q]) or (not usePlan and ownWrit)) then
			writs = writs + 1
			if not ownWrit then
				want(w.w, 1)
				names[w.w] = "Craftsman's Writ: " .. (H.ItemName(w.i) or "")
			end
			local missing = (w.n or 1) - (WM.owned[w.i] or 0)
			if missing > 0 then
				local e = H.EvalWrit(w)
				local r = WM.db.recipes[w.i]
				if e.itemSrc == "craft" and r and r[2] then
					local crafts = math.ceil(missing / math.max(1, r[1] or 1))
					for _, rg in ipairs(r[2]) do
						if not WM.VENDOR_REAGENTS[rg[1]] then want(rg[1], rg[2] * crafts) end
					end
				else
					want(w.i, w.n or 1)
				end
			end
		end
	end
	for _, c in ipairs(WM.CRATES or {}) do
		if cplan[c.id] then
			local e = H.EvalCrate(c)
			if (WM.owned[c.id] or 0) == 0 then want(c.id, 1) end
			local o = e.opt or c.opts[1]
			if o then want(o[1], o[2]) end
		end
	end
	return need, names, writs, usePlan
end

local function SendToWritPath()
	if not WritPath_SetShopList then
		Print("WritPath isn't loaded, so there's nothing to send the list to.")
		return
	end
	local need, names, writs, usePlan = Needed()
	local list = {}
	for id, q in pairs(need) do
		local bags = WritPath_BagCount and WritPath_BagCount(id) or (WM.owned[id] or 0)
		-- bought earlier and still in the mail counts as yours (WritPath
		-- counts only your bags against the list, so take it off the total)
		local mail = WritPath_Owned and math.max(0, WritPath_Owned(id) - bags) or 0
		local total = q - mail
		if total > bags then
			-- bought cheapest first up the listings; WritPath holds back any
			-- purchase over 125% of `unit`, so that's the dearest one needed
			local c, past, short, top = Walk(id, 0, total - bags)
			list[#list + 1] = {
				id = id,
				name = H.ItemName(id) or names[id],
				total = total,
				unit = (top and top > 0) and top or nil,
				writ = names[id] ~= nil,
				cost = c, past = past, short = short,
			}
		end
	end
	if #list == 0 then
		Print(writs == 0 and "Nothing to buy: no undelivered writs are missing items."
			or "Everything needed is already in your bags (or the mail).")
		return
	end
	-- writs first, then what goes into them
	table.sort(list, function(a, b)
		if a.writ ~= b.writ then return a.writ end
		return (a.name or "") < (b.name or "")
	end)
	local old = WritPathNav and WritPathNav.shopList
	local replaced = 0
	for _, it in ipairs(old or {}) do
		if not it.skipped and (it.total or 0) > (WritPath_BagCount and WritPath_BagCount(it.id) or 0) then
			replaced = replaced + 1
		end
	end
	local cost, unpriced, shortList, guessed = 0, 0, {}, false
	for _, it in ipairs(list) do
		if it.cost then
			cost = cost + it.cost
			if (it.short or 0) > 0 then
				shortList[#shortList + 1] = fmt("%s (%d short)", it.name or ("item " .. it.id), it.short)
			elseif (it.past or 0) > 0 then
				guessed = true
			end
		else
			unpriced = unpriced + 1
		end
		it.writ, it.cost, it.past, it.short = nil, nil, nil, nil
	end
	WritPath_SetShopList(list)
	Print(fmt("Sent %d items for %d %swrit%s to WritPath's buy panel, about %s%s%s buying up the listings.", #list, writs,
		usePlan and "planned " or "", writs == 1 and "" or "s", guessed and "at least " or "", Coins(cost),
		unpriced > 0 and fmt(" (+%d unpriced)", unpriced) or ""))
	if #shortList > 0 then
		Print(col("orange", "Fewer listed than you need: " .. table.concat(shortList, ", ") .. "."))
	end
	Print("Open the Auction House: the panel docks beside it, and each click buys the next cheapest lot.")
	if replaced > 0 then
		Print(col("orange", fmt("This replaced WritPath's previous list (%d items still to buy on it).", replaced)))
	end
end

-- WritMaster's "Shop list" button goes to WritPath instead of Auctionator
-- (/wr shop toggles). Its silent refresh when the Auction House opens still
-- builds the Auctionator list, so that tab keeps working if you use it.
local origShoppingList = WM.ShoppingList
WM.ShoppingList = function(self, auto)
	if auto or (db and db.shopAuctionator) or not WritPath_SetShopList then
		return origShoppingList(self, auto)
	end
	SendToWritPath()
end

-- ---------------------------------------------------------------------------
-- Route -> WritPath's planner and guide
-- ---------------------------------------------------------------------------

-- WritPath plans "just the writs you have" (its planner with no rep target):
-- every writ in your bags whose item is there too, ordered with its flights,
-- boats and roads; Start route there hands it to its guide arrow.
local function RouteWithWritPath()
	H.ScanBags()
	local ready, waiting = 0, 0
	for q in pairs(WM.Plan()) do
		local w = WM.byQuest[q]
		if w and not H.IsDoneToday(q) then
			if (WM.owned[w.w] or 0) > 0 and (WM.owned[w.i] or 0) >= (w.n or 1) then
				ready = ready + 1
			else
				waiting = waiting + 1
			end
		end
	end
	WritPath_OpenPlanner("mine")
	Print("WritPath's planner is open with the writs you can hand in now: press " ..
		col("gold", "Start route") .. " there and its guide takes over.")
	if waiting > 0 then
		Print(col("orange", fmt("%d planned writ%s still need%s the writ or its item, so %s not on it yet: Shop list buys them.",
			waiting, waiting == 1 and "" or "s", waiting == 1 and "s" or "", waiting == 1 and "it's" or "they're")))
	end
end

local function UseWritPathRoute()
	return WritPath_OpenPlanner and not (db and db.routeWritMaster)
end

-- the Route button (and /writ route, minimap right-click) go to WritPath
-- (/wr route toggles). WritMaster's own route list is still one click away
-- on its Route tab button when this is off.
local origRouteButton, origRoute = WM.RouteButton, WM.Route
WM.RouteButton = function(self, ...)
	local UI = H.UI
	-- on WritMaster's route tab the button reads "Writs" and goes back
	if UI and UI.tab == 5 then return origRouteButton(self, ...) end
	if UseWritPathRoute() then return RouteWithWritPath() end
	return origRouteButton(self, ...)
end
WM.Route = function(self, quiet, ...)
	if not quiet and UseWritPathRoute() then return RouteWithWritPath() end
	return origRoute(self, quiet, ...)
end

-- ---------------------------------------------------------------------------
-- /wr
-- ---------------------------------------------------------------------------

SLASH_WRITRETURNS1 = "/wr"
SLASH_WRITRETURNS2 = "/writreturns"
SlashCmdList.WRITRETURNS = function(msg)
	msg = strlower(strtrim(msg or ""))
	if msg == "buy" then
		SendToWritPath()
		return
	elseif msg == "shop" then
		db.shopAuctionator = not db.shopAuctionator
		Print("WritMaster's Shop list button now goes to " ..
			(db.shopAuctionator and "an Auctionator shopping list." or "WritPath's buy panel."))
		return
	elseif msg == "route" then
		db.routeWritMaster = not db.routeWritMaster
		Print("WritMaster's Route button now uses " ..
			(db.routeWritMaster and "WritMaster's own route." or "WritPath's planner and guide."))
		return
	elseif msg == "forget" then
		wipe(cdb.rep)
		ApplyRep()
		Refresh()
		Print("Forgot the rep learned from turn-ins; back to the patch-note values.")
		return
	end
	local rows, rep = Today()
	if #rows == 0 then
		Print("No writs turned in today (that WritReturns saw).")
	else
		Print(fmt("%d writs turned in today, about %s rep:", #rows, col("white", rep)))
		for _, r in ipairs(rows) do
			local name = H.ItemName(r.w.i) or ("item " .. r.w.i)
			Print(fmt("  %s  %s %s", date("%H:%M", r.t), name, col("grey", TIER_LONG[r.w.t] or r.w.t)))
		end
	end
	local parts = {}
	for _, t in ipairs({ "J", "E", "A" }) do
		local r, seen = Rep(t)
		local g, n = Pouch(t)
		parts[#parts + 1] = fmt("%s %d rep%s, pouch %s%s", TIER_LONG[t], r, seen and "" or "*",
			n > 0 and "" or "up to ", Coins(g) .. (n > 0 and fmt(" (avg of %d)", n) or ""))
	end
	Print(table.concat(parts, "; ") .. col("grey", "   * = patch notes, not seen yet."))
	Print(col("grey", "/wr buy  send the writ shopping list to WritPath   /wr shop  Shop list button: WritPath or Auctionator"))
	Print(col("grey", "/wr route  Route button: WritPath or WritMaster   /wr forget  reset learned rep"))
end
