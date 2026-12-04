--!nonstrict
-- Pure render of the Workspaces section (tern.ui nodes from model data).
-- All canvas click strings are prefixed "workspaces:"; menu items are
-- { id = "workspaces:<key>", label = "Human label" }.
-- The router strips the prefix before calling action().
local ui     = tern.ui
local shared = require("../../sections/shared")
local V      = {}

-- Human labels (kept for reference; never used as dispatch keys).
local M = {
	newSession = "New Session…", expandAll = "Expand All", collapseAll = "Collapse All", filter = "Filter…",
	switch = "Switch to Session", newTab = "New Tab", rename = "Rename…",
	up = "Move Up", down = "Move Down", top = "Move to Top", move = "Move…",
	lock = "Lock Session", unlock = "Unlock Session", copyPath = "Copy Path", finder = "Reveal in Finder",
	collapseOthers = "Collapse Others", close = "Close",
	goTab = "Go to Tab", newPaneRight = "New Pane Right", newPaneDown = "New Pane Down",
	even = "Even Out Panes", toSession = "Move to Session…",
	openPR = "Open Pull Request", openTicket = "Open Ticket",
	ice = "Add to Ice Box", unice = "Remove from Ice Box",
	newWorkspace = "New Workspace…", deleteWorkspace = "Delete Workspace…", setAgent = "Set Agent for This Host…",
	refresh = "Refresh", connectJira = "Connect Jira…", connectLinear = "Connect Linear…",
}
V.M = M

-- Short action IDs that apply to tabs (used by actions.luau to disambiguate).
V.TAB_ACTS = { gotab=true, rename=true, newpaneright=true, newpanedown=true,
	even=true, up=true, down=true, move=true, tosession=true, close=true }

-- Builds a namespaced menu item.
local function mid(key, label)
	return { id = "workspaces:" .. key, label = label }
end

local function sessionMenu(ws)
	local menu = {}
	if not ws.current then table.insert(menu, mid("switch", M.switch)) end
	if ws.pr then table.insert(menu, mid("openpr", M.openPR)) end
	if ws.ticket and ws.ticket.url then table.insert(menu, mid("openTicket", M.openTicket)) end
	for _, x in { mid("newtab_m", M.newTab), mid("rename", M.rename) } do table.insert(menu, x) end
	if ws.vcs == "jj" then table.insert(menu, mid("newworkspace", M.newWorkspace)) end
	table.insert(menu, if ws.iced then mid("unice", M.unice) else mid("ice", M.ice))
	for _, x in {
		mid("up", M.up), mid("down", M.down), mid("top", M.top), mid("move", M.move),
		if ws.locked then mid("unlock", M.unlock) else mid("lock", M.lock),
		mid("copypath", M.copyPath), mid("finder", M.finder),
		mid("collapseothers", M.collapseOthers), mid("setagent", M.setAgent),
	} do table.insert(menu, x) end
	if ws.secondary and ws.workspace and not ws.locked then table.insert(menu, mid("deleteworkspace", M.deleteWorkspace)) end
	if not ws.locked then table.insert(menu, mid("close", M.close)) end
	return menu
end

local function tabMenu(tab)
	local menu = { mid("gotab", M.goTab), mid("rename", M.rename), mid("newpaneright", M.newPaneRight), mid("newpanedown", M.newPaneDown) }
	if tab.panes > 1 then table.insert(menu, mid("even", M.even)) end
	for _, x in { mid("up", M.up), mid("down", M.down), mid("move", M.move), mid("tosession", M.toSession), mid("close", M.close) } do
		table.insert(menu, x)
	end
	return menu
end

local function plural(n, word)
	return tostring(n) .. " " .. word .. (if n == 1 then "" else "s")
end

local PR_LABEL = { draft = "Draft", open = "Open", merged = "Merged", closed = "Closed" }
local PR_ROLE = { draft = "arc.prDraft", open = "arc.prOpen", merged = "arc.prMerged", closed = "arc.prClosed" }

local function prSummary(pr)
	return "#" .. pr.number .. " " .. (pr.title or "") .. " · " .. (PR_LABEL[pr.state] or pr.state)
end

local function ticketSummary(t)
	local parts = { t.key }
	if t.status then table.insert(parts, t.status) end
	local line = table.concat(parts, " · ")
	return if t.title then line .. " — " .. t.title else line
end

local function details(ws)
	local lines = {}
	local function add(s) if s and s ~= "" then table.insert(lines, s) end end
	add(ws.bookmark)
	add(if ws.host then ws.root .. " @" .. ws.host else ws.root)
	if ws.secondary and ws.workspace then add("jj workspace " .. ws.workspace) end
	if ws.change then add("@ " .. ws.change .. (if ws.desc then " " .. ws.desc else " (no description)")) end
	if ws.conflict then add("Conflicts: resolve them before you go on") end
	local c = ws.changes or {}
	if ws.vcs == "jj" and c.files and c.files > 0 then
		add(plural(c.files, "file") .. " changed, +" .. (c.added or 0) .. " −" .. (c.deleted or 0) .. " (at your last jj command)")
	elseif ws.vcs == "git" and ws.dirty then
		local kinds = {}
		if c.edited then table.insert(kinds, "edited") end
		if c.untracked then table.insert(kinds, "new files") end
		add("Uncommitted: " .. table.concat(kinds, ", "))
	end
	if ws.ahead and ws.behind and (ws.ahead > 0 or ws.behind > 0) then
		add(ws.ahead .. " ahead, " .. ws.behind .. " behind")
	end
	if ws.pr then add(prSummary(ws.pr)) end
	if ws.ticket and not ws.ticket.pending then add(ticketSummary(ws.ticket)) end
	return table.concat(lines, "\n")
end

local DOT = { waiting = "arc.dotWaiting", failed = "arc.dotFailed", working = "arc.dotWorking",
	running = "arc.dotWorking", done = "arc.dotDone" }
local DOT_TITLE = { waiting = "Waiting for you", failed = "A command failed", working = "Working",
	running = "Running", done = "Finished while you were away" }

local function links(ws)
	local out = {}
	local t = ws.ticket
	if t and t.url then
		table.insert(out, ui.el("button", { key = "ticket", role = if t.source == "linear" then "arc.linear" else "arc.jira",
			href = t.url, title = if t.pending then t.key else ticketSummary(t), aria = "Ticket " .. t.key, actions = { click = "open" } }))
	elseif t then
		table.insert(out, ui.node("badge", { key = "ticket", text = t.key, tone = "muted",
			title = "Connect Jira or Linear (header menu) to link " .. t.key }))
	end
	local pr = ws.pr
	if pr then
		table.insert(out, ui.el("button", { key = "pr", role = PR_ROLE[pr.state] or "arc.prOpen", href = pr.url,
			title = prSummary(pr), aria = "Pull request " .. pr.number, actions = { click = "open" } }))
	end
	return out
end

local TAB_DOT = { waiting = "arc.tabDotWaiting", failed = "arc.tabDotFailed", working = "arc.tabDotWorking",
	running = "arc.tabDotWorking", done = "arc.tabDotDone" }

local function quick(key, icon, action, title)
	return shared.quick("workspaces", key, icon, action, title)
end

local function slot(key, label, value, role)
	return ui.node("item", { key = key, label = label, icon = "corner-down-right", tone = "accent",
		role = role, actions = { click = "workspaces:drop=" .. value } })
end

local function tabRow(ws, tab)
	local detail = nil
	if tab.where and tab.where ~= tab.name then detail = tab.where end
	if tab.panes > 1 then detail = (if detail then detail .. " · " else "") .. tab.panes .. " panes" end
	local children = {
		ui.el("div", { key = "dot", role = TAB_DOT[tab.state] or "arc.tabDot", title = DOT_TITLE[tab.state] }),
		ui.node("item", {
			key = "i", grow = 1, label = tab.name, detail = detail,
			title = tab.where, actions = { click = "workspaces:tab=" .. ws.id .. ":" .. tab.id, menu = tabMenu(tab) },
		}),
	}
	if tab.state == "waiting" then
		table.insert(children, ui.node("text", { key = "st", role = "arc.waitingLabel", text = "waiting", title = "An agent is waiting for you" }))
	end
	table.insert(children, quick("x", "x", "close=tab:" .. tab.id, "Close tab"))
	table.insert(children, quick("grip", "grip", "pick=tab:" .. tab.id, "Move tab"))
	return ui.node("row", { key = "t" .. tab.id, role = if tab.current then "arc.tabOn" else "arc.tab" }, children)
end

local function card(ws, mv)
	local dotRole = DOT[ws.state] or (if #ws.tabs > 0 then "arc.dotOpen" else "arc.dotIdle")
	local head = {
		ui.node("icon", { key = "fold", name = if ws.open then "chev" else "chev-r", role = "arc.fold",
			title = if ws.open then "Collapse" else "Expand", actions = { click = "workspaces:fold=ws:" .. ws.id } }),
		if ws.iced then ui.node("text", { key = "dot", role = "arc.iceMark", text = "🧊", title = "In the Ice Box" })
			else ui.el("div", { key = "dot", role = dotRole, title = DOT_TITLE[ws.state] or (if #ws.tabs > 0 then "Open" else "No tabs") }),
		ui.node("item", {
			key = "i", grow = 1, label = { ui.span(ws.name, "strong") },
			detail = if ws.vcs then nil elseif ws.host then "@" .. ws.host else (if ws.open then nil else #ws.tabs .. " tabs"),
			title = if ws.vcs then details(ws) else ws.folder,
			actions = { click = "workspaces:ws=" .. ws.id, menu = sessionMenu(ws) },
		}),
	}
	if ws.dirty then table.insert(head, ui.node("text", { key = "dirty", role = "arc.dirty", text = "✱", title = "Uncommitted changes" })) end
	if ws.conflict then table.insert(head, ui.node("badge", { key = "conflict", text = "conflicts", tone = "error", title = "Resolve the conflicts" })) end
	for _, n in links(ws) do table.insert(head, n) end
	if ws.locked then table.insert(head, ui.node("icon", { key = "lock", name = "lock", tone = "muted", title = "Locked" })) end
	table.insert(head, quick("up", "chev-up", "wsup=" .. ws.id, "Move up"))
	table.insert(head, quick("down", "chev", "wsdown=" .. ws.id, "Move down"))
	table.insert(head, quick("new", "plus", "newtab=" .. ws.id, "New tab"))
	table.insert(head, quick("grip", "grip", "pick=ws:" .. ws.id, "Move session"))

	local children = { ui.node("row", { key = "h", role = "arc.cardHead" }, head) }
	if ws.vcs then
		local spans = { ui.span(ws.bookmark or (if ws.vcs == "jj" then "no bookmark" else "detached"), "muted") }
		if ws.change then table.insert(spans, ui.span(" · " .. ws.change, "muted")) end
		if ws.host then table.insert(spans, ui.span(" · @" .. ws.host, "muted")) end
		table.insert(children, ui.node("text", { key = "sub", role = "arc.cardSub", spans = spans, title = details(ws),
			actions = { click = "workspaces:ws=" .. ws.id, menu = sessionMenu(ws) } }))
	end
	local movingTab = mv and mv.kind == "tab"
	if ws.open then
		local tabs = {}
		for _, tab in ws.tabs do
			if movingTab and mv.ws == ws.id and tab.id ~= mv.id then
				table.insert(tabs, slot("d" .. tab.id, "Move here", "tab:" .. tab.id .. ":" .. ws.id, "arc.slotTab"))
			end
			table.insert(tabs, tabRow(ws, tab))
		end
		if movingTab and mv.ws == ws.id then table.insert(tabs, slot("dend", "Move to the end", "tab:0:" .. ws.id, "arc.slotTab")) end
		if #ws.tabs == 0 then
			table.insert(tabs, ui.node("text", { key = "none", role = "arc.note", spans = { ui.span("No tabs", "muted") } }))
		end
		table.insert(children, ui.node("col", { key = "l", role = "arc.tabs" }, tabs))
	end
	if movingTab and mv.ws ~= ws.id and mv.host == ws.hostId then
		table.insert(children, slot("dinto", "Move into " .. ws.name, "tab:0:" .. ws.id, "arc.slotTab"))
	end
	return ui.node("col", {
		key = "w" .. ws.id, role = if ws.current then "arc.cardOn" else "arc.card",
		mark = if mv and mv.kind == "ws" and mv.id == ws.id then "pick" else nil,
	}, children)
end

function V.header(model)
	local menu = {
		mid("newsession", M.newSession), mid("expandall", M.expandAll), mid("collapseall", M.collapseAll),
		mid("filter", M.filter), mid("refresh", M.refresh),
		mid("connectjira", M.connectJira), mid("connectlinear", M.connectLinear),
	}
	local children = {
		ui.node("text", { key = "title", text = "WORKSPACES", tone = "muted", grow = 1 }),
		ui.node("icon", { key = "filter", name = "search", tone = if model.filter then "accent" else "muted",
			title = "Filter", aria = "Filter", actions = { click = "workspaces:filter" } }),
		ui.node("icon", { key = "refresh", name = "repeat", tone = "muted", title = "Refresh branches, pull requests and tickets",
			aria = "Refresh", actions = { click = "workspaces:refresh" } }),
	}
	if model.iced > 0 then
		table.insert(children, ui.el("button", { key = "ice", role = if model.showIce then "arc.iceOn" else "arc.ice",
			text = "🧊", title = (if model.showIce then "Hide" else "Show") .. " the Ice Box (" .. model.iced .. ")",
			aria = "Ice Box", actions = { click = "workspaces:icebox" } }))
	end
	table.insert(children, ui.node("icon", { key = "new", name = "plus", tone = "muted", title = "New session from a folder",
		aria = "New session", actions = { click = "workspaces:newsession" } }))
	return ui.node("row", { key = "header", role = "arc.header", actions = { menu = menu } }, children)
end

function V.render(model)
	local nodes = {}
	local mv = model.moving
	if model.filter then
		table.insert(nodes, ui.node("row", { key = "filtering", role = "arc.bar" }, {
			ui.node("text", { key = "what", grow = 1, spans = { ui.span("Filter ", "muted"), ui.span(model.filter, "strong") } }),
			ui.node("item", { key = "clear", label = "Clear", icon = "x", actions = { click = "workspaces:clearfilter" } }),
		}))
	end
	if mv then
		table.insert(nodes, ui.node("row", { key = "moving", role = "arc.bar" }, {
			ui.node("text", { key = "what", grow = 1, spans = { ui.span("Moving ", "muted"), ui.span(mv.name, "strong"),
				ui.span(" · click a slot", "muted") } }),
			ui.node("item", { key = "cancel", label = "Cancel", icon = "x", actions = { click = "workspaces:cancelmove" } }),
		}))
	end
	local list = {}
	for _, ws in model.sessions do
		if mv and mv.kind == "ws" and ws.id ~= mv.id then
			table.insert(list, slot("d" .. ws.id, "Move here", "ws:" .. ws.id, "arc.slot"))
		end
		table.insert(list, card(ws, mv))
	end
	if mv and mv.kind == "ws" then table.insert(list, slot("dend", "Move to the end", "ws:0", "arc.slot")) end
	if #model.sessions == 0 then
		table.insert(list, ui.node("text", { key = "none", role = "arc.note", spans = {
			ui.span(if model.filter then "Nothing matches" else "No sessions", "muted") } }))
	end
	table.insert(nodes, ui.node("col", { key = "l", role = "arc.list" }, list))
	return nodes
end

return V
