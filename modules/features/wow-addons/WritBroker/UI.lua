-- WritBroker window (/wb): a Writs and a Favor tab, each with a target box,
-- Plan, the plan itself, and Buy list (the plan's AH shopping to the buy
-- panel). Route hands over to WritPath's planner and guide, which routes the
-- writs you have once their items are in your bags.
--
-- /wb                 open or close the window
-- /wb writs <rep>     plan writs for that much more rep (no number: the ones that pay)
-- /wb favor <favor>   plan crates for that much more Merchant's Favor
-- /wb perk <0-3>      your Performance Bonus rank (default 3)
-- /wb buffer <%>      extra printed Favor against bad luck (default 5)
-- /wb buy             open the buy panel
-- /wb depth           what the prices are from

local _, WB = ...
local fmt, floor = string.format, math.floor
local col, Coins = WB.col, WB.Coins

local function Num(n)
	local s = tostring(floor(n + 0.5))
	return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

-- ---------------------------------------------------------------------------
-- A plan as text
-- ---------------------------------------------------------------------------

local function Flags(past, short)
	if (short or 0) > 0 then return col("orange", " !") end
	if (past or 0) > 0 then return col("grey", " ?") end
	return ""
end

local function ShopLines(L, shop)
	if #shop.ah > 0 then
		L[#L + 1] = " "
		L[#L + 1] = col("gold", "To buy at the auction house") .. col("grey", " (cheapest first, up the listings)")
		for _, b in ipairs(shop.ah) do
			L[#L + 1] = fmt("  %s x%d  %s%s", b.name, b.n, Coins(b.cost),
				col("grey", b.n > 1 and fmt("  (%s each on average, up to %s)", Coins(b.cost / b.n), Coins(b.top)) or "")) .. Flags(b.past, b.short)
		end
	end
	if #shop.vendor > 0 then
		L[#L + 1] = " "
		L[#L + 1] = col("gold", "From a vendor")
		for _, b in ipairs(shop.vendor) do L[#L + 1] = fmt("  %s x%d  %s", b.name, b.n, Coins(b.cost)) end
	end
	local anyPast = false
	for _, b in ipairs(shop.ah) do if b.past > 0 then anyPast = true end end
	L[#L + 1] = " "
	if anyPast then
		L[#L + 1] = col("grey", "? = more than the listings known for it: priced at the dearest known, so at least that.")
	end
	L[#L + 1] = col("grey", "Prices: " .. (shop.src or "none") .. (shop.oldest and (", " .. WB.Ago(shop.oldest)) or "") .. ". " .. WB.DepthStatus())
end

local function WritsText(p)
	local L = {}
	if p.target then
		L[#L + 1] = fmt("%s %d writs, %s rep%s", col("gold", "Plan:"), #p.picks, col("white", Num(p.rep)),
			p.reached and "" or col("orange", fmt(" (short of %s: not enough writs left that can be bought)", Num(p.target))))
	else
		L[#L + 1] = fmt("%s the %d writs that pay for themselves, %s rep", col("gold", "Plan:"), #p.picks, col("white", Num(p.rep)))
	end
	local net = p.cost - p.pouch
	L[#L + 1] = fmt("Cost %s, Coin Pouches back about %s: %s", Coins(p.cost), Coins(p.pouch),
		net <= 0 and col("green", "+" .. Coins(-net) .. " profit") or col("white", Coins(net) .. " net")
			.. col("grey", fmt(" (%s a rep)", Coins(net / math.max(1, p.rep)))))
	L[#L + 1] = " "
	for _, o in ipairs(p.picks) do
		local w = o.c.w
		L[#L + 1] = fmt("  %s %s  %s%s%s", w.name, col("grey", fmt("(%s, %d rep)", w.tier, o.c.rep)),
			o.net <= 0 and col("green", "+" .. Coins(-o.net)) or col("white", "-" .. Coins(o.net)),
			o.crafted and col("blue", "  craft") or "", Flags(o.past, 0))
	end
	if p.more and #p.more > 0 then
		L[#L + 1] = " "
		L[#L + 1] = col("gold", "Next cheapest") .. col("grey", " (on top of the plan)")
		for _, o in ipairs(p.more) do
			L[#L + 1] = fmt("  %s %s  -%s  %s a rep", o.c.w.name, col("grey", fmt("(%s, %d rep)", o.c.w.tier, o.c.rep)),
				Coins(o.net), Coins(o.net / o.c.rep))
		end
	end
	ShopLines(L, p.shop)
	return table.concat(L, "\n")
end

local function FavorText(p)
	local L = {}
	local s = WB.db.settings
	L[#L + 1] = fmt("Need %s more Favor. Perk rank %d: +%d%% on average, so %s printed Favor; with the %d%% buffer, %s.",
		col("white", Num(p.needed)), s.perk, floor((p.mult - 1) * 100 + 0.5), Num(p.printed), s.buffer, col("white", Num(p.aim)))
	local n = 0
	for _, g in ipairs(p.groups) do n = n + g.count end
	L[#L + 1] = fmt("%s %d crates, %s printed Favor (about %s with the perk) for %s; %s silver back.%s",
		col("gold", "Plan:"), n, Num(p.earned), Num(p.expected), col("white", Coins(p.cost)), Coins(p.back),
		p.reached and "" or col("orange", " Short: not enough crates and fillings listed."))
	if p.locked > 0 then L[#L + 1] = col("grey", fmt("(%d crates need a higher level to fill.)", p.locked)) end
	L[#L + 1] = " "
	for _, g in ipairs(p.groups) do
		L[#L + 1] = fmt("  %dx %s with %d %s  %s%s", g.count, g.name, g.per, WB.ItemName(g.fill), Coins(g.cost),
			col("grey", fmt("  (%s a Favor)", Coins((g.cost - g.silver * g.count) / (g.favor * g.count))))) .. Flags(g.past, 0)
	end
	ShopLines(L, p.shop)
	return table.concat(L, "\n")
end

-- ---------------------------------------------------------------------------
-- Window
-- ---------------------------------------------------------------------------

local win, tabs, box, label, info, text, scroll, buyBtn, routeBtn
local tab = "writs"
local lastPlan = {}

local function ShowPlan()
	local p = lastPlan[tab]
	if not p then
		text:SetText(col("grey", tab == "writs"
			and "Type how much more rep you need and press Plan. Leave it empty for every writ that pays for itself."
			or "Type how much more Merchant's Favor you need and press Plan."))
	else
		text:SetText(p.kind == "writs" and WritsText(p) or FavorText(p))
	end
	scroll:SetVerticalScroll(0)
	buyBtn:SetEnabled(p ~= nil and #p.shop.ah > 0)
end

local function ShowInfo()
	if tab == "writs" then
		label:SetText("Rep needed:")
		info:SetText(WritPath_WritsDoneLine and WritPath_WritsDoneLine() or "")
	else
		label:SetText("Favor needed:")
		local have = WB.FavorHave()
		local s = WB.db.settings
		info:SetText(fmt("You have %s Merchant's Favor. Perk rank %d, buffer %d%% (/wb perk, /wb buffer).",
			have and Num(have) or "?", s.perk, s.buffer))
	end
end

local function Plan()
	local n = tonumber(box:GetText())
	if tab == "writs" then
		lastPlan.writs = WB.PlanWrits(n and n > 0 and n or nil)
	else
		if not (n and n > 0) then WB.Print("Type how much more Favor you need first."); return end
		lastPlan.favor = WB.PlanFavor(n)
	end
	ShowPlan()
end

local function SelectTab(t)
	tab = t
	for k, b in pairs(tabs) do
		if k == t then b:LockHighlight() else b:UnlockHighlight() end
	end
	box:SetText(lastPlan[t] and tostring(lastPlan[t].target or lastPlan[t].needed or "") or "")
	ShowInfo()
	ShowPlan()
end

local function SendToBuyer()
	local p = lastPlan[tab]
	if not p then return end
	local items = {}
	for _, b in ipairs(p.shop.ah) do
		items[#items + 1] = { id = b.id, n = b.n, unit = b.top > 0 and b.top or nil, est = b.cost }
	end
	-- writs first, then what they're made of or filled with
	table.sort(items, function(a, b)
		local wa, wb = WritPath_Writs[a.id] ~= nil, WritPath_Writs[b.id] ~= nil
		if wa ~= wb then return wa end
		return WB.ItemName(a.id) < WB.ItemName(b.id)
	end)
	local title = p.kind == "writs" and fmt("%d writs, %s rep", #p.picks, Num(p.rep))
		or fmt("Favor: %s printed", Num(p.earned))
	WB.SetShopping({ title = title, kind = p.kind, items = items, t = time() })
	WB.Print(fmt("Buy list ready: %d items, about %s. %s", #items, Coins(p.shop.total),
		WB.Buyer.ahOpen and "It's beside the auction house." or "It opens beside the auction house."))
end

local function Build()
	if win then return end
	win = CreateFrame("Frame", "WritBrokerFrame", UIParent, "BackdropTemplate")
	win:SetSize(560, 520)
	win:SetPoint("CENTER")
	win:SetFrameStrata("DIALOG")
	win:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	win:SetBackdropColor(0.05, 0.05, 0.08, 0.96)
	win:SetMovable(true)
	win:EnableMouse(true)
	win:RegisterForDrag("LeftButton")
	win:SetScript("OnDragStart", win.StartMoving)
	win:SetScript("OnDragStop", win.StopMovingOrSizing)
	table.insert(UISpecialFrames, "WritBrokerFrame")

	local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 12, -12)
	title:SetText(col("blue", "WritBroker"))
	local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 2, 2)

	tabs = {}
	for i, t in ipairs({ { "writs", "Writs" }, { "favor", "Favor" } }) do
		local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
		b:SetSize(80, 22)
		b:SetPoint("TOPLEFT", 120 + (i - 1) * 84, -10)
		b:SetText(t[2])
		b:SetScript("OnClick", function() SelectTab(t[1]) end)
		tabs[t[1]] = b
	end

	label = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	label:SetPoint("TOPLEFT", 14, -46)
	box = CreateFrame("EditBox", nil, win, "InputBoxTemplate")
	box:SetSize(90, 20)
	box:SetPoint("TOPLEFT", 120, -42)
	box:SetAutoFocus(false)
	box:SetNumeric(true)
	box:SetScript("OnEnterPressed", function(self) self:ClearFocus(); Plan() end)
	local plan = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
	plan:SetSize(80, 22)
	plan:SetPoint("LEFT", box, "RIGHT", 10, 0)
	plan:SetText("Plan")
	plan:SetScript("OnClick", function() box:ClearFocus(); Plan() end)

	info = win:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	info:SetPoint("TOPLEFT", 14, -70)
	info:SetPoint("TOPRIGHT", -14, -70)
	info:SetJustifyH("LEFT")

	scroll = CreateFrame("ScrollFrame", "WritBrokerScroll", win, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", 12, -88)
	scroll:SetPoint("BOTTOMRIGHT", -32, 44)
	local child = CreateFrame("Frame", nil, scroll)
	child:SetSize(500, 10)
	scroll:SetScrollChild(child)
	text = child:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	text:SetPoint("TOPLEFT")
	text:SetWidth(500)
	text:SetJustifyH("LEFT")
	text:SetJustifyV("TOP")
	text:SetSpacing(2)
	hooksecurefunc(text, "SetText", function() child:SetHeight(math.max(10, text:GetStringHeight() + 10)) end)

	buyBtn = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
	buyBtn:SetSize(110, 24)
	buyBtn:SetPoint("BOTTOMLEFT", 12, 12)
	buyBtn:SetText("Buy list")
	buyBtn:SetScript("OnClick", SendToBuyer)
	routeBtn = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
	routeBtn:SetSize(110, 24)
	routeBtn:SetPoint("LEFT", buyBtn, "RIGHT", 8, 0)
	routeBtn:SetText("Route")
	routeBtn:SetScript("OnClick", function()
		if WritPath_OpenPlanner then
			WritPath_OpenPlanner("mine")
			WB.Print("WritPath's planner is open with the writs you can hand in now: press Start route there.")
		end
	end)
	local again = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
	again:SetSize(110, 24)
	again:SetPoint("BOTTOMRIGHT", -12, 12)
	again:SetText("Replan")
	again:SetScript("OnClick", Plan)
	SelectTab(tab)
end

function WB.Toggle()
	Build()
	if win:IsShown() then win:Hide() else win:Show(); ShowInfo() end
end

function WB.PlanText(p) return p.kind == "writs" and WritsText(p) or FavorText(p) end

-- ---------------------------------------------------------------------------
-- /wb
-- ---------------------------------------------------------------------------

SLASH_WRITBROKER1 = "/wb"
SLASH_WRITBROKER2 = "/writbroker"
SlashCmdList.WRITBROKER = function(msg)
	local cmd, arg = strlower(strtrim(msg or "")):match("^(%S*)%s*(.-)$")
	local n = tonumber(arg)
	if cmd == "" then
		WB.Toggle()
	elseif cmd == "writs" or cmd == "favor" then
		Build()
		win:Show()
		SelectTab(cmd)
		box:SetText(n and tostring(n) or "")
		if n or cmd == "writs" then Plan() end
	elseif cmd == "perk" and n and n >= 0 and n <= 3 then
		WB.db.settings.perk = floor(n)
		WB.Print(fmt("Performance Bonus rank %d: crates pay %d%% more Favor on average.", n, n * 5))
	elseif cmd == "buffer" and n and n >= 0 and n <= 50 then
		WB.db.settings.buffer = floor(n)
		WB.Print(fmt("Favor plans aim %d%% over the average, against bad luck on the doubles.", n))
	elseif cmd == "buy" then
		WB.Buyer.Open()
	elseif cmd == "depth" then
		WB.Print(WB.DepthStatus())
	else
		WB.Print("/wb  window   /wb writs [rep]   /wb favor <favor>   /wb perk <0-3>   /wb buffer <%>   /wb buy   /wb depth")
	end
end
