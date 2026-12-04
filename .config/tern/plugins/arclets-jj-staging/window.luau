--!nonstrict
-- window.luau — jjharness: opens a sidebar canvas and renders the jj section
-- for a configurable test folder.  Mirrors the pattern in arclets-next/window.luau:
local Section = require("./jj_section")
local M       = require("./core/machines")
local C       = require("./core/cache")

local PLUGIN = tern.plugin.id
local TITLE  = "jj"

-- ── Test folder ────────────────────────────────────────────────────────────
-- Change TEST_FOLDER to point at any jj repo when testing remotely.
local TEST_FOLDER = tern.kv.get("jjharness-folder") or "/tmp/arclets-work-jj/repo"

local function set_folder(path)
	TEST_FOLDER = path
	tern.kv.set("jjharness-folder", path)
end

-- ── Draw state ─────────────────────────────────────────────────────────────
local rendered    = {}   -- pane → last JSON signature
local pendingDraw = nil  -- { pane, data, sig } or nil
local drawQueued  = false

local function make_ctx(cx)
	local m = M.localMachine()
	local host_alias = tern.kv.get("jjharness-host")
	if host_alias and host_alias ~= "" then
		-- Create an SSH machine directly from the alias — exec stub uses ssh(1) directly.
		-- Also check for a connected Tern host with this name (preferred: uses multiplexing).
		local found = false
		for _, h in cx.hosts:list() do
			if h.name == host_alias and h.state == "connected" then
				m = { id = tostring(h.id), kind = "ssh", alias = h.name, label = h.name }
				found = true; break
			end
		end
		if not found then
			m = { id = host_alias, kind = "ssh", alias = host_alias, label = host_alias }
		end
	end
	-- content = first non-sidebar pane in the shown tab
	local tab     = cx.session:focused() and cx.session:tab_of(cx.session:focused())
	local content = nil
	if tab then
		local layout = cx.session:layout(tab)
		local function first_leaf(t)
			if not t then return nil end
			if t.pane then return t.pane end
			return first_leaf(t[1]) or first_leaf(t[2])
		end
		-- Skip our own sidebar pane
		local own = {}
		for _, c in cx.canvas:list() do
			if c.owner == PLUGIN and c.title == TITLE then own[c.pane] = true end
		end
		local function first_content(t)
			if not t then return nil end
			if t.pane and not own[t.pane] then return t.pane end
			if t.pane then return nil end
			return first_content(t[1]) or first_content(t[2])
		end
		content = layout and first_content(layout.root)
	end
	local folder = tern.kv.get("jjharness-folder") or TEST_FOLDER
	return { machine = m, folder = folder, session = nil, probe = { vcs = "jj" }, content = content }
end

local function find_canvas(cx)
	for _, info in cx.canvas:list() do
		if info.owner == PLUGIN and info.title == TITLE then
			return info.pane
		end
	end
	return nil
end

-- open_or_reuse: get the sidebar canvas pane, opening one if needed.
local openedAt = 0
local OPEN_COOLDOWN = 5000

local function open_canvas(cx)
	local pane = find_canvas(cx)
	if pane then return pane end
	local now = tern.now()
	if now - openedAt < OPEN_COOLDOWN then return nil end
	openedAt = now
	local tab = cx.session:focused() and cx.session:tab_of(cx.session:focused())
	if not tab then return nil end
	local ctx     = make_ctx(cx)
	local target  = ctx.content
	local new_pane, err = cx.canvas:open({
		title  = TITLE,
		about  = "jj change tree — " .. TEST_FOLDER,
		view   = tern.ui.col({ tern.ui.text({ tern.ui.span("Loading…", "muted") }) }),
		how    = "beside",
		target = target,
		focus  = false,
	})
	if not new_pane then
		tern.log.warn("jjharness: cannot open canvas: " .. tostring(err))
	end
	return new_pane
end

-- draw: compute model → diff signature → schedule canvas:set on next tick.
local function draw(cx)
	local pane = find_canvas(cx)
	if not pane then return end
	local ctx  = make_ctx(cx)
	local data = Section.model(cx, ctx)
	local sig  = tern.json.encode(data)
	if rendered[pane] == sig then return end
	local first = pendingDraw == nil
	pendingDraw = { pane = pane, data = data, sig = sig }
	if not first then return end
	tern.timer(0, function(c)
		local job   = pendingDraw
		pendingDraw = nil
		if not c or not job then return end
		local nodes = Section.render(job.data)
		local view  = tern.ui.node("col", { key = "s" }, nodes)
		local ok, err = pcall(function()
			c.canvas:set(job.pane, { view = view })
			rendered[job.pane] = job.sig
		end)
		if not ok then tern.log.warn("jjharness: canvas:set failed: " .. tostring(err)) end
	end)
end

local function redraw()
	if drawQueued then return end
	drawQueued = true
	tern.timer(0, function(cx)
		drawQueued = false
		if not cx then return end
		local ok, err = pcall(draw, cx)
		if not ok then tern.log.warn("jjharness: draw error: " .. tostring(err)) end
	end)
end
-- Wire the real cache's redraw callback so it re-renders when async fetches complete.
C.init({ redraw = redraw })

-- ── Canvas action routing ──────────────────────────────────────────────────

tern.on("canvas_action", function(ev, cx)
	if ev.owner ~= PLUGIN then return false end
	-- Accept actions from both the sidebar canvas and the "jj diff" canvas.
	if ev.title ~= TITLE and ev.title ~= "jj diff" then return false end

	-- Parse "jj:act=value" format.
	local raw = ev.act or ""
	if raw:sub(1, 3) == "jj:" then raw = raw:sub(4) end
	local act, value = raw:match("^([^=]+)=?(.*)$")
	if not act then return false end

	local ctx = make_ctx(cx)
	local ok, handled = pcall(Section.action, cx, act, value, ev, ctx)
	if not ok then
		tern.log.warn("jjharness: action error: " .. tostring(handled))
		pcall(function() cx:toast("error", "action error", tostring(handled)) end)
		return true
	end
	if handled then redraw() end
	return handled
end)

-- ── Events ─────────────────────────────────────────────────────────────────

tern.on("window_start", function(cx)
	open_canvas(cx)
	-- Activate: snapshot + invalidate on first load.
	local ctx = make_ctx(cx)
	Section.activate(cx, ctx)
	redraw()
end)

for _, name in { "focus", "tab_created", "tab_closed", "pane_created", "pane_closed" } do
	tern.on(name, function(_ev, cx)
		open_canvas(cx)
		redraw()
	end)
end

-- Slow poll: re-reads model when cache data changes (jj.op TTL = 3 s).
local POLL_MS = 3500
local function poll(cx)
	if cx then
		open_canvas(cx)
		redraw()
	end
	tern.timer(POLL_MS, poll)
end
tern.timer(POLL_MS, poll)

-- ── Commands ──────────────────────────────────────────────────────────────

tern.command({
	id    = "set_folder",
	title = "JJ Harness: set test folder",
	icon  = "folder",
	run   = function(cx)
		cx:prompt({ placeholder = "Absolute path to jj repo", value = TEST_FOLDER }):next(function(v, _, c)
			if not v or not c then return end
			set_folder(v)
			local ctx = make_ctx(c)
			Section.activate(c, ctx)
			redraw()
		end)
	end,
})

tern.command({
	id    = "set_remote",
	title = "JJ Harness: set remote host alias",
	icon  = "server",
	run   = function(cx)
		local current = tern.kv.get("jjharness-host") or ""
		cx:prompt({ placeholder = "Host alias (empty = local)", value = current }):next(function(v, _, c)
			if v == nil or not c then return end
			tern.kv.set("jjharness-host", v ~= "" and v or nil)
			redraw()
		end)
	end,
})

tern.command({
	id    = "activate",
	title = "JJ Harness: snapshot + refresh",
	icon  = "repeat",
	run   = function(cx)
		local ctx = make_ctx(cx)
		Section.activate(cx, ctx)
		redraw()
	end,
})

-- TEST ONLY: directly invoke an action without a pointer event.
tern.command({
	id    = "test_sel",
	title = "JJ Harness: test select first change",
	icon  = "check",
	run   = function(cx)
		local ctx = make_ctx(cx)
		-- Deliver a sel action for the first change in the log
		local data = Section.model(cx, ctx)
		-- Find the first change that has a description (skip empty WC @)
		local first_id = nil
		local n = 0
		for _, r in (data.rows or {}) do
			if r.id and r.id ~= "" then
				n += 1
				if n >= 2 then first_id = r.id; break end  -- skip the first (usually empty WC)
			end
		end
		if not first_id then
			-- fallback: first non-empty change
			for _, r in (data.rows or {}) do
				if r.id and r.id ~= "" then first_id = r.id; break end
			end
		end
		if not first_id then
			cx:toast("error", "No changes found"); return
		end
		local ok, err = pcall(Section.action, cx, "sel", first_id, {}, ctx)
		if not ok then cx:toast("error", "action error", tostring(err)); return end
		cx:toast("success", "Opened: " .. first_id)
		redraw()
	end,
})

tern.command({
	id    = "test_diff",
	title = "JJ Harness: open diff for selected file",
	icon  = "file",
	run   = function(cx)
		local ctx = make_ctx(cx)
		local data = Section.model(cx, ctx)
		if not data.open then cx:toast("info", "Select a change first"); return end
		if not data.files or not data.files.files or #data.files.files == 0 then
			cx:toast("info", "No files in selected change"); return
		end
		local path = data.files.files[1].path
		Section.action(cx, "file", path, {}, ctx)
		cx:toast("info", "Opening diff: " .. path)
	end,
})

tern.command({
	id    = "test_info",
	title = "JJ Harness: show current machine/folder",
	icon  = "info",
	run   = function(cx)
		local ctx = make_ctx(cx)
		local kv_host   = tern.kv.get("jjharness-host") or "(none)"
		local kv_folder = tern.kv.get("jjharness-folder") or "(none)"
		cx:toast("info",
			"machine=" .. ctx.machine.id .. " kind=" .. ctx.machine.kind,
			"folder=" .. (ctx.folder or "nil") .. "  kv_host=" .. kv_host .. "  kv_folder=" .. kv_folder)
	end,
})

tern.command({
	id    = "set_remote_direct",
	title = "JJ Harness: set remote arca.ssh (direct)",
	icon  = "server",
	run   = function(cx)
		tern.kv.set("jjharness-host",   "arca.ssh")
		tern.kv.set("jjharness-folder", "/home/yigit.colakoglu/jj/runtime-parquet-codec-tests")
		local ctx = make_ctx(cx)
		Section.activate(cx, ctx)
		redraw()
		cx:toast("success", "Remote set: " .. ctx.machine.id .. " @ " .. ctx.folder)
	end,
})

tern.command({
	id    = "set_local_direct",
	title = "JJ Harness: switch to local repo",
	icon  = "home",
	run   = function(cx)
		tern.kv.set("jjharness-host",   nil)
		tern.kv.set("jjharness-folder", "/tmp/arclets-work-jj/repo")
		local ctx = make_ctx(cx)
		Section.activate(cx, ctx)
		redraw()
		cx:toast("success", "Local: " .. ctx.machine.id .. " @ " .. ctx.folder)
	end,
})
