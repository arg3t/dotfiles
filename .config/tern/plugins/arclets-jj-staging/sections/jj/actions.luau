--!nonstrict
-- actions.luau: handles all jj section interactions.
-- Called by the section router with (cx, act, value, ev, ctx) for both sidebar and diff canvas.

local E    = require("./core/exec")
local C    = require("./core/cache")
local JJ   = require("./services/jj")
local Diff = require("./sections/jj/diff")

-- ── Mutation table ─────────────────────────────────────────────────────────────
-- Each entry: fn(id) → (label, argv)
local MUTATIONS = {
	new          = function(id) return "new",     { "new", id } end,
	edit         = function(id) return "edit",    { "edit", id } end,
	squash       = function(id) return "squash",  { "squash", "-r", id, "--use-destination-message" } end,
	rebase_trunk = function(id) return "rebase",  { "rebase", "-s", id, "-o", "trunk()" } end,
	duplicate    = function(id) return "dup",     { "duplicate", id } end,
	revert       = function(id) return "revert",  { "revert", "-r", id, "-B", "@" } end,
	push         = function(id) return "push",    { "git", "push", "-c", id } end,
	abandon      = function(id) return "abandon", { "abandon", id } end,
	abandon_tree = function(id) return "abandon", { "abandon", id .. "::" } end,
	undo         = function()   return "undo",    { "undo" } end,
	fetch        = function()   return "fetch",   { "git", "fetch" } end,
}

-- ── Internal helpers ───────────────────────────────────────────────────────────

local function do_mutate(ctx, label, args, cx_for_toast)
	local m      = ctx.machine
	local folder = ctx.folder
	tern.kv.set("jj-busy-" .. folder, "jj " .. label .. "…")
	E.run(m, JJ.argv(args), { cwd = folder, timeout_ms = 60000 }, function(r, cx2)
		tern.kv.set("jj-busy-" .. folder, nil)
		if not r.ok then
			local msg  = r.stderr:match("Error: ([^\n]*)") or r.stderr:gsub("%s+$", "")
			local cx_t = cx2 or cx_for_toast
			if cx_t then pcall(function() cx_t:toast("error", "jj " .. label .. " failed", msg) end) end
		end
		-- Snapshot the working copy, then invalidate all cached jj data for this root.
		JJ.snapshot(m, folder, function()
			JJ.invalidate(m, folder)
		end)
	end)
end

-- ── Public action dispatcher ───────────────────────────────────────────────────
local A = {}

function A.action(cx, act, value, ev, ctx)
	if not ctx or not ctx.machine or not ctx.folder then return false end
	local m      = ctx.machine
	local folder = ctx.folder

	-- ── Navigation & selection ────────────────────────────────────────────────

	if act == "sel" then
		-- If in move-mode, treat sel as the drop target.
		local moving = tern.kv.get("jj-moving-" .. folder)
		if moving then
			tern.kv.set("jj-moving-" .. folder, nil)
			if value ~= moving then
				local alt = ev and ev.mods and table.find(ev.mods, "alt")
				if alt then
					do_mutate(ctx, "rebase", { "rebase", "-r", moving, "-A", value }, cx)
				else
					do_mutate(ctx, "rebase", { "rebase", "-s", moving, "-o", value }, cx)
				end
			end
			return true
		end
		-- Toggle open/closed for the inline file list.
		local current = tern.kv.get("jj-open-" .. folder)
		tern.kv.set("jj-open-" .. folder, if current == value then nil else value)
		return true

	elseif act == "edit" then
		-- Double-click → jj edit (also reachable from menu).
		do_mutate(ctx, "edit", { "edit", value }, cx)
		return true

	-- ── File / diff ───────────────────────────────────────────────────────────

	elseif act == "file" then
		Diff.show(cx, ctx, value)
		return true

	elseif act == "mode" then
		-- Diff mode toggle (Auto / Unified / Split).
		tern.kv.set("jj-diff-mode", value ~= "" and value or nil)
		Diff.refresh_mode(cx, folder)
		return true

	-- ── Move mode ─────────────────────────────────────────────────────────────

	elseif act == "move" then
		tern.kv.set("jj-moving-" .. folder, value)
		return true

	elseif act == "cancel" then
		tern.kv.set("jj-moving-" .. folder, nil)
		return true

	-- ── Cache refresh ─────────────────────────────────────────────────────────

	elseif act == "refresh" then
		JJ.snapshot(m, folder, function()
			JJ.invalidate(m, folder)
		end)
		return true

	-- ── Describe (needs a text prompt) ────────────────────────────────────────

	elseif act == "describe" then
		-- Read current description from log cache if available.
		local log_data = C.get("jj.log", { machine = m, folder = folder, op_id = "none" })
		local desc = ""
		if log_data and log_data.rows then
			for _, r in log_data.rows do
				if r.id == value then desc = r.desc or ""; break end
			end
		end
		local id = value  -- capture before :next runs
		cx:prompt({ value = desc, placeholder = "Description" }):next(function(text, _, c2)
			if text == nil or not c2 then return end
			do_mutate(ctx, "describe", { "describe", "-r", id, "-m", text }, c2)
		end)
		return true

	-- ── Split (needs interactive terminal) ────────────────────────────────────

	elseif act == "split" then
		local host_spec = if m.kind == "local" then "local" else (m.alias or m.id)
		local ok, err = pcall(function()
			cx.hosts:terminal(host_spec, { cwd = folder, command = "jj split -r " .. value })
		end)
		if not ok then
			pcall(function() cx:toast("error", "Could not open terminal", tostring(err)) end)
		end
		return true

	-- ── Standard mutations ────────────────────────────────────────────────────

	elseif MUTATIONS[act] then
		local label, args = MUTATIONS[act](value)
		do_mutate(ctx, label, args, cx)
		return true
	end

	return false
end

return A
