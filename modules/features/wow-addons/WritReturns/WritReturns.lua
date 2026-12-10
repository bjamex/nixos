-- WritReturns: an add-on to Inri's WritMaster (/writ), so it survives that
-- addon's CurseForge updates instead of being a patch to it.
--
-- In WritMaster's Writs tab it
--   * ticks the writs this character turned in since the daily reset (a green
--     check and "(today)"); writs done before that keep WritMaster's "(done)".
--     Today's turn-ins are logged from the moment this addon is loaded (plus
--     WritPath's turn-in log); ones from earlier today show as "(done)".
--   * adds two columns: Pouch (the Coin Pouch gold a writ of that tier pays)
--     and Net (pouch minus WritMaster's writ + item cost). Click Net to sort
--     by it, best return first.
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
-- tier, the patch notes' maximum is shown in grey.
--
-- It hooks WritMaster through its global (_G.InriWritMaster) and its list
-- widget's SetColumns/SetData, so a WritMaster update that renames the "Total"
-- column or those methods turns this addon off quietly rather than breaking it.
-- /wr prints today's turn-ins and what has been learned.

local ADDON = ...
local WM = _G.InriWritMaster
if type(WM) ~= "table" or type(WM.H) ~= "table" then return end
local H = WM.H
local col = H.col
local fmt, floor, abs = string.format, math.floor, math.abs

local PATCH_REP = { J = 175, E = 225, A = 300 }
local POUCH_MAX = { J = 10000, E = 25000, A = 60000 } -- "up to" 1g / 2g 50s / 6g
local TIER_LONG = { J = "Journeyman", E = "Expert", A = "Artisan" }
local TODAY_ICON = "|TInterface\\RaidFrame\\ReadyCheck-Ready:13|t"

-- the Writs tab's columns, narrowed to make room for Pouch and Net
local WIDTH = {
	["Requested item"] = 176,
	["Writ"] = 66,
	["Item"] = 70,
	["Total"] = 70,
	["Rep/gold"] = 60,
	["Customer zone"] = 108,
}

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

local function Net(e)
	if not e.total then return nil end
	return (Pouch(e.w.t)) - e.total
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
-- Writs tab: columns, cells, tooltip, sort
-- ---------------------------------------------------------------------------

local patchedCols = setmetatable({}, { __mode = "k" })

-- the Writs tab's column list with Pouch and Net after Total; nil if it
-- doesn't look like the Writs tab (or WritMaster changed it)
local function WritCols(cols)
	if patchedCols[cols] then return patchedCols[cols], patchedCols[cols].at end
	if not (cols[1] and cols[1].title == "Requested item") then return nil end
	local out, at = {}, nil
	for _, c in ipairs(cols) do
		local n = {}
		for k, v in pairs(c) do n[k] = v end
		n.w = WIDTH[c.title] or c.w
		out[#out + 1] = n
		if c.title == "Total" then
			at = #out + 1
			out[#out + 1] = { title = "Pouch", w = 58, j = "RIGHT" }
			out[#out + 1] = { title = "Net", w = 66, j = "RIGHT", sort = "net", price = true }
		end
	end
	if not at then return nil end
	out.at = at
	patchedCols[cols] = out
	return out, at
end

local DONE = col("grey", " (done)")

local function ExtendCells(e, cells, at)
	local q = e.w.q
	if IsToday(q) then
		local name = cells[1] or ""
		local i = name:find(DONE, 1, true)
		if i then name = name:sub(1, i - 1) .. name:sub(i + #DONE) end
		cells[1] = name .. col("green", " (today)")
		cells[2] = TODAY_ICON
	end
	local gold, n = Pouch(e.w.t)
	local pouch = n > 0 and col("white", Coins(gold)) or col("grey", Coins(gold))
	local net = Net(e)
	local netText = net and (Signed(net) .. (e.complete and "" or col("grey", "*"))) or col("grey", "—")
	table.insert(cells, at, netText)
	table.insert(cells, at, pouch)
end

local function TooltipExtra(e)
	local w = e.w
	local rep, seen = Rep(w.t)
	local gold, n = Pouch(w.t)
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine(col("gold", "Expected return"))
	GameTooltip:AddDoubleLine("Reputation", rep .. col("grey", seen and "  (what you got last time)" or "  (patch notes)"))
	if n > 0 then
		GameTooltip:AddDoubleLine("Coin Pouch", Coins(gold) .. col("grey", fmt("  (average of %d)", n)))
	else
		GameTooltip:AddDoubleLine("Coin Pouch", "up to " .. Coins(gold) .. col("grey", "  (none logged yet)"))
	end
	if e.total then
		GameTooltip:AddDoubleLine("Cost (writ + item)", Coins(e.total) .. (e.complete and "" or col("grey", "  partial")))
		local net = Net(e)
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

local wrappedCells, wrappedTips = {}, {}

local function SortByNet(data)
	local s = WM.db and WM.db.settings
	if not (s and s.sort == "net") then return end
	local best = s.sortAsc -- first click (asc) puts the best return on top
	local nets = {}
	for _, e in ipairs(data) do nets[e] = Net(e) end
	table.sort(data, function(a, b)
		local na, nb = nets[a], nets[b]
		if (na == nil) ~= (nb == nil) then return na ~= nil end
		if na and na ~= nb then
			if best then return na > nb end
			return na < nb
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

	function L:SetColumns(cols, ...)
		local patched, at = WritCols(cols)
		self.wrAt = at
		return origCols(self, patched or cols, ...)
	end

	function L:SetData(data)
		local at = self.wrAt
		if at and type(data) == "table" then
			local cf = self.cellFn
			if cf and not wrappedCells[cf] then
				local f = function(e)
					local cells = cf(e)
					if type(cells) == "table" and type(e) == "table" and e.w then
						ExtendCells(e, cells, at)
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
			SortByNet(data)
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
			list[#list + 1] = {
				id = id,
				name = H.ItemName(id) or names[id],
				total = total,
				unit = WM.AHPrice and WM.AHPrice(id) or nil,
				writ = names[id] ~= nil,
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
	local cost, unpriced = 0, 0
	for _, it in ipairs(list) do
		it.writ = nil
		if it.unit then
			local bags = WritPath_BagCount and WritPath_BagCount(it.id) or 0
			cost = cost + it.unit * (it.total - bags)
		else
			unpriced = unpriced + 1
		end
	end
	WritPath_SetShopList(list)
	Print(fmt("Sent %d items for %d %swrit%s to WritPath's buy panel, about %s%s.", #list, writs,
		usePlan and "planned " or "", writs == 1 and "" or "s", Coins(cost),
		unpriced > 0 and fmt(" (+%d unpriced)", unpriced) or ""))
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
