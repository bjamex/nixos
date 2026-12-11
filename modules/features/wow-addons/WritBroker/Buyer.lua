-- WritBroker buy panel: the plan's shopping list beside the auction house, a
-- click per purchase (the game only lets an addon buy inside your click).
--
-- For each item it searches by itself, then the button says what your click
-- buys:
--   * a commodity: as many as you still need, cheapest units first, up to the
--     price cap. Click once for the game's firm quote, again to confirm it.
--   * an item (writs): the cheapest auction per unit, preferring one that
--     isn't a bigger stack than you need. One click buys it.
-- The cap is 25% over the dearest unit price the plan was worked out at; a
-- lot over it waits for Shift-click. Right-click the button to skip the item.
-- What's bought is counted here as it's confirmed, so purchases still in the
-- mail don't get bought twice. Your own auctions are never bought.

local _, WB = ...
local fmt, min, max = string.format, math.min, math.max
local col, Coins = WB.col, WB.Coins

local CAP = 1.25

local B = { phase = "idle" }
WB.Buyer = B

local function List() return WB.char and WB.char.shop end
local function Left(it) return max(0, it.n - (it.bought or 0)) end

local function Current()
	local l = List()
	if not l then return nil end
	if B.it and not B.it.skipped and Left(B.it) > 0 then return B.it end
	for _, it in ipairs(l.items) do
		if not it.skipped and Left(it) > 0 then return it end
	end
end

-- ---------------------------------------------------------------------------
-- Panel
-- ---------------------------------------------------------------------------

local panel, button, skipBtn, status, header, rows = nil, nil, nil, nil, nil, {}
local ROWS = 16
local offset = 0
local Render

local function Build()
	if panel then return end
	panel = CreateFrame("Frame", "WritBrokerBuyer", UIParent, "BackdropTemplate")
	panel:SetSize(300, 470)
	panel:SetFrameStrata("HIGH")
	panel:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	panel:SetBackdropColor(0.05, 0.05, 0.08, 0.95)
	panel:SetMovable(true)
	panel:EnableMouse(true)
	panel:RegisterForDrag("LeftButton")
	panel:SetScript("OnDragStart", panel.StartMoving)
	panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
	panel:EnableMouseWheel(true)
	panel:SetScript("OnMouseWheel", function(_, d)
		local l = List()
		local n = l and #l.items or 0
		offset = max(0, min(max(0, n - ROWS), offset - d * 3))
		Render()
	end)

	header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	header:SetPoint("TOPLEFT", 10, -10)
	header:SetPoint("TOPRIGHT", -28, -10)
	header:SetJustifyH("LEFT")

	local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 2, 2)

	button = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	button:SetSize(280, 36)
	button:SetPoint("TOP", 0, -32)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:SetScript("OnClick", function(_, btn) B.Click(btn) end)

	status = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	status:SetPoint("TOPLEFT", 10, -74)
	status:SetPoint("TOPRIGHT", -10, -74)
	status:SetJustifyH("LEFT")
	status:SetJustifyV("TOP")
	status:SetHeight(42)

	for i = 1, ROWS do
		local r = CreateFrame("Button", nil, panel)
		r:SetSize(280, 20)
		r:SetPoint("TOPLEFT", 10, -120 - (i - 1) * 20)
		r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		r.name:SetPoint("LEFT", 0, 0)
		r.name:SetWidth(170)
		r.name:SetJustifyH("LEFT")
		r.n = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		r.n:SetPoint("LEFT", 172, 0)
		r.n:SetWidth(50)
		r.n:SetJustifyH("RIGHT")
		r.cost = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		r.cost:SetPoint("RIGHT", 0, 0)
		r.cost:SetWidth(60)
		r.cost:SetJustifyH("RIGHT")
		r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		r:SetScript("OnClick", function(self, btn)
			local it = self.it
			if not it then return end
			if btn == "RightButton" then
				it.skipped = not it.skipped
				if B.it == it then B.it = nil; B.Search() end
			elseif not it.skipped and Left(it) > 0 and B.phase ~= "quote" and B.phase ~= "confirm" and B.phase ~= "buying" then
				B.it = it
				B.Search()
			end
			Render()
		end)
		rows[i] = r
	end

	skipBtn = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	skipBtn:SetPoint("BOTTOMLEFT", 10, 10)
	skipBtn:SetPoint("BOTTOMRIGHT", -10, 10)
	skipBtn:SetJustifyH("LEFT")
	skipBtn:SetText("Click a row to buy it next, right-click to skip it. Right-click the button skips the item it's on.")
	skipBtn:SetWordWrap(true)
end

local function Dock()
	if not panel then return end
	panel:ClearAllPoints()
	local ah = _G.AuctionHouseFrame or _G.AuctionFrame
	if ah and ah:IsShown() then
		panel:SetPoint("TOPLEFT", ah, "TOPRIGHT", 4, 0)
	else
		panel:SetPoint("CENTER")
	end
end

function Render()
	if not (panel and panel:IsShown()) then return end
	local l = List()
	if not l then
		header:SetText("WritBroker: nothing to buy")
		button:SetText("No list: plan one in /wb")
		button:Disable()
		status:SetText("")
		for _, r in ipairs(rows) do r:Hide() end
		return
	end
	local spent, left, done = 0, 0, true
	for _, it in ipairs(l.items) do
		spent = spent + (it.paid or 0)
		if not it.skipped and Left(it) > 0 then
			done = false
			left = left + (it.unit or 0) * Left(it)
		end
	end
	header:SetText(fmt("%s  %s", col("blue", "WritBroker"), col("white", l.title or "Shopping")))
	local it = B.it
	local ph = B.phase
	button:Enable()
	if done then
		button:SetText("All bought")
		button:Disable()
		status:SetText(fmt("Spent %s. %s", Coins(spent),
			l.kind == "writs" and "Press Route in /wb for WritPath's guide to the customers." or "Fill the crates and hand them in."))
	elseif ph == "searching" then
		button:SetText("Searching: " .. WB.ItemName(it.id))
		button:Disable()
		status:SetText(fmt("Spent %s so far, about %s left.", Coins(spent), Coins(left)))
	elseif ph == "ready" or ph == "over" then
		local p = B.pick
		button:SetText(fmt("%s %dx %s: %s", ph == "over" and "Over cap:" or "Buy", p.qty, WB.ItemName(it.id), Coins(p.total)))
		local each = fmt("%s each", Coins(p.total / p.qty))
		if ph == "over" then
			status:SetText(col("orange", fmt("%s, over the %s cap (25%% over the plan's price). Shift-click buys it anyway; right-click skips.",
				each, Coins((it.unit or 0) * CAP))))
		else
			status:SetText(fmt("%s. Need %d more of it. Spent %s, about %s left.", each, Left(it), Coins(spent), Coins(left)))
		end
	elseif ph == "quote" then
		button:SetText("Getting the price...")
		button:Disable()
		status:SetText("")
	elseif ph == "confirm" then
		button:SetText(fmt("Confirm %dx for %s", B.pick.qty, Coins(B.quote or B.pick.total)))
		local warn = B.quote and B.quote > B.pick.total * 1.02
		status:SetText(warn and col("orange", fmt("Dearer than the search showed (%s): someone bought the cheapest. Right-click cancels.", Coins(B.pick.total)))
			or "The game's firm price. Click to buy, right-click to cancel.")
	elseif ph == "buying" then
		button:SetText("Buying...")
		button:Disable()
	elseif ph == "none" then
		button:SetText("None listed: " .. WB.ItemName(it.id) .. " (click to skip)")
		status:SetText(col("orange", "Nothing of it on the auction house (that isn't yours)."))
	elseif ph == "wait" then
		button:SetText("Auction house busy: click again")
		status:SetText("")
	else
		button:SetText("Start buying")
		status:SetText(fmt("%d items, about %s.", #l.items, Coins(left)))
	end
	for i, r in ipairs(rows) do
		local x = l.items[i + offset]
		r.it = x
		if x then
			local cur = x == B.it
			local nm = WB.ItemName(x.id)
			r.name:SetText((cur and col("gold", "> ") or "") .. (x.skipped and col("grey", nm .. " (skipped)") or (Left(x) == 0 and col("green", nm) or nm)))
			r.n:SetText(fmt("%d/%d", x.bought or 0, x.n))
			r.cost:SetText(col("grey", Coins(x.paid and x.paid > 0 and x.paid or x.est)))
			r:Show()
		else
			r:Hide()
		end
	end
end
B.Render = function() Render() end

function B.Open()
	Build()
	Dock()
	panel:Show()
	if B.phase == "idle" and Current() and B.ahOpen then B.Search() end
	Render()
end

-- ---------------------------------------------------------------------------
-- Searching and choosing
-- ---------------------------------------------------------------------------

local function Ready()
	local ca = C_AuctionHouse
	return not ca.IsThrottledMessageSystemReady or ca.IsThrottledMessageSystemReady()
end

local searchToken = 0
function B.Search()
	local it = Current()
	B.it, B.pick, B.quote = it, nil, nil
	if not it or not B.ahOpen then B.phase = "idle"; Render(); return end
	B.phase = "searching"
	Render()
	searchToken = searchToken + 1
	local token = searchToken
	local function send(tries)
		if token ~= searchToken or B.phase ~= "searching" then return end
		if not Ready() then
			if tries < 20 then C_Timer.After(0.3, function() send(tries + 1) end) end
			return
		end
		C_AuctionHouse.SendSearchQuery(C_AuctionHouse.MakeItemKey(it.id), {}, true)
		-- no answer: ask again
		C_Timer.After(5, function()
			if token == searchToken and B.phase == "searching" and tries < 3 then send(tries + 1) end
		end)
	end
	send(0)
end

local function Decide(pick)
	B.pick = pick
	if not pick then
		B.phase = "none"
	elseif B.it.unit and B.it.unit > 0 and pick.total > B.it.unit * CAP * pick.qty + 0.5 then
		B.phase = "over"
	else
		B.phase = "ready"
	end
	Render()
end

-- commodities: as many as still needed, cheapest units first; units over the
-- cap only when nothing under it is left
local function ChooseCommodity(id)
	local it, ca = B.it, C_AuctionHouse
	local need, capU = Left(it), it.unit and it.unit > 0 and it.unit * CAP or nil
	local got, total, any = 0, 0, nil
	for k = 1, ca.GetNumCommoditySearchResults(id) or 0 do
		local r = ca.GetCommoditySearchResultInfo(id, k)
		if r and r.unitPrice and r.quantity then
			local q = r.quantity - (r.numOwnerItems or 0)
			if q > 0 then
				any = any or { kind = "commodity", id = id, qty = min(q, need), total = r.unitPrice * min(q, need) }
				if got < need and (not capU or r.unitPrice <= capU) then
					local take = min(q, need - got)
					got, total = got + take, total + take * r.unitPrice
				end
			end
		end
	end
	if got > 0 then return { kind = "commodity", id = id, qty = got, total = total } end
	return any -- over the cap (Decide says so), or nil: none listed
end

-- items: each auction bought whole; the cheapest per unit that isn't more than
-- you need, else the cheapest per unit
local function ChooseItem(itemKey)
	local it, ca = B.it, C_AuctionHouse
	local need, fit, any = Left(it), nil, nil
	for k = 1, ca.GetNumItemSearchResults(itemKey) or 0 do
		local r = ca.GetItemSearchResultInfo(itemKey, k)
		if r and r.buyoutAmount and r.buyoutAmount > 0 and r.auctionID and not (r.containsOwnerItem or r.containsAccountItem) then
			local q = r.quantity or 1
			local p = { kind = "item", auctionID = r.auctionID, qty = q, total = r.buyoutAmount, unit = r.buyoutAmount / q }
			if q <= need and (not fit or p.unit < fit.unit) then fit = p end
			if not any or p.unit < any.unit then any = p end
		end
	end
	return fit or any
end

-- ---------------------------------------------------------------------------
-- Buying (inside your click)
-- ---------------------------------------------------------------------------

local function Bought(qty, paid)
	local it = B.it
	it.bought = (it.bought or 0) + qty
	it.paid = (it.paid or 0) + (paid or 0)
	WB.Print(fmt("Bought %s x%d for %s.", WB.ItemName(it.id), qty, Coins(paid or 0)))
	B.pending = nil
	B.Search()
end

local function Buy()
	local p = B.pick
	if not Ready() then B.phase = "wait"; Render(); return end
	if p.kind == "item" then
		B.phase = "buying"
		B.pending = { auctionID = p.auctionID, qty = p.qty, paid = p.total }
		C_AuctionHouse.PlaceBid(p.auctionID, p.total)
	else
		B.phase = "quote"
		C_AuctionHouse.StartCommoditiesPurchase(p.id, p.qty)
	end
	Render()
end

function B.Click(btn)
	local ph = B.phase
	if btn == "RightButton" then
		if ph == "confirm" or ph == "quote" then
			if C_AuctionHouse.CancelCommoditiesPurchase then C_AuctionHouse.CancelCommoditiesPurchase() end
			B.Search()
		elseif B.it and ph ~= "buying" then
			B.it.skipped = true
			B.Search()
		end
		return
	end
	if ph == "ready" or (ph == "over" and IsShiftKeyDown()) or (ph == "wait" and B.pick) then
		Buy()
	elseif ph == "confirm" then
		B.phase = "buying"
		B.pending = { qty = B.pick.qty, paid = B.quote or B.pick.total }
		C_AuctionHouse.ConfirmCommoditiesPurchase(B.pick.id, B.pick.qty)
		Render()
	elseif ph == "none" then
		B.it.skipped = true
		B.Search()
	elseif ph == "idle" or ph == "wait" then
		B.Search()
	end
end

-- ---------------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------------

local ev = CreateFrame("Frame")
for _, e in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "COMMODITY_SEARCH_RESULTS_UPDATED",
	"ITEM_SEARCH_RESULTS_UPDATED", "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE",
	"COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED", "AUCTION_HOUSE_PURCHASE_COMPLETED",
	"AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", "UI_ERROR_MESSAGE" }) do
	pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, event, a1, a2)
	if event == "AUCTION_HOUSE_SHOW" then
		B.ahOpen = true
		B.phase = "idle"
		if Current() then
			B.Open()
		end
	elseif event == "AUCTION_HOUSE_CLOSED" then
		B.ahOpen = false
		B.phase, B.pick, B.pending = "idle", nil, nil
		if panel then panel:Hide() end
	elseif not B.it then
		return
	elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
		if B.phase == "searching" and a1 == B.it.id then Decide(ChooseCommodity(a1)) end
	elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
		if B.phase == "searching" and type(a1) == "table" and a1.itemID == B.it.id then Decide(ChooseItem(a1)) end
	elseif event == "COMMODITY_PRICE_UPDATED" then
		if B.phase == "quote" then
			B.quote = a2
			B.phase = "confirm"
			Render()
		end
	elseif event == "COMMODITY_PRICE_UNAVAILABLE" or event == "COMMODITY_PURCHASE_FAILED" then
		if B.phase == "quote" or B.phase == "buying" or B.phase == "confirm" then
			WB.Print(col("orange", "That purchase didn't go through; looking again."))
			B.Search()
		end
	elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
		if B.phase == "buying" and B.pending then Bought(B.pending.qty, B.pending.paid) end
	elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
		if B.phase == "buying" and B.pending and B.pending.auctionID == a1 then Bought(B.pending.qty, B.pending.paid) end
	elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
		if B.phase == "searching" then C_Timer.After(1, B.Search) end
	elseif event == "UI_ERROR_MESSAGE" then
		-- an item auction gone, or not enough gold: look again rather than wait forever
		if B.phase == "buying" and B.pending and B.pending.auctionID then
			C_Timer.After(0.5, function() if B.phase == "buying" then B.Search() end end)
		end
	end
end)

-- a new shopping list from a plan: { title, kind, items = { {id, n, unit, est}, ... } }
function WB.SetShopping(list)
	WB.char.shop = list
	B.it, B.phase, offset = nil, "idle", 0
	if B.ahOpen then B.Open() else Render() end
end
