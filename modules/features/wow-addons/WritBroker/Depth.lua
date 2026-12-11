-- WritBroker market depth: every listing of the items writs and crates use,
-- and what buying n of one costs, cheapest first.
--
-- Goonberg saves only the 10 cheapest price levels of an item and WritPath the
-- 8 cheapest listings: far too few for 130 crates. So every full scan that
-- comes in (Goonberg asks for one each time you open the AH, at most every 15
-- minutes; Auctionator's and WritPath's count too) is read again here, keeping
-- every listing of the writs, the items they ask for and their reagents, the
-- crates and their fillings. Whenever the AH shows an item's listings (the buy
-- panel's searches, clicking it, Goonberg's ladder) those replace it, as the
-- newest. With nothing of ours for an item, Goonberg's scan is used, then
-- WritPath's, then Auctionator's lowest price (no depth).
--
-- WritBrokerDB.depth = { t = last full read, n = items read,
--   items = { [id] = { t = when, d = { price, qty, price, qty, ... }, search?, partial? } } }

local _, WB = ...
local fmt, min, max = string.format, math.min, math.max

local MAX_LEVELS = 400 -- price levels kept per item, cheapest first

local function DepthDB()
	WB.db.depth = WB.db.depth or { t = 0, items = {} }
	return WB.db.depth
end

-- ---------------------------------------------------------------------------
-- Which items
-- ---------------------------------------------------------------------------

local wanted
function WB.Wanted()
	if wanted then return wanted end
	local w = {}
	local function add(id) if id then w[id] = true end end
	for id, wr in pairs(WritPath_Writs or {}) do
		add(id)
		add(wr.req)
		local r = WB.db and WB.db.recipes[wr.req]
		if r and r[2] then for _, rg in ipairs(r[2]) do add(rg[1]) end end
	end
	for _, c in ipairs(WritPath_Crates or {}) do
		add(c[1])
		for _, f in ipairs(c[6] or {}) do add(f[1]) end
	end
	wanted = w
	return w
end
function WB.ForgetWanted() wanted = nil end

-- ---------------------------------------------------------------------------
-- An item's listings
-- ---------------------------------------------------------------------------

local function AuctionatorPrice(id)
	local api = Auctionator and Auctionator.API and Auctionator.API.v1
	if not (api and api.GetAuctionPriceByItemID) then return nil end
	local ok, p = pcall(api.GetAuctionPriceByItemID, "WritBroker", id)
	return ok and type(p) == "number" and p > 0 and p or nil
end

-- listings cheapest first as { {price, qty}, ... }; how many are listed in all
-- (nil: unknown); when; where from; and a lowest price when that's all there is
local function LevelsRaw(id)
	local gt = _G.GoonbergTerminal
	local it
	if type(gt) == "table" and type(gt.Market) == "function" and gt.db then
		local ok, m = pcall(gt.Market, gt, "home")
		it = ok and type(m) == "table" and type(m.items) == "table" and m.items[id] or nil
		if type(it) ~= "table" then it = nil end
	end
	-- ours, unless Goonberg has seen the item since (a guildmate's scan) by 15 minutes
	local mine = WB.db and WB.db.depth and WB.db.depth.items[id]
	if mine and mine.d and mine.d[2] and mine.t >= (it and (it.seen or it.dt) or 0) - 900 then
		local out, n = {}, 0
		for i = 1, #mine.d - 1, 2 do
			out[#out + 1] = { mine.d[i], mine.d[i + 1] }
			n = n + mine.d[i + 1]
		end
		return out, (not mine.partial) and n or nil, mine.t,
			mine.search and "the AH's listings" or "the full scan"
	end
	if it then
		if type(it.d) == "table" and it.d[2] then
			local out = {}
			for i = 1, #it.d - 1, 2 do out[#out + 1] = { it.d[i], it.d[i + 1] } end
			local stale = it.dt and it.seen and it.dt < it.seen
			return out, (not stale) and it.qty or nil, it.dt, "Goonberg (10 cheapest prices)"
		end
		if it.min and (it.qty or 0) > 0 then
			return {}, it.qty, it.seen, "Goonberg (lowest price only)", it.min
		end
	end
	local wp = type(WritPathPrices) == "table" and WritPathPrices
	local e = wp and type(wp.items) == "table" and wp.items[id]
	if type(e) == "table" and type(e.l) == "table" and e.l[1] then
		if wp.kind == "summary" then return {}, e.l[1][2], wp.t, "WritPath (lowest price only)", e.l[1][1] end
		local out = {}
		for _, x in ipairs(e.l) do out[#out + 1] = { x[1], x[2] } end
		return out, nil, wp.t, "WritPath (8 cheapest)"
	end
	local p = AuctionatorPrice(id)
	if p then return {}, nil, nil, "Auctionator (lowest price only)", p end
end

-- kept for two seconds: the planners ask for the same items thousands of times
local cache, cacheAt, NONE = {}, -1, {}
function WB.Levels(id)
	local now = GetTime()
	if now - cacheAt > 2 then wipe(cache); cacheAt = now end
	local c = cache[id]
	if not c then
		c = { LevelsRaw(id) }
		if c[1] == nil then c = NONE end
		cache[id] = c
	end
	if c == NONE then return nil end
	return c[1], c[2], c[3], c[4], c[5]
end

-- n of an item bought cheapest first after the first `from` (what the plan
-- buys before it). Returns: cost; how many of the n are priced past the
-- listings known (at the dearest one known, so at least that); how many more
-- than are listed; the dearest unit price; source; when. nil: no price at all.
function WB.Walk(id, from, n)
	if n <= 0 then return 0, 0, 0, 0 end
	local vendor = WB.VENDOR[id]
	if vendor then return vendor * n, 0, 0, vendor, "vendor" end
	local levels, listed, t, src, low = WB.Levels(id)
	if not levels then return nil end
	local skip, left, cost, top, seen = from or 0, n, 0, low, 0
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
	local avail = listed and max(0, listed - (from or 0) - (n - left)) or left
	local past = min(left, avail)
	return cost + left * top, past, left - past, top, src, t
end

-- ---------------------------------------------------------------------------
-- Reading the auction house
-- ---------------------------------------------------------------------------

-- { [unit price] = qty } as flat price, qty pairs cheapest first; and whether
-- there were more levels than are kept
local function Book(units)
	local prices = {}
	for p in pairs(units) do prices[#prices + 1] = p end
	table.sort(prices)
	local d = {}
	for i = 1, min(#prices, MAX_LEVELS) do
		d[#d + 1] = prices[i]
		d[#d + 1] = units[prices[i]]
	end
	return d, #prices > MAX_LEVELS
end

local function Changed()
	cacheAt = -1
	WB.Fire("Depth")
end

local reading -- the full scan being read (a table), true while waiting to start, or nil

local function ReadReplicate()
	local ca = C_AuctionHouse
	if reading or not (ca and ca.GetNumReplicateItems and ca.GetReplicateItemInfo) then return end
	local n = ca.GetNumReplicateItems() or 0
	if n == 0 then return end
	local want, me = WB.Wanted(), UnitName("player")
	local job = { start = time() }
	reading = job
	local found, pending, asked, i = {}, {}, {}, 0
	-- one auction; an item the client hasn't loaded comes without its count and
	-- price, so it's asked for and read again afterwards
	local function Take(k)
		local _, _, q, _, _, _, _, _, _, buy, _, _, _, owner, _, _, id, full = ca.GetReplicateItemInfo(k)
		if not (id and want[id]) then return true end
		if not (q and buy and q > 0) or full == false then
			if not asked[id] and C_Item and C_Item.RequestLoadItemDataByID then
				asked[id] = true
				pcall(C_Item.RequestLoadItemDataByID, id)
			end
			return false
		end
		if buy > 0 and owner ~= me then
			local u = found[id] or {}
			u[buy / q] = (u[buy / q] or 0) + q
			found[id] = u
		end
		return true
	end
	local function Done()
		if reading ~= job then return end
		reading = nil
		local dd, count = DepthDB(), 0
		for id in pairs(want) do
			local it = dd.items[id]
			if it and it.search and it.t >= job.start then
				-- the AH showed its listings while this was read: those are newer
			elseif found[id] then
				local d, more = Book(found[id])
				dd.items[id] = { t = job.start, d = d, partial = more or nil }
				count = count + 1
			else
				dd.items[id] = nil -- none listed
			end
		end
		dd.t, dd.n = job.start, count
		Changed()
	end
	local function Resolve(tries)
		if reading ~= job then return end
		local still = {}
		for _, k in ipairs(pending) do
			if not Take(k) then still[#still + 1] = k end
		end
		pending = still
		if #pending > 0 and tries < 20 then
			C_Timer.After(0.5, function() Resolve(tries + 1) end)
		else
			Done()
		end
	end
	local function Step()
		if reading ~= job then return end -- the auction house was closed
		local t0 = debugprofilestop()
		-- a few milliseconds a frame, so the game doesn't stall
		while i < n do
			if not Take(i) then pending[#pending + 1] = i end
			i = i + 1
			if i % 250 == 0 and debugprofilestop() - t0 > 6 then break end
		end
		if i < n then
			C_Timer.After(0, Step)
		elseif #pending > 0 then
			C_Timer.After(0.5, function() Resolve(1) end)
		else
			Done()
		end
	end
	Step()
end

local function Store(id, units, full)
	local d, more = Book(units)
	DepthDB().items[id] = { t = time(), d = d, search = true, partial = (more or not full) or nil }
	Changed()
end

-- the AH's listings of a commodity, as it shows them
function WB.ReadCommodity(id)
	local ca = C_AuctionHouse
	if not (id and WB.Wanted()[id] and ca.GetNumCommoditySearchResults) then return end
	local units = {}
	for k = 1, ca.GetNumCommoditySearchResults(id) or 0 do
		local r = ca.GetCommoditySearchResultInfo(id, k)
		if r and r.unitPrice and r.quantity then
			local q = r.quantity - (r.numOwnerItems or 0)
			if q > 0 then units[r.unitPrice] = (units[r.unitPrice] or 0) + q end
		end
	end
	Store(id, units, not ca.HasFullCommoditySearchResults or ca.HasFullCommoditySearchResults(id))
end

-- and of an item (each auction its own buyout)
function WB.ReadItemSearch(itemKey)
	local ca = C_AuctionHouse
	local id = type(itemKey) == "table" and itemKey.itemID
	if not (id and WB.Wanted()[id] and ca.GetNumItemSearchResults) then return end
	local units = {}
	for k = 1, ca.GetNumItemSearchResults(itemKey) or 0 do
		local r = ca.GetItemSearchResultInfo(itemKey, k)
		local q, total = r and r.quantity, r and r.buyoutAmount
		if q and q > 0 and total and total > 0 and not r.containsOwnerItem then
			units[total / q] = (units[total / q] or 0) + q
		end
	end
	Store(id, units, not ca.HasFullItemSearchResults or ca.HasFullItemSearchResults(itemKey))
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "REPLICATE_ITEM_LIST_UPDATE", "COMMODITY_SEARCH_RESULTS_UPDATED",
	"ITEM_SEARCH_RESULTS_UPDATED", "AUCTION_HOUSE_CLOSED" }) do
	pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, event, a1)
	if not WB.db then return end
	if event == "REPLICATE_ITEM_LIST_UPDATE" then
		-- the update comes several times for one scan: read it once
		if not reading and time() - (DepthDB().t or 0) > 600 then
			reading = true
			C_Timer.After(1, function()
				if reading == true then
					reading = nil
					ReadReplicate()
				end
			end)
		end
	elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
		pcall(WB.ReadCommodity, a1)
	elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
		pcall(WB.ReadItemSearch, a1)
	elseif event == "AUCTION_HOUSE_CLOSED" then
		reading = nil -- the scan can't be read with the AH closed: drop a half-read one
	end
end)

function WB.DepthStatus()
	local dd = WB.db and WB.db.depth
	if not (dd and dd.t and dd.t > 0) then
		return "No full scan read yet: open the auction house and let Goonberg (or Auctionator) run its full scan."
	end
	return fmt("Full depth for %d items from the full scan %s.", dd.n or 0, WB.Ago(dd.t))
end
