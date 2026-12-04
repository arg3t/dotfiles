# arclets-next — Layout Guide

## What changed from `arclets`

The plugin was restructured from a flat root-level set of files into layered
subdirectories. All existing behavior is preserved; no new configuration is needed.

### New layout

```
core/           — shared infrastructure
  exec.luau     — E.run / E.script (process + SSH, with PATH resolve and concurrency cap)
  machines.luau — M.localMachine / M.ofHost; Machine type
  cache.luau    — C.define / C.get / C.invalidate (stale-while-revalidate, demand-driven)
  store.luau    — typed tern.kv accessors

shell/          — draw loop and routing
  rail.luau     — sidebar placement (ensureRail / rebuild / follow / ours)
  draw.luau     — dynamic model/render loop; dispatches to the active section
  router.luau   — Section registry; canvas_action dispatch; section bar builder

services/       — domain data fetchers
  vcs.luau      — probe, addWorkspace, removeWorkspace
  prs.luau      — find / refresh
  tickets.luau  — get / setupJira / setupLinear
  jj.luau       — JJ.parse / JJ.parse_summary / JJ.argv; cache kinds jj.op / jj.log / jj.files

sections/       — one directory per section tab
  workspaces/   — Workspaces section (session list, drag-reorder, PR/ticket, ice box)
  arclets/      — Arclets section (create, start, connect, setup Tern host)
  jj/           — jj section (change graph, inline file list, diff canvas, mutations)

styles/         — plugin-global CSS (window.global sheet, one file per section)
  base.css      — shared tokens / resets
  workspaces.css
  arclets.css
  icons.css
  jj.css        — arc-jj-* graph shapes (CSS-drawn lines, corners, nodes)
```

### Section contract

Every section in `sections/X/init.luau` exports a `build(model, view, actions, …)` factory
function (no top-level `require` calls). `window.luau` loads each dependency directly with
`require("./sections/X/module")` and calls `build()` to assemble the section table passed to
`router.register()`.

This design works in both the fixture harness (which does not support `./sibling` requires from
init files) and real deployed plugins.

### jj section

- **graph**: CSS-drawn change tree via `arc-jj-*` classes; 5 node styles (working-copy,
  normal, immutable, conflict, empty); 8-lane colour palette.
- **inline file list**: click any change row to expand its `jj diff --summary`.
- **diff canvas**: click a file to open a "jj diff" canvas beside the current pane with
  Auto / Unified / Split toggle.
- **mutations**: right-click menu — new, edit, describe, squash, split, move, rebase-on-trunk,
  duplicate, revert, push, abandon. Move mode: click to rebase `-s … -o` or Alt-click for `-A`.
- **remote**: all jj commands run via `core/exec.luau`'s SSH path; multiplexed connections
  (first hit ~1.6 s, subsequent ~200 ms). `jj --ignore-working-copy` everywhere except
  `activate` and mutations.

## Verification screenshots

| File | What it shows |
|------|---------------|
| `after/workspaces.png` | Workspaces section with section bar (Workspaces · Arclets · jj) |
| `after/arclets.png` | Arclets section, section bar active |
| `after/jj-section.png` | jj section with demo repo graph (5 changes) |
| `after/jj-expanded.png` | "Update a.txt" row expanded with inline file list |

Baseline screenshots are in `baseline/`.

## Phase 1 — Remote layer (refactor, no behaviour change)

Three new directories extract the "set up an Arclet as a Tern host" chain into reusable modules.

```
core/
  hosts.luau    — alias / nameOfAlias / find / saved / forgetStale / switchThen
  jobs.luau     — step-tracked async ops (replaces S.busy / S.ops / S.opOrder in arclets model)

remote/
  bootstrap.luau          — tern-remote-setup chain (log-polled) → checkService → connectHost
  providers/
    local.luau            — trivial local-Mac provider (always ready)
    ssh.luau              — turn an SSH alias into a connected Tern host
    arclet.luau           — Arclet lifecycle (new / resume) then delegates to ssh provider
```

### Dependency graph

```
window.luau
  └─ sections/arclets/init → model → core/jobs, core/hosts, core/cache
                           → actions → remote/bootstrap, remote/providers/arclet
                                                          └─ remote/providers/ssh
                                                          └─ core/hosts, core/jobs
```

### Verification (Phase 1 shots in `after/`)

| File | Elements | What it shows |
|------|----------|---------------|
| `after/phase1-arclets.png` | 874 | Arclets section after Phase 1 refactor; 4 arclets, ACTIVE |
| `after/jj-graph.png` | 995 | jj section with jjdemo repo graph |
| `after/jj-diff-unified.png` | 1137 | "jj diff" canvas, unified mode, `demo.lua +4 -2` |
| `after/jj-diff-split.png` | 1137 | "jj diff" canvas, split toggle selected |
| `after/jj-context-menu.png` | 1027 | Right-click context menu on "add demo.lua" row |
| `after/jj-move-mode.png` | 1376 | Move mode TUI (jj move interactive) open in terminal |
