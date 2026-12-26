-- Pure session logic, kept separate from the WoW UI/API adapter.
local _, W = ...
W.NPC = 10916
W.MAP = 1452 -- Forever UiMapID (Retail uses 83)
W.AREA = 618 -- Winterspring area ID, for localized name fallback
W.ITEMS = {
    {12820, "Firewater"}, {21383, "Spirit Beads"}, {14047, "Runecloth"},
    {12431, "Winterfall E'ko"},
}
W.itemIDs = {}
for _, item in ipairs(W.ITEMS) do W.itemIDs[item[1]] = true end

local function number(v, fallback, lo, hi)
    if type(v) ~= "number" or v ~= v then return fallback end
    return math.max(lo, math.min(hi, v))
end
local function bool(v, fallback)
    if type(v) == "boolean" then return v end
    return fallback
end
function W.NewSession()
    return {elapsed=0, seen=0, deaths=0, manual=0, waves=0, loot={}, runners={},
        startedAt=0, anchor=0, notified=true, manualReminder=false,
        phase="idle", source="", waveDeaths=0, waveManual=0, lastNew=0}
end
function W.Init(db)
    db = type(db)=="table" and db or {}
    local migrate = db.timingVersion ~= 2
    -- Old default was spawn-based; migrate it to the observed death-based
    -- window. Keep explicitly changed non-default upper intervals.
    local oldInterval=db.interval
    if migrate and (oldInterval==nil or oldInterval==90) then db.interval=60 end
    db.interval = math.floor(number(db.interval,60,15,1800))
    db.earliest = math.floor(number(db.earliest,db.interval,15,db.interval))
    db.lootOffset = math.floor(number(db.lootOffset,4,0,15))
    db.running = bool(db.running,true)
    db.autoHide = bool(db.autoHide,true)
    db.alert = bool(db.alert,true)
    db.sightAlert = bool(db.sightAlert,true)
    db.minimap = bool(db.minimap,true)
    db.locked = bool(db.locked,false)
    db.alpha = number(db.alpha,1,0.35,1)
    db.angle = number(db.angle,225,0,360)
    db.position = type(db.position)=="table" and db.position or {}
    db.history = type(db.history)=="table" and db.history or {}
    db.session = type(db.session)=="table" and db.session or W.NewSession()
    local s = db.session
    for _, k in ipairs({"elapsed","seen","deaths","manual","waves","startedAt","anchor","waveDeaths","waveManual","lastNew"}) do
        s[k] = number(s[k],0,0,10^12)
    end
    s.lastRespawnDelay = number(s.lastRespawnDelay,nil,0,10^12)
    s.notified = bool(s.notified,true)
    s.manualReminder = bool(s.manualReminder,false)
    s.loot = type(s.loot)=="table" and s.loot or {}
    for _, item in ipairs(W.ITEMS) do s.loot[item[1]]=number(s.loot[item[1]],0,0,10^12) end
    s.runners = type(s.runners)=="table" and s.runners or {}
    if migrate or (s.phase~="idle" and s.phase~="farming" and s.phase~="waiting") then
        -- Previous spawn anchors cannot be reused as death anchors.
        s.anchor=0; s.notified=true; s.manualReminder=false
        s.phase="idle"; s.source=""; s.waveDeaths=0; s.waveManual=0; s.lastNew=0
    end
    if type(s.source)~="string" then s.source="" end
    db.timingVersion=2
    return db
end
-- Save only a compact immutable summary, never the GUID tracking table.
function W.EndSession(db, now, tracking)
    local s=db.session
    local hasData=s.elapsed>=1 or s.seen>0 or s.deaths>0 or s.manual>0 or s.waves>0
    local loot={}
    for _,item in ipairs(W.ITEMS) do
        local id=item[1]
        loot[id]=s.loot[id] or 0
        if loot[id]>0 then hasData=true end
    end
    -- Do not create empty entries on accidental double-clicks.
    if not hasData then return nil end
    local history=db.history
    local record={
        id=#history+1,
        startedAt=s.startedAt>0 and math.min(s.startedAt,now) or math.max(0,now-math.floor(s.elapsed)),
        endedAt=now, elapsed=s.elapsed, seen=s.seen,
        deaths=s.deaths, manual=s.manual, waves=s.waves, loot=loot,
    }
    history[#history+1]=record

    -- Reset only farming totals. A session boundary must not disturb
    -- a running respawn estimate or repeat already observed corpse deaths.
    local fresh=W.NewSession()
    fresh.startedAt=tracking and now or 0
    fresh.anchor=s.anchor
    fresh.notified=s.notified
    fresh.manualReminder=s.manualReminder
    fresh.phase=s.phase
    fresh.source=s.source
    fresh.lastNew=s.lastNew
    fresh.lastRespawnDelay=s.lastRespawnDelay
    for guid,rec in pairs(s.runners) do
        if type(rec)=="table" and type(rec.wave)=="number" and rec.wave>=s.waves-1 then
            -- Current pack is wave zero in the new session, previous pack
            -- remains negative. Keep only recent packs for deduplication.
            fresh.runners[guid]={seen=rec.seen,dead=rec.dead,lastAlive=rec.lastAlive,
                wave=rec.wave==s.waves and 0 or -1}
        elseif type(rec)=="table" and rec.wave==nil and rec.dead then
            -- Older saved-variable versions may lack a wave identifier.
            fresh.runners[guid]={seen=rec.seen,dead=true,lastAlive=rec.lastAlive,wave=-1}
        end
    end
    db.session=fresh
    return record
end
function W.SetWindow(db,earliest,latest)
    if type(earliest)~="number" or type(latest)~="number" or earliest<15 or latest>1800 or earliest>latest then return false end
    db.earliest=math.floor(earliest); db.interval=math.floor(latest)
    return true
end
function W.SetLootOffset(db,seconds)
    if type(seconds)~="number" or seconds~=seconds or seconds<0 or seconds>15 then return false end
    db.lootOffset=math.floor(seconds)
    return true
end
-- The time a corpse is looted is not the time it died. Prefer a fresh
-- combat-end timestamp, clamped to the last known living observation.
-- For loot-only batches without combat context, apply a calibrated offset
-- and keep the existing recent anchor so each corpse cannot extend it.
function W.EstimateDeathTime(db,guid,observedAt,combatEnd,source)
    local s=db.session
    local rec=s.runners[guid]
    local lastAlive=type(rec)=="table" and type(rec.lastAlive)=="number" and rec.lastAlive or 0
    local recent=type(combatEnd)=="number" and combatEnd>0 and combatEnd<=observedAt
        and observedAt-combatEnd<=15 and combatEnd>=lastAlive
    if recent then
        -- A directly observed death immediately preceding combat end is
        -- a better timestamp than the end-of-combat proxy.
        if source=="loot" and (s.source=="death" or s.source=="manual")
            and s.anchor>=lastAlive and s.anchor<=combatEnd and combatEnd-s.anchor<=2 then
            return s.anchor,s.source
        end
        return combatEnd,"combat"
    end
    if source=="loot" then
        if s.anchor>0 and s.anchor>=lastAlive and observedAt>=s.anchor
            and observedAt-s.anchor<=15 then
            return s.anchor,s.source~="" and s.source or "loot"
        end
        return math.min(observedAt,math.max(1,lastAlive,observedAt-db.lootOffset)),"loot"
    end
    return observedAt,source or "death"
end
function W.BeginWave(db, now)
    local s=db.session
    s.waves=s.waves+1
    s.phase="farming"; s.anchor=0; s.notified=true
    s.manualReminder=false; s.source=""; s.waveDeaths=0; s.waveManual=0
    s.lastNew=now
end
function W.StartTimer(db, now, source, manualReminder)
    local s=db.session
    if s.phase=="idle" then W.BeginWave(db,now) end
    s.phase="waiting"; s.anchor=now; s.notified=false
    s.source=source or "death"; s.manualReminder=manualReminder==true
end
function W.Remaining(db, now)
    local a=db.session.anchor
    if a<=0 then return nil end
    return math.max(0,math.min(db.interval,a+db.interval-now))
end
function W.Overdue(db, now)
    local a=db.session.anchor
    if a<=0 or now<a+db.interval then return nil end
    return now-a-db.interval
end
function W.EarlyRemaining(db, now)
    local a=db.session.anchor
    if a<=0 then return nil end
    return math.max(0,math.min(db.earliest,a+db.earliest-now))
end
function W.Observe(db,guid,dead,now,force,source,deathAt)
    local s=db.session
    local rec=s.runners[guid]
    if type(rec)~="table" then rec={}; s.runners[guid]=rec end
    local wave,seen,death=false,false,false
    if not dead then
        local newLife=not rec.seen or rec.dead==true
        local sinceDeath=s.anchor>0 and now-s.anchor or 0
        -- Do not require a timer to expire to recognize a respawn. A dead
        -- GUID seen alive again is new life; a new GUID near the expected
        -- window is a likely new pack. A long sighting gap also recovers
        -- if no deaths were observable at all.
        if s.phase=="idle" or (newLife and ((rec.dead==true and s.anchor>0 and rec.wave==s.waves)
                or (s.anchor>0 and sinceDeath>=math.max(10,db.earliest-15))
                or (s.anchor==0 and s.lastNew>0 and now-s.lastNew>=db.interval))) then
            if s.anchor>0 then
                s.lastRespawnDelay=math.max(0,now-s.anchor-db.interval)
            end
            W.BeginWave(db,now); wave=true
        end
        if newLife then
            rec.seen=true; rec.dead=false; rec.wave=s.waves
            s.seen=s.seen+1; s.lastNew=now; seen=true
        elseif rec.wave==nil or s.phase=="farming" then rec.wave=s.waves end
        rec.lastAlive=now
        return wave,seen,false
    end
    if not rec.dead and (rec.seen or force) then
        deathAt=type(deathAt)=="number" and math.min(now,deathAt) or now
        -- A loot-only cycle can be detected even without a readable live
        -- unit. A known corpse from an older wave does not move this timer.
        if s.phase=="idle" or (not rec.wave and s.anchor>0 and deathAt-s.anchor>=db.interval) then
            W.BeginWave(db,now); wave=true
        end
        rec.wave=rec.wave or s.waves
        rec.dead=true; s.deaths=s.deaths+1; death=true
        if rec.wave==s.waves then
            s.waveDeaths=s.waveDeaths+1
            -- Late discovery of an earlier corpse must never move the last
            -- kill anchor backward or re-arm its warning at the same time.
            if s.anchor<=0 or deathAt>s.anchor then
                W.StartTimer(db,deathAt,source or "death")
            end
        end
    end
    return wave,seen,death
end
function W.ManualDeath(db, now)
    local s=db.session
    if s.phase=="idle" then W.BeginWave(db,now) end
    s.manual=s.manual+1; s.waveDeaths=s.waveDeaths+1; s.waveManual=s.waveManual+1
    W.StartTimer(db,now,"manual")
end
function W.UndoManual(db)
    local s=db.session
    if s.manual>0 then
        s.manual=s.manual-1
        if s.waveManual>0 then s.waveManual=s.waveManual-1; s.waveDeaths=math.max(0,s.waveDeaths-1) end
    end
end
function W.AddLoot(db,id,qty)
    if not W.itemIDs[id] or type(qty)~="number" or qty <= 0 then return end
    local loot=db.session.loot
    loot[id]=(loot[id] or 0)+qty
end
function W.Tick(db,now,dt,active)
    local s=db.session
    if active then
        if s.startedAt==0 then s.startedAt=now end
        s.elapsed=s.elapsed+math.max(0,dt)
    end
    local remaining=W.EarlyRemaining(db,now)
    if remaining==0 and not s.notified then
        s.notified=true
        -- Manual fallback timers can notify even if zone detection failed.
        -- Do not replay stale reminders after reloading.
        return (active or s.manualReminder) and now-(s.anchor+db.earliest)<=15
    end
    return false
end

-- Build a locale-aware pattern from the client self-loot message templates.
-- Handles positional placeholders (e.g. %1$s) and literal "%" characters.
local function literal(s) return (s:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])","%%%1")) end
function W.CompileLoot(template)
    if type(template)~="string" then return nil end
    local pat, args = {"^"}, {}
    local i=1
    while i<=#template do
        local c=template:sub(i,i)
        if c=="%" then
            local rest=template:sub(i)
            local pos, kind=rest:match("^%%(%d+)%$([sd])")
            local consumed
            if pos then consumed=3+#pos else
                kind=rest:match("^%%([sd])")
                if kind then consumed=2 end
            end
            if kind then
                args[#args+1]=kind
                pat[#pat+1]=kind=="d" and "(%d+)" or "(.-)"
                i=i+consumed
            elseif rest:sub(1,2)=="%%" then pat[#pat+1]="%%"; i=i+2
            else pat[#pat+1]="%%"; i=i+1 end
        else pat[#pat+1]=literal(c); i=i+1 end
    end
    pat[#pat+1]="$"
    return {pattern=table.concat(pat),args=args}
end
function W.ParseLoot(msg,templates)
    if type(msg)~="string" then return nil end
    for _, spec in ipairs(templates) do
        local matches={msg:match(spec.pattern)}
        if #matches>0 then
            local link, qty
            for i,kind in ipairs(spec.args) do
                if kind=="s" then link=matches[i] else qty=tonumber(matches[i]) end
            end
            local id=link and tonumber(link:match("|Hitem:(%d+)"))
            if id then return id,qty or 1 end
        end
    end
end
