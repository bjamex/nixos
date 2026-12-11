-- WritBroker planners. Both build the plan one pick at a time, always taking
-- the one that adds the least cost per rep (writs) or per Favor (crates) on
-- top of what's planned so far: what's in your bags goes first and free, then
-- each item is bought up its listings from where the plan already stopped, so
-- prices climb as a plan buys deeper (Depth.lua).
--
-- Writs: to a rep target, each writ (left to do, and high enough for) costs
-- its named writ plus its item, from the AH or as reagents when you know the
-- recipe and that's cheaper, less the Coin Pouch it pays. Picks that turn out
-- not to be needed to reach the target are dropped again at the end. Without
-- a target: every writ that pays for itself.
--
-- Favor: the target is the Favor you'll be handed on average. The Performance
-- Bonus perk gives each crate a 5% a rank chance to pay double, so the crates'
-- printed Favor only has to reach target / (1 + 5% x rank), plus the safety
-- buffer (setting) for runs of bad luck. Each crate costs the crate plus its
-- cheapest filling, less the silver it pays back.

local _, WB = ...
local fmt, min, max, ceil = string.format, math.min, math.max, math.ceil

-- ---------------------------------------------------------------------------
-- Getting items, on top of a plan
-- ---------------------------------------------------------------------------

local function NewState() return { claims = {}, pool = {}, buys = {} } end

local function Pool(st, id)
	if st.pool[id] == nil then st.pool[id] = WB.Have(id) end
	return st.pool[id]
end

-- n of an item: from your bags first, then bought. nil when the rest has no price.
local function Get(st, id, n)
	local bags = min(Pool(st, id), n)
	local buy = n - bags
	local p = { id = id, n = n, bags = bags, buy = buy, cost = 0, past = 0, short = 0, top = 0 }
	if buy > 0 then
		local c, past, short, top, src, t = WB.Walk(id, st.claims[id] or 0, buy)
		if not c then return nil end
		p.cost, p.past, p.short, p.top, p.src, p.t = c, past, short, top or 0, src, t
	end
	return p
end

local function Commit(st, p)
	st.pool[p.id] = Pool(st, p.id) - p.bags
	if p.buy > 0 then
		st.claims[p.id] = (st.claims[p.id] or 0) + p.buy
		local b = st.buys[p.id]
		if not b then
			b = { id = p.id, n = 0, cost = 0, top = 0, past = 0, short = 0, vendor = WB.VENDOR[p.id] ~= nil }
			st.buys[p.id] = b
		end
		b.n, b.cost = b.n + p.buy, b.cost + p.cost
		b.top, b.past, b.short = max(b.top, p.top or 0), b.past + p.past, b.short + p.short
		b.src, b.t = p.src or b.src, p.t or b.t
	end
end

-- the plan's shopping: what to buy at the AH (cheapest first) and from a vendor
local function Shopping(st)
	local ah, vendor, total, oldest, src = {}, {}, 0, nil, nil
	for _, b in pairs(st.buys) do
		b.name = WB.ItemName(b.id)
		total = total + b.cost
		if b.vendor then
			vendor[#vendor + 1] = b
		else
			ah[#ah + 1] = b
			if b.t and (not oldest or b.t < oldest) then oldest, src = b.t, b.src end
		end
	end
	local byName = function(a, b) return a.name < b.name end
	table.sort(ah, byName)
	table.sort(vendor, byName)
	return { ah = ah, vendor = vendor, total = total, oldest = oldest, src = src }
end

-- ---------------------------------------------------------------------------
-- Writs
-- ---------------------------------------------------------------------------

-- what doing writ c costs on top of the plan in st; nil when it can't be bought
local function WritOption(st, c)
	local w = c.w
	local writ = Get(st, c.id, 1)
	if not writ or writ.short > 0 then return nil end
	local n = w.n or 1
	local ah = Get(st, w.req, n)
	local craft
	local made, reagents = WB.Recipe(w.req)
	if made then
		local bags = min(Pool(st, w.req), n)
		local crafts = ceil((n - bags) / made)
		craft = { cost = 0, past = 0, short = 0, parts = {} }
		if bags > 0 then
			craft.parts[1] = { id = w.req, n = bags, bags = bags, buy = 0, cost = 0, past = 0, short = 0 }
		end
		for _, rg in ipairs(crafts > 0 and reagents or {}) do
			local p = Get(st, rg[1], rg[2] * crafts)
			if not p then craft = nil; break end
			craft.parts[#craft.parts + 1] = p
			craft.cost, craft.past, craft.short = craft.cost + p.cost, craft.past + p.past, craft.short + p.short
		end
	end
	local ahOK = ah and ah.short == 0
	local craftOK = craft and craft.short == 0
	local o = { c = c, parts = { writ } }
	if craftOK and (not ahOK or craft.cost < ah.cost) then
		o.crafted = true
		for _, p in ipairs(craft.parts) do o.parts[#o.parts + 1] = p end
	elseif ahOK then
		o.parts[2] = ah
	else
		return nil -- fewer listed than it needs, and no recipe to make it
	end
	o.cost, o.past = 0, 0
	for _, p in ipairs(o.parts) do o.cost, o.past = o.cost + p.cost, o.past + p.past end
	o.pouch = WB.Pouch(w.tier)
	o.net = o.cost - o.pouch
	o.per = o.net / c.rep
	return o
end

local function CommitOption(st, o)
	for _, p in ipairs(o.parts) do Commit(st, p) end
end

-- target: rep wanted (nil: every writ that pays for itself)
function WB.PlanWrits(target)
	local cands = WB.WritsLeft()
	local st, used, picks = NewState(), {}, {}
	local rep = 0
	while not (target and rep >= target) do
		local best
		for _, c in ipairs(cands) do
			if not used[c.id] then
				local o = WritOption(st, c)
				if o and (not best or o.per < best.per) then best = o end
			end
		end
		if not best or (not target and best.net > 0) then break end
		CommitOption(st, best)
		used[best.c.id] = true
		picks[#picks + 1] = best
		rep = rep + best.c.rep
	end
	-- picks not needed to reach the target, dearest per rep first, leave; the
	-- rest are priced again in the order they were picked
	if target and rep > target and #picks > 1 then
		local order = {}
		for i, o in ipairs(picks) do order[i] = o end
		table.sort(order, function(a, b) return a.per > b.per end)
		local drop, left = {}, rep
		for _, o in ipairs(order) do
			if left - o.c.rep >= target then drop[o] = true; left = left - o.c.rep end
		end
		if next(drop) then
			local kept = {}
			st, rep = NewState(), 0
			for _, o in ipairs(picks) do
				if not drop[o] then
					local again = WritOption(st, o.c)
					if again then
						CommitOption(st, again)
						kept[#kept + 1] = again
						rep = rep + o.c.rep
					end
				end
			end
			picks = kept
		end
	end
	-- what the next few cheapest would cost on top, to compare
	local more = {}
	if not target then
		local inPlan = {}
		for _, o in ipairs(picks) do inPlan[o.c.id] = true end
		for _, c in ipairs(cands) do
			if not inPlan[c.id] then
				local o = WritOption(st, c)
				if o then more[#more + 1] = o end
			end
		end
		table.sort(more, function(a, b) return a.per < b.per end)
		for i = #more, 11, -1 do more[i] = nil end
	end
	local cost, pouch = 0, 0
	for _, o in ipairs(picks) do cost, pouch = cost + o.cost, pouch + o.pouch end
	return {
		kind = "writs", target = target, picks = picks, rep = rep, cost = cost, pouch = pouch,
		reached = not target or rep >= target, left = #cands, more = more, shop = Shopping(st),
	}
end

-- ---------------------------------------------------------------------------
-- Merchant's Favor
-- ---------------------------------------------------------------------------

function WB.FavorHave()
	return WritPath_FavorHave and WritPath_FavorHave() or nil
end

-- needed: Favor wanted on top of what you have
function WB.PlanFavor(needed)
	local s = WB.db.settings
	local mult = 1 + 0.05 * (s.perk or 0)
	local printed = ceil(needed / mult)
	local aim = ceil(printed * (1 + (s.buffer or 0) / 100))
	local level = UnitLevel("player") or 60
	if level < 10 then level = 60 end -- a bank alt: the crates are for another character
	local st, groups, byKey = NewState(), {}, {}
	local earned, cost, back, steps, locked = 0, 0, 0, 0, 0
	for _, c in ipairs(WritPath_Crates or {}) do
		if level < c[3] then locked = locked + 1 end
	end
	while earned < aim and steps < 2000 do
		steps = steps + 1
		local best
		for _, c in ipairs(WritPath_Crates or {}) do
			if level >= c[3] then
				local crate = Get(st, c[1], 1)
				if crate and crate.short == 0 then
					for fi, f in ipairs(c[6]) do
						local fill = Get(st, f[1], f[2])
						if fill and fill.short == 0 then
							local per = (crate.cost + fill.cost - c[5]) / c[4]
							if not best or per < best.per then
								best = { c = c, fi = fi, f = f, crate = crate, fill = fill, per = per }
							end
						end
					end
				end
			end
		end
		if not best then break end
		Commit(st, best.crate)
		Commit(st, best.fill)
		local c = best.c
		earned, back = earned + c[4], back + c[5]
		local spend = best.crate.cost + best.fill.cost
		cost = cost + spend
		local key = c[1] .. ":" .. best.fi
		local g = byKey[key]
		if not g then
			g = { crate = c[1], name = c[2], favor = c[4], silver = c[5], fill = best.f[1], per = best.f[2], count = 0, cost = 0, past = 0 }
			byKey[key] = g
			groups[#groups + 1] = g
		end
		g.count, g.cost = g.count + 1, g.cost + spend
		g.past = g.past + best.crate.past + best.fill.past
	end
	table.sort(groups, function(a, b) return a.count * a.favor > b.count * b.favor end)
	return {
		kind = "favor", needed = needed, mult = mult, printed = printed, aim = aim, earned = earned,
		expected = math.floor(earned * mult), cost = cost, back = back, groups = groups,
		reached = earned >= aim, locked = locked, shop = Shopping(st),
	}
end
