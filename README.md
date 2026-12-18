# relog-hub

ROB RUSH toolkit (`relog`) + keyless loader.

## usage

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/polojodj-sketch/relog-hub/refs/heads/main/loader"))()
```

- `loader` fetches `relog.lua` (raw → jsdelivr fallback, cache-busted) and hot-reloads if already running.
- `relog.lua` — ESP (GUI frames, no `Drawing` needed) · aimbot · silent aim · no spread · speed · AC watcher.
- Menu: `RightShift` or the floating `r` button. No key.

## features

- **ESP** — boxes, names, role, distance, weapon, state, health bar, skeleton, tracers, loot nodes and pickups. Works for players and `RRNpcs`.
- **Aimbot** — hold key / always on / touch hold, head·torso·closest, mouse (`mousemoverel`) or camera (binds after the game's camera), smoothing, sticky, ping prediction.
- **Silent aim** — hooks the live `GunFeel.computeShot` table (heap walk, `getreg` fallback), hit part, FOV, hit chance, reach, aim sync, body turn, wall check; no spread.
- **Speed** — Glide (noise-humanized frame push) or WalkSpeed, auto-stops on `RRACGuardEvent` lock.
- **Diagnostics** — live target counts, hook copies / redirects / server hits, AC trips, fps / ping in the watermark.

## notes

- place `134478737307892` · universe `10778875696` · dump v655 (2026-12-13)
- identifiers verified against `scrdsx/ScrdsxRobRush`.
