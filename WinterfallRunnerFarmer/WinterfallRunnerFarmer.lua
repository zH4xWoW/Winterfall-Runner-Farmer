local ADDON, W = ...
local db, inZone, initialized, manualVisibility = nil, false, false, nil
local templates = {}
local lastCombatEnd=0
local elapsed,zoneElapsed=0,0
local historyWindow,historyIndex,RefreshHistory,OpenHistory
local UI, settings, minimap, UpdateUI, RefreshSettings, UpdateVisibility, PositionMinimap
local events = CreateFrame("Frame")
local function now() return GetServerTime and GetServerTime() or time() end
local function say(s) print("|cff79d9dcWFR|r: "..s) end
local function safe(v)
    -- Never compare, inspect, convert, store, or derive information from secrets.
    return not issecretvalue or not issecretvalue(v)
end
local function readOne(fn,...)
    if type(fn)~="function" then return nil end
    local ok,v=pcall(fn,...)
    if not ok or not safe(v) then return nil end
    return v
end
local function active() return db and db.running and inZone end
local function clock(seconds)
    seconds=math.max(0,math.floor(seconds or 0))
    return ("%d:%02d"):format(math.floor(seconds/60),seconds%60)
end
local function sessionClock(seconds)
    seconds=math.floor(seconds or 0)
    return ("%02d:%02d:%02d"):format(math.floor(seconds/3600),math.floor(seconds/60)%60,seconds%60)
end
local function currentMap()
    return C_Map and readOne(C_Map.GetBestMapForUnit,"player")
end
local function zoneNames()
    -- All strings are passed through readOne's secret guard first.
    return readOne(GetZoneText),readOne(GetRealZoneText)
end
local function getZone()
    local id=currentMap()
    local visited={}
    for _=1,8 do
        if type(id)~="number" or id==0 or visited[id] then break end
        if id==W.MAP then return true end
        visited[id]=true
        local info=C_Map and readOne(C_Map.GetMapInfo,id)
        if type(info)~="table" then break end
        local parent=info.parentMapID
        if not safe(parent) then break end
        id=parent
    end
    -- A map may be temporarily unavailable, or the player may be in a
    -- sub-map. Compare the localized zone name as a separate fallback.
    local names={Winterspring=true}
    local info=C_Map and readOne(C_Map.GetMapInfo,W.MAP)
    if type(info)=="table" then
        local name=info.name
        if safe(name) and type(name)=="string" and name~="" then names[name]=true end
    end
    local area=C_Map and readOne(C_Map.GetAreaInfo,W.AREA)
    if type(area)=="string" and area~="" then names[area]=true end
    local zone,real=zoneNames()
    return (type(zone)=="string" and names[zone]==true)
        or (type(real)=="string" and names[real]==true)
end
local function refreshZone()
    local old=inZone
    inZone=getZone()
    if old~=inZone then manualVisibility=nil; lastCombatEnd=0 end
    if UpdateVisibility then UpdateVisibility() end
end
local function isRunnerGUID(guid)
    return safe(guid) and type(guid)=="string"
        and tonumber(guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))==W.NPC
end
local function runnerInfo(unit)
    -- Only inspect the selected/hovered unit using public readable values.
    -- pcall and issecretvalue discard unavailable combat data immediately.
    -- No combat log, nameplate scanning, or automated target selection.
    if not active() then return end
    local guid=readOne(UnitGUID,unit)
    if not isRunnerGUID(guid) then return end
    local dead=readOne(UnitIsDeadOrGhost,unit)
    if type(dead)~="boolean" then return end
    return guid,dead
end
local function observe(unit)
    local guid,dead=runnerInfo(unit)
    if not guid then return end
    local stamp=now()
    local deathAt,source
    if dead then
        local endStamp=readOne(InCombatLockdown)==true and 0 or lastCombatEnd
        deathAt,source=W.EstimateDeathTime(db,guid,stamp,endStamp,"death")
    end
    local wave,seen,death=W.Observe(db,guid,dead,stamp,false,source,deathAt)
    if wave and seen and db.sightAlert then say("Runner pack sighted! Waiting for the last death.") end
    return guid,dead,death
end
local function windowText()
    if db.earliest==db.interval then return clock(db.interval) end
    return clock(db.earliest).."-"..clock(db.interval)
end
local function manualLastKill()
    -- Manual timing must not depend on map availability or a prior pause.
    refreshZone()
    if inZone and not db.running then db.running=true; say("Farming tracking resumed.") end
    W.StartTimer(db,now(),"manual",not inZone)
    manualVisibility=true
    UpdateVisibility()
    say("Last kill marked. Estimated respawn window: "..windowText()..".")
    if not inZone then
        say("Winterspring not detected; manual timer is running, but automatic farming counters stay inactive. /wfr debug")
    end
    UpdateUI()
end
-- Loot sources provide a second opportunity to recognize runner corpses.
-- Never inspect a secret GUID or run the loot-source fallback in combat.
local function observeLoot()
    if not active() or readOne(InCombatLockdown)~=false then return end
    if type(GetLootSourceInfo)~="function" then return end
    local n=readOne(GetNumLootItems)
    if type(n)~="number" or n<1 or n>1000 then return end
    local targetGuid,targetDead=runnerInfo("target")
    local hoverGuid,hoverDead=runnerInfo("mouseover")
    local stamp=now()
    local function sources(ok,...)
        if not ok then return end
        for i=1,select("#",...),2 do
            local guid=select(i,...)
            if isRunnerGUID(guid) and not (guid==targetGuid and targetDead==false)
                and not (guid==hoverGuid and hoverDead==false) then
                local deathAt,source=W.EstimateDeathTime(db,guid,stamp,lastCombatEnd,"loot")
                W.Observe(db,guid,true,stamp,true,source,deathAt)
            end
        end
    end
    for slot=1,n do sources(pcall(GetLootSourceInfo,slot)) end
end
local function manualDeath()
    refreshZone()
    if not inZone then say("Winterspring not detected. /wfr debug"); return end
    if not db.running then say("Farming tracking is paused. Click Resume first."); return end
    local guid,dead=runnerInfo("target")
    if not guid or not dead then guid,dead=runnerInfo("mouseover") end
    if guid and dead then
        local _,_,added=W.Observe(db,guid,true,now(),true)
        say(added and "Runner death logged." or "This corpse is already logged.")
    else
        W.ManualDeath(db,now())
        say("Manual death logged. Use /wfr undo if needed.")
    end
    UpdateUI()
end
local function toggleRunning()
    db.running=not db.running
    lastCombatEnd=0
    if active() then observe("target"); observe("mouseover") end
    UpdateUI()
end
local function newSession()
    elapsed=0
    db.session=W.NewSession()
    lastCombatEnd=0
    say("New farming session started. Previous session discarded; history preserved.")
    if active() then observe("target"); observe("mouseover") end
    UpdateUI()
end
local function endSession()
    -- Account for the pending portion of the active session's last UI tick.
    if active() and elapsed>0 then
        db.session.elapsed=db.session.elapsed+elapsed
        if db.session.startedAt==0 then db.session.startedAt=now() end
    end
    elapsed=0
    local record=W.EndSession(db,now(),active())
    if not record then say("No farming activity to save yet."); return end
    historyIndex=#db.history
    say(("Session #%d saved | %s | %d deaths | %d Firewater. New session ready. /wfr history"):format(
        record.id,sessionClock(record.elapsed),record.deaths+record.manual,record.loot[12820] or 0))
    if historyWindow and historyWindow:IsShown() then RefreshHistory() end
    UpdateUI()
end
StaticPopupDialogs["WFR_RESET_SESSION"]={
    text="Discard the current farming session without saving it? Session history will not be affected.",
    button1="Reset",button2="Cancel",OnAccept=newSession,
    timeout=0,whileDead=true,hideOnEscape=true,
}
local function resetPrompt() StaticPopup_Show("WFR_RESET_SESSION") end
local function toggleWindow()
    manualVisibility=not UI:IsShown()
    UpdateVisibility()
end
local function toolTip(frame,title,body)
    frame:SetScript("OnEnter",function(self)
        GameTooltip:SetOwner(self,"ANCHOR_TOP")
        GameTooltip:AddLine(title,0.48,0.85,0.86)
        GameTooltip:AddLine(body,1,1,1,true)
        GameTooltip:Show()
    end)
    frame:SetScript("OnLeave",function() GameTooltip:Hide() end)
end
local function font(parent,template,x,y)
    local f=parent:CreateFontString(nil,"OVERLAY",template or "GameFontNormal")
    f:SetPoint("TOPLEFT",x,y)
    return f
end
local function rightFont(parent,template,x,y)
    local f=parent:CreateFontString(nil,"OVERLAY",template or "GameFontNormal")
    f:SetPoint("TOPRIGHT",x,y)
    return f
end
local function button(parent,label,w,h,x,y,action)
    local b=CreateFrame("Button",nil,parent,"UIPanelButtonTemplate")
    b:SetSize(w,h); b:SetPoint("TOPLEFT",x,y)
    b:SetText(label); b:SetScript("OnClick",action)
    return b
end
local function panel(name,w,h)
    local f=CreateFrame("Frame",name,UIParent,"BackdropTemplate")
    f:SetSize(w,h); f:SetPoint("CENTER")
    f:SetFrameStrata("MEDIUM"); f:SetClampedToScreen(true)
    f:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",
        edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1})
    f:SetBackdropColor(0.045,0.065,0.08,0.97)
    f:SetBackdropBorderColor(0.27,0.48,0.52,1)
    f:EnableMouse(true)
    return f
end
local function line(parent,x,y,w)
    local t=parent:CreateTexture(nil,"ARTWORK")
    t:SetColorTexture(0.26,0.43,0.46,0.6); t:SetSize(w,1); t:SetPoint("TOPLEFT",x,y)
end
local function savePosition()
    local point,_,relativePoint,x,y=UI:GetPoint(1)
    db.position={point=point,relativePoint=relativePoint,x=x,y=y}
end
local function createMain()
    UI=panel("WinterfallRunnerFarmerFrame",350,321)
    UI:SetMovable(true); UI:RegisterForDrag("LeftButton")
    UI:SetScript("OnDragStart",function(self) if not db.locked then self:StartMoving() end end)
    UI:SetScript("OnDragStop",function(self) self:StopMovingOrSizing(); savePosition() end)
    local p=db.position
    if type(p.point)=="string" and type(p.relativePoint)=="string" and type(p.x)=="number" and type(p.y)=="number" then
        UI:ClearAllPoints(); UI:SetPoint(p.point,UIParent,p.relativePoint,p.x,p.y)
    end
    local title=font(UI,"GameFontNormalLarge",12,-12)
    title:SetText("Winterfall Runner Farmer"); title:SetTextColor(0.48,0.85,0.86)
    local version=rightFont(UI,"GameFontDisableSmall",-46,-15); version:SetText("v0.3.11")
    local close=CreateFrame("Button",nil,UI,"UIPanelCloseButton")
    close:SetPoint("TOPRIGHT",2,2); close:SetScript("OnClick",toggleWindow)
    UI.mode=font(UI,"GameFontHighlightSmall",12,-36)
    UI.sessionTime=rightFont(UI,"GameFontHighlightSmall",-12,-36)
    line(UI,12,-54,326)
    UI.timerLabel=font(UI,"GameFontNormalSmall",12,-64); UI.timerLabel:SetText("ESTIMATED RESPAWN WINDOW")
    UI.timer=font(UI,"GameFontNormalHuge",12,-80)
    UI.wave=rightFont(UI,"GameFontHighlightSmall",-12,-89)
    UI.bar=CreateFrame("StatusBar",nil,UI)
    UI.bar:SetPoint("TOPLEFT",12,-113); UI.bar:SetSize(326,8)
    UI.bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    UI.bar.bg=UI.bar:CreateTexture(nil,"BACKGROUND"); UI.bar.bg:SetAllPoints(); UI.bar.bg:SetColorTexture(0.12,0.17,0.19,1)
    UI.bar:SetMinMaxValues(0,1)
    UI.lastRespawn=font(UI,"GameFontHighlightSmall",12,-130)
    UI.seen=font(UI,"GameFontHighlight",12,-151)
    UI.deaths=rightFont(UI,"GameFontHighlight",-12,-151)
    UI.rate=font(UI,"GameFontHighlightSmall",12,-171)
    UI.manual=rightFont(UI,"GameFontHighlightSmall",-12,-171)
    line(UI,12,-190,326)
    local loot=font(UI,"GameFontNormalSmall",12,-200); loot:SetText("WINTERSPRING LOOT")
    UI.loot={}
    for i,item in ipairs(W.ITEMS) do
        local col=(i-1)%2; local row=math.floor((i-1)/2)
        local x=12+col*167; local y=-218-row*19
        local l=font(UI,"GameFontHighlightSmall",x,y); l:SetText(item[2])
        local value=font(UI,"GameFontNormalSmall",x+124,y)
        value:SetTextColor(0.48,0.85,0.86); UI.loot[item[1]]=value
    end
    line(UI,12,-256,326)
    UI.run=button(UI,"Pause",76,23,12,-265,toggleRunning)
    local spawn=button(UI,"Last Kill",105,23,92,-265,manualLastKill)
    local death=button(UI,"+ Death",89,23,201,-265,manualDeath)
    local opts=button(UI,"?",44,23,294,-265,function() settings:SetShown(not settings:IsShown()); RefreshSettings() end)
    local finish=button(UI,"End Session",112,23,12,-291,endSession)
    local history=button(UI,"History",100,23,128,-291,function() OpenHistory() end)
    local reset=button(UI,"Reset",106,23,232,-291,resetPrompt)
    toolTip(finish,"End Session","Save the current farming totals to session history and begin a fresh session. The live respawn countdown is preserved.")
    toolTip(history,"Session History","View previously completed farming sessions, including loot totals and hourly rates.")
    toolTip(spawn,"Mark last kill","Start the respawn window from now without adding a death count. Use only if automatic detection missed your last kill. Works even if zone detection is unavailable.")
    toolTip(death,"Log a runner death","If a readable Runner corpse is selected, log it once and update the timer. Otherwise adds a manual death and starts the timer. /wfr undo removes one manual count.")
    toolTip(opts,"Settings / help","Adjust the timer, alerts, visibility, lock and opacity.")
    toolTip(reset,"Discard session","Clear only the current session after confirmation, without saving it to history.")
    UI:SetAlpha(db.alpha)
end
local HISTORY_ROWS=6
local function formatDate(stamp,short)
    if type(stamp)~="number" or stamp<=0 then return "Unknown" end
    local fn=date or (os and os.date)
    if type(fn)=="function" then
        local ok,text=pcall(fn,short and "%m/%d %H:%M" or "%Y-%m-%d %H:%M:%S",stamp)
        if ok and type(text)=="string" then return text end
    end
    return tostring(math.floor(stamp))
end
local function selectHistory(index)
    historyIndex=math.max(1,math.min(#db.history,index))
    RefreshHistory()
end
local function createHistory()
    historyWindow=panel("WinterfallRunnerFarmerHistory",510,352)
    historyWindow:SetFrameStrata("DIALOG")
    historyWindow:SetMovable(true); historyWindow:RegisterForDrag("LeftButton")
    historyWindow:SetScript("OnDragStart",function(self) self:StartMoving() end)
    historyWindow:SetScript("OnDragStop",function(self) self:StopMovingOrSizing() end)
    local title=font(historyWindow,"GameFontNormalLarge",12,-12)
    title:SetText("Farming Session History"); title:SetTextColor(0.48,0.85,0.86)
    local close=CreateFrame("Button",nil,historyWindow,"UIPanelCloseButton"); close:SetPoint("TOPRIGHT",2,2)
    close:SetScript("OnClick",function() historyWindow:Hide() end)
    historyWindow.count=font(historyWindow,"GameFontHighlightSmall",12,-37)
    line(historyWindow,12,-54,486)
    local v=historyWindow:CreateTexture(nil,"ARTWORK")
    v:SetColorTexture(0.26,0.43,0.46,0.6); v:SetSize(1,265); v:SetPoint("TOPLEFT",194,-62)
    historyWindow.rows={}
    for i=1,HISTORY_ROWS do
        local b=button(historyWindow,"",174,32,12,-63-(i-1)*35,function(self)
            if self.sessionIndex and self.sessionIndex>0 then selectHistory(self.sessionIndex) end
        end)
        historyWindow.rows[i]=b
    end
    local function page(delta)
        local total=#db.history
        if total==0 then return end
        local pageIndex=math.floor((total-(historyIndex or total))/HISTORY_ROWS)
        selectHistory(total-(pageIndex+delta)*HISTORY_ROWS)
    end
    historyWindow.older=button(historyWindow,"Older",83,23,12,-279,function() page(1) end)
    historyWindow.newer=button(historyWindow,"Newer",83,23,103,-279,function() page(-1) end)
    historyWindow.detailTitle=font(historyWindow,"GameFontNormalLarge",207,-65)
    historyWindow.started=font(historyWindow,"GameFontHighlightSmall",207,-88)
    historyWindow.ended=font(historyWindow,"GameFontHighlightSmall",207,-105)
    line(historyWindow,207,-124,291)
    historyWindow.duration=font(historyWindow,"GameFontHighlight",207,-135)
    historyWindow.firewaterRate=font(historyWindow,"GameFontHighlightSmall",207,-155)
    historyWindow.deathRate=rightFont(historyWindow,"GameFontHighlightSmall",-12,-155)
    historyWindow.seen=font(historyWindow,"GameFontHighlightSmall",207,-177)
    historyWindow.deaths=font(historyWindow,"GameFontHighlightSmall",207,-195)
    historyWindow.waves=font(historyWindow,"GameFontHighlightSmall",207,-213)
    line(historyWindow,207,-233,291)
    historyWindow.lootTitle=font(historyWindow,"GameFontNormalSmall",207,-243)
    historyWindow.lootTitle:SetText("LOOT COLLECTED")
    historyWindow.loot={}
    for i,item in ipairs(W.ITEMS) do
        local col=(i-1)%2; local row=math.floor((i-1)/2)
        local x=207+col*147; local y=-260-row*20
        local f=font(historyWindow,"GameFontHighlightSmall",x,y)
        f:SetWidth(145); f:SetJustifyH("LEFT")
        historyWindow.loot[item[1]]=f
    end
    local note=font(historyWindow,"GameFontDisableSmall",12,-330)
    note:SetText("Saved per character. Times shown in client-local time.")
    historyWindow:Hide()
end
RefreshHistory=function()
    if not historyWindow then return end
    local total=#db.history
    historyIndex=total>0 and math.max(1,math.min(total,historyIndex or total)) or 0
    local page=historyIndex>0 and math.floor((total-historyIndex)/HISTORY_ROWS) or 0
    local top=total-page*HISTORY_ROWS
    local bottom=math.max(1,top-HISTORY_ROWS+1)
    historyWindow.count:SetText(total==0 and "No saved sessions" or ("%d saved session%s | %d-%d"):format(total,total==1 and "" or "s",bottom,top))
    for i,b in ipairs(historyWindow.rows) do
        local index=top-i+1
        local record=db.history[index]
        if index>0 and record then
            b.sessionIndex=index
            local label=("#%d  %s"):format(record.id or index,formatDate(record.endedAt,true))
            b:SetText(index==historyIndex and "|cff79d9dc"..label.."|r" or label)
            b:Show()
        else
            b.sessionIndex=0; b:Hide()
        end
    end
    historyWindow.older:SetEnabled(bottom>1)
    historyWindow.newer:SetEnabled(page>0)
    local r=db.history[historyIndex]
    if r then historyWindow.lootTitle:Show() else historyWindow.lootTitle:Hide() end
    if not r then
        historyWindow.detailTitle:SetText("No completed sessions")
        for _,k in ipairs({"started","ended","duration","firewaterRate","deathRate","seen","deaths","waves"}) do historyWindow[k]:SetText("") end
        for _,f in pairs(historyWindow.loot) do f:SetText("") end
        return
    end
    local seconds=r.elapsed or 0
    local deaths=(r.deaths or 0)+(r.manual or 0)
    local loot=r.loot or {}
    historyWindow.detailTitle:SetText(("Session #%d"):format(r.id or historyIndex))
    historyWindow.started:SetText("Started: "..formatDate(r.startedAt))
    historyWindow.ended:SetText("Ended:   "..formatDate(r.endedAt))
    historyWindow.duration:SetText("Active farming: "..sessionClock(seconds))
    historyWindow.firewaterRate:SetText(("Firewater/hr: %.1f"):format(seconds>0 and (loot[12820] or 0)*3600/seconds or 0))
    historyWindow.deathRate:SetText(("Kills/hr: %.0f"):format(seconds>0 and deaths*3600/seconds or 0))
    historyWindow.seen:SetText(("Runners seen: %d"):format(r.seen or 0))
    historyWindow.deaths:SetText(("Kills logged: %d (%d manual)"):format(deaths,r.manual or 0))
    historyWindow.waves:SetText(("Waves sighted/logged: %d"):format(r.waves or 0))
    for _,item in ipairs(W.ITEMS) do
        historyWindow.loot[item[1]]:SetText(("%s: |cff79d9dc%d|r"):format(item[2],loot[item[1]] or 0))
    end
end
OpenHistory=function(index)
    if not historyWindow then createHistory() end
    historyIndex=type(index)=="number" and math.floor(index) or #db.history
    RefreshHistory()
    historyWindow:Show()
end
local function checkbox(parent,label,y,key)
    local c=CreateFrame("CheckButton",nil,parent,"UICheckButtonTemplate")
    c:SetPoint("TOPLEFT",12,y); c:SetSize(24,24)
    local t=font(parent,"GameFontHighlight",40,y-5); t:SetText(label)
    c:SetScript("OnClick",function(self)
        db[key]=self:GetChecked() and true or false
        if key=="autoHide" then manualVisibility=nil; UpdateVisibility() end
        if key=="minimap" and minimap then minimap:SetShown(db.minimap) end
    end)
    return c
end
local function createSettings()
    settings=panel("WinterfallRunnerFarmerSettings",360,365)
    settings:SetFrameStrata("DIALOG")
    local t=font(settings,"GameFontNormalLarge",12,-12); t:SetText("Runner Farmer settings"); t:SetTextColor(0.48,0.85,0.86)
    local close=CreateFrame("Button",nil,settings,"UIPanelCloseButton"); close:SetPoint("TOPRIGHT",2,2)
    local l=font(settings,"GameFontHighlight",12,-46); l:SetText("Respawn window (sec)")
    local function makeSeconds(x,y)
        local e=CreateFrame("EditBox",nil,settings,"InputBoxTemplate")
        e:SetSize(53,24); e:SetPoint("TOPLEFT",x,y or -40)
        e:SetAutoFocus(false); e:SetNumeric(true); e:SetMaxLetters(4)
        return e
    end
    settings.earliest=makeSeconds(175)
    local dash=font(settings,"GameFontHighlight",235,-46); dash:SetText("-")
    settings.seconds=makeSeconds(246)
    local function apply()
        if W.SetWindow(db,tonumber(settings.earliest:GetText()),tonumber(settings.seconds:GetText())) then UpdateUI()
        else say("Enter a window from 15 to 1800 seconds, with the earlier time first.") end
        settings.earliest:SetText(tostring(db.earliest)); settings.seconds:SetText(tostring(db.interval))
        settings.earliest:ClearFocus(); settings.seconds:ClearFocus()
    end
    for _,e in ipairs({settings.earliest,settings.seconds}) do
        e:SetScript("OnEnterPressed",apply)
        e:SetScript("OnEscapePressed",function(self) self:ClearFocus(); RefreshSettings() end)
    end
    button(settings,"Set",42,24,305,-40,apply)
    local offsetLabel=font(settings,"GameFontHighlight",12,-77); offsetLabel:SetText("Loot delay fallback (sec)")
    settings.offset=makeSeconds(246,-71)
    local function applyOffset()
        if not W.SetLootOffset(db,tonumber(settings.offset:GetText())) then say("Enter a loot delay from 0 to 15 seconds.") end
        settings.offset:SetText(tostring(db.lootOffset)); settings.offset:ClearFocus()
    end
    settings.offset:SetScript("OnEnterPressed",applyOffset)
    settings.offset:SetScript("OnEscapePressed",function(self) self:ClearFocus(); RefreshSettings() end)
    button(settings,"Set",42,24,305,-71,applyOffset)
    toolTip(settings.offset,"Loot timing fallback","Only used if a recent combat-end timestamp or existing timer anchor is unavailable. Default 4 seconds.")
    settings.checks={}
    settings.checks.autoHide=checkbox(settings,"Hide outside Winterspring", -107,"autoHide")
    settings.checks.sightAlert=checkbox(settings,"Local message on new runner sighting",-136,"sightAlert")
    settings.checks.alert=checkbox(settings,"Local message when spawn window opens",-165,"alert")
    settings.checks.minimap=checkbox(settings,"Show minimap button",-194,"minimap")
    settings.checks.locked=checkbox(settings,"Lock tracker position",-223,"locked")
    settings.alphaLabel=font(settings,"GameFontHighlightSmall",12,-260)
    local slider=CreateFrame("Slider","WinterfallRunnerFarmerOpacitySlider",settings,"OptionsSliderTemplate")
    slider:SetSize(185,17); slider:SetPoint("TOPLEFT",165,-257)
    slider:SetMinMaxValues(0.35,1); slider:SetValueStep(0.05)
    slider:SetScript("OnValueChanged",function(_,v)
        db.alpha=v; UI:SetAlpha(v); settings.alphaLabel:SetText(("Opacity: %.0f%%"):format(v*100))
    end)
    settings.slider=slider
    local note=font(settings,"GameFontDisableSmall",12,-288)
    note:SetWidth(332); note:SetJustifyH("LEFT")
    note:SetText("The timer prefers a readable death or recent combat end. Loot confirms missed deaths without adding the looting delay. Use Last Kill if both methods miss the final kill.")
    settings:Hide()
end
RefreshSettings=function()
    settings.earliest:SetText(tostring(db.earliest))
    settings.seconds:SetText(tostring(db.interval))
    settings.offset:SetText(tostring(db.lootOffset))
    for k,c in pairs(settings.checks) do c:SetChecked(db[k]) end
    settings.slider:SetValue(db.alpha)
    settings.alphaLabel:SetText(("Opacity: %.0f%%"):format(db.alpha*100))
end
PositionMinimap=function()
    local radians=math.rad(db.angle)
    minimap:ClearAllPoints()
    minimap:SetPoint("CENTER",Minimap,"CENTER",(Minimap:GetWidth()/2+4)*math.cos(radians),(Minimap:GetHeight()/2+4)*math.sin(radians))
end
local function createMinimap()
    minimap=CreateFrame("Button","WinterfallRunnerFarmerMinimapButton",Minimap)
    minimap:SetSize(32,32); minimap:SetFrameStrata("HIGH"); minimap:SetFrameLevel(Minimap:GetFrameLevel()+10)
    minimap:EnableMouse(true)
    local icon=minimap:CreateTexture(nil,"ARTWORK"); icon:SetSize(23,23); icon:SetPoint("CENTER",0,0)
    icon:SetTexture("Interface\\AddOns\\WinterfallRunnerFarmer\\WinterfallRunnerFarmerIcon"); icon:SetTexCoord(0,1,0,1)
    local border=minimap:CreateTexture(nil,"OVERLAY"); border:SetSize(52,52); border:SetPoint("TOPLEFT",0,0)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    minimap:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    minimap:RegisterForClicks("LeftButtonUp","RightButtonUp")
    minimap:RegisterForDrag("LeftButton")
    minimap:SetScript("OnClick",function(_,which)
        if which=="RightButton" then settings:SetShown(not settings:IsShown()); RefreshSettings() else toggleWindow() end
    end)
    minimap:SetScript("OnDragStart",function(self)
        self:SetScript("OnUpdate",function()
            local x,y=GetCursorPosition()
            local scale=Minimap:GetEffectiveScale(); local mx,my=Minimap:GetCenter()
            if not mx or not my or not scale or scale==0 then return end
            db.angle=(math.deg(math.atan2(y/scale-my,x/scale-mx))+360)%360
            PositionMinimap()
        end)
    end)
    minimap:SetScript("OnDragStop",function(self) self:SetScript("OnUpdate",nil) end)
    minimap:SetScript("OnHide",function(self) self:SetScript("OnUpdate",nil) end)
    Minimap:HookScript("OnSizeChanged",PositionMinimap)
    toolTip(minimap,"Winterfall Runner Farmer","Left-click: show/hide tracker. Right-click: settings. Drag to move.")
    PositionMinimap(); minimap:SetShown(db.minimap)
end
UpdateVisibility=function()
    if not UI then return end
    local show=manualVisibility
    if show==nil then show=not db.autoHide or inZone end
    UI:SetShown(show)
end
UpdateUI=function()
    if not UI then return end
    local s=db.session
    if not inZone then UI.mode:SetText("|cff9daab3Outside Winterspring|r")
    elseif db.running then UI.mode:SetText("|cff79d9dcTracking active|r")
    else UI.mode:SetText("|cffffc66dPaused|r") end
    UI.sessionTime:SetText(sessionClock(s.elapsed))
    local stamp=now()
    local rem=W.Remaining(db,stamp)
    local early=W.EarlyRemaining(db,stamp)
    local overdue=W.Overdue(db,stamp)
    UI.lastRespawn:SetText(s.lastRespawnDelay~=nil and ("Last respawn delay: +"..clock(s.lastRespawnDelay)) or "Last respawn delay: --")
    local source=s.source=="loot" and "LOOT DELAY ESTIMATE"
        or (s.source=="combat" and "COMBAT END ESTIMATE")
        or (s.source=="manual" and "MANUAL LAST KILL" or "LAST DEATH ESTIMATE")
    UI.timerLabel:SetText(rem and (source.."  ("..windowText()..")") or "ESTIMATED RESPAWN WINDOW")
    if rem==nil then
        UI.timer:SetText(s.phase=="farming" and "|cff79d9dcFARMING|r" or "|cff9daab3--:--|r"); UI.bar:SetValue(0)
    elseif rem<=0 then
        UI.timer:SetText("|cffffc66dDUE +"..clock(overdue or 0).."|r"); UI.bar:SetValue(1)
        UI.bar:SetStatusBarColor(0.4,0.85,0.7)
    elseif early<=0 then
        UI.timer:SetText("|cffffc66dWINDOW "..clock(math.ceil(rem)).."|r")
        UI.bar:SetValue(1-rem/db.interval); UI.bar:SetStatusBarColor(0.85,0.65,0.3)
    else
        UI.timer:SetText("|cffebf6f7"..clock(math.ceil(early)).."|r")
        UI.bar:SetValue(1-rem/db.interval); UI.bar:SetStatusBarColor(0.3,0.68,0.75)
    end
    UI.wave:SetText(s.waves==0 and s.phase~="idle" and ("Prior wave | Kills: %d"):format(s.waveDeaths) or ("Wave %d | Kills: %d"):format(s.waves,s.waveDeaths))
    UI.seen:SetText(("Runners seen: %d"):format(s.seen))
    UI.deaths:SetText(("Kills logged: %d"):format(s.deaths+s.manual))
    UI.rate:SetText(("Kills/hr: %.0f"):format(s.elapsed>0 and ((s.deaths+s.manual)*3600/s.elapsed) or 0))
    UI.manual:SetText(("Manual: %d"):format(s.manual))
    for id,f in pairs(UI.loot) do f:SetText(tostring(s.loot[id] or 0)) end
    UI.run:SetText(db.running and "Pause" or "Resume")
end
local function debugStatus()
    local id=currentMap()
    local zone,real=zoneNames()
    local function readable(value,kind)
        return type(value)==kind and tostring(value) or "unavailable"
    end
    say(("Map ID: %s (expected %d) | Zone: %s | Real zone: %s | Winterspring: %s | Running: %s"):format(
        readable(id,"number"),W.MAP,readable(zone,"string"),readable(real,"string"),
        inZone and "yes" or "no",db.running and "yes" or "no"))
    local age=lastCombatEnd>0 and tostring(math.max(0,now()-lastCombatEnd)).."s ago" or "unavailable"
    say(("Timer source: %s | Last combat end: %s | Loot delay fallback: %ds"):format(
        db.session.source~="" and db.session.source or "none",age,db.lootOffset))
end
local function help()
    say("/wfr - toggle tracker; /wfr minimap [show|hide|reset] - minimap button; /wfr settings - options; /wfr lastkill - mark final kill (timer only); /wfr death - log death; /wfr undo - remove one manual death; /wfr end - save and start new; /wfr history - saved sessions; /wfr reset - discard current; /wfr pause or resume; /wfr window 45 60 - set window; /wfr lootoffset 4 - fallback delay; /wfr status - print totals; /wfr debug - zone diagnostics.")
    say("Target or mouse over runners; loot confirms missed deaths using recent combat end or a compensated timestamp. Use Last Kill for a missed death. Loot counts are selected Winterspring self-loot.")
end
SLASH_WINTERFALLRUNNERFARMER1="/wfr"
SLASH_WINTERFALLRUNNERFARMER2="/winterfallrunner"
SlashCmdList.WINTERFALLRUNNERFARMER=function(msg)
    if not initialized then return end
    local cmd,arg=msg:match("^%s*(%S*)%s*(.-)%s*$"); cmd=cmd:lower()
    if cmd=="" or cmd=="toggle" then toggleWindow()
    elseif cmd=="settings" or cmd=="options" then settings:SetShown(not settings:IsShown()); RefreshSettings()
    elseif cmd=="minimap" then
        arg=arg:lower()
        if arg=="reset" then db.angle=225; db.minimap=true; PositionMinimap()
        elseif arg=="show" then db.minimap=true
        elseif arg=="hide" then db.minimap=false
        elseif arg=="" then db.minimap=not db.minimap
        else say("Usage: /wfr minimap [show|hide|reset]"); return end
        minimap:SetShown(db.minimap); RefreshSettings()
        say("Minimap button: "..(db.minimap and "shown" or "hidden"))
    elseif cmd=="spawn" or cmd=="lastkill" then manualLastKill()
    elseif cmd=="death" or cmd=="kill" then manualDeath()
    elseif cmd=="undo" then W.UndoManual(db); UpdateUI()
    elseif cmd=="end" or cmd=="endsession" then endSession()
    elseif cmd=="history" then OpenHistory(tonumber(arg))
    elseif cmd=="reset" then resetPrompt()
    elseif cmd=="pause" then if db.running then toggleRunning() end
    elseif cmd=="resume" or cmd=="start" then if not db.running then toggleRunning() end
    elseif cmd=="window" then
        local first,last=arg:match("^(%d+)%s+(%d+)$")
        if W.SetWindow(db,tonumber(first),tonumber(last)) then RefreshSettings(); UpdateUI(); say("Window: "..windowText())
        else say("Usage: /wfr window 45 60 (15-1800 seconds).") end
    elseif cmd=="interval" then
        local n=tonumber(arg)
        if n and W.SetWindow(db,n,n) then RefreshSettings(); UpdateUI(); say("Window: "..windowText())
        else say("Usage: /wfr interval 60 (15-1800 seconds).") end
    elseif cmd=="lootoffset" then
        if W.SetLootOffset(db,tonumber(arg)) then RefreshSettings(); say("Loot delay fallback: "..db.lootOffset.."s")
        else say("Usage: /wfr lootoffset 4 (0-15 seconds).") end
    elseif cmd=="debug" then
        refreshZone(); debugStatus(); UpdateUI()
    elseif cmd=="status" then
        local s=db.session
        say(("Time %s | Seen %d | Deaths %d (%d manual) | Waves %d | Firewater %d"):format(sessionClock(s.elapsed),s.seen,s.deaths+s.manual,s.manual,s.waves,s.loot[12820] or 0))
    else help() end
end
events:SetScript("OnUpdate",function(_,dt)
    if not initialized then return end
    elapsed=elapsed+dt
    if elapsed<0.25 then return end
    local delta=elapsed; elapsed=0
    zoneElapsed=zoneElapsed+delta
    if zoneElapsed>=2 then
        zoneElapsed=0
        refreshZone()
    end
    if active() then observe("target"); observe("mouseover") end
    if W.Tick(db,now(),delta,active()) and db.alert then say(db.earliest==db.interval and "Estimated respawn is due! Actual respawn may vary." or "Estimated respawn window open! Actual respawn may vary.") end
    if UI:IsShown() then UpdateUI() end
end)
local function register(name)
    local ok=pcall(events.RegisterEvent,events,name)
    if not ok then return false end
    return true
end
events:SetScript("OnEvent",function(_,event,...)
    if event=="ADDON_LOADED" then
        local name=...
        if name~=ADDON then return end
        db=W.Init(WinterfallRunnerFarmerDB); WinterfallRunnerFarmerDB=db
        for _,template in ipairs({LOOT_ITEM_SELF_MULTIPLE or false,LOOT_ITEM_SELF or false}) do
            local spec=W.CompileLoot(template)
            if spec then templates[#templates+1]=spec end
        end
        return
    elseif event=="PLAYER_LOGIN" then
        if not db or initialized then return end
        createMain(); createSettings(); createMinimap()
        initialized=true; refreshZone()
        observe("target"); observe("mouseover"); UpdateUI()
        return
    end
    if not initialized then return end
    if event=="PLAYER_ENTERING_WORLD" or event=="ZONE_CHANGED_NEW_AREA" or event=="ZONE_CHANGED" or event=="ZONE_CHANGED_INDOORS" then
        if event=="PLAYER_ENTERING_WORLD" then lastCombatEnd=0 end
        refreshZone(); observe("target"); observe("mouseover"); UpdateUI()
    elseif event=="PLAYER_TARGET_CHANGED" then observe("target")
    elseif event=="UPDATE_MOUSEOVER_UNIT" then observe("mouseover")
    elseif event=="PLAYER_REGEN_DISABLED" then lastCombatEnd=0
    elseif event=="PLAYER_REGEN_ENABLED" then
        lastCombatEnd=active() and now() or 0
        observe("target"); observe("mouseover"); UpdateUI()
    elseif event=="UNIT_FLAGS" or event=="UNIT_HEALTH" then
        local unit=...
        if safe(unit) and (unit=="target" or unit=="mouseover") then observe(unit) end
    elseif event=="LOOT_READY" or event=="LOOT_OPENED" then observeLoot(); UpdateUI()
    elseif event=="CHAT_MSG_LOOT" and active() then
        local msg=...
        if safe(msg) and type(msg)=="string" then
            local id,qty=W.ParseLoot(msg,templates)
            if id then W.AddLoot(db,id,qty) end
        end
    end
end)
for _,event in ipairs({"ADDON_LOADED","PLAYER_LOGIN","PLAYER_ENTERING_WORLD","ZONE_CHANGED_NEW_AREA",
    "ZONE_CHANGED","ZONE_CHANGED_INDOORS","PLAYER_TARGET_CHANGED","UPDATE_MOUSEOVER_UNIT",
    "PLAYER_REGEN_DISABLED","PLAYER_REGEN_ENABLED","UNIT_FLAGS","UNIT_HEALTH","LOOT_READY","LOOT_OPENED","CHAT_MSG_LOOT"}) do register(event) end
