# Arclets Baseline — Actions Inventory

Every action, menu item and command the plugin exposes as of the baseline
(`arclets` source, pre-refactor). This is the regression reference.

---

## Canvas actions (`canvas_action` events; routed by `act=` / `value=`)

Handled by **`ws.action`**:

| act | value | Effect |
|-----|-------|--------|
| `drop` | `ws:<id>` \| `tab:<id>:<ws>` | Place the picked-up session/tab at this slot |
| `pick` | `ws:<id>` \| `tab:<id>` | Pick up session/tab for drag-reorder |
| `cancelmove` | — | Cancel the in-flight move |
| `fold` | `ws:<id>` | Toggle expand/collapse on a session card |
| `ws` | `<session id>` | Switch to session |
| `wsup` | `<session id>` | Move session one position up |
| `wsdown` | `<session id>` | Move session one position down |
| `tab` | `<ws>:<tab>` | Go to tab (focus its first pane) |
| `newtab` | `<session id>` | New tab in that session (opens at session folder) |
| `close` | `tab:<tab id>` | Close tab via the × quick button |
| `newsession` | — | New session (folder picker on local, name prompt on remote) |
| `filter` | — | Open the filter prompt |
| `clearfilter` | — | Clear the current filter |
| `refresh` | — | Refresh git branches, PRs and tickets |
| `icebox` | — | Toggle Ice Box visibility |

Handled by **`arclets.action`**:

| act | value | Effect |
|-----|-------|--------|
| `asec` | `workspaces` \| `arclets` | Switch the section bar |
| `arefresh` | — | Refresh the Arclet list |
| `anew` | — | Open the new-Arclet flow (profile picker → name prompt) |
| `astartall` | — | Start every stopped Arclet |
| `adismiss` | `<op id>` | Dismiss a finished create/setup card |
| `ago` | `<arclet name>` | Go to connected host, or set up and go |
| `ahost` | `<arclet name>` | Set up as Tern host (don't switch) |
| `ashell` | `<arclet name>` | Open a shell tab (`arclet resume …; exec $SHELL -l`) |
| `atoggle` | `<arclet name>` | Start (if STOPPED) or stop the Arclet |

---

## Right-click menus (menu item labels)

### Workspaces header menu

`New Session…` / `Expand All` / `Collapse All` / `Filter…` /
`Refresh` / `Connect Jira…` / `Connect Linear…`

### Session card menu

Conditional items are marked with `(when …)`.

- `Switch to Session` *(when not already current)*
- `Open Pull Request` *(when `ws.pr` is set)*
- `Open Ticket` *(when `ws.ticket.url` is set)*
- `New Tab`
- `Rename…`
- `New Workspace…` *(when `ws.vcs == "jj"`)*
- `Add to Ice Box` / `Remove from Ice Box` *(toggle)*
- `Move Up` / `Move Down` / `Move to Top` / `Move…`
- `Lock Session` / `Unlock Session` *(toggle)*
- `Copy Path`
- `Reveal in Finder`
- `Collapse Others`
- `Set Agent for This Host…`
- `Delete Workspace…` *(when `ws.secondary` and `ws.workspace` and not locked)*
- `Close` *(when not locked)*

### Tab row menu

- `Go to Tab`
- `Rename…`
- `New Pane Right` / `New Pane Down`
- `Even Out Panes` *(when `tab.panes > 1`)*
- `Move Up` / `Move Down` / `Move…` / `Move to Session…`
- `Close`

### Arclets header menu

`New Arclet…` / `Start All Stopped Arclets` / `Refresh Arclets`

### Arclet row menu

`Go to Tern Host` / `Set Up as Tern Host` / `Open Shell` /
`Start Arclet` *(when STOPPED)* / `Stop Arclet` *(when ACTIVE)*

---

## Palette commands (`tern.command`)

| id | keys | Title |
|----|------|-------|
| `toggle` | `cmd+\` | Show or hide the sidebar |
| `goto_1` … `goto_9` | `cmd+ctrl+1` … `cmd+ctrl+9` | Sidebar: go to session N |
| `attention` | `cmd+ctrl+0` | Sidebar: next pane that needs you |
| `filter` | `cmd+ctrl+f` | Sidebar: filter sessions |
| `arclets` | `ctrl+cmd+a` | Arclets (show Arclets section, open sidebar) |
| `new_arclet` | — | Arclet: New… |
| `start_all` | — | Arclet: Start all stopped |
| `connect_jira` | — | Tickets: Connect Jira… |
| `connect_linear` | — | Tickets: Connect Linear… |
| `new_workspace` | — | Workspaces: New jj Workspace… |

---

## Overrides

| Command overridden | Effect |
|-------------------|--------|
| `split_right` | Splits the tab's content pane, not the sidebar, when the sidebar holds focus |
| `split_down` | Same for vertical split |

---

## Carly export

```
ticket_workspace(ticket: string, session: string?) -> string
```

Creates a jj workspace for a ticket in the current (or named) session's jj
repo, opens a session in it, and starts the host's agent on the ticket.

---

## Chrome / status bar

Shows `N waiting` with a bell icon when any pane is waiting for input;
clicking it runs the `attention` command.

---

## KV keys written (tern.kv)

`agents` · `autostart_at` · `icebox` · `jira-email` · `jira-site` ·
`open` · `panel-open` · `panel-share` · `picker-start` · `section` ·
`show-icebox` · `unseen` · `ws-order`

---

## Screenshots

- `baseline-workspaces.png` — Workspaces section, Default session expanded, tmp tab
- `baseline-arclets.png` — Arclets section, two ACTIVE arclets
- `baseline-session-menu.png` — Right-click menu on the Default session (current; no Switch item)
- `baseline-tab-menu.png` — Right-click menu on the tmp tab
