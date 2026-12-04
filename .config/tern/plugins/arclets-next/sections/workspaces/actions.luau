--!nonstrict
-- Workspaces section: action handler. Receives act already stripped of the
-- "workspaces:" prefix by the router.  Dispatches on act (short ID) + ev.node.
local W = require("../../sections/workspaces/model")
local V = require("../../sections/workspaces/view")
local tickets = require("../../services/tickets")
local vcs = require("../../services/vcs")
local exec = require("../../core/exec")
local machines = require("../../core/machines")

local A = {}

-- ---- Helpers (duplicated from model for local use) -------------------------

local function records(key)
	local v = tern.kv.get(key)
	return if type(v) == "table" then v else {}
end

local HOME = tern.getenv("HOME") or "/"

local function tabInfoOf(cx, tab)
	for _, t in cx.session:tabs() do if t.id == tab then return t end end
	return nil
end

local function sessionInfo(cx, id)
	for _, s in cx.session:sessions() do if s.id == id then return s end end
	return nil
end

local function hostOfSession(cx, id)
	for _, s in cx.sessions:list() do if s.id == id then return s.host end end
	return nil
end

local function sessionFolder(cx, id) return machines.sessionFolder(cx, id) end

local function tabToSession(cx, tab, ws)
	local panes = W.tabPanes(cx, tab)
	if #panes == 0 then return end
	local newTab = cx.layout:move_to_new_tab(panes[1], ws, { focus = false })
	for i = 2, #panes do
		if newTab then cx.layout:move_to_tab(panes[i], newTab, { focus = false }) end
	end
end

local function showSession(cx, id)
	if not id then return end
	if cx.sessions:current().id == id then return end
	-- Guard: verify the session still exists before switching (avoids "Unknown session N").
	for _, s in cx.sessions:list() do
		if s.id == id then pcall(cx.sessions.switch, cx.sessions, id); return end
	end
	pcall(function() cx:toast("info", "That session is gone", "It may have been closed") end)
end

-- ---- Internal state refs (via W) -------------------------------------------

local function ask(cx, opts, fn)
	cx:prompt(opts):next(function(value, _, c)
		if c and value ~= nil then
			local ok, err = pcall(fn, c, value)
			if not ok then tern.log.warn("arclets ws: " .. tostring(err)) end
		end
	end)
end

local function confirm(cx, question, label, fn)
	cx:pick({ placeholder = question, icon = "x", action = "confirm", items = {
		{ label = label, icon = "x", go = true }, { label = "Cancel" },
	} }):next(function(item, _, c)
		if c and item and item.go then pcall(fn, c) end
	end)
end

local function pickSession(cx, except, fn)
	local host = hostOfSession(cx, except)
	local items = {}
	for _, s in cx.session:sessions() do
		if s.id ~= except and hostOfSession(cx, s.id) == host then table.insert(items, { label = s.name, id = s.id }) end
	end
	if #items == 0 then return cx:toast("info", "No other session on this host") end
	cx:pick({ placeholder = "Move to session", icon = "sidebar", action = "move", items = items }):next(function(item, _, c)
		if c and item then pcall(fn, c, item.id) end
	end)
end

local function placeSession(cx, id, to)
	local ids = W.sessionOrder(cx)
	local from = table.find(ids, id)
	if not from then return end
	table.remove(ids, from)
	table.insert(ids, math.clamp(to, 1, #ids + 1), id)
	tern.kv.set("ws-order", ids)
end

local function closeSession(cx, ws)
	local cur = cx.sessions:current()
	if cur.id == ws then
		for _, s in cx.sessions:list() do
			if s.id ~= ws and s.host == cur.host then cx.sessions:switch(s.id); break end
		end
	end
	tern.timer(200, function(c)
		if c then pcall(function() c.sessions:close(ws) end) end
	end)
end

-- ---- targetOf: extracts session/tab ids from the node path ----------------

local function targetOf(node)
	node = node or ""
	return tonumber(node:match("%.w(%d+)")), tonumber(node:match("%.t(%d+)"))
end

-- ---- Drop (drag-reorder) ---------------------------------------------------

local function drop(cx, value)
	local m = W.getMoving()
	W.setMoving(nil)
	if not m then return end
	local kind, a, b = string.match(value or "", "^(%a+):(%d+):?(%d*)$")
	a, b = tonumber(a), tonumber(b)
	if kind ~= m.kind or not a then return end
	if kind == "ws" then
		local ids = W.sessionOrder(cx)
		local from = table.find(ids, m.id)
		if not from then return end
		table.remove(ids, from)
		local at = if a == 0 then #ids + 1 else table.find(ids, a)
		if at then table.insert(ids, at, m.id); tern.kv.set("ws-order", ids) end
	elseif kind == "tab" then
		if b and b ~= m.ws then tabToSession(cx, m.id, b); return end
		local tabs = {}
		for _, t in cx.session:tabs() do if t.session == m.ws then table.insert(tabs, t) end end
		table.sort(tabs, function(x, y) return x.position < y.position end)
		local from, to
		for _, t in tabs do
			if t.id == m.id then from = t.position end
			if t.id == a then to = t.position end
		end
		if not from then return end
		if a == 0 then to = #tabs elseif not to then return elseif from < to then to -= 1 end
		cx.layout:order_tab(m.id, to)
	end
end

-- ---- menuAct: dispatch from menu items (act = short key after prefix) ------

local function menuAct(cx, act, node)
	local ws, tab = targetOf(node)
	-- Header acts
	if act == "newsession" then
		if cx.hosts:current().kind ~= "local" then
			return ask(cx, { placeholder = "Session name", icon = "plus", action = "create" },
				function(c, name) c.sessions:create({ name = if name:match("%S") then name else nil }) end)
		end
		local start = tern.kv.get("picker-start")
		if type(start) ~= "string" or not tern.fs.exists(start) then start = HOME end
		exec.run(machines.localMachine(), {
			"/usr/bin/osascript", "-e", "on run argv", "-e",
			'POSIX path of (choose folder with prompt "Choose a folder for the new session" default location (POSIX file (item 1 of argv)))',
			"-e", "end run", start }, { timeout_ms = 30 * 60 * 1000 }, function(r, c)
			if not c or not r.ok then return end
			local path = (r.stdout or ""):match("^%s*(.-)%s*$"):gsub("/+$", "")
			if path == "" then return end
			tern.kv.set("picker-start", path:match("^(.*)/[^/]+$") or path)
			pcall(function() c.sessions:create({ name = W.basename(path), cwd = path }) end)
		end)
		return
	elseif act == "expandall" then local ws2 = {} for _, s in cx.session:sessions() do ws2[tostring(s.id)] = true end; tern.kv.set("open", ws2); return
	elseif act == "collapseall" then local ws2 = {} for _, s in cx.session:sessions() do ws2[tostring(s.id)] = false end; tern.kv.set("open", ws2); return
	elseif act == "filter" then
		ask(cx, { value = W.getFilter() or "", placeholder = "Filter sessions and tabs", icon = "search", action = "filter" },
			function(_, v) local t = v:match("^%s*(.-)%s*$"); W.setFilter(if t ~= "" then t else nil) end)
		return
	elseif act == "refresh" then W.refreshAll(); return
	elseif act == "connectjira" then tickets.setupJira(cx); return
	elseif act == "connectlinear" then tickets.setupLinear(cx); return
	end
	-- Tab acts (V.TAB_ACTS[act] and node has a tab id)
	if tab and V.TAB_ACTS[act] then
		local info = tabInfoOf(cx, tab)
		if not info then return end
		local name = if info.name and info.name ~= "" then info.name else info.title
		if act == "gotab" then
			local panes = W.tabPanes(cx, tab)
			local target = if info and not (function() local own = {}; for _, c in cx.canvas:list() do if c.owner == "arclets" then own[c.pane] = true end end return own end)()[info.pane] then info.pane else panes[1]
			showSession(cx, ws)
			if target and cx.session:pane(target) then cx.layout:focus(target) end
		elseif act == "rename" then
			ask(cx, { value = name, placeholder = "Tab name (blank resets)", icon = "pen", action = "rename" },
				function(c, v) c.layout:name_tab(tab, v) end)
		elseif act == "newpaneright" or act == "newpanedown" then
			local target = W.tabPanes(cx, tab)[1]
			if target then
				showSession(cx, ws)
				cx.layout:split(target, if act == "newpaneright" then "right" else "down", { cwd = info.cwd ~= "" and info.cwd or nil })
			end
		elseif act == "even" then cx.layout:even(tab)
		elseif act == "up" then cx.layout:order_tab(tab, math.max(1, info.position - 1))
		elseif act == "down" then cx.layout:order_tab(tab, info.position + 1)
		elseif act == "move" then
			local first = W.tabPanes(cx, tab)[1]
			local p = first and cx.session:pane(first)
			local s = sessionInfo(cx, info.session)
			W.setMoving({ kind = "tab", id = tab, ws = info.session, host = hostOfSession(cx, info.session),
				name = if info.name and info.name ~= "" then info.name elseif p then W.paneTitle(p) else "tab" })
		elseif act == "tosession" then pickSession(cx, ws, function(c, id) tabToSession(c, tab, id) end)
		elseif act == "close" then
			confirm(cx, "Close tab " .. name .. " and its programs?", "Close tab", function(c)
				for _, pid in W.tabPanes(c, tab) do c.layout:close(pid) end
			end)
		end
		return
	end
	-- Session acts
	local s = ws and sessionInfo(cx, ws)
	if not s then return end
	local row = W.row(ws)
	if act == "switch" then showSession(cx, ws)
	elseif act == "openpr" then
		local url = row and row.pr and row.pr.url
		if url then exec.run(machines.localMachine(), { "/usr/bin/open", url }, { timeout_ms = 10000 }, function() end) end
	elseif act == "openTicket" then
		local url = row and row.ticket and row.ticket.url
		if url then exec.run(machines.localMachine(), { "/usr/bin/open", url }, { timeout_ms = 10000 }, function() end) end
	elseif act == "ice" or act == "unice" then
		local all = records("icebox")
		all[tostring(ws)] = if act == "ice" then true else nil
		tern.kv.set("icebox", all)
	elseif act == "newworkspace" then
		ask(cx, { placeholder = "Workspace name, or a ticket such as ENG-123", icon = "branch", action = "create" },
			function(c, v) W.createWorkspace(c, ws, v) end)
	elseif act == "deleteworkspace" then
		if not (row and row.secondary and row.workspace and row.root) then return end
		confirm(cx, "Delete jj workspace " .. row.workspace .. " and its folder " .. row.root .. "?", "Delete workspace", function(c)
			local m = machines.ofHost(c, row.hostId or c.hosts:current().id) or machines.localMachine()
			vcs.removeWorkspace(m, row.root, row.workspace, function(ok, err, c2)
				if not c2 then return end
				if not ok then return c2:toast("error", "Kept workspace " .. row.workspace, err) end
				c2:toast("success", "Deleted workspace " .. row.workspace)
				closeSession(c2, ws)
			end)
		end)
	elseif act == "setagent" then
		local hostId = row and row.hostId or cx.hosts:current().id
		local m = machines.ofHost(cx, hostId) or machines.localMachine()
		ask(cx, { value = W.agentFor(m.alias), placeholder = "Agent command for tickets on " .. (m.alias or "this Mac") .. " (omp, claude, …)",
			icon = "sparkle", action = "save" }, function(_, v)
			local all = records("agents")
			all[m.alias or "local"] = if v:match("%S") then v:match("^%s*(.-)%s*$") else nil
			tern.kv.set("agents", all)
		end)
	elseif act == "newtab_m" then
		showSession(cx, ws)
		cx.layout:new_tab({ cwd = sessionFolder(cx, ws) })
	elseif act == "rename" then
		ask(cx, { value = s.name, placeholder = "Session name", icon = "pen", action = "rename" },
			function(c, v) if v:match("%S") then c.sessions:rename(ws, v) end end)
	elseif act == "up" then placeSession(cx, ws, (table.find(W.sessionOrder(cx), ws) or 1) - 1)
	elseif act == "down" then placeSession(cx, ws, (table.find(W.sessionOrder(cx), ws) or 0) + 1)
	elseif act == "top" then placeSession(cx, ws, 1)
	elseif act == "move" then
		local si = sessionInfo(cx, ws)
		if si then W.setMoving({ kind = "ws", id = ws, name = si.name }) end
	elseif act == "lock" then cx.sessions:lock(ws)
	elseif act == "unlock" then cx.sessions:unlock(ws)
	elseif act == "copypath" then
		local path = sessionFolder(cx, ws)
		cx:copy(path); cx:toast("info", "Path copied", path)
	elseif act == "finder" then
		exec.run(machines.localMachine(), { "/usr/bin/open", sessionFolder(cx, ws) }, { timeout_ms = 10000 }, function() end)
	elseif act == "collapseothers" then
		local all = {}
		for _, x in cx.session:sessions() do all[tostring(x.id)] = x.id == ws end
		tern.kv.set("open", all)
	elseif act == "close" then
		confirm(cx, "Close session " .. s.name .. " and all its programs?", "Close session",
			function(c) closeSession(c, ws) end)
	end
end

-- ---- A.action: the Section contract ----------------------------------------

function A.action(cx, act, value, ev, _ctx)
	local node = ev and ev.node
	local m = W.getMoving()
	if m and act ~= "drop" and act ~= "pick" then
		W.setMoving(nil)
	elseif act == "drop" then drop(cx, value)
	elseif act == "pick" then
		local kind, id = string.match(value or "", "^(%a+):(%d+)$")
		if kind then
			if kind == "ws" then
				local si = sessionInfo(cx, tonumber(id))
				if si then W.setMoving({ kind = "ws", id = tonumber(id), name = si.name }) end
			elseif kind == "tab" then
				local info = tabInfoOf(cx, tonumber(id))
				if info then
					local first = W.tabPanes(cx, tonumber(id))[1]
					local p = first and cx.session:pane(first)
					W.setMoving({ kind = "tab", id = tonumber(id), ws = info.session,
						host = hostOfSession(cx, info.session),
						name = if info.name and info.name ~= "" then info.name elseif p then W.paneTitle(p) else "tab" })
				end
			end
		end
	elseif act == "cancelmove" then W.setMoving(nil)
	elseif act == "fold" then
		local id = string.match(value or "", "^ws:(%d+)$")
		if id then
			local all = records("open")
			local cur = all[id]
			if cur == nil then cur = true end
			all[id] = not cur
			tern.kv.set("open", all)
		end
	elseif act == "ws" then showSession(cx, tonumber(value))
	elseif act == "wsup" or act == "wsdown" then
		local ws = tonumber(value)
		local at = ws and table.find(W.sessionOrder(cx), ws)
		if at then placeSession(cx, ws, if act == "wsup" then at - 1 else at + 1) end
	elseif act == "tab" then
		local ws, tab = string.match(value or "", "^(%d+):(%d+)$")
		if tab then
			local info = tabInfoOf(cx, tonumber(tab))
			local panes = W.tabPanes(cx, tonumber(tab))
			local target = if info then info.pane else panes[1]
			showSession(cx, tonumber(ws))
			if target and cx.session:pane(target) then cx.layout:focus(target) end
		end
	elseif act == "newtab" then
		local ws = tonumber(value)
		if ws then showSession(cx, ws); cx.layout:new_tab({ cwd = sessionFolder(cx, ws) }) end
	elseif act == "close" then
		-- Quick-button X: value = "tab:123"; menu Close: value = nil, node has tab or ws id
		local tab_id_v = string.match(value or "", "^tab:(%d+)$")
		local use_node = if tab_id_v then ".t" .. tab_id_v else node
		menuAct(cx, "close", use_node)
	elseif act == "newsession" then menuAct(cx, "newsession", node)
	elseif act == "filter" then menuAct(cx, "filter", node)
	elseif act == "clearfilter" then W.setFilter(nil)
	elseif act == "refresh" then W.refreshAll()
	elseif act == "icebox" then tern.kv.set("show-icebox", tern.kv.get("show-icebox") ~= true)
	else
		-- Menu-originated acts (prefix stripped by router).
		local ok, err = pcall(menuAct, cx, act, node)
		if not ok then tern.log.warn("arclets ws action: " .. tostring(err)) end
	end
	return true
end

return A
