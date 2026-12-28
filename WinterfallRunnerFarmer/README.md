# Winterfall Runner Farmer — Forever v0.3.10

A lightweight, per-character Winterfall Runner farming tracker for WoW: Forever.
TOC metadata: Forever 1.60.1 / 1.60.2 (16001 / 16002).

## Installation / upgrade

1. Extract the `WinterfallRunnerFarmer` folder into
   `World of Warcraft\_forever_\Interface\AddOns\`, replacing the previous version.
2. Enable **Winterfall Runner Farmer** and reload the UI.
3. Enter Winterspring or type `/wfr` to show the tracker.

The addon folder and per-character `WinterfallRunnerFarmerDB` SavedVariables identifier are unchanged from v0.3.8.

Existing per-character farming totals, loot and UI settings survive the upgrade.
The previous default of 90 seconds is migrated to 60 seconds, while other
custom intervals are kept. Any previous spawn-based countdown is cleared
because its anchor does not represent a Runner death.

## Farming workflow

- The default is **60 seconds after the last observed Runner death**, based on
  actual farming timing reported by the player. It is an estimate, not a
  confirmed server-side guarantee.
- Target or mouse over a living Runner (NPC 10916). Only readable public unit values are used. A newly
  recognized pack shows **FARMING**; sighting a living Runner does not start
  the death-based countdown.
- The first observed death starts the estimate. Each additional distinct
  observed death in the current pack resets the countdown to its new time.
  Thus, when the final death is observed the countdown is anchored to it.
- If the addon misses a death, readable Runner GUIDs from LOOT_READY /
  LOOT_OPENED may recover it. The timer prefers the direct death observation
  or a recent combat-end timestamp (within 15 seconds), rather than the
  current loot time. Multiple corpses looted after the same combat end share
  the same estimate. Loot slots and repeated loot events are deduplicated.
  A late observation cannot push the timer backward or rearm it at the same
  timestamp. A directly observed final death close to combat end is retained.
- When no recent combat end or existing usable timer anchor is available,
  the loot observation uses the configurable **loot delay fallback**, initially
  four seconds. Additional corpses in that short loot batch reuse its recent
  timer anchor instead of continually extending the estimate.
- A new Runner near the expected respawn time can be recognized before the
  full timer expires. A previously dead GUID seen alive again is allowed to
  count as a new life. Pack boundaries are estimates; they can be wrong if
  only some runners are observed.
- **Last Kill** (replaces Mark Spawn) manually starts the death-based timer
  without adding a death to your counters. Use it if the addon misses the
  last death. It also works if zone detection fails.
- **+ Death** logs a readable selected Runner corpse once, or increments the
  manual death total if no corpse is readable. A newly logged death updates
  the timer. Use `/wfr undo` to remove a manual count (does not undo the timer).
- **DUE** means the estimated interval expired, not that the game confirmed
  the respawn. With a variable interval (e.g. 45–60), the countdown first
  reaches the earliest estimate, shows WINDOW until the latest estimate, and
  then DUE. The alert fires once when the window opens.
- Tracking is enabled by default in Winterspring. The window automatically
  hides outside the zone unless disabled in Settings. Session time and
  automatic tracking pause outside the zone or when Pause is selected.
- Selected loot totals are your self-loot gains in Winterspring: Firewater,
  Spirit Beads, Runecloth and Winterfall E'ko.
  These totals are not restricted exclusively to Runners.

## End Session and History

- **End Session** archives a snapshot of the current farming session and
  immediately zeroes its accumulated duration, sightings, deaths, waves,
  and loot for the next session. Empty sessions are not logged.
- Respawn timing, configured interval, loot delay, UI settings and pause state
  are retained. The current countdown continues across the session boundary.
  The most recent Runner GUIDs remain in the live tracker to prevent duplicate
  corpse counts, but are not copied into the history.
- **History** opens a separate searchable-by-session-number browser.
  Select a row to see start/end times, active farming duration, deaths
  (including manual counts), runner sightings, waves, kills/hr,
  Firewater/hour and all six tracked loot totals. Kills/hr is based on the
  tracker's observed and manually logged Runner deaths, not personal killing-blow credit. Use Older/Newer to page
  through completed sessions, newest first.
- Use `/wfr history 3` to open saved session #3 directly, if present.
- Sessions are saved per character through the game's normal SavedVariables
  persistence on logout/reload. They remain until the corresponding saved
  variables are deleted; the addon does not automatically prune history.
- **Reset** remains a confirmed discard of the current session only and
  never removes history. Use End Session instead whenever you want to keep
  the results.

## Settings / commands

Click **?** or right-click the minimap icon to configure the earliest and latest
respawn estimates, alerts, visibility, minimap, tracker opacity and frame lock.
Set both numbers to 60 for an exact one-minute estimate. If you later measure
a range, set them separately (15–1800 seconds). The loot delay fallback can be
adjusted independently from 0–15 seconds (default 4).

| Command | Action |
| --- | --- |
| /wfr | Toggle the tracker |
| /wfr settings | Open settings |
| /wfr lastkill | Mark final death time without adding a death count |
| /wfr spawn | Legacy alias for /wfr lastkill |
| /wfr death | Log a death and update the timer |
| /wfr undo | Remove one manual death count |
| /wfr pause | Pause tracking |
| /wfr resume | Resume tracking |
| /wfr interval 60 | Set a fixed 60-second estimate |
| /wfr window 45 60 | Set the earliest/latest estimates |
| /wfr lootoffset 4 | Set the loot-only fallback delay correction (0–15 seconds) |
| /wfr status | Print a session summary |
| /wfr debug | Print zone, timer source, combat-end timestamp age and offset diagnostics |
| /wfr end | Save the current session and start another |
| /wfr history | Open the completed session browser |
| /wfr history 3 | Open a particular saved session by number |
| /wfr reset | Discard the current session after confirmation; preserve history |
| /wfr help | Display commands |

## Forever compatibility and limitations

Uses Midnight/Mainline secret-value guards. No legacy combat-log events,
nameplate scanning, automatic target selection or secret-value parsing.
Target/mouseover observations can occur in combat only when the client returns
ordinary readable GUID and dead-state values; errors and secrets are dropped.
Loot-source checks only happen outside combat. Combat-end timing is a proxy,
not a direct killing-blow timestamp. An unrelated or delayed combat exit,
old corpses, pickpocketing, quick auto-loot, or restricted data can affect
the estimate. Manual Last Kill remains the fallback for missed observations.

### v0.2.1 timing correction

- Keeps the 60-second default and existing saved settings.
- Captures combat end and prefers publicly readable death-state events.
- Uses combat-end timing for post-combat loot discoveries and does not extend
  the countdown for each corpse in the same looting sequence.
- Adds an independent, adjustable 4-second loot-delay correction for cases
  without suitable combat or existing timing evidence.
- Retains the timer source in the tracker and includes it in /wfr debug.

## Reference material

- Blizzard, [Combat Philosophy and Addon Disarmament in Midnight](https://news.blizzard.com/en-us/article/24246290/combat-philosophy-and-addon-disarmament-in-midnight)
- [Forever Winterspring UiMapID](https://wow-forever-wiki.com/w/Winterspring)
- [Forever Winterfall Runner](https://www.wowhead.com/forever/npc=10916/winterfall-runner)
- [GetLootSourceInfo](https://warcraft.wiki.gg/wiki/API_GetLootSourceInfo)
- [LOOT_READY](https://warcraft.wiki.gg/wiki/Event:LOOT_READY)

## Validation

Lua syntax and headless tests passed for the one-minute default and migration,
death-based re-anchoring, early respawns, recycled GUIDs, distinct and
duplicate loot-source observations, secret values, zone detection, manual
timing, readable death-state events, combat-end timestamps, and delayed
loot regression cases, immutable session snapshots, reload preservation,
empty-session prevention, new-session counter reset, history pagination and
respawn timer carryover. Live Forever testing is still required for actual API availability,
UI placement, respawn timing, and automatic observation success rates.

### v0.3.4
- Rebranded the displayed addon name to Winterfall Runner Farmer.
- Retained internal identifiers and slash commands for upgrade compatibility.

### v0.3.7
- Changed the wave counter label from Killed to Kills.

### v0.3.6
- Changed the wave counter label from Deaths to Killed.

### v0.3.5
- Count upward after the latest estimated respawn time (DUE +0:00).
- Retain the last observed respawn delay when a live pack is recognized; zero means on time or early. Loot-only detection does not establish a spawn timestamp. The measurement includes any delay before targeting or mouseover.
- Preserve the last delay across End Session and reload; expand the main panel by 18 pixels.

## v0.3.10

- Use the new dedicated 128 × 128 icon for the minimap button and AddOns list.
- Retain the original full-size logo texture.

## v0.3.9

- Minimap button uses the bundled custom TGA emblem, with higher frame strata and full texture coordinates.
- Left-click toggles the tracker, right-click opens settings, and left-drag moves the button.
- `/wfr minimap` toggles visibility; `/wfr minimap show`, `hide`, and `reset` restore or adjust the button. Reset restores the default position and shows the button.
