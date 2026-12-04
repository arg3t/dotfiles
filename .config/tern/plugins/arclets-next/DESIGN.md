# Arclets Redesign — Interface Spec

The jj section worker codes against this spec exactly.

```lua
-- core/machines.luau
export type Machine = { id: string, kind: "local" | "ssh", alias: string?, label: string }
M.localMachine(): Machine                        -- id = "local", label = "this Mac"
M.ofHost(cx, hostId): Machine?                   -- cx.hosts:list(): kind "remote" -> { id = h.name, kind = "ssh", alias = h.name, label = <short name> }; local host -> localMachine()
M.ofSession(cx, sessionId): (Machine?, string?)  -- the session's machine and its folder (current sessionFolder logic)

-- core/exec.luau
export type Result = { ok: boolean, status: number, stdout: string, stderr: string, timed_out: boolean, unreachable: boolean, why: string }
E.run(m: Machine, argv: { string }, opts: { cwd: string?, timeout_ms: number?, stdin: string? }?, cb: (r: Result, cx: any?) -> ())
E.script(m: Machine, sh: string, args: { string }, opts, cb)   -- /bin/sh -c sh sh args...
E.quote(s: string): string
-- Never raises. PATH per machine resolved once via `$SHELL -lic` (markers \036…\036), cached, fallback to remote.luau's PATH list.
-- ssh: BatchMode=yes, ConnectTimeout=10, ControlMaster=auto, ControlPersist=300, ControlPath in a 0700 dir /tmp/arclets-<uid>/%C, LogLevel=ERROR.
-- Max 4 in flight per machine, FIFO queue. ssh exit 255 / connect timeout -> unreachable = true.

-- core/cache.luau  (stale-while-revalidate, demand-driven)
C.init({ redraw = function() end })
C.define(kind: string, spec: { ttl_ms: number, key: (args: any) -> string, machine: (args: any) -> Machine?, run: (args: any, done: (value: any?, err: string?, offline: boolean?) -> ()) -> () })
C.get(kind, args): (any?, { at: number?, stale: boolean, loading: boolean, err: string?, offline: boolean })
C.invalidate(kind: string?, match: ((args: any) -> boolean)?)
-- get returns last value immediately, starts a refresh when stale (inflight deduped), calls redraw when the JSON of the value changed.
-- One scheduler timer (1 s) refreshes only entries read by a model in the last ~10 s. Per-machine offline backoff 5 s -> 15 s -> 60 s.
-- done(value, err, offline?): pass offline=true (e.g. r.unreachable from exec) to trigger backoff. Never infer from error strings.

-- Section contract (sections/<id>/init.luau returns this)
export type Ctx = { session: any?, machine: Machine?, folder: string?, probe: any?, content: number? }
-- probe = vcs.probe info for the session folder (vcs = "jj"|"git"|"none", root, ...)
-- content = the shown tab's first non-sidebar pane (what firstContent returns); a section may open a canvas beside it
export type Section = {
  id: string, title: string, icon: string,
  model: (cx: any, ctx: Ctx) -> any,          -- plain JSON-able data; reads data only via cache.get
  render: (data: any) -> { any },             -- pure: tern.ui nodes under the section bar
  action: (cx: any, act: string, value: string?, ev: any, ctx: Ctx) -> boolean,
  activate: ((cx: any, ctx: Ctx) -> ())?,     -- called when the section becomes shown (and on session change while shown)
}
-- Router: every node action / menu item id is "<section id>:<act>=<value>". The router strips the prefix and calls that section's action. It accepts canvas_action events from canvases titled "Arclets" and "jj diff".
-- Section bar is built from the registry, order: workspaces, arclets, jj.
-- core/store.luau: typed tern.kv accessors; keep every existing key name (agents autostart_at icebox jira-email jira-site open panel-open panel-share picker-start section show-icebox unseen ws-order).
```

> **Integration complete.** `services/jj.luau`, `sections/jj/`, and `styles/jj.css` are
> now in arclets-next. `router.register(jjSect)` is wired in `window.luau`.

> **Fixture-harness path note.** Tern's fixture loader does not support `./sibling` or
> `../` navigation from `init.luau` files (they get the parent component's context).
> All `init.luau` files in `sections/X/` therefore export only a `build(model, view, actions, …)`
> factory function with **no top-level requires**. `window.luau` loads every dependency
> directly with `require("./sections/X/module")` and calls `build()` to assemble the
> section table. Non-init files (`model.luau`, `view.luau`, `actions.luau`) use `../../`
> paths as documented and work correctly.

## Target layout

```
core/
  exec.luau       — E.run / E.script / E.quote (replaces remote.luau + common.cli)
  machines.luau   — M.localMachine / M.ofHost / M.ofSession
  cache.luau      — C.define / C.get / C.invalidate (replaces ad-hoc TTL caches)
  store.luau      — typed tern.kv accessors

shell/
  rail.luau       — sidebar placement (ensureRail / rebuild / follow / ours)
  draw.luau       — model / render / redraw loop
  router.luau     — canvas_action dispatch, section registry

services/
  vcs.luau        — probe, addWorkspace, removeWorkspace (uses exec)
  prs.luau        — P.find / P.refresh (uses exec via cache)
  tickets.luau    — T.get / T.setupJira / T.setupLinear

sections/
  workspaces/
    init.luau     — Section build() factory (no requires; assembled by window.luau)
    model.luau    — W.model (pure, reads cache)
    view.luau     — W.render (pure UI nodes) + W.header
    actions.luau  — W.action / menus
  arclets/
    init.luau     — Section build() factory (no requires; assembled by window.luau)
    model.luau    — A.model + nameSessions, autostart
    view.luau     — A.render + A.header
    actions.luau  — A.action / ops
  jj/
    init.luau     — Section build(model, view, actions, jj) factory
    model.luau    — M.model (jj.op / jj.log / jj.files cache reads)
    view.luau     — render(data) → nodes
    actions.luau  — A.action (sel, edit, file, mode, move, describe, mutations)
    graph.luau    — graph_box / graph_row (CSS shapes)
    diff.luau     — D.show / D.refresh_mode ("jj diff" canvas)
  tickets/
    init.luau     — Section build(model, view, actions, svc) factory; svc = services/tickets
    model.luau    — M.model (linear-my-issues + jira-my-issues cache reads)
    view.luau     — render(data) — empty state + per-source rows; opens URL via cx:open
    actions.luau  — refresh, open, connect_jira, connect_linear
  github/
    init.luau     — Section build(model, view, actions, svc) factory; svc = services/github
    model.luau    — M.model (gh-review-prs + gh-my-prs cache reads)
    view.luau     — render(data) — two groups (Needs review / My PRs)
    actions.luau  — refresh, open

services/
  vcs.luau        — probe, addWorkspace, removeWorkspace
  prs.luau        — find / refresh (per-repo `pr` cache kind, TTL 2 min)
  tickets.luau    — get / setupJira / setupLinear; linear-my-issues + jira-my-issues cache kinds
  jj.luau         — JJ.parse / JJ.parse_summary / JJ.argv; jj.op / jj.log / jj.files
  github.luau     — gh-review-prs + gh-my-prs cache kinds (TTL 2 min, exec via `gh` CLI)

styles/
  base.css        — shared tokens / resets
  workspaces.css  — arc.card*, arc.dot*, arc.tab*, arc.slot, arc.bar
  arclets.css     — arc.row, arc.viewOn, arc.views, arc.header
  icons.css       — icon definitions
  jj.css          — arc-jj-* graph shapes, lane palette, row styles
  tickets.css     — arc.tk.row, arc.tk.source
  github.css      — arc.gh.row, arc.gh.source

> **Section bar**: icon-only (no text labels); `title`/`aria` on each button provides tooltip.
> Five sections in order: Workspaces (users), Arclets (server), jj (branch), Tickets (list), GitHub (eye).

window.luau       — loads all section deps directly, calls build(), wires events/commands
plugin.toml       — styles: base workspaces arclets icons jj tickets github
```

## KV keys (must keep exact names)

`agents`, `autostart_at`, `icebox`, `jira-email`, `jira-site`, `open`, `panel-open`,
`panel-share`, `picker-start`, `section`, `show-icebox`, `unseen`, `ws-order`,
`jj-busy-<folder>`, `jj-diff-mode`, `jj-moving-<folder>`, `jj-open-<folder>`


## Remote layer (Phase 1 — pure refactor; no behaviour change)

### core/hosts.luau
Host ↔ Machine binding helpers (pure; cx passed in).
- `H.alias(name)` → `"arclet_<name>.ssh"`
- `H.nameOfAlias(str)` → arclet name or nil
- `H.find(cx, alias)` → connected host or nil
- `H.saved(cx, alias)` → bool (appears in `tern remote hosts`)
- `H.forgetStale(cx, keepId, alias)` → disconnect stale entries
- `H.switchThen(cx, hostId, fn(c))` → switch to host, then call fn in timer(250) with fresh cx (the pattern used by Workspaces openWorkspace and the PR Guide guide action)

### core/jobs.luau
Generic step-tracked async jobs (the Arclets "ops", extracted).
State: `J.busy` (entityId → status string), `J.ops`, `J.opOrder`.
- `J.init({redraw, later, refresh})` — wire hooks
- `J.new(id, title, firstLabel, note?, extraSteps?)` → job
- `J.finish(cx, job, err?, title?, sub?)` — complete job, toast, auto-drop after 4 s
- `J.drop(id)` — remove immediately
- `J.list()` → array of JSON-encodable job views (for model)
- `J.redraw()` — call the redraw hook

### remote/bootstrap.luau
`tern remote setup` chain extracted from arclets/actions.luau.  
`B.SETUP_STEPS` — the progress label table.  
`B.run(cx, alias, job, {go}, done(host?, err?))` — full setup: log-polled `tern remote setup`, checkService, connectHost.  
No Arclet knowledge; alias is passed in.

### remote/providers/{local,ssh,arclet}.luau
Common contract:
```
Target   = { id, label, machine, hostId?, home? }
Provider = { kind,
             status(cx, spec) → { state: "ready"|"stopped"|"absent"|"unreachable"|"unknown", target? },
             ensure(cx, spec, job, done(target?, err?)) }
```
- **local**: spec `{}` → this Mac, always ready.
- **ssh**: spec `{alias}` → ready if connected; saved → reconnect (bootstrap.connect); absent → full bootstrap.run.
- **arclet**: spec `{name, profile?}` → reads arclets-state cache; absent → `arclet new`; STOPPED → `arclet resume`; then ssh.ensure for `arclet_<name>.ssh`.

### remote/placement.luau, remote/requirements.luau
Phase 2. Not yet implemented.
