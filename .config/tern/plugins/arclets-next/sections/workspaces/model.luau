--!nonstrict
-- Workspaces section: shared state, cache kinds, W.model, and exported helpers.
-- actions.luau requires this module to share filter/moving/known/etc.
local vcs = require("../../services/vcs")
local prs = require("../../services/prs")
local tickets = require("../../services/tickets")
local exec = require("../../core/exec")
local machines = require("../../core/machines")
local cache = require("../../core/cache")

local W = {}

local HOME = tern.getenv("HOME") or "/"

-- Hooks wired by W.init(); redraws and reports from actions/model callbacks.
local hooks = {
	redraw = function() end,
	ours = function(_cx) return {} end,
	report = function(_cx, _err) end,
}

-- ---- Cache kinds -----------------------------------------------------------

cache.define("git-branch", {
	ttl_ms = 15000,
	key = function(folder) return "git|" .. folder end,
	machine = function(_) return machines.localMachine() end,
	run = function(folder, done)
		exec.run(machines.localMachine(), { "git", "-C", folder, "symbolic-ref", "--short", "HEAD" },
			{ timeout_ms = 5000 }, function(r)
			local branch = if r.ok then r.stdout:gsub("%s+$", "") else nil
			done(if branch ~= "" then branch else nil, nil, false)
		end)
	end,
})

cache.define("vcs-probe", {
	ttl_ms = 30000,
	key = function(args) return args.machineId .. "|" .. args.folder end,
	machine = function(args) return args.machine end,
	run = function(args, done)
		vcs.probe(args.machine, args.folder, function(info, err, _, unreachable)
			done(info, err, unreachable)
		end)
	end,
})

-- ---- Shared mutable state --------------------------------------------------

local filter = nil
local moving = nil
local known = {}
local lastState = {}
local unseen = {}
do
	local saved = tern.kv.get("unseen")
	if type(saved) == "table" then
		for k, v in saved do
			local id = tonumber(k)
			if id then unseen[id] = v end
		end
	end
end
local unseenKey = ""
local order = {}
local attention = {}
W.waiting = 0

-- Accessors for actions.luau
function W.getFilter() return filter end
function W.setFilter(v) filter = v end
function W.getMoving() return moving end
function W.setMoving(v) moving = v end

-- ---- Internal helpers ------------------------------------------------------

local function records(key)
	local v = tern.kv.get(key)
	return if type(v) == "table" then v else {}
end

local function basename(path)
	return path:match("([^/]+)/*$") or path
end

W.basename = basename

local AGENTS = {
	omp = true, pi = true, claude = true, codex = true, opencode = true, gemini = true,
	aider = true, amp = true, ["cursor-agent"] = true, crush = true, goose = true,
}

local function agentOf(line)
	for segment in string.gmatch(line, "[^;&|]+") do
		for word in string.gmatch(segment, "%S+") do
			if not string.find(word, "=", 1, true) then
				local name = string.match(word, "([^/]+)$")
				if AGENTS[name] then return name end
				break
			end
		end
	end
	return nil
end

local function paneState(pane, agents)
	local agent = agents[pane.pane]
	if agent then return if agent.state == "waiting_input" then "waiting" else agent.state end
	if pane.kind ~= "terminal" and pane.kind ~= "agent" then return "none" end
	if pane.exited then return "exited" end
	local line = pane.running and pane.running.line
	if line and agentOf(line) then return if pane.busy then "working" else "idle" end
	if line then return "running" end
	return "shell"
end

local SHOWN = { waiting = true, working = true, running = true }
local RANK  = { waiting = 5, failed = 4, working = 3, done = 2, running = 1 }
local function shown(pane, state) return unseen[pane] or (if SHOWN[state] then state else nil) end
local function worst(a, b)
	if not a then return b end
	if not b then return a end
	return if RANK[b] > RANK[a] then b else a
end

local function paneTitle(pane)
	if pane.title and pane.title ~= "" then return pane.title end
	if pane.running then return pane.running.line end
	if pane.path then return basename(pane.path) end
	return pane.program or pane.kind or "pane"
end

W.paneTitle = paneTitle

local function leaves(tree, out)
	out = out or {}
	if not tree then return out end
	if tree.pane then table.insert(out, tree.pane) return out end
	leaves(tree[1], out)
	leaves(tree[2], out)
	return out
end

W.leaves = leaves

local function tabPanes(cx, tab)
	local own = hooks.ours(cx)
	local layout = cx.session:layout(tab)
	local list = {}
	for _, p in leaves(layout and layout.root) do
		if not own[p] then table.insert(list, p) end
	end
	return list
end

W.tabPanes = tabPanes

local function gitBranch(folder)
	local v, _ = cache.get("git-branch", folder)
	return if type(v) == "string" then v else nil
end

local function hostLabel(h)
	if not h or h.kind ~= "remote" then return nil end
	return h.name:match("^arclet_([a-z0-9-]+)%.ssh$") or h.name
end

local function probeOf(m, folder)
	local args = { machine = m, folder = folder, machineId = m.id }
	local v, _ = cache.get("vcs-probe", args)
	return v
end

function W.refreshAll()
	cache.invalidate("vcs-probe")
	cache.invalidate("git-branch")
	prs.refresh()
end

function W.agentFor(alias)
	local all = records("agents")
	local cmd = all[alias or "local"]
	return if type(cmd) == "string" and cmd ~= "" then cmd else "omp"
end

local function sessionOrder(cx)
	local rank = {}
	for i, id in records("ws-order") do rank[tostring(id)] = i end
	local list = {}
	for i, s in cx.session:sessions() do table.insert(list, { id = s.id, i = i }) end
	table.sort(list, function(a, b)
		local ra, rb = rank[tostring(a.id)], rank[tostring(b.id)]
		if ra and rb then return ra < rb end
		if ra or rb then return ra ~= nil end
		return a.i < b.i
	end)
	local ids = {}
	for _, x in list do table.insert(ids, x.id) end
	return ids
end

W.sessionOrder = sessionOrder

local function notifyUnseen(cx, kind, title)
	local text = if kind == "done" then "Finished" elseif kind == "failed" then "Command failed" else "Waiting for you"
	pcall(function() cx:toast(if kind == "failed" then "error" else "info", title, text) end)
end

-- ---- W.model ---------------------------------------------------------------

function W.model(cx, _ctx)
	local own = hooks.ours(cx)
	local agents = {}
	for _, a in cx.agents:list() do agents[a.pane] = a end
	local focused = cx.session:focused()
	local focusedTab = focused and cx.session:tab_of(focused)
	local current = cx.sessions:current()

	local hostOf, hosts = {}, {}
	for _, h in cx.hosts:list() do hosts[h.id] = h end
	for _, s in cx.sessions:list() do hostOf[s.id] = hosts[s.host] end
	local tabInfo = {}
	for _, t in cx.session:tabs() do tabInfo[t.id] = t end
	local paneInfo = {}
	for _, p in cx.session:panes() do
		if p.tab and not p.parked and not own[p.pane] then paneInfo[p.pane] = p end
	end

	local open = records("open")
	local ice = records("icebox")
	known = {}
	local byId, waitingList, failedList, doneList = {}, {}, {}, {}
	W.waiting = 0
	local q = filter and filter:lower()
	local function hit(text) return q ~= nil and type(text) == "string" and text:lower():find(q, 1, true) ~= nil end

	for _, s in cx.session:sessions() do
		local h = hostOf[s.id]
		local ws = {
			id = s.id, name = s.name, current = s.id == current.id, locked = s.locked,
			host = hostLabel(h), hostId = h and h.id, tabs = {}, working = 0, blocked = 0,
		}
		local folder
		for _, tabId in s.tabs do
			local info = tabInfo[tabId]
			local tab = { id = tabId, position = info and info.position or 1, current = tabId == focusedTab, panes = 0 }
			local first, cwd = nil, nil
			for _, pid in tabPanes(cx, tabId) do
				local p = paneInfo[pid]
				if p then
					local state = paneState(p, agents)
					local title = paneTitle(p)
					local prev = lastState[pid]
					lastState[pid] = state
					if pid == focused or tab.current then
						unseen[pid] = nil
					elseif prev == "working" and state ~= "working" and state ~= "waiting" then
						unseen[pid] = "done"
						notifyUnseen(cx, "done", title)
					elseif prev == "running" and state ~= "running" and p.last and p.last.status ~= 0 then
						unseen[pid] = "failed"
						notifyUnseen(cx, "failed", title)
					elseif prev and prev ~= "waiting" and state == "waiting" then
						notifyUnseen(cx, "waiting", title)
					end
					local mark = shown(pid, state)
					if state == "waiting" then
						W.waiting += 1
						table.insert(waitingList, { ws = s.id, pane = pid })
					elseif mark == "failed" then table.insert(failedList, { ws = s.id, pane = pid })
					elseif mark == "done" then table.insert(doneList, { ws = s.id, pane = pid }) end
					if mark == "waiting" or mark == "failed" then ws.blocked += 1
					elseif mark == "working" or mark == "running" then ws.working += 1 end
					tab.state = worst(tab.state, mark)
					tab.panes += 1
					tab.agent = tab.agent or agents[pid] ~= nil
					tab.hit = tab.hit or hit(title) or hit(p.program)
					first = first or title
					if p.cwd and p.cwd ~= "" and (cwd == nil or (info and info.pane == pid)) then cwd = p.cwd end
				end
			end
			if tab.panes > 0 then
				tab.name = if info and info.name and info.name ~= "" then info.name else first
				folder = folder or cwd
				if cwd then
					local branch = not ws.host and gitBranch(cwd)
					tab.where = if branch then branch else (if cwd == HOME then "~" else basename(cwd))
					tab.git = branch ~= nil and branch ~= false
				end
				ws.state = worst(ws.state, tab.state)
				table.insert(ws.tabs, tab)
			end
		end
		ws.folder = folder or HOME
		local mProbe = if h and h.kind == "remote"
			then ({ id = h.name, kind = "ssh", alias = h.name, label = hostLabel(h) or h.name } :: machines.Machine)
			else machines.localMachine()
		local info = folder and probeOf(mProbe, folder)
		if info and info.vcs ~= "none" then
			ws.vcs, ws.root, ws.workspace, ws.secondary = info.vcs, info.root, info.workspace, info.secondary
			ws.change, ws.desc, ws.dirty, ws.conflict = info.change, info.desc, info.dirty, info.conflict
			ws.changes, ws.ahead, ws.behind = info.changes, info.ahead, info.behind
			local heads = if info.vcs == "jj" then info.bookmarks else (if info.branch then { info.branch } else {})
			ws.bookmark = heads[1]
			ws.pr = prs.find(info.repos, heads)
			local key = tickets.keyOf(ws.bookmark, ws.workspace, s.name, info.desc, info.headDesc)
			if key then
				local t = tickets.get(key)
				ws.ticket = if t then t else { key = key, url = tickets.guessUrl(key), pending = t == nil }
			end
		end
		ws.iced = ice[tostring(s.id)] == true
		local stored = open[tostring(s.id)]
		ws.open = stored ~= false
		local keep = true
		if q then
			if not (hit(ws.name) or hit(ws.folder)) then
				local kept = {}
				for _, t in ws.tabs do
					if hit(t.name) or hit(t.where) or t.hit then table.insert(kept, t) end
				end
				ws.tabs = kept
				keep = #kept > 0
			end
			ws.open = true
		end
		for _, t in ws.tabs do t.hit = nil end
		known[s.id] = ws
		if keep then byId[s.id] = ws end
	end

	local keepMarks, parts = {}, {}
	for id, v in unseen do
		if paneInfo[id] then
			keepMarks[tostring(id)] = v
			table.insert(parts, tostring(id) .. v)
		else
			unseen[id] = nil
		end
	end
	table.sort(parts)
	local key = table.concat(parts, ",")
	if key ~= unseenKey then
		unseenKey = key
		tern.kv.set("unseen", if #parts > 0 then keepMarks else nil)
	end

	attention = {}
	for _, list in { waitingList, failedList, doneList } do
		for _, x in list do table.insert(attention, x) end
	end
	local sessions, iced = {}, {}
	order = {}
	local showIce = tern.kv.get("show-icebox") == true
	for _, id in sessionOrder(cx) do
		local ws = byId[id]
		if ws and ws.iced then
			if showIce or ws.current then table.insert(iced, ws) end
		elseif ws then
			table.insert(sessions, ws)
		end
	end
	for _, ws in iced do table.insert(sessions, ws) end
	for _, ws in sessions do table.insert(order, ws.id) end
	local icedCount = 0
	for _, ws in byId do if ws.iced then icedCount += 1 end end
	return { sessions = sessions, filter = filter, moving = moving, showIce = showIce, iced = icedCount,
		jira = tickets.jiraSite() ~= nil }
end

-- ---- Navigation / extras ---------------------------------------------------

function W.gotoIndex(cx, i)
	local id = order[i] or sessionOrder(cx)[i]
	if id then
		if cx.sessions:current().id ~= id then pcall(cx.sessions.switch, cx.sessions, id) end
	end
end

function W.attention(cx)
	local x = attention[1]
	if not x then return cx:toast("info", "Nothing needs you") end
	if x.ws and cx.sessions:current().id ~= x.ws then pcall(cx.sessions.switch, cx.sessions, x.ws) end
	if x.pane and cx.session:pane(x.pane) then cx.layout:focus(x.pane) end
end

function W.row(ws) return known[ws] end
function W.findRow(cx, name)
	if name and name ~= "" then
		for _, row in known do if row.name == name then return row end end
		return nil
	end
	return known[cx.sessions:current().id]
end
function W.sessionNames()
	local out = {}
	for _, row in known do if row.vcs == "jj" then table.insert(out, row.name) end end
	table.sort(out)
	return out
end

function W.createWorkspace(cx, ws_id, input, cb)
	cb = cb or function() end
	local row = known[ws_id]
	if not row or row.vcs ~= "jj" then return cb(false, "that session's folder is not a jj repository") end
	local text = (input or ""):match("^%s*(.-)%s*$")
	local ticket = tickets.keyOf(text)
	local name = if ticket and text:upper() == ticket then ticket:lower() else (text:gsub("%s+", "-"))
	if name == "" or not name:match(vcs.NAME) then return cb(false, "use letters, digits, '.', '_' and '-' for the name") end
	local hostId = row.hostId or cx.hosts:current().id
	local m = machines.ofHost(cx, hostId) or machines.localMachine()
	vcs.addWorkspace(m, row.root, name, "trunk()", function(path, err, c)
		if not path then
			if c then c:toast("error", "Could not create workspace " .. name, err) end
			return cb(false, err)
		end
		if c then
			c:toast("success", "Workspace " .. name .. " is ready", path)
			-- Open the workspace session then start agent on ticket.
			if c.hosts:current().id ~= hostId then c.hosts:switch(hostId) end
			tern.timer(250, function(c2)
				if not c2 then return end
				local ok, err2 = pcall(function()
					if c2.hosts:current().id ~= hostId then error("could not switch to workspace host") end
					local s = c2.sessions:create({ name = if ticket then ticket else name, cwd = path })
					if s and c2.sessions:current().id ~= s.id then c2.sessions:switch(s.id) end
				end)
				if not ok then return hooks.report(c2, err2) end
				if not ticket then return hooks.redraw() end
				local alias = (machines.ofHost(c2, hostId) or machines.localMachine()).alias
				tern.timer(400, function(c3)
					if not c3 then return end
					local t = tickets.get(ticket)
					local url = t and t.url or tickets.guessUrl(ticket)
					local ok2, err3 = pcall(function()
						c3.agents:start({ prompt = string.format("Please read ticket %s%s to understand your task and ask any questions you have before we start.", ticket, if url then " (" .. url .. ")" else ""),
							cwd = path, command = W.agentFor(alias) })
					end)
					if not ok2 then hooks.report(c3, err3) end
					hooks.redraw()
				end)
			end)
		end
		cb(true, path)
	end)
end

function W.init(h)
	hooks = h
	-- cache.init is called by window.luau before this runs; do not call it here.
	tickets.init({})
	prs.init({})
end

-- Fast model: only updates W.waiting for the chrome status bar. Used by draw.luau
-- when a non-Workspaces section is shown, avoiding the expensive full session scan
-- (O(sessions × tabs × panes)) that can exceed the 50 ms timer budget on large workspaces.
function W.modelLight(cx)
	W.waiting = 0
	for _, a in cx.agents:list() do
		if a.state == "waiting_input" then W.waiting += 1 end
	end
end

return W
