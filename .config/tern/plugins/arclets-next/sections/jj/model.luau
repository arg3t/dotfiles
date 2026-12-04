--!nonstrict
-- model.luau: reads all jj section data from cache + tern.kv; returns a JSON-encodable snapshot.
-- Called on every redraw; must be fast (all slow work is in C.define run callbacks).

local C = require("../../core/cache")

local MAX_ROWS = 150
local M = {}

function M.model(cx, ctx)
	local m      = ctx and ctx.machine
	local folder = ctx and ctx.folder
	if not m or not folder then
		return {
			repo_name     = "jj",
			machine_label = "",
			machine_kind  = "local",
			folder        = "",
			rows          = {},
			total_rows    = 0,
			open          = nil,
			files         = nil,
			files_loading = false,
			files_err     = nil,
			moving        = nil,
			err           = "No folder",
			offline       = false,
			loading       = false,
			busy          = nil,
		}
	end

	-- Probe guard: if vcs-probe has loaded and says this is not a jj repo, return a
	-- friendly empty state without running any jj commands.  When probe is nil the
	-- fetch is still in flight; fall through so jj.op can fire (it fails quickly and
	-- the guard will fire on the next redraw once probe arrives).
	local probe = ctx and ctx.probe
	if probe and probe.vcs ~= "jj" then
		return {
			repo_name     = folder:match("([^/]+)/?$") or folder,
			machine_label = m.alias or m.label or m.id,
			machine_kind  = m.kind,
			folder        = folder,
			rows          = {}, total_rows = 0,
			open          = nil, files = nil, files_loading = false,
			files_err     = nil, moving = nil, busy = nil,
			offline       = false, loading = false,
			err           = "Not a jj repository.",
		}
	end


	local repo_name = folder:match("([^/]+)/?$") or folder

	-- Fast poll: jj.op (3 s TTL) tells us if the repo has changed.
	local op_args      = { machine = m, folder = folder }
	local op_id, op_m  = C.get("jj.op", op_args)

	-- Log: keyed by op_id so only refetches when the repo state changes.
	local log_args        = { machine = m, folder = folder, op_id = op_id or "none" }
	local log_data, log_m = C.get("jj.log", log_args)

	-- Files for the currently open change (expanded inline).
	local open = tern.kv.get("jj-open-" .. folder)
	local files_data, files_m
	if open then
		files_data, files_m = C.get("jj.files", { machine = m, folder = folder, rev = open })
	end

	-- Cap rows at MAX_ROWS.
	local rows = {}
	local total = 0
	if log_data then
		total = #log_data.rows
		local n = math.min(total, MAX_ROWS)
		for i = 1, n do rows[i] = log_data.rows[i] end
	end

	-- Determine error: prefer log error; fall back to op error only when log has no data.
	local err = log_m.err
	if not err and not log_data then err = op_m.err end

	return {
		repo_name     = repo_name,
		machine_label = m.alias or m.label or m.id,
		machine_kind  = m.kind,
		folder        = folder,
		rows          = rows,
		total_rows    = total,
		open          = open,
		files         = files_data,
		files_loading = open ~= nil and files_m ~= nil
			and (files_m.loading == true or (files_m.stale == true and files_data == nil)),
		files_err     = (files_data == nil and files_m ~= nil) and files_m.err or nil,
		moving        = tern.kv.get("jj-moving-" .. folder),
		err           = err,
		offline       = log_m.offline == true or op_m.offline == true,
		loading       = log_m.loading == true or op_m.loading == true,
		busy          = tern.kv.get("jj-busy-" .. folder),
	}
end

return M
