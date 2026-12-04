--!nonstrict
-- The sidebar: one canvas pane per tab, the tab's full-height left column (the left side of the
-- tab's root split) at the same width in every tab, with two sections: Workspaces (ws.luau) and
-- Arclets (arclets.luau). It never reloads plugins. The placement and rebuild steps follow Kai.
local ws = require("./ws")
local wsView = require("./ws_view")
local arclets = require("./arclets")
local AV = require("./arclets_view")
local tickets = require("./tickets")

local PLUGIN = tern.plugin.id
local TITLE = "Arclets"
local ABOUT = "Workspaces and Arclets sidebar. Clicks switch sessions, tabs and panes, reorder and move them, and start, stop and set up Arclets as Tern hosts."
local SHARE = 0.18 -- the sidebar's share of the tab's width, the same in every tab
local POLL_MS = 5000

local problem = nil
local function report(cx, text)
	problem = tostring(text)
	tern.log.warn(PLUGIN .. ": " .. problem)
	pcall(function() cx:toast("error", tern.plugin.name, if #problem <= 80 then problem else "See Tern's log for details.") end)
end

local wantPanel = tern.kv.get("panel-open") ~= false
local rendered = {} -- pane -> signature of the view it shows
local leaves = ws.leaves

-- Canvases we opened that `cx.canvas:list()` does not report yet (it lags an open, more over a
-- remote host's relay, and the new pane can be missing from the window's panes and tabs for a
-- moment too): pane -> { at, tab }. Until listed (or 10 s) they count as the sidebar of the tab
-- they opened in, or the next event (the open's own pane_created, a focus) would see no
-- sidebar, treat the new canvas as content, and open another beside it. `openedAt` also keeps
-- a tab from a second open within those 10 s, whatever the lists say.
local pending = {}
local openedAt = {} -- tab -> tern.now() of our last open there
local PENDING_MS = 10000

-- Our canvases: pane set, and tab -> pane (one per tab; duplicates in a tab close). The Kai
-- fork (0.3) titled its canvases "Workspaces", and 0.5 floated "Arclets" and "Arclets input"
-- canvases; those close too.
local function ours(cx)
	local set, byTab = {}, {}
	for _, c in cx.canvas:list() do
		local info = c.owner == PLUGIN and cx.session:pane(c.pane)
		if info and (info.floating or c.title == "Workspaces" or c.title == "Arclets input") then
			cx.layout:close(c.pane)
			rendered[c.pane] = nil
		elseif c.owner == PLUGIN and c.title == TITLE then
			pending[c.pane] = nil
			set[c.pane] = true
			local tab = cx.session:tab_of(c.pane)
			if tab and not byTab[tab] then
				byTab[tab] = c.pane
			elseif tab then
				cx.layout:close(c.pane)
				rendered[c.pane] = nil
			end
		end
	end
	for pane, p in pending do
		if tern.now() - p.at > PENDING_MS then
			pending[pane] = nil
		else
			set[pane] = true
			local tab = cx.session:tab_of(pane) or p.tab
			byTab[tab] = byTab[tab] or pane
		end
	end
	return set, byTab
end

local function shownTab(cx)
	local focused = cx.session:focused()
	return focused and cx.session:tab_of(focused)
end

-- The tab's first content pane in layout order (left-to-right, top-to-bottom).
local function firstContent(cx, tab, own)
	local layout = cx.session:layout(tab)
	for _, p in leaves(layout and layout.root) do
		if not own[p] then return p end
	end
	return nil
end

-- The tree without `skip`: its parent split collapses into the sibling.
local function prune(tree, skip)
	if not tree then return nil end
	if tree.pane then return if tree.pane == skip then nil else tree end
	local a, b = prune(tree[1], skip), prune(tree[2], skip)
	if a and b then return { split = tree.split, ratio = tree.ratio, a, b } end
	return a or b
end

local function firstLeaf(tree)
	return leaves(tree)[1]
end

-- The leaf touching a subtree's right and bottom edges.
local function lastLeaf(tree)
	while tree and not tree.pane do tree = tree[2] end
	return tree and tree.pane
end

local function nodeAt(tree, path)
	for _, i in path do tree = tree and tree[i] end
	return tree
end

-- Our pane's share of the tab's width when it is the tab's full-height left column, else nil.
local function railShare(cx, tab, pane)
	local layout = cx.session:layout(tab)
	local root = layout and layout.root
	if root and root.split == "right" and root[1] and root[1].pane == pane then return root.ratio end
	return nil
end

-- Steers a split's ratio by resizing a leaf on its divider: step, measure, correct. Tern resizes
-- in cells, so the cells per share are learned from the first step. `sign` is -1 when the leaf
-- sits after the divider (growing it shrinks the ratio).
local function steer(cx, leaf, dir, want, measure, sign)
	sign = sign or 1
	local r = measure()
	if not (want and r and leaf) then return end
	local step = math.floor((want - r) * 150 + 0.5)
	for _ = 1, 8 do
		if math.abs(r - want) < 0.006 or step == 0 then return end
		if not cx.layout:resize(leaf, dir, sign * step) then return end
		local after = measure()
		if not after or after == r then return end
		step = math.floor((want - after) * step / (after - r) + 0.5)
		r = after
	end
end

-- Rebuilds `tree` leaf by leaf: each split moves its second side's first leaf beside its first
-- side's first leaf, then both sides expand in place.
local function expand(cx, node)
	if not node or node.pane then return end
	cx.layout:move(firstLeaf(node[2]), firstLeaf(node[1]), node.split, { focus = false })
	expand(cx, node[1])
	expand(cx, node[2])
end

local function restoreRatios(cx, tab, node, path)
	if not node or node.pane then return end
	local function measure()
		local layout = cx.session:layout(tab)
		local now = layout and nodeAt(layout.root, path)
		return now and not now.pane and now.ratio or nil
	end
	-- Tern moves "the nearest divider", which from a leaf's side may be another one; if the
	-- first side did not move this divider, push from the second side.
	steer(cx, lastLeaf(node[1]), node.split, node.ratio, measure)
	local r = measure()
	if r and node.ratio and math.abs(r - node.ratio) > 0.01 then
		steer(cx, firstLeaf(node[2]), if node.split == "right" then "left" else "up", node.ratio, measure, -1)
	end
	local first, second = table.clone(path), table.clone(path)
	table.insert(first, 1)
	table.insert(second, 2)
	restoreRatios(cx, tab, node[1], first)
	restoreRatios(cx, tab, node[2], second)
end

-- Tern only places a pane beside a leaf, so a tab with several panes (a vertical split, say)
-- cannot take a full-height column directly. Its other panes step out to a scratch tab, the
-- sidebar reopens left of the one that stays (as the tab's root split, so `ratio` makes it
-- exactly SHARE: Tern resizes only in whole cells, from wherever a divider starts, so resizing
-- leaves tabs a few pixels apart), and the layout is rebuilt to its right with the same shape
-- and ratios. Programs keep running; the scratch tab closes once empty.
local function rebuild(cx, tab, pane)
	-- A tab you left before this callback ran waits for your next visit: rebuilding it now would
	-- hand the focus back to it and pull you out of the tab you went to.
	if shownTab(cx) ~= tab then return nil end
	local layout = cx.session:layout(tab)
	local tree = layout and prune(layout.root, pane)
	if not tree then return nil end
	local list = leaves(tree)
	local session
	for _, info in cx.session:tabs() do
		if info.id == tab then session = info.session end
	end
	if #list > 1 then
		local scratch = cx.layout:move_to_new_tab(list[2], session, { focus = false })
		if not scratch then return nil end
		for i = 3, #list do cx.layout:move_to_tab(list[i], scratch, { focus = false }) end
	end
	cx.layout:close(pane)
	rendered[pane], pending[pane] = nil, nil
	local opened, err = cx.canvas:open({
		title = TITLE, about = ABOUT, focus = false, target = list[1], dir = "left", ratio = SHARE,
		view = tern.ui.col({ tern.ui.text({ tern.ui.span("Loading…", "muted") }) }),
	})
	if opened then
		pending[opened], openedAt[tab] = { at = tern.now(), tab = tab }, tern.now()
	else
		report(cx, err or "Could not open the sidebar")
	end
	expand(cx, tree)
	if layout.focus and layout.focus ~= pane and cx.session:pane(layout.focus) then cx.layout:focus(layout.focus) end
	return tree
end

-- Makes the sidebar the tab's full-height left column at SHARE; true once it is. A sidebar in
-- another place, or at a width from before this run, is rebuilt; a divider dragged since then
-- springs back in whole cells, without a rebuild.
local rebuilding = {} -- tab -> true while its layout is rebuilt around the sidebar
local placed = {} -- tab -> true once its sidebar was put in place in this run
local function ensureRail(cx, tab, pane)
	if rebuilding[tab] then return false end
	local r = railShare(cx, tab, pane)
	if r and math.abs(r - SHARE) < 0.0005 then
		placed[tab] = true
		return true
	end
	if r and placed[tab] then
		if math.abs(r - SHARE) > 0.006 then
			steer(cx, pane, "right", SHARE, function() return railShare(cx, tab, pane) end)
		end
		return true
	end
	-- Rebuild in callbacks of their own (each has a 50 ms budget).
	rebuilding[tab] = true
	tern.timer(0, function(c)
		if not c then rebuilding[tab] = nil return end
		local ok, tree = pcall(rebuild, c, tab, pane)
		if not ok then report(c, tree) end
		tern.timer(0, function(c2)
			rebuilding[tab] = nil
			if ok and tree then placed[tab] = true end
			if c2 and ok and tree then pcall(restoreRatios, c2, tab, tree, { 2 }) end
		end)
	end)
	return false
end

-- Gives the shown tab its sidebar, full height and at the shared width; closes a sidebar left
-- alone in its tab.
local function follow(cx)
	local own, byTab = ours(cx)
	for tab, pane in byTab do
		if not firstContent(cx, tab, own) and not rebuilding[tab] then
			cx.layout:close(pane)
			rendered[pane] = nil
		end
	end
	if not wantPanel then return end
	local tab = shownTab(cx)
	if not tab then return end
	-- The sidebar takes no keys, so it never keeps the focus (a closed neighbour can hand it over).
	if own[cx.session:focused() or -1] then
		local content = firstContent(cx, tab, own)
		if content then cx.layout:focus(content) end
	end
	local pane = byTab[tab]
	if pane then
		ensureRail(cx, tab, pane)
		return
	end
	if openedAt[tab] and tern.now() - openedAt[tab] < PENDING_MS then return end
	local target = firstContent(cx, tab, own)
	if not target then return end
	openedAt[tab] = tern.now()
	local opened, err = cx.canvas:open({
		title = TITLE, about = ABOUT, focus = false, target = target, dir = "left", ratio = SHARE,
		view = tern.ui.col({ tern.ui.text({ tern.ui.span("Loading…", "muted") }) }),
	})
	if opened then pending[opened] = { at = tern.now(), tab = tab } else report(cx, err or "Could not open the sidebar") end
end

-- Drawing. Only the shown tab's sidebar redraws; the others catch up when shown. A draw is two
-- callbacks, each well inside the 50 ms budget: the model here, the view and update next.
local pendingDraw = nil
local function model(cx)
	local section = arclets.section()
	return {
		section = section,
		-- The Workspaces model always runs: it notices agents and commands finishing, and counts
		-- what waits for the status bar, whichever section shows.
		ws = (function()
			pcall(arclets.nameSessions, cx)
			local m = ws.model(cx)
			return if section == "workspaces" then m else nil
		end)(),
		arclets = if section == "arclets" then arclets.model(cx) else nil,
	}
end

local function render(data)
	local children = {}
	if data.section == "arclets" then
		table.insert(children, AV.header(data.arclets))
		table.insert(children, AV.sectionBar("arclets"))
		for _, n in AV.render(data.arclets) do table.insert(children, n) end
	else
		table.insert(children, wsView.header(data.ws))
		table.insert(children, AV.sectionBar("workspaces"))
		for _, n in wsView.render(data.ws) do table.insert(children, n) end
	end
	return tern.ui.node("col", { key = "s", role = "arc.root" }, children)
end

local function draw(cx)
	local _, byTab = ours(cx)
	local tab = shownTab(cx)
	local pane = tab and byTab[tab]
	if not pane then return end
	local data = model(cx)
	local signature = tern.json.encode(data)
	if rendered[pane] == signature then return end
	local first = pendingDraw == nil
	pendingDraw = { pane = pane, data = data, signature = signature }
	if not first then return end
	tern.timer(0, function(c)
		local job = pendingDraw
		pendingDraw = nil
		if not c or not job then return end
		local ok, err = pcall(function()
			c.canvas:set(job.pane, { view = render(job.data) })
			rendered[job.pane] = job.signature
		end)
		-- A canvas can refuse updates until its state reaches this window; the next draw retries.
		if not ok and not tostring(err):find("not a canvas", 1, true) and problem ~= tostring(err) then report(c, err) end
	end)
end

local drawQueued = false
local function redraw()
	if drawQueued then return end
	drawQueued = true
	tern.timer(0, function(cx)
		drawQueued = false
		if not cx then return end
		local ok, err = pcall(draw, cx)
		if not ok and problem ~= tostring(err) then report(cx, err) end
	end)
end

local function followAndDraw(cx)
	local ok, err = pcall(follow, cx)
	if not ok and problem ~= tostring(err) then report(cx, err) end
	redraw()
end

ws.init({ redraw = redraw, report = report, ours = function(cx) return (ours(cx)) end })
arclets.init({ redraw = redraw, later = function(ms, fn) tern.timer(ms, fn) end })

-- Clicks keep the tab's content focused, so the tab keeps its own title.
local function returnFocus(cx, pane)
	local own = ours(cx)
	if not own[cx.session:focused() or -1] then return end
	local tab = pane and cx.session:tab_of(pane)
	local target = tab and firstContent(cx, tab, own)
	if target then cx.layout:focus(target) end
end

tern.on("canvas_action", function(ev, cx)
	if ev.owner and ev.owner ~= PLUGIN then return nil end
	if ev.title and ev.title ~= TITLE then return nil end
	local act, value = ev.act, ev.value
	if value == nil then act, value = string.match(ev.act, "^([^=]+)=?(.*)$") end
	returnFocus(cx, ev.pane)
	tern.timer(0, function(c) if c then pcall(returnFocus, c, ev.pane) end end)
	for _, handler in { arclets.action, ws.action } do
		local ok, handled = pcall(handler, cx, act, value, ev.act, ev.node)
		if not ok then
			report(cx, handled)
			return true
		end
		if handled then
			followAndDraw(cx)
			return true
		end
	end
	return false
end)

-- Commands -----------------------------------------------------------------------------------

local function setWantPanel(want)
	wantPanel = want
	tern.kv.set("panel-open", want)
end

tern.command({ id = "toggle", title = "Show or hide the sidebar", icon = "sidebar", keys = { "cmd+\\" }, run = function(cx)
	local own = ours(cx)
	if wantPanel and next(own) ~= nil then
		setWantPanel(false)
		-- Closed on purpose, so toggling on opens at once instead of waiting out PENDING_MS.
		table.clear(pending)
		table.clear(openedAt)
		table.clear(placed)
		for pane in own do
			cx.layout:close(pane)
			rendered[pane] = nil
		end
		return
	end
	setWantPanel(true)
	followAndDraw(cx)
end })

for i = 1, 9 do
	tern.command({ id = "goto_" .. i, title = "Sidebar: go to session " .. i, icon = "sidebar", keys = { "cmd+ctrl+" .. i },
		run = function(cx) ws.gotoIndex(cx, i); followAndDraw(cx) end })
end
tern.command({ id = "attention", title = "Sidebar: next pane that needs you", icon = "bell", keys = { "cmd+ctrl+0" },
	run = function(cx) ws.attention(cx); followAndDraw(cx) end })
tern.command({ id = "filter", title = "Sidebar: filter sessions", icon = "search", keys = { "cmd+ctrl+f" },
	run = function(cx)
		arclets.setSection("workspaces")
		ws.action(cx, "filter", nil)
	end })
tern.command({ id = "arclets", title = "Arclets", icon = "server", keys = { "ctrl+cmd+a" },
	run = function(cx)
		arclets.setSection("arclets")
		setWantPanel(true)
		followAndDraw(cx)
	end })
tern.command({ id = "new_arclet", title = "Arclet: New…", icon = "plus", run = function(cx) arclets.newArclet(cx) end })
tern.command({ id = "start_all", title = "Arclet: Start all stopped", icon = "play", run = function(cx) arclets.startAll(cx) end })
tern.command({ id = "connect_jira", title = "Tickets: Connect Jira…", icon = "lock", run = function(cx) tickets.setupJira(cx) end })
tern.command({ id = "connect_linear", title = "Tickets: Connect Linear…", icon = "lock", run = function(cx) tickets.setupLinear(cx) end })
tern.command({ id = "new_workspace", title = "Workspaces: New jj Workspace…", icon = "branch", run = function(cx)
	local row = ws.findRow(cx, nil)
	if not row or row.vcs ~= "jj" then return cx:toast("info", "This session's folder is not a jj repository") end
	cx:prompt({ placeholder = "Workspace name, or a ticket such as ENG-123", icon = "branch", action = "create" }):next(function(v, _, c)
		if c and v then ws.createWorkspace(c, row.id, v) end
	end)
end })

-- Carly: "start ENG-123 in a new workspace" makes a jj workspace for the ticket in the current
-- session's repo (or the named session's), opens its session and starts the host's agent on it.
tern.carly.export("ticket_workspace", {
	sig = "ticket_workspace(ticket: string, session: string?) -> string",
	doc = "Create a jj workspace for a Jira or Linear ticket (like ENG-123) in the jj repository of the current Tern "
		.. "session, or of the session named `session`, open a session in it, and start the host's coding agent on the "
		.. "ticket. Returns once creation starts.",
}, function(ticket, ...)
	-- Positional arguments come first, then cx: an omitted `session` shifts cx into its place.
	local session, cx = ...
	if type(session) ~= "string" then session, cx = nil, session end
	if type(ticket) ~= "string" or not tickets.keyOf(ticket) then return "Give a ticket key such as ENG-123." end
	local key = tickets.keyOf(ticket)
	local row = ws.findRow(cx, session)
	if not row then return "No session named " .. tostring(session) .. "." end
	if row.vcs ~= "jj" then return "Session " .. row.name .. " is not in a jj repository." end
	ws.createWorkspace(cx, row.id, key)
	return "Creating jj workspace " .. key:lower() .. " from " .. row.name .. "; its session and agent open when it is ready."
end)
tern.carly.context(function()
	local names = ws.sessionNames()
	if #names == 0 then return nil end
	return "Arclets plugin: ticket_workspace(ticket, session?) makes a jj workspace and agent for a ticket. Sessions in jj repos: "
		.. table.concat(names, ", ")
end)

-- A split asked for while the sidebar has focus splits the tab's content instead.
for _, dir in { "right", "down" } do
	tern.override("split_" .. dir, function(cx)
		local own = ours(cx)
		local focused = cx.session:focused()
		if not focused or not own[focused] then return false end
		local target = firstContent(cx, cx.session:tab_of(focused), own)
		if not target then return false end
		local info = cx.session:pane(target)
		cx.layout:split(target, dir, { cwd = info and info.cwd ~= "" and info.cwd or nil })
		return true
	end)
end

tern.chrome.status(function()
	if ws.waiting > 0 then
		return { { text = ws.waiting .. " waiting", icon = "bell", tone = "accent", command = "plugin." .. PLUGIN .. ".attention" } }
	end
	return nil
end)

-- Events -------------------------------------------------------------------------------------

tern.on("window_start", function(cx)
	followAndDraw(cx)
	arclets.autostart(cx)
end)
for _, name in { "focus", "tab_created", "tab_closed", "pane_created", "pane_closed", "session_ended" } do
	tern.on(name, function(_ev, cx) followAndDraw(cx) end)
end
local waitingShown = 0
for _, name in { "title", "cwd", "command_started", "command_finished", "agent_state", "agent_finished" } do
	tern.on(name, function(_ev, _cx)
		redraw()
		if ws.waiting ~= waitingShown then
			waitingShown = ws.waiting
			pcall(tern.chrome.refresh)
		end
	end)
end

-- A slow poll for what no event reports: git branches, Arclet state, the other tabs' panes.
local function poll(cx)
	if cx then followAndDraw(cx) end
	tern.timer(POLL_MS, poll)
end
tern.timer(POLL_MS, poll)
