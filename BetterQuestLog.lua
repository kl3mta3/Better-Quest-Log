local addonName = ...

local DETAILS_WIDTH = 320
local CHAT_ICON = "Interface\\ChatFrame\\UI-ChatIcon-Chat-Up"
local GEAR_ICON = "Interface\\Buttons\\UI-OptionsButton"
local SIZES = {
	small = { row = 18, scale = 1, rowFont = "GameFontHighlightSmall", bodyFont = "GameFontHighlight" },
	medium = { row = 21, scale = 1.15, rowFont = "GameFontHighlight", bodyFont = "GameFontHighlightMedium" },
	large = { row = 25, scale = 1.35, rowFont = "GameFontHighlightLarge", bodyFont = "GameFontHighlightLarge" },
}
local DONE_ICON = "Interface\\RaidFrame\\ReadyCheck-Ready"
local COLS = { "select", "level", "name", "status", "xp", "location" }
local LABELS = { level = "Lvl", name = "Name", status = "", xp = "XP", location = "Location" }
local JUSTIFY = { level = "LEFT", name = "LEFT", xp = "RIGHT", location = "LEFT" }
local TAG_TEXT = { D = "Dungeon", R = "Raid" }

local defaults = {
	selectGrey = false,
	ignoreComplete = true,
	replaceKey = true,
	width = 600,
	height = 520,
	lfgTemplate = "LFG #QName",
	mapSide = "left",
	textSize = "small",
	alwaysMap = false,
	minimapAngle = 200,
	minimapHide = false,
	hideMapQuestLog = true,
}

local db
local allQuests, quests, selected = {}, {}, {}
local rows, headerButtons = {}, {}
local colX, colW = {}, {}
local expandedByUs = {}
local pendingDelete = {}
local sortKey, sortAsc = "location", true
local filterMode = "zone"
local editing = false
local detailKey
local refreshPending = false
local keyOverridePending = false
local lastKeySignature
local lastWaypoint

local searchText = ""
local dungeonOnly = false
local mapDocked, mapSide, mapRestore

local main, listScroll, content, countText, emptyText
local editButton, showAllCheck, locationButton, greyCheck, ignoreCheck, dungeonCheck, dungeonTopCheck, deleteButton, searchBox
local details, keyOwner

local Refresh, ScheduleRefresh, ShowDetails, UpdateDetails, ShowQuestMenu, PlaceDetails, ToggleSettings

local function Print(msg)
	DEFAULT_CHAT_FRAME:AddMessage("|cff33ccffBetterQuestLog:|r " .. msg)
end

local function SizeInfo()
	return SIZES[db and db.textSize or "small"] or SIZES.small
end

local function RowHeight()
	return SizeInfo().row
end

local function FontObject(name)
	if name and _G[name] then return _G[name] end
	return GameFontHighlight
end

local function IsSecret(v)
	return issecretvalue and issecretvalue(v) or false
end

local function Safe(v)
	if IsSecret(v) then return nil end
	return v
end

local function QuestieModule(name)
	if not (QuestieLoader and QuestieLoader.ImportModule) then return nil end
	local ok, module = pcall(QuestieLoader.ImportModule, QuestieLoader, name)
	if ok and type(module) == "table" then return module end
end

local function NumEntries()
	if C_QuestLog and C_QuestLog.GetNumQuestLogEntries then
		return (C_QuestLog.GetNumQuestLogEntries()) or 0
	end
	return (GetNumQuestLogEntries()) or 0
end

local function GetEntry(index)
	if C_QuestLog and C_QuestLog.GetInfo then
		local info = C_QuestLog.GetInfo(index)
		if not info then return nil end
		local complete = false
		if info.questID and info.questID > 0 and C_QuestLog.IsComplete then
			complete = C_QuestLog.IsComplete(info.questID) and true or false
		end
		return {
			title = info.title,
			level = info.level or info.difficultyLevel,
			isHeader = info.isHeader,
			isCollapsed = info.isCollapsed,
			isComplete = complete,
			questID = info.questID,
			group = Safe(info.suggestedGroup),
			skip = info.isHidden or info.isTask or info.isBounty,
		}
	end
	local title, level, suggestedGroup, isHeader, isCollapsed, isComplete, _, questID = GetQuestLogTitle(index)
	if not title then return nil end
	return {
		title = title,
		level = level,
		group = tonumber(suggestedGroup),
		isHeader = isHeader and true or false,
		isCollapsed = isCollapsed and true or false,
		isComplete = (isComplete == 1 or isComplete == true),
		questID = questID,
	}
end

local function HasID(q)
	return q.questID and q.questID > 0
end

local function Lvl(q)
	return q.level or 0
end

local function FindIndex(q)
	if HasID(q) and C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
		local index = C_QuestLog.GetLogIndexForQuestID(q.questID)
		if index then return index end
	end
	for i = 1, NumEntries() do
		local e = GetEntry(i)
		if e and not e.isHeader then
			if HasID(q) then
				if e.questID == q.questID then return i end
			elseif e.title == q.title then
				return i
			end
		end
	end
end

local function SelectForAPI(q)
	local index = FindIndex(q)
	if HasID(q) and C_QuestLog and C_QuestLog.SetSelectedQuest then
		pcall(C_QuestLog.SetSelectedQuest, q.questID)
	elseif index and SelectQuestLogEntry then
		SelectQuestLogEntry(index)
	end
	return index
end

local function RewardXP(q)
	if not HasID(q) or not GetQuestLogRewardXP then return 0 end
	local ok, xp = pcall(GetQuestLogRewardXP, q.questID)
	xp = ok and Safe(xp)
	if type(xp) ~= "number" then return 0 end
	return xp
end

local function FormatXP(xp)
	if not xp or xp <= 0 then return "-" end
	if xp >= 10000 then return ("%.1fk"):format(xp / 1000) end
	return tostring(xp)
end

local function LevelColor(level)
	if level and level > 0 and GetQuestDifficultyColor then
		local c = GetQuestDifficultyColor(level)
		if c and c.r then return c.r, c.g, c.b end
	end
	return 1, 0.82, 0
end

local function IsGrey(q)
	if HasID(q) and C_QuestLog and C_QuestLog.IsQuestTrivial then
		local ok, result = pcall(C_QuestLog.IsQuestTrivial, q.questID)
		if ok and type(result) == "boolean" then return result end
	end
	if not q.level or q.level <= 0 then return false end
	if GetQuestDifficultyColor and QuestDifficultyColors and QuestDifficultyColors.trivial then
		local c = GetQuestDifficultyColor(q.level)
		local t = QuestDifficultyColors.trivial
		if c == t then return true end
		return c ~= nil and c.r == t.r and c.g == t.g and c.b == t.b
	end
	local range = GetQuestGreenRange and GetQuestGreenRange() or 8
	return (UnitLevel("player") - q.level) > range
end

local function InstanceTag(q)
	if not HasID(q) then return nil end
	local questieDB = QuestieModule("QuestieDB")
	if questieDB and questieDB.IsDungeonQuest then
		local ok, isDungeon = pcall(questieDB.IsDungeonQuest, q.questID)
		if ok and isDungeon then return "D" end
		if questieDB.IsRaidQuest then
			local ok2, isRaid = pcall(questieDB.IsRaidQuest, q.questID)
			if ok2 and isRaid then return "R" end
		end
	end
	if C_QuestLog and C_QuestLog.GetQuestTagInfo then
		local ok, tag = pcall(C_QuestLog.GetQuestTagInfo, q.questID)
		if ok and type(tag) == "table" then
			local okID, id = pcall(function() return Safe(tag.tagID) end)
			if okID then
				if id == 81 or id == 85 then return "D" end
				if id == 62 or id == 88 or id == 89 then return "R" end
			end
		end
	end
	return nil
end

local function ObjectiveFraction(text, have, need, finished)
	if type(need) ~= "number" or need <= 0 then
		local a, b = (text or ""):match("(%d+)%s*/%s*(%d+)")
		have, need = tonumber(a), tonumber(b)
	end
	if type(need) == "number" and need > 0 and type(have) == "number" then
		return math.min(have / need, 1)
	end
	return finished and 1 or 0
end

local function QuestProgress(q, index)
	if q.isComplete then return 1 end
	local sum, count = 0, 0
	if HasID(q) and C_QuestLog and C_QuestLog.GetQuestObjectives then
		local ok, objectives = pcall(C_QuestLog.GetQuestObjectives, q.questID)
		if ok and type(objectives) == "table" then
			for _, o in ipairs(objectives) do
				sum = sum + ObjectiveFraction(Safe(o.text), Safe(o.numFulfilled), Safe(o.numRequired), Safe(o.finished))
				count = count + 1
			end
		end
	elseif index and GetNumQuestLeaderBoards and GetQuestLogLeaderBoard then
		for i = 1, (GetNumQuestLeaderBoards(index) or 0) do
			local text, _, finished = GetQuestLogLeaderBoard(i, index)
			sum = sum + ObjectiveFraction(text, nil, nil, finished)
			count = count + 1
		end
	end
	if count == 0 then return nil end
	return sum / count
end

local function CanAbandonQuest(q)
	if HasID(q) and C_QuestLog and C_QuestLog.CanAbandonQuest then
		local ok, result = pcall(C_QuestLog.CanAbandonQuest, q.questID)
		if ok and Safe(result) == false then return false end
	end
	return true
end

local function IsSelectable(q)
	return q.canAbandon and not (db.ignoreComplete and q.isComplete)
end

local function ExpandAllHeaders()
	if not ExpandQuestHeader then return end
	local i, guard = 1, 0
	while i <= NumEntries() and guard < 200 do
		local e = GetEntry(i)
		if e and e.isHeader and e.isCollapsed then
			expandedByUs[#expandedByUs + 1] = e.title
			ExpandQuestHeader(i)
			guard = guard + 1
		end
		i = i + 1
	end
end

local function RestoreHeaders()
	if #expandedByUs == 0 then return end
	local want = {}
	for _, title in ipairs(expandedByUs) do want[title] = true end
	wipe(expandedByUs)
	if not CollapseQuestHeader then return end
	for i = NumEntries(), 1, -1 do
		local e = GetEntry(i)
		if e and e.isHeader and e.title and want[e.title] and not e.isCollapsed then
			CollapseQuestHeader(i)
		end
	end
end

local function CurrentZones()
	local zones = {}
	local real = GetRealZoneText and GetRealZoneText()
	local zone = GetZoneText and GetZoneText()
	local sub = GetSubZoneText and GetSubZoneText()
	if real and real ~= "" then zones[real] = true end
	if zone and zone ~= "" then zones[zone] = true end
	if sub and sub ~= "" then zones[sub] = true end
	return zones
end

local function Scan()
	wipe(allQuests)
	local present = {}
	local header = OTHER or "Other"
	local zones = CurrentZones()
	for i = 1, NumEntries() do
		local e = GetEntry(i)
		if e then
			if e.isHeader then
				header = e.title or header
			elseif e.title and not e.skip then
				e.location = header
				e.key = HasID(e) and e.questID or e.title
				e.grey = IsGrey(e)
				e.xp = RewardXP(e)
				e.tag = InstanceTag(e)
				e.canAbandon = CanAbandonQuest(e)
				e.progress = QuestProgress(e, i)
				e.here = zones[header] and true or false
				allQuests[#allQuests + 1] = e
				present[e.key] = true
			end
		end
	end
	for key in pairs(selected) do
		if not present[key] then selected[key] = nil end
	end
end

local function FindQuest(key)
	for _, q in ipairs(allQuests) do
		if q.key == key then return q end
	end
end

local function Cmp(a, b)
	if a == b then return 0 end
	return a < b and -1 or 1
end

local function Lower(s)
	return (s or ""):lower()
end

local function CompareQuests(a, b)
	local primary, rest = 0, 0
	if sortKey == "level" then
		primary = Cmp(Lvl(a), Lvl(b))
		rest = Cmp(Lower(a.location), Lower(b.location))
		if rest == 0 then rest = Cmp(Lower(a.title), Lower(b.title)) end
	elseif sortKey == "name" then
		primary = Cmp(Lower(a.title), Lower(b.title))
		rest = Cmp(Lvl(a), Lvl(b))
	elseif sortKey == "status" then
		primary = Cmp(a.isComplete and 0 or 1, b.isComplete and 0 or 1)
		rest = Cmp(Lvl(a), Lvl(b))
		if rest == 0 then rest = Cmp(Lower(a.title), Lower(b.title)) end
	elseif sortKey == "xp" then
		primary = Cmp(a.xp or 0, b.xp or 0)
		rest = Cmp(Lvl(a), Lvl(b))
		if rest == 0 then rest = Cmp(Lower(a.title), Lower(b.title)) end
	else
		local here = Cmp(a.here and 0 or 1, b.here and 0 or 1)
		if here ~= 0 then return here < 0 end
		primary = Cmp(Lower(a.location), Lower(b.location))
		rest = Cmp(Lvl(a), Lvl(b))
		if rest == 0 then rest = Cmp(Lower(a.title), Lower(b.title)) end
	end
	if not sortAsc then primary = -primary end
	if primary ~= 0 then return primary < 0 end
	return rest < 0
end

local function PassesFilter(q)
	if dungeonOnly and not q.tag then return false end
	if searchText ~= "" then
		return Lower(q.title):find(searchText, 1, true) ~= nil or Lower(q.location):find(searchText, 1, true) ~= nil
	end
	if dungeonOnly then return true end
	if filterMode == "zone" then return q.here end
	if filterMode == "all" then return true end
	return q.location == filterMode
end

local function BuildVisible()
	wipe(quests)
	for _, q in ipairs(allQuests) do
		if PassesFilter(q) then quests[#quests + 1] = q end
	end
	table.sort(quests, CompareQuests)
end

local function FilterLabel()
	if filterMode == "zone" then return "Current Zone" end
	if filterMode == "all" then return "All Locations" end
	return filterMode
end

local function SelectedTargets()
	local list = {}
	for _, q in ipairs(quests) do
		if selected[q.key] and IsSelectable(q) then list[#list + 1] = q end
	end
	return list
end

local function SetGreySelection(on)
	for _, q in ipairs(quests) do
		if q.grey then
			if on and IsSelectable(q) then
				selected[q.key] = true
			elseif not on then
				selected[q.key] = nil
			end
		end
	end
end

local function IsTracked(q)
	if HasID(q) and C_QuestLog and C_QuestLog.GetQuestWatchType then
		local ok, watchType = pcall(C_QuestLog.GetQuestWatchType, q.questID)
		return ok and watchType ~= nil
	end
	if IsQuestWatched then
		local index = FindIndex(q)
		return index and IsQuestWatched(index) and true or false
	end
	return false
end

local function SetTracked(q, on)
	if HasID(q) and C_QuestLog and C_QuestLog.AddQuestWatch then
		if on then
			pcall(C_QuestLog.AddQuestWatch, q.questID)
		else
			pcall(C_QuestLog.RemoveQuestWatch, q.questID)
		end
	else
		local index = FindIndex(q)
		if index then
			if on and AddQuestWatch then AddQuestWatch(index) elseif not on and RemoveQuestWatch then RemoveQuestWatch(index) end
		end
	end
	ScheduleRefresh()
end

local function CanShare(q)
	if not HasID(q) or not (IsInGroup and IsInGroup()) then return false end
	if C_QuestLog and C_QuestLog.IsPushableQuest then
		local ok, result = pcall(C_QuestLog.IsPushableQuest, q.questID)
		return ok and Safe(result) and true or false
	end
	return false
end

local function ShareQuest(q)
	SelectForAPI(q)
	if QuestLogPushQuest then pcall(QuestLogPushQuest) end
end

local function IsFocused(q)
	if not (HasID(q) and C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID) then return false end
	return C_SuperTrack.GetSuperTrackedQuestID() == q.questID
end

local function SetFocused(q, on)
	if not (HasID(q) and C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID) then return end
	if on then
		if not IsTracked(q) then SetTracked(q, true) end
		C_SuperTrack.SetSuperTrackedQuestID(q.questID)
	else
		C_SuperTrack.SetSuperTrackedQuestID(0)
	end
end

local function AbandonOne(q)
	if HasID(q) and C_QuestLog and C_QuestLog.SetSelectedQuest and C_QuestLog.SetAbandonQuest and C_QuestLog.AbandonQuest then
		C_QuestLog.SetSelectedQuest(q.questID)
		C_QuestLog.SetAbandonQuest()
		C_QuestLog.AbandonQuest()
		return true
	end
	local index = FindIndex(q)
	if index and SelectQuestLogEntry and SetAbandonQuest and AbandonQuest then
		SelectQuestLogEntry(index)
		SetAbandonQuest()
		AbandonQuest()
		return true
	end
	return false
end

local function AbandonPending()
	local done, failed = 0, 0
	for _, q in ipairs(pendingDelete) do
		local ok, result = pcall(AbandonOne, q)
		if ok and result then
			done = done + 1
			selected[q.key] = nil
		else
			failed = failed + 1
		end
	end
	wipe(pendingDelete)
	if failed > 0 then
		Print(("abandoned %d quest(s), %d could not be abandoned."):format(done, failed))
	else
		Print(("abandoned %d quest(s)."):format(done))
	end
	ScheduleRefresh()
end

StaticPopupDialogs["BETTERQUESTLOG_CONFIRM_DELETE"] = {
	text = "%s",
	button1 = YES or "Yes",
	button2 = NO or "No",
	OnAccept = function() AbandonPending() end,
	OnCancel = function() wipe(pendingDelete) end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	showAlert = true,
	preferredIndex = 3,
}

local function ConfirmAbandon(list)
	wipe(pendingDelete)
	for _, q in ipairs(list) do
		if q.canAbandon then pendingDelete[#pendingDelete + 1] = q end
	end
	if #pendingDelete == 0 then
		Print("that quest can't be abandoned.")
		return
	end
	local lines = { ("Abandon %d quest(s)? This cannot be undone.\n"):format(#pendingDelete) }
	for i = 1, math.min(#pendingDelete, 10) do
		lines[#lines + 1] = pendingDelete[i].title
	end
	if #pendingDelete > 10 then
		lines[#lines + 1] = ("...and %d more"):format(#pendingDelete - 10)
	end
	StaticPopup_Show("BETTERQUESTLOG_CONFIRM_DELETE", table.concat(lines, "\n"))
end

local function OpenMapModule()
	local openMap = _G.OpenMap
	if type(openMap) ~= "table" or type(openMap.GetModule) ~= "function" then return nil end
	local ok, module = pcall(openMap.GetModule, openMap, "worldmap")
	if ok and type(module) == "table" and type(module.db) == "table" then return module end
end

local function CopyValue(v)
	if type(v) ~= "table" then return v end
	local copy = {}
	for k, x in pairs(v) do copy[k] = x end
	return copy
end

local function SaveMainPoint()
	if not main then return end
	local left, top = main:GetLeft(), main:GetTop()
	if left and top then db.point = { "TOPLEFT", "BOTTOMLEFT", left, top } end
end

local function AnchorMainAbsolute()
	if not main then return end
	local left, top = main:GetLeft(), main:GetTop()
	if not (left and top) then return end
	main:ClearAllPoints()
	main:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
	db.point = { "TOPLEFT", "BOTTOMLEFT", left, top }
end

local function AttachWindowToMap()
	local map = WorldMapFrame
	if not (mapDocked and main and map and map:IsShown()) then return end
	main:ClearAllPoints()
	if mapSide == "right" then
		main:SetPoint("TOPRIGHT", map, "TOPLEFT", 0, 0)
	else
		main:SetPoint("TOPLEFT", map, "TOPRIGHT", 0, 0)
	end
end

local function PlaceMapAtWindow()
	local map = WorldMapFrame
	if not (mapDocked and main and map and map:IsShown()) or InCombatLockdown() then return end
	local s = main:GetEffectiveScale()
	local top, left, right = main:GetTop(), main:GetLeft(), main:GetRight()
	if not (top and left and right) then return end
	top, left, right = top * s, left * s, right * s
	local m = map:GetEffectiveScale()
	local point, x
	if mapSide == "right" then
		point, x = "TOPLEFT", right / m
	else
		point, x = "TOPRIGHT", left / m
	end
	local openMap = OpenMapModule()
	if openMap then openMap.db.window = { point, "BOTTOMLEFT", x, top / m } end
	map:ClearAllPoints()
	map:SetPoint(point, UIParent, "BOTTOMLEFT", x, top / m)
end

local function UndockMap()
	if not mapDocked then return end
	AnchorMainAbsolute()
	mapDocked = false
	mapSide = nil
	if mapRestore then
		if mapRestore.openMap then
			local openMap = OpenMapModule()
			if openMap then
				openMap.db.window = mapRestore.window
				openMap.db.windowSize = mapRestore.windowSize
				openMap.db.windowScale = mapRestore.windowScale
			end
		elseif mapRestore.scale and WorldMapFrame and not InCombatLockdown() then
			WorldMapFrame:SetScale(mapRestore.scale)
		end
	end
	mapRestore = nil
	if details and details:IsShown() then PlaceDetails() end
end

local function DockMap()
	local map = WorldMapFrame
	if not (main and main:IsShown() and map and map:IsShown()) then return end
	if (map.IsMaximized and map:IsMaximized()) or InCombatLockdown() then return end
	if not map.bqlHooked then
		map.bqlHooked = true
		map:HookScript("OnHide", UndockMap)
		hooksecurefunc(map, "StopMovingOrSizing", function()
			if mapDocked and main and main:IsShown() then SaveMainPoint() end
		end)
	end
	if mapDocked then AnchorMainAbsolute() end

	local s = main:GetEffectiveScale()
	local top, left, right, bottom = main:GetTop(), main:GetLeft(), main:GetRight(), main:GetBottom()
	if not (top and left and right and bottom) then return end
	top, left, right, bottom = top * s, left * s, right * s, bottom * s
	local screenW = UIParent:GetRight() * UIParent:GetEffectiveScale()

	local openMap = OpenMapModule()
	if openMap and not mapDocked then
		mapRestore = {
			openMap = true,
			window = CopyValue(openMap.db.window),
			windowSize = CopyValue(openMap.db.windowSize),
			windowScale = openMap.db.windowScale,
		}
	elseif not mapDocked then
		mapRestore = { scale = map:GetScale() }
	end

	local m
	if openMap then
		m = map:GetEffectiveScale()
	else
		local parentScale = map:GetEffectiveScale() / map:GetScale()
		local newScale = ((top - bottom) / map:GetHeight()) / parentScale
		map:SetScale(math.max(0.4, math.min(1.5, newScale)))
		m = map:GetEffectiveScale()
	end

	local h = (top - bottom) / m
	local w = map:GetWidth() * h / map:GetHeight()
	if openMap then
		h = math.max(320, h)
		w = math.max(480, w)
	end

	local winW = right - left
	if openMap then
		local roomW = (screenW - winW) / m
		if w > roomW then w = math.max(480, roomW) end
	end
	local mapW = w * m

	local side = db.mapSide == "right" and "right" or "left"
	local newLeft
	if side == "left" and left < mapW then
		newLeft = math.max(left, math.min(mapW, screenW - winW))
	elseif side == "right" and right + mapW > screenW then
		newLeft = math.min(left, math.max(0, screenW - mapW - winW))
	end
	if newLeft and math.abs(newLeft - left) > 0.5 then
		left, right = newLeft, newLeft + winW
		main:ClearAllPoints()
		main:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left / s, top / s)
		db.point = { "TOPLEFT", "BOTTOMLEFT", left / s, top / s }
	end

	mapSide = side
	mapDocked = true
	if openMap then
		openMap.db.windowSize = { math.floor(w + 0.5), math.floor(h + 0.5) }
	end
	PlaceMapAtWindow()
	AttachWindowToMap()
	if details and details:IsShown() then PlaceDetails() end
end

local function DockSoon()
	DockMap()
	if C_Timer and C_Timer.After then C_Timer.After(0, DockMap) end
end

local function KeepMapQuestLogClosed()
	return db and db.replaceKey and db.hideMapQuestLog
end

local function ForgetMapQuestLogOpen()
	if not KeepMapQuestLogClosed() then return end
	local ok, value = pcall(GetCVar, "questLogOpen")
	if ok and value ~= nil and value ~= "0" then pcall(SetCVar, "questLogOpen", "0") end
end

local function CloseMapQuestLog()
	if not KeepMapQuestLogClosed() then return end
	ForgetMapQuestLogOpen()
	local map = WorldMapFrame
	if not (map and map:IsShown()) or InCombatLockdown() then return end
	if map.IsMaximized and map:IsMaximized() then return end
	local shown
	if map.IsSidePanelShown then
		shown = map:IsSidePanelShown()
	elseif map.QuestLog then
		shown = map.QuestLog:IsShown()
	end
	if not shown then return end
	if map.HandleUserActionCloseSidePanel then
		map:HandleUserActionCloseSidePanel()
	elseif map.HandleUserActionToggleSidePanel then
		map:HandleUserActionToggleSidePanel()
	else
		return
	end
	if map.SidePanelToggle and map.SidePanelToggle.Refresh then map.SidePanelToggle:Refresh() end
	if mapDocked then DockMap() end
end

local function HookMapQuestLog()
	local map = WorldMapFrame
	if not map or map.bqlQuestLogHooked then return end
	map.bqlQuestLogHooked = true
	map:HookScript("OnShow", function()
		if C_Timer and C_Timer.After then C_Timer.After(0, CloseMapQuestLog) else CloseMapQuestLog() end
	end)
	map:HookScript("OnHide", ForgetMapQuestLogOpen)
end

local function ToggleDockedMap()
	if not WorldMapFrame then return end
	if WorldMapFrame:IsShown() then
		if ToggleWorldMap then ToggleWorldMap() elseif HideUIPanel then HideUIPanel(WorldMapFrame) end
		return
	end
	if ToggleWorldMap then ToggleWorldMap() elseif ShowUIPanel then ShowUIPanel(WorldMapFrame) end
	DockSoon()
end

local function ShowOnMap(q)
	if HasID(q) then
		local trackerUtils = QuestieModule("TrackerUtils")
		if trackerUtils and trackerUtils.ShowQuestOnMap then
			local ok, shown = pcall(trackerUtils.ShowQuestOnMap, q.questID)
			if ok and shown then
				DockSoon()
				return
			end
		end
		if QuestMapFrame_OpenToQuestDetails then
			local ok = pcall(QuestMapFrame_OpenToQuestDetails, q.questID)
			if ok then
				DockSoon()
				return
			end
		end
	end
	if ToggleWorldMap and not (WorldMapFrame and WorldMapFrame:IsShown()) then
		ToggleWorldMap()
		DockSoon()
	end
	Print(("no map location known for %s."):format(q.title))
end

local function AddWaypoint(mapID, x, y, title)
	if lastWaypoint and TomTom.RemoveWaypoint then pcall(TomTom.RemoveWaypoint, TomTom, lastWaypoint) end
	local ok, uid = pcall(TomTom.AddWaypoint, TomTom, mapID, x, y, { title = title, crazy = true, from = "BetterQuestLog" })
	if ok then lastWaypoint = uid end
	return ok
end

local function AddTomTom(q)
	if not (TomTom and TomTom.AddWaypoint) then
		Print("TomTom is not loaded.")
		return
	end
	if HasID(q) then
		local trackerUtils = QuestieModule("TrackerUtils")
		if trackerUtils and trackerUtils.SetQuestTomTomTarget then
			local ok, set = pcall(trackerUtils.SetQuestTomTomTarget, q.questID)
			if ok and set then
				Print(("TomTom waypoint set for %s."):format(q.title))
				return
			end
		end
		if C_QuestLog and C_QuestLog.GetNextWaypoint then
			local ok, mapID, x, y = pcall(C_QuestLog.GetNextWaypoint, q.questID)
			if ok and Safe(mapID) and Safe(x) and Safe(y) and AddWaypoint(mapID, x, y, q.title) then
				Print(("TomTom waypoint set for %s."):format(q.title))
				return
			end
		end
		if C_Map and C_Map.GetBestMapForUnit and C_QuestLog and C_QuestLog.GetQuestsOnMap then
			local mapID = C_Map.GetBestMapForUnit("player")
			local ok, list = pcall(C_QuestLog.GetQuestsOnMap, mapID)
			if mapID and ok and type(list) == "table" then
				for _, info in ipairs(list) do
					if info.questID == q.questID and info.x and info.y and AddWaypoint(mapID, info.x, info.y, q.title) then
						Print(("TomTom waypoint set for %s."):format(q.title))
						return
					end
				end
			end
		end
	end
	Print(("no location known for %s."):format(q.title))
end

local function QuestLink(q)
	if HasID(q) and GetQuestLink then
		local ok, link = pcall(GetQuestLink, q.questID)
		link = ok and Safe(link)
		if type(link) == "string" and link ~= "" then return link end
	end
	return "[" .. q.title .. "]"
end

local function ExpandTemplate(template, q)
	local values = {
		qname = q.title,
		questname = q.title,
		qlevel = Lvl(q) > 0 and tostring(Lvl(q)) or "?",
		qlocation = q.location or "",
		qlink = QuestLink(q),
		qxp = tostring(q.xp or 0),
		qgroup = (q.group and q.group > 1) and tostring(q.group) or "",
	}
	local text = (template or defaults.lfgTemplate):gsub("#(%a+)", function(tag)
		return values[tag:lower()]
	end)
	return text
end

local function OpenChatWith(text)
	if ChatFrameUtil and ChatFrameUtil.OpenChat then
		ChatFrameUtil.OpenChat(text)
	elseif ChatFrame_OpenChat then
		ChatFrame_OpenChat(text)
	else
		Print(text)
	end
end

local function PostLFG(q)
	OpenChatWith(ExpandTemplate(db.lfgTemplate, q))
end

local function UpdateFooter()
	if not main then return end
	local n = #SelectedTargets()
	deleteButton:SetText(("Delete Selected (%d)"):format(n))
	if n > 0 then deleteButton:Enable() else deleteButton:Disable() end
	if searchText ~= "" then
		countText:SetText(("%d of %d match"):format(#quests, #allQuests))
	elseif filterMode == "all" then
		countText:SetText(("%d quests"):format(#allQuests))
	else
		countText:SetText(("%d of %d quests"):format(#quests, #allQuests))
	end
end

local function UpdateFilterUI()
	showAllCheck:SetChecked(filterMode ~= "zone")
	locationButton:SetText(FilterLabel())
end

local function ShowRowTooltip(row)
	local q = row.quest
	if not q then return end
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
	GameTooltip:AddLine(q.title, 1, 1, 1)
	GameTooltip:AddLine(("Level %s"):format(Lvl(q) > 0 and Lvl(q) or "?"), LevelColor(q.level))
	if q.tag then
		GameTooltip:AddLine(("%s: %s"):format(TAG_TEXT[q.tag], q.location or "?"), 1, 0.56, 0.13)
	else
		GameTooltip:AddLine(q.location or "", 0.8, 0.8, 0.8)
	end
	if q.group and q.group > 1 then
		GameTooltip:AddLine(("Group of %d recommended"):format(q.group), 0.4, 1, 0.4)
	end
	GameTooltip:AddLine(q.isComplete and "Complete" or "In progress", q.isComplete and 0.3 or 0.8, q.isComplete and 1 or 0.8, q.isComplete and 0.3 or 0.8)
	if not q.isComplete and q.progress then
		GameTooltip:AddLine(("Progress: %d%%"):format(math.floor(q.progress * 100 + 0.5)), 0.8, 0.8, 0.8)
	end
	if q.xp and q.xp > 0 then GameTooltip:AddLine(("%d XP"):format(q.xp), 0.6, 0.6, 1) end
	if q.grey then GameTooltip:AddLine("Grey (trivial) quest", 0.6, 0.6, 0.6) end
	if not q.canAbandon then GameTooltip:AddLine("Can't be abandoned", 1, 0.3, 0.3) end
	if editing and q.isComplete and db.ignoreComplete then GameTooltip:AddLine("Protected by Ignore Complete", 0.3, 1, 0.3) end
	GameTooltip:AddLine(editing and "Click: select   Right-click: menu" or "Click: details   Right-click: menu", 0.5, 0.5, 0.5)
	GameTooltip:Show()
end

local function UpdateProgressBar(row)
	local q = row.quest
	local p = q and q.progress
	if not (p and p > 0 and colW.name) then
		row.bar:Hide()
		return
	end
	row.bar:SetWidth(math.max(1, (colW.name - 2) * p))
	if q.isComplete then
		row.bar:SetColorTexture(0.3, 1, 0.3, 0.16)
	else
		row.bar:SetColorTexture(1, 0.82, 0, 0.16)
	end
	row.bar:Show()
end

local function LayoutRow(row)
	if not colW.name then return end
	local h = RowHeight()
	local font = FontObject(SizeInfo().rowFont)
	row:SetHeight(h)
	row:ClearAllPoints()
	row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(row.index - 1) * h)
	row:SetWidth(colX.location + colW.location)
	for _, key in ipairs(COLS) do
		local fs = row[key]
		if fs then
			fs:SetFontObject(font)
			fs:ClearAllPoints()
			fs:SetPoint("LEFT", row, "LEFT", colX[key] + 3, 0)
			fs:SetWidth(math.max(1, colW[key] - 6))
		end
	end
	row.bar:ClearAllPoints()
	row.bar:SetPoint("TOPLEFT", row, "TOPLEFT", colX.name + 1, -2)
	row.bar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", colX.name + 1, 2)
	UpdateProgressBar(row)
	row.check:ClearAllPoints()
	row.check:SetPoint("LEFT", row, "LEFT", 1, 0)
	row.check:SetShown(editing)
	row.done:ClearAllPoints()
	row.done:SetPoint("CENTER", row, "LEFT", colX.status + colW.status / 2, 0)
end

local function Layout()
	if not listScroll then return end
	local w = math.floor(listScroll:GetWidth() or 0)
	if w < 150 then return end
	local scale = SizeInfo().scale
	colW.select = editing and 22 or 0
	colW.level = math.floor(70 * scale)
	colW.status = math.floor(26 * scale)
	colW.xp = math.floor(50 * scale)
	local fixed = colW.select + colW.level + colW.status + colW.xp
	local loc = math.floor((w - fixed) * 0.36)
	if loc < 80 then loc = 80 elseif loc > 220 then loc = 220 end
	colW.location = loc
	colW.name = w - fixed - loc
	local x = 0
	for _, key in ipairs(COLS) do
		colX[key] = x
		x = x + colW[key]
	end
	content:SetWidth(w)
	for key, b in pairs(headerButtons) do
		b:ClearAllPoints()
		b:SetPoint("BOTTOMLEFT", listScroll, "TOPLEFT", colX[key], 2)
		b:SetSize(colW[key], 18)
	end
	for _, row in ipairs(rows) do LayoutRow(row) end
end

local function CreateRow(index)
	local row = CreateFrame("Button", nil, content)
	row.index = index
	row:SetHeight(RowHeight())
	row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(index - 1) * RowHeight())
	row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

	if index % 2 == 0 then
		local bg = row:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(1, 1, 1, 0.05)
	end

	local sel = row:CreateTexture(nil, "BACKGROUND", nil, 1)
	sel:SetAllPoints()
	sel:SetColorTexture(1, 0.82, 0, 0.2)
	sel:Hide()
	row.sel = sel

	local bar = row:CreateTexture(nil, "BACKGROUND", nil, 2)
	bar:Hide()
	row.bar = bar

	local check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
	check:SetSize(18, 18)
	check:SetScript("OnClick", function(self)
		local q = row.quest
		if q then
			selected[q.key] = self:GetChecked() and true or nil
			UpdateFooter()
		end
	end)
	row.check = check

	for _, key in ipairs({ "level", "name", "xp", "location" }) do
		local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		fs:SetJustifyH(JUSTIFY[key])
		if fs.SetWordWrap then fs:SetWordWrap(false) end
		row[key] = fs
	end

	local done = row:CreateTexture(nil, "OVERLAY")
	done:SetSize(14, 14)
	done:SetTexture(DONE_ICON)
	row.done = done

	row:SetScript("OnClick", function(self, button)
		local q = self.quest
		if not q then return end
		if button == "RightButton" then
			ShowQuestMenu(self, q)
		elseif editing then
			if IsSelectable(q) then
				selected[q.key] = not selected[q.key] or nil
				self.check:SetChecked(selected[q.key] and true or false)
				UpdateFooter()
			end
		else
			ShowDetails(q)
		end
	end)
	row:SetScript("OnEnter", ShowRowTooltip)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)

	rows[index] = row
	LayoutRow(row)
	return row
end

local function UpdateRows()
	for i, q in ipairs(quests) do
		local row = rows[i] or CreateRow(i)
		row.quest = q

		local levelText = Lvl(q) > 0 and tostring(Lvl(q)) or "?"
		if q.tag then levelText = levelText .. " |cffff9020[" .. q.tag .. "]|r" end
		if q.group and q.group > 1 then levelText = levelText .. " |cff66ff66+" .. q.group .. "|r" end
		row.level:SetText(levelText)
		row.level:SetTextColor(LevelColor(q.level))

		row.name:SetText(q.title)
		if q.grey then
			row.name:SetTextColor(0.6, 0.6, 0.6)
		else
			row.name:SetTextColor(1, 1, 1)
		end
		UpdateProgressBar(row)

		row.done:SetShown(q.isComplete and true or false)

		row.xp:SetText(FormatXP(q.xp))
		row.xp:SetTextColor(0.6, 0.6, 1)

		row.location:SetText(q.location or "")
		if q.here then
			row.location:SetTextColor(0.4, 0.8, 1)
		else
			row.location:SetTextColor(0.85, 0.85, 0.85)
		end

		row.sel:SetShown(q.key == detailKey)

		local can = IsSelectable(q)
		if can then row.check:Enable() else row.check:Disable() end
		row.check:SetChecked(can and selected[q.key] and true or false)
		row.check:SetShown(editing)
		row:Show()
	end
	for i = #quests + 1, #rows do
		rows[i]:Hide()
		rows[i].quest = nil
	end
	content:SetHeight(math.max(1, #quests * RowHeight()))
	if #quests == 0 then
		if #allQuests == 0 then
			emptyText:SetText("Your quest log is empty.")
		elseif dungeonOnly then
			emptyText:SetText(searchText ~= "" and "No dungeon quests match your search." or "No dungeon quests in your log.")
		elseif searchText ~= "" then
			emptyText:SetText("No quests match your search.")
		elseif filterMode == "zone" then
			emptyText:SetText(("No quests in %s.\nTick Show All to see every quest."):format(GetRealZoneText and GetRealZoneText() or "this zone"))
		else
			emptyText:SetText(("No quests in %s."):format(FilterLabel()))
		end
		emptyText:Show()
	else
		emptyText:Hide()
	end
end

local function UpdateHeaders()
	for key, button in pairs(headerButtons) do
		if key == sortKey then
			button.label:SetTextColor(1, 1, 1)
			button.arrow:SetTexture(sortAsc and "Interface\\Buttons\\Arrow-Up-Up" or "Interface\\Buttons\\Arrow-Down-Up")
			button.arrow:Show()
		else
			button.label:SetTextColor(1, 0.82, 0)
			button.arrow:Hide()
		end
	end
end

Refresh = function()
	if not main or not main:IsVisible() then return end
	ExpandAllHeaders()
	Scan()
	if db.ignoreComplete then
		for _, q in ipairs(allQuests) do
			if q.isComplete then selected[q.key] = nil end
		end
	end
	BuildVisible()
	UpdateHeaders()
	UpdateFilterUI()
	UpdateRows()
	UpdateFooter()
	if details and details:IsShown() then UpdateDetails() end
end

ScheduleRefresh = function()
	if not main or not main:IsVisible() then return end
	if not (C_Timer and C_Timer.After) then
		Refresh()
		return
	end
	if refreshPending then return end
	refreshPending = true
	C_Timer.After(0.05, function()
		refreshPending = false
		Refresh()
	end)
end

local function GetObjectives(q, index)
	local list = {}
	if HasID(q) and C_QuestLog and C_QuestLog.GetQuestObjectives then
		local ok, objectives = pcall(C_QuestLog.GetQuestObjectives, q.questID)
		if ok and type(objectives) == "table" then
			for _, o in ipairs(objectives) do
				local text = Safe(o.text)
				if type(text) == "string" and text ~= "" then
					list[#list + 1] = { text = text, finished = Safe(o.finished) and true or false }
				end
			end
			return list
		end
	end
	if index and GetNumQuestLeaderBoards and GetQuestLogLeaderBoard then
		for i = 1, (GetNumQuestLeaderBoards(index) or 0) do
			local text, _, finished = GetQuestLogLeaderBoard(i, index)
			if text then list[#list + 1] = { text = text, finished = finished and true or false } end
		end
	end
	return list
end

local function GetQuestTexts(index)
	if not GetQuestLogQuestText then return nil, nil end
	local ok, description, objective = pcall(GetQuestLogQuestText, index)
	if not ok then return nil, nil end
	return Safe(description), Safe(objective)
end

local function ItemLines(q, countFn, infoFn)
	local lines = {}
	if not (countFn and infoFn) then return lines end
	local ok, n = pcall(countFn, q.questID)
	n = ok and Safe(n)
	if type(n) ~= "number" then return lines end
	for i = 1, n do
		local okInfo, name, texture, count, quality = pcall(infoFn, i, q.questID)
		name = okInfo and Safe(name)
		if type(name) == "string" then
			count = Safe(count)
			quality = Safe(quality)
			local color = ITEM_QUALITY_COLORS and quality and ITEM_QUALITY_COLORS[quality]
			local hex = color and color.hex or "|cffffffff"
			local icon = Safe(texture) and ("|T%s:16:16|t "):format(texture) or ""
			local amount = (type(count) == "number" and count > 1) and (" x" .. count) or ""
			lines[#lines + 1] = icon .. hex .. name .. "|r" .. amount
		end
	end
	return lines
end

local function RewardLines(q)
	local lines = {}
	if q.xp and q.xp > 0 then lines[#lines + 1] = ("|cff9999ff%d XP|r"):format(q.xp) end
	if HasID(q) and GetQuestLogRewardMoney then
		local ok, money = pcall(GetQuestLogRewardMoney, q.questID)
		money = ok and Safe(money)
		if type(money) == "number" and money > 0 then
			lines[#lines + 1] = GetCoinTextureString and GetCoinTextureString(money) or (money .. " copper")
		end
	end
	if HasID(q) then
		for _, line in ipairs(ItemLines(q, GetNumQuestLogRewards, GetQuestLogRewardInfo)) do
			lines[#lines + 1] = line
		end
		local choices = ItemLines(q, GetNumQuestLogChoices, GetQuestLogChoiceInfo)
		if #choices > 0 then
			lines[#lines + 1] = "|cffffd100Choose one:|r"
			for _, line in ipairs(choices) do lines[#lines + 1] = "  " .. line end
		end
	end
	return lines
end

PlaceDetails = function()
	if not details then return end
	details:ClearAllPoints()
	local right = main:GetRight()
	local scale = main:GetEffectiveScale() / UIParent:GetEffectiveScale()
	local screen = UIParent:GetRight()
	local left
	if mapDocked then
		left = mapSide == "right"
	else
		left = right and screen and (right + DETAILS_WIDTH) * scale > screen
	end
	if left then
		details:SetPoint("TOPRIGHT", main, "TOPLEFT", 2, 0)
		details:SetPoint("BOTTOMRIGHT", main, "BOTTOMLEFT", 2, 0)
	else
		details:SetPoint("TOPLEFT", main, "TOPRIGHT", -2, 0)
		details:SetPoint("BOTTOMLEFT", main, "BOTTOMRIGHT", -2, 0)
	end
end

UpdateDetails = function()
	if not details then return end
	local q = detailKey and FindQuest(detailKey)
	if not q then
		details:Hide()
		return
	end

	local index = SelectForAPI(q)
	local description, objectiveText = GetQuestTexts(index)
	local objectives = GetObjectives(q, index)

	details.titleText:SetText(q.title)
	details.titleText:SetTextColor(LevelColor(q.level))

	local parts = {}
	local meta = ("Level %s"):format(Lvl(q) > 0 and Lvl(q) or "?")
	if q.tag then
		meta = meta .. "  -  |cffff9020" .. TAG_TEXT[q.tag] .. ": " .. (q.location or "?") .. "|r"
	else
		meta = meta .. "  -  " .. (q.location or "")
	end
	parts[#parts + 1] = meta
	parts[#parts + 1] = q.isComplete and "|cff33ff33Ready to turn in|r" or "|cffccccccIn progress|r"
	parts[#parts + 1] = ""

	parts[#parts + 1] = "|cffffd100Objectives|r"
	if objectiveText and objectiveText ~= "" then parts[#parts + 1] = objectiveText end
	for _, o in ipairs(objectives) do
		parts[#parts + 1] = (o.finished and "|cff33ff33- " or "|cffffffff- ") .. o.text .. "|r"
	end
	parts[#parts + 1] = ""

	if description and description ~= "" then
		parts[#parts + 1] = "|cffffd100Description|r"
		parts[#parts + 1] = description
		parts[#parts + 1] = ""
	end

	local rewards = RewardLines(q)
	if #rewards > 0 then
		parts[#parts + 1] = "|cffffd100Rewards|r"
		for _, line in ipairs(rewards) do parts[#parts + 1] = line end
	end

	local w = math.max(100, math.floor(details.scroll:GetWidth() or 0))
	details.body:SetFontObject(FontObject(SizeInfo().bodyFont))
	local titleW
	if details.titleText.GetUnboundedStringWidth then
		titleW = details.titleText:GetUnboundedStringWidth()
	else
		details.titleText:SetWidth(0)
		titleW = details.titleText:GetStringWidth()
	end
	details.titleText:SetWidth(math.max(40, math.min((titleW or 0) + 2, w - 44)))
	details.body:SetWidth(w)
	details.body:SetText(table.concat(parts, "\n"))
	details.child:SetWidth(w)
	details.child:SetHeight(math.max(details.titleText:GetStringHeight(), 26) + details.body:GetStringHeight() + 20)

	details.trackButton:SetText(IsTracked(q) and "Untrack" or "Track")
	if q.canAbandon then details.abandonButton:Enable() else details.abandonButton:Disable() end
	if TomTom and TomTom.AddWaypoint then details.tomtomButton:Enable() else details.tomtomButton:Disable() end
end

ShowDetails = function(q)
	if not details then return end
	local changed = detailKey ~= q.key
	detailKey = q.key
	PlaceDetails()
	details:Show()
	if changed then details.scroll:SetVerticalScroll(0) end
	UpdateDetails()
	UpdateRows()
end

ShowQuestMenu = function(owner, q)
	if not (MenuUtil and MenuUtil.CreateContextMenu) then
		ShowDetails(q)
		return
	end
	MenuUtil.CreateContextMenu(owner, function(_, root)
		root:CreateTitle(q.title)
		if HasID(q) and C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
			local focused = IsFocused(q)
			root:CreateButton(focused and "Stop Focusing" or "Focus Quest", function() SetFocused(q, not focused) end)
		end
		local tracked = IsTracked(q)
		root:CreateButton(tracked and "Untrack Quest" or "Track Quest", function() SetTracked(q, not tracked) end)
		local share = root:CreateButton("Share Quest", function() ShareQuest(q) end)
		if share.SetEnabled then share:SetEnabled(CanShare(q)) end
		local abandon = root:CreateButton("Abandon Quest", function() ConfirmAbandon({ q }) end)
		if abandon.SetEnabled then abandon:SetEnabled(q.canAbandon and true or false) end
		root:CreateDivider()
		root:CreateButton("Post LFG Message", function() PostLFG(q) end)
		root:CreateButton("Show Details", function() ShowDetails(q) end)
		root:CreateButton("Show on Map", function() ShowOnMap(q) end)
		if TomTom and TomTom.AddWaypoint then
			root:CreateButton("Add TomTom Waypoint", function() AddTomTom(q) end)
		end
	end)
end

local function ShowLocationMenu(owner)
	if not (MenuUtil and MenuUtil.CreateContextMenu) then return end
	local counts, names = {}, {}
	for _, q in ipairs(allQuests) do
		local loc = q.location or "?"
		if not counts[loc] then
			counts[loc] = 0
			names[#names + 1] = loc
		end
		counts[loc] = counts[loc] + 1
	end
	table.sort(names, function(a, b) return a:lower() < b:lower() end)
	local zones = CurrentZones()

	local function IsSelected(value) return filterMode == value end
	local function SetSelected(value)
		filterMode = value
		Refresh()
		return MenuResponse and MenuResponse.Close
	end

	MenuUtil.CreateContextMenu(owner, function(_, root)
		if root.SetScrollMode then root:SetScrollMode(400) end
		root:CreateRadio("Current Zone", IsSelected, SetSelected, "zone")
		root:CreateRadio(("All Locations (%d)"):format(#allQuests), IsSelected, SetSelected, "all")
		root:CreateDivider()
		for _, loc in ipairs(names) do
			local label = ("%s (%d)"):format(loc, counts[loc])
			if zones[loc] then label = "|cff66ccff" .. label .. "|r" end
			root:CreateRadio(label, IsSelected, SetSelected, loc)
		end
	end)
end

local function MakeToggle(parent, label, x, y, onClick)
	local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	check:SetSize(22, 22)
	check:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
	local text = check:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	text:SetPoint("LEFT", check, "RIGHT", 1, 0)
	text:SetText(label)
	check:SetHitRectInsets(0, -text:GetStringWidth() - 4, 0, 0)
	check:SetScript("OnClick", onClick)
	return check
end

local function CreateHeaders(parent)
	for _, key in ipairs(COLS) do
		if LABELS[key] then
			local button = CreateFrame("Button", nil, parent)
			button:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

			local label = button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
			label:SetPoint("LEFT", button, "LEFT", 3, 0)
			label:SetText(LABELS[key])
			button.label = label

			local arrow = button:CreateTexture(nil, "OVERLAY")
			arrow:SetSize(12, 12)
			arrow:Hide()
			button.arrow = arrow

			if key == "status" then
				local icon = button:CreateTexture(nil, "OVERLAY")
				icon:SetSize(14, 14)
				icon:SetPoint("LEFT", button, "LEFT", 3, 0)
				icon:SetTexture(DONE_ICON)
				arrow:SetPoint("LEFT", icon, "RIGHT", -1, 0)
				button:SetScript("OnEnter", function(self)
					GameTooltip:SetOwner(self, "ANCHOR_TOP")
					GameTooltip:AddLine("Completed")
					GameTooltip:Show()
				end)
				button:SetScript("OnLeave", function() GameTooltip:Hide() end)
			else
				arrow:SetPoint("LEFT", label, "RIGHT", 1, 0)
			end

			button:SetScript("OnClick", function()
				if sortKey == key then
					sortAsc = not sortAsc
				else
					sortKey = key
					sortAsc = key ~= "xp"
				end
				Refresh()
			end)

			headerButtons[key] = button
		end
	end

	local line = parent:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(1, 0.82, 0, 0.35)
	line:SetHeight(1)
	line:SetPoint("BOTTOMLEFT", listScroll, "TOPLEFT", 0, 1)
	line:SetPoint("BOTTOMRIGHT", listScroll, "TOPRIGHT", 0, 1)
end

local function SavePosition()
	SaveMainPoint()
	db.width, db.height = main:GetSize()
end

local function ApplyEditMode()
	editButton:SetText(editing and (DONE or "Done") or (EDIT or "Edit"))
	greyCheck:SetShown(editing)
	ignoreCheck:SetShown(editing)
	dungeonCheck:SetShown(editing)
	deleteButton:SetShown(editing)
	listScroll:SetPoint("TOPLEFT", main, "TOPLEFT", 12, editing and -120 or -98)
	if not editing then wipe(selected) end
	Layout()
end

local function CreateDetails()
	local d = CreateFrame("Frame", "BetterQuestLogDetails", main, "BasicFrameTemplateWithInset")
	d:SetWidth(DETAILS_WIDTH)
	d:EnableMouse(true)
	d:Hide()

	local header = d:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	header:SetPoint("TOP", d, "TOP", 0, -5)
	header:SetText("Quest Details")

	local scroll = CreateFrame("ScrollFrame", "BetterQuestLogDetailsScroll", d, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", d, "TOPLEFT", 12, -32)
	scroll:SetPoint("BOTTOMRIGHT", d, "BOTTOMRIGHT", -32, 66)
	scroll:HookScript("OnSizeChanged", function()
		if d:IsShown() then UpdateDetails() end
	end)
	d.scroll = scroll

	local child = CreateFrame("Frame", nil, scroll)
	child:SetSize(1, 1)
	scroll:SetScrollChild(child)
	d.child = child

	local titleText = child:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	titleText:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -2)
	titleText:SetJustifyH("LEFT")
	d.titleText = titleText

	local lfgButton = CreateFrame("Button", nil, child, "UIPanelButtonTemplate")
	lfgButton:SetSize(34, 26)
	lfgButton:SetPoint("LEFT", titleText, "RIGHT", 6, 0)
	lfgButton:SetFrameLevel(child:GetFrameLevel() + 5)
	lfgButton:SetText("")
	local lfgIcon = lfgButton:CreateTexture(nil, "OVERLAY")
	lfgIcon:SetSize(22, 22)
	lfgIcon:SetPoint("CENTER", lfgButton, "CENTER", 0, 0)
	lfgIcon:SetTexture(CHAT_ICON)
	lfgButton:SetScript("OnClick", function()
		local q = detailKey and FindQuest(detailKey)
		if q then PostLFG(q) end
	end)
	lfgButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine("Post LFG message")
		local q = detailKey and FindQuest(detailKey)
		if q then GameTooltip:AddLine(ExpandTemplate(db.lfgTemplate, q), 1, 1, 1, true) end
		GameTooltip:AddLine("Change the message in Settings.", 0.6, 0.6, 0.6)
		GameTooltip:Show()
	end)
	lfgButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
	d.lfgButton = lfgButton

	local body = child:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	body:SetPoint("TOPLEFT", titleText, "BOTTOMLEFT", 0, -8)
	body:SetJustifyH("LEFT")
	body:SetJustifyV("TOP")
	if body.SetSpacing then body:SetSpacing(2) end
	d.body = body

	local function Current() return detailKey and FindQuest(detailKey) end
	local half = (DETAILS_WIDTH - 30) / 2

	local trackButton = CreateFrame("Button", nil, d, "UIPanelButtonTemplate")
	trackButton:SetSize(half, 22)
	trackButton:SetPoint("BOTTOMLEFT", d, "BOTTOMLEFT", 10, 36)
	trackButton:SetScript("OnClick", function()
		local q = Current()
		if q then SetTracked(q, not IsTracked(q)) end
	end)
	d.trackButton = trackButton

	local abandonButton = CreateFrame("Button", nil, d, "UIPanelButtonTemplate")
	abandonButton:SetSize(half, 22)
	abandonButton:SetPoint("BOTTOMRIGHT", d, "BOTTOMRIGHT", -10, 36)
	abandonButton:SetText("Abandon")
	abandonButton:SetScript("OnClick", function()
		local q = Current()
		if q then ConfirmAbandon({ q }) end
	end)
	d.abandonButton = abandonButton

	local mapButton = CreateFrame("Button", nil, d, "UIPanelButtonTemplate")
	mapButton:SetSize(half, 22)
	mapButton:SetPoint("BOTTOMLEFT", d, "BOTTOMLEFT", 10, 10)
	mapButton:SetText("Show on Map")
	mapButton:SetScript("OnClick", function()
		local q = Current()
		if q then ShowOnMap(q) end
	end)

	local tomtomButton = CreateFrame("Button", nil, d, "UIPanelButtonTemplate")
	tomtomButton:SetSize(half, 22)
	tomtomButton:SetPoint("BOTTOMRIGHT", d, "BOTTOMRIGHT", -10, 10)
	tomtomButton:SetText("TomTom")
	tomtomButton:SetScript("OnClick", function()
		local q = Current()
		if q then AddTomTom(q) end
	end)
	d.tomtomButton = tomtomButton

	d:SetScript("OnHide", function()
		detailKey = nil
		if main:IsShown() then UpdateRows() end
	end)

	tinsert(UISpecialFrames, "BetterQuestLogDetails")
	details = d
end

local function CreateMain()
	local maxH = math.floor((UIParent:GetHeight() or 800) - 20)
	local maxW = math.floor((UIParent:GetWidth() or 1200) - 20)
	local f = CreateFrame("Frame", "BetterQuestLogFrame", UIParent, "BasicFrameTemplateWithInset")
	f:SetSize(math.min(db.width or 600, maxW), math.min(db.height or 520, maxH))
	f:SetFrameStrata("HIGH")
	f:SetToplevel(true)
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:SetResizable(true)
	if f.SetResizeBounds then
		f:SetResizeBounds(440, 300, maxW, maxH)
	elseif f.SetMinResize then
		f:SetMinResize(440, 300)
		f:SetMaxResize(maxW, maxH)
	end
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(self)
		if mapDocked then AnchorMainAbsolute() end
		self:StartMoving()
		if mapDocked then
			self:SetScript("OnUpdate", PlaceMapAtWindow)
		end
	end)
	f:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
		self:StopMovingOrSizing()
		SavePosition()
		if mapDocked then
			PlaceMapAtWindow()
			AttachWindowToMap()
		end
		if details and details:IsShown() then PlaceDetails() end
	end)
	if db.point then
		f:SetPoint(db.point[1], UIParent, db.point[2], db.point[3], db.point[4])
	else
		f:SetPoint("CENTER", UIParent, "CENTER", -120, 40)
	end
	f:Hide()
	tinsert(UISpecialFrames, "BetterQuestLogFrame")
	main = f

	local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	title:SetPoint("TOP", f, "TOP", 0, -5)
	title:SetText("BetterQuestLog")

	local gear = CreateFrame("Button", nil, f)
	gear:SetSize(18, 18)
	gear:SetPoint("TOPRIGHT", f, "TOPRIGHT", -28, -3)
	gear:SetFrameLevel(f:GetFrameLevel() + 10)
	gear:SetNormalTexture(GEAR_ICON)
	gear:SetHighlightTexture(GEAR_ICON, "ADD")
	gear:SetScript("OnClick", function() ToggleSettings() end)
	gear:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine("Settings")
		GameTooltip:Show()
	end)
	gear:SetScript("OnLeave", function() GameTooltip:Hide() end)

	editButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	editButton:SetSize(64, 22)
	editButton:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -28)
	editButton:SetScript("OnClick", function()
		editing = not editing
		ApplyEditMode()
		if editing and db.selectGrey then
			Refresh()
			SetGreySelection(true)
		end
		Refresh()
	end)

	showAllCheck = MakeToggle(f, "Show All", 84, -28, function(self)
		filterMode = self:GetChecked() and "all" or "zone"
		Refresh()
	end)

	local function SetDungeonOnly(on)
		dungeonOnly = on and true or false
		dungeonCheck:SetChecked(dungeonOnly)
		dungeonTopCheck:SetChecked(dungeonOnly)
		Refresh()
		if editing and db.selectGrey then
			SetGreySelection(true)
			Refresh()
		end
	end

	dungeonTopCheck = MakeToggle(f, "Dungeons Only", 160, -28, function(self)
		SetDungeonOnly(self:GetChecked())
	end)

	local mapButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	mapButton:SetSize(64, 22)
	mapButton:SetPoint("TOPLEFT", f, "TOPLEFT", 276, -28)
	mapButton:SetText("Map")
	mapButton:SetScript("OnClick", ToggleDockedMap)

	countText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	countText:SetPoint("TOPRIGHT", f, "TOPRIGHT", -14, -34)

	locationButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	locationButton:SetSize(150, 22)
	locationButton:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -52)
	locationButton:SetScript("OnClick", function(self) ShowLocationMenu(self) end)

	searchBox = CreateFrame("EditBox", "BetterQuestLogSearch", f, "SearchBoxTemplate")
	searchBox:SetHeight(20)
	searchBox:SetPoint("TOPLEFT", f, "TOPLEFT", 176, -53)
	searchBox:SetPoint("TOPRIGHT", f, "TOPRIGHT", -16, -53)
	searchBox:SetAutoFocus(false)
	if searchBox.Instructions then searchBox.Instructions:SetText("Search Quest Log") end
	searchBox:HookScript("OnTextChanged", function(self)
		local text = Lower(self:GetText())
		if text ~= searchText then
			searchText = text
			Refresh()
		end
	end)

	greyCheck = MakeToggle(f, "Select Grey", 12, -76, function(self)
		db.selectGrey = self:GetChecked() and true or false
		SetGreySelection(db.selectGrey)
		Refresh()
	end)

	ignoreCheck = MakeToggle(f, "Ignore Complete", 140, -76, function(self)
		db.ignoreComplete = self:GetChecked() and true or false
		if db.selectGrey and not db.ignoreComplete then SetGreySelection(true) end
		Refresh()
	end)

	dungeonCheck = MakeToggle(f, "Dungeons Only", 280, -76, function(self)
		SetDungeonOnly(self:GetChecked())
	end)

	listScroll = CreateFrame("ScrollFrame", "BetterQuestLogScroll", f, "UIPanelScrollFrameTemplate")
	listScroll:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -98)
	listScroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -32, 40)
	listScroll:HookScript("OnSizeChanged", Layout)

	content = CreateFrame("Frame", nil, listScroll)
	content:SetSize(1, 1)
	listScroll:SetScrollChild(content)

	CreateHeaders(f)

	emptyText = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	emptyText:SetPoint("CENTER", listScroll, "CENTER")
	emptyText:Hide()

	deleteButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	deleteButton:SetSize(170, 22)
	deleteButton:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
	deleteButton:SetScript("OnClick", function() ConfirmAbandon(SelectedTargets()) end)

	local grip = CreateFrame("Button", nil, f)
	grip:SetSize(16, 16)
	grip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -5, 5)
	grip:SetFrameLevel(f:GetFrameLevel() + 20)
	grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	grip:SetScript("OnMouseDown", function()
		if mapDocked then AnchorMainAbsolute() end
		f:StartSizing("BOTTOMRIGHT")
	end)
	grip:SetScript("OnMouseUp", function()
		f:StopMovingOrSizing()
		SavePosition()
		Layout()
		if mapDocked then DockMap() end
		if details and details:IsShown() then PlaceDetails() end
	end)

	CreateDetails()

	f:SetScript("OnShow", function()
		filterMode = "zone"
		editing = false
		dungeonOnly = false
		dungeonCheck:SetChecked(false)
		dungeonTopCheck:SetChecked(false)
		searchText = ""
		searchBox:SetText("")
		searchBox:ClearFocus()
		sortKey, sortAsc = "location", true
		greyCheck:SetChecked(db.selectGrey)
		ignoreCheck:SetChecked(db.ignoreComplete)
		ApplyEditMode()
		Refresh()
		if C_Timer and C_Timer.After then
			C_Timer.After(0, function()
				Layout()
				Refresh()
				if db.alwaysMap and f:IsShown() and not InCombatLockdown() and WorldMapFrame and not WorldMapFrame:IsShown() then
					ToggleDockedMap()
				end
			end)
		end
	end)

	f:SetScript("OnHide", function()
		StaticPopup_Hide("BETTERQUESTLOG_CONFIRM_DELETE")
		wipe(selected)
		editing = false
		RestoreHeaders()
		if db.alwaysMap and mapDocked and WorldMapFrame and WorldMapFrame:IsShown() and not InCombatLockdown() then
			if ToggleWorldMap then ToggleWorldMap() elseif HideUIPanel then HideUIPanel(WorldMapFrame) end
		end
	end)
end

local function ApplyTextSize()
	Layout()
	if main and main:IsShown() then Refresh() end
end

local function ToggleMain()
	if not db then return end
	if not main then CreateMain() end
	main:SetShown(not main:IsShown())
end

local function ApplyKeyOverride()
	if not keyOwner or not db then return end
	local keys = { GetBindingKey("TOGGLEQUESTLOG") }
	local signature = (db.replaceKey and "1:" or "0:") .. table.concat(keys, ",")
	if signature == lastKeySignature then return end
	if InCombatLockdown() then
		keyOverridePending = true
		return
	end
	keyOverridePending = false
	lastKeySignature = signature
	ClearOverrideBindings(keyOwner)
	if db.replaceKey then
		for _, key in ipairs(keys) do
			SetOverrideBindingClick(keyOwner, false, key, "BetterQuestLogToggleButton", "LeftButton")
		end
	end
end

local ADDON_ICON = "Interface\\Icons\\INV_Misc_Book_08"
local minimapButton

local function SetEnabled(on)
	db.replaceKey = on and true or false
	lastKeySignature = nil
	ApplyKeyOverride()
	if not on and main and main:IsShown() then main:Hide() end
	if on then CloseMapQuestLog() end
	Print(on and "enabled. Your quest log key opens BetterQuestLog." or "disabled. Your quest log key opens the normal quest log.")
end

local function HandleIconClick(button)
	if not db then return end
	if button == "RightButton" then
		ToggleSettings()
	elseif IsShiftKeyDown() then
		SetEnabled(not db.replaceKey)
	else
		ToggleMain()
	end
end

local function ShowIconTooltip(owner)
	GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
	GameTooltip:AddLine("BetterQuestLog")
	if db and db.replaceKey then
		GameTooltip:AddLine("Enabled", 0.3, 1, 0.3)
	else
		GameTooltip:AddLine("Disabled", 1, 0.3, 0.3)
	end
	GameTooltip:AddLine("Left-click: open / close", 1, 1, 1)
	GameTooltip:AddLine("Right-click: settings", 1, 1, 1)
	GameTooltip:AddLine("Shift-click: enable / disable", 1, 1, 1)
	GameTooltip:Show()
end

local function PositionMinimapButton()
	local angle = math.rad(db.minimapAngle or 200)
	local radius = (Minimap:GetWidth() / 2) + 5
	minimapButton:ClearAllPoints()
	minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function UpdateMinimapButton()
	if minimapButton then minimapButton:SetShown(not db.minimapHide) end
end

local function CreateMinimapButton()
	if minimapButton or not Minimap then return end
	local b = CreateFrame("Button", "BetterQuestLogMinimapButton", Minimap)
	b:SetSize(31, 31)
	b:SetFrameStrata("MEDIUM")
	b:SetFrameLevel(Minimap:GetFrameLevel() + 8)
	b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	b:RegisterForDrag("LeftButton")
	b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

	local bg = b:CreateTexture(nil, "BACKGROUND")
	bg:SetSize(20, 20)
	bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	bg:SetPoint("TOPLEFT", b, "TOPLEFT", 7, -5)

	local icon = b:CreateTexture(nil, "ARTWORK")
	icon:SetSize(17, 17)
	icon:SetTexture(ADDON_ICON)
	icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
	icon:SetPoint("TOPLEFT", b, "TOPLEFT", 7, -6)

	local border = b:CreateTexture(nil, "OVERLAY")
	border:SetSize(53, 53)
	border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	border:SetPoint("TOPLEFT", b, "TOPLEFT")

	b:SetScript("OnClick", function(_, button) HandleIconClick(button) end)
	b:SetScript("OnEnter", function(self) ShowIconTooltip(self) end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	b:SetScript("OnDragStart", function(self)
		GameTooltip:Hide()
		self:SetScript("OnUpdate", function()
			local mx, my = Minimap:GetCenter()
			local px, py = GetCursorPosition()
			local scale = Minimap:GetEffectiveScale()
			db.minimapAngle = math.deg(math.atan2(py / scale - my, px / scale - mx))
			PositionMinimapButton()
		end)
	end)
	b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)

	minimapButton = b
	PositionMinimapButton()
	UpdateMinimapButton()
end

_G.BetterQuestLog_OnAddonCompartmentClick = function(_, button) HandleIconClick(button) end
_G.BetterQuestLog_OnAddonCompartmentEnter = function(_, owner) ShowIconTooltip(owner) end
_G.BetterQuestLog_OnAddonCompartmentLeave = function() GameTooltip:Hide() end

local settingsFrame

local function MakeRadioGroup(parent, x, y, options, getValue, setValue)
	local buttons = {}
	local offset = x
	for _, opt in ipairs(options) do
		local check = MakeToggle(parent, opt.label, offset, y, function()
			setValue(opt.value)
			for _, b in ipairs(buttons) do b:SetChecked(b.value == opt.value) end
		end)
		check.value = opt.value
		buttons[#buttons + 1] = check
		offset = offset + (opt.width or 90)
	end
	return function()
		local current = getValue()
		for _, b in ipairs(buttons) do b:SetChecked(b.value == current) end
	end
end

local function CreateSettings()
	local s = CreateFrame("Frame", "BetterQuestLogSettings", UIParent, "BasicFrameTemplateWithInset")
	s:SetSize(380, 338)
	s:SetFrameStrata("DIALOG")
	s:SetClampedToScreen(true)
	s:SetMovable(true)
	s:EnableMouse(true)
	s:RegisterForDrag("LeftButton")
	s:SetScript("OnDragStart", s.StartMoving)
	s:SetScript("OnDragStop", s.StopMovingOrSizing)
	s:Hide()
	tinsert(UISpecialFrames, "BetterQuestLogSettings")

	local title = s:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	title:SetPoint("TOP", s, "TOP", 0, -5)
	title:SetText("BetterQuestLog Settings")

	local function Label(text, y)
		local fs = s:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		fs:SetPoint("TOPLEFT", s, "TOPLEFT", 16, y)
		fs:SetText(text)
		return fs
	end

	Label("LFG message", -36)

	local edit = CreateFrame("EditBox", nil, s, "InputBoxTemplate")
	edit:SetSize(338, 22)
	edit:SetPoint("TOPLEFT", s, "TOPLEFT", 22, -54)
	edit:SetAutoFocus(false)
	edit:SetMaxLetters(255)
	edit:SetScript("OnTextChanged", function(self, userInput)
		if userInput then db.lfgTemplate = self:GetText() end
	end)
	edit:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	edit:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

	local defaultButton = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
	defaultButton:SetSize(70, 20)
	defaultButton:SetPoint("TOPRIGHT", s, "TOPRIGHT", -16, -32)
	defaultButton:SetText(DEFAULT or "Default")
	defaultButton:SetScript("OnClick", function()
		db.lfgTemplate = defaults.lfgTemplate
		edit:SetText(db.lfgTemplate)
	end)

	local help = s:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	help:SetPoint("TOPLEFT", s, "TOPLEFT", 18, -80)
	help:SetWidth(344)
	help:SetJustifyH("LEFT")
	help:SetText("Tags: #QName  #QLevel  #QLocation  #QLink  #QXP  #QGroup")

	Label("Map side", -106)
	local syncSide = MakeRadioGroup(s, 16, -124, {
		{ label = "Left", value = "left", width = 90 },
		{ label = "Right", value = "right" },
	}, function() return db.mapSide end, function(v)
		db.mapSide = v
		if mapDocked then DockMap() end
	end)

	local alwaysCheck = MakeToggle(s, "Always open the map with the quest log", 16, -150, function(self)
		db.alwaysMap = self:GetChecked() and true or false
	end)

	Label("Text size", -182)
	local syncSize = MakeRadioGroup(s, 16, -200, {
		{ label = "Small", value = "small", width = 90 },
		{ label = "Medium", value = "medium", width = 100 },
		{ label = "Large", value = "large" },
	}, function() return db.textSize end, function(v)
		db.textSize = v
		ApplyTextSize()
	end)

	local keyCheck = MakeToggle(s, "Enabled (quest log key L opens BetterQuestLog)", 16, -236, function(self)
		SetEnabled(self:GetChecked() and true or false)
	end)

	local minimapCheck = MakeToggle(s, "Show minimap button", 16, -262, function(self)
		db.minimapHide = not self:GetChecked()
		UpdateMinimapButton()
	end)

	local mapLogCheck = MakeToggle(s, "Keep the map's own quest log closed", 16, -288, function(self)
		db.hideMapQuestLog = self:GetChecked() and true or false
		if db.hideMapQuestLog then CloseMapQuestLog() end
	end)

	s:SetScript("OnShow", function()
		minimapCheck:SetChecked(not db.minimapHide)
		mapLogCheck:SetChecked(db.hideMapQuestLog)
		edit:SetText(db.lfgTemplate or defaults.lfgTemplate)
		edit:SetCursorPosition(0)
		syncSide()
		syncSize()
		alwaysCheck:SetChecked(db.alwaysMap)
		keyCheck:SetChecked(db.replaceKey)
	end)

	settingsFrame = s
end

ToggleSettings = function()
	if not db then return end
	if not settingsFrame then CreateSettings() end
	if settingsFrame:IsShown() then
		settingsFrame:Hide()
		return
	end
	settingsFrame:ClearAllPoints()
	if main and main:IsShown() then
		settingsFrame:SetPoint("TOP", main, "TOP", 0, -30)
	else
		settingsFrame:SetPoint("CENTER", UIParent, "CENTER")
	end
	settingsFrame:Show()
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("UPDATE_BINDINGS")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("QUEST_LOG_UPDATE")
events:RegisterEvent("QUEST_WATCH_LIST_CHANGED")
events:RegisterEvent("SUPER_TRACKING_CHANGED")
events:RegisterEvent("ZONE_CHANGED")
events:RegisterEvent("ZONE_CHANGED_NEW_AREA")
events:RegisterEvent("ZONE_CHANGED_INDOORS")
events:RegisterEvent("PLAYER_LEVEL_UP")
events:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" then
		if arg1 == addonName then
			BetterQuestLogDB = BetterQuestLogDB or {}
			db = BetterQuestLogDB
			for k, v in pairs(defaults) do
				if db[k] == nil then db[k] = v end
			end
			keyOwner = CreateFrame("Button", "BetterQuestLogToggleButton", UIParent)
			keyOwner:SetSize(1, 1)
			keyOwner:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -10, 10)
			keyOwner:RegisterForClicks("AnyUp", "AnyDown")
			keyOwner:SetScript("OnClick", function(_, _, down)
				if down then return end
				ToggleMain()
			end)
		end
	elseif event == "PLAYER_LOGIN" then
		ApplyKeyOverride()
		CreateMinimapButton()
		HookMapQuestLog()
		ForgetMapQuestLogOpen()
	elseif event == "UPDATE_BINDINGS" then
		ApplyKeyOverride()
	elseif event == "PLAYER_REGEN_ENABLED" then
		if keyOverridePending then ApplyKeyOverride() end
	else
		ScheduleRefresh()
	end
end)

SLASH_BETTERQUESTLOG1 = "/bql"
SLASH_BETTERQUESTLOG2 = "/betterquestlog"
SlashCmdList["BETTERQUESTLOG"] = function(msg)
	if not db then return end
	msg = (msg or ""):lower():match("^%s*(.-)%s*$")
	if msg == "config" or msg == "settings" or msg == "options" then
		ToggleSettings()
		return
	end
	if msg == "key" then
		db.replaceKey = not db.replaceKey
		lastKeySignature = nil
		ApplyKeyOverride()
		Print(db.replaceKey and "your quest log key now opens BetterQuestLog." or "your quest log key opens the normal quest log again.")
		return
	end
	if msg == "reset" then
		db.point, db.width, db.height = nil, defaults.width, defaults.height
		if main then
			main:ClearAllPoints()
			main:SetPoint("CENTER", UIParent, "CENTER", -120, 40)
			main:SetSize(db.width, db.height)
		end
		Print("window position and size reset.")
		return
	end
	ToggleMain()
end
