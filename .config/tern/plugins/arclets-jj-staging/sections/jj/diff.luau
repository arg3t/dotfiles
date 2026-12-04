--!nonstrict
-- diff.luau: manages the "jj diff" canvas (one per window).
-- D.show opens or reuses the canvas and fetches the diff via E.run.
-- D.refresh_mode rebuilds the view in place when the user switches Auto/Unified/Split.

local E   = require("./core/exec")
local JJ  = require("./services/jj")

local D   = {}
local MAX_DIFF = JJ.MAX_DIFF

-- Per-window state for the currently shown diff.
-- Stored module-level because window.luau's VM is per-plugin per-window.
local cur = nil  -- { rev, path, folder, pane, text?, diff_err? } or nil

-- ── Canvas lookup ──────────────────────────────────────────────────────────────

function D.find_canvas(cx)
	for _, info in cx.canvas:list() do
		if info.owner == tern.plugin.id and info.title == "jj diff" then
			return info.pane
		end
	end
	return nil
end

-- ── View builder ───────────────────────────────────────────────────────────────

local function build_view(rev, path, text, diff_err)
	local ui   = tern.ui
	local mode = tern.kv.get("jj-diff-mode")
	if mode ~= "unified" and mode ~= "split" then mode = nil end

	local function choice(label, value)
		local act = "jj:mode=" .. (value or "")
		return ui.button(label, { on = mode == value, size = "sm", actions = { click = act } })
	end

	-- Buttons row — keyed "end" so the card's ["end"] prop can hoist it into the head.
	local end_row = ui.node("row", { key = "end", gap = "xs" }, {
		choice("Auto", nil), choice("Unified", "unified"), choice("Split", "split"),
	})

	local body    = {}
	local meta    = { ui.span("in " .. rev, "mono") }
	local has_diff = false

	if diff_err then
		table.insert(body, ui.text({ ui.span(diff_err, "error") }))
	elseif not text then
		table.insert(body, ui.node("spinner", { style = "dots" }))
	else
		-- Trim to MAX_DIFF bytes.
		local raw = text:sub(1, MAX_DIFF)
		local cut = #text > MAX_DIFF

		-- Split at first hunk header.
		local hunk_start = raw:find("\n@@", 1, true)
		local hunks      = if hunk_start then raw:sub(hunk_start + 1) else ""
		local header     = raw:sub(1, hunk_start and hunk_start or #raw)

		-- Extract interesting git notes (rename from, binary, etc.), skip the diff/index/---/+++ lines.
		local notes = {}
		for line in header:gmatch("[^\n]+") do
			if not line:match("^diff %-%-git ")
				and not line:match("^index ")
				and not line:match("^%-%-%- ")
				and not line:match("^%+%+%+ ") then
				table.insert(notes, line)
			end
		end

		-- Count insertions and deletions.
		local adds, dels = 0, 0
		for line in hunks:gmatch("[^\n]+") do
			local s = line:sub(1, 1)
			if s == "+" then adds = adds + 1 elseif s == "-" then dels = dels + 1 end
		end

		has_diff = hunks ~= ""

		if not has_diff then
			local nt = #notes > 0 and table.concat(notes, " · ") or "No text changes."
			table.insert(body, ui.text({ ui.span(nt, "muted") }))
		else
			local d = ui.diff(hunks, path)
			d.p.mode = mode
			table.insert(body, d)
		end

		if has_diff then
			table.insert(meta, 1, ui.span("+" .. adds .. " ", "ins num"))
			table.insert(meta, 2, ui.span("−" .. dels .. "  ", "del num"))
		end
		if has_diff and #notes > 0 then
			table.insert(meta, ui.span("  " .. table.concat(notes, " · "), "muted"))
		end

		if cut then
			table.insert(body, ui.text({ ui.span("Diff cut at " .. MAX_DIFF .. " bytes.", "warning") }))
		end
	end

	local card = ui.card(
		{ ui.span(path, "path") },
		{ end_row, table.unpack(body) },
		{
			key     = "file",
			icon    = "file",
			meta    = meta,
			["end"] = "main.file.end",
			inset   = has_diff,
		}
	)
	return ui.col({ card })
end

-- ── Public API ─────────────────────────────────────────────────────────────────

-- D.show: open or reuse the "jj diff" canvas for `path` in the currently open change.
function D.show(cx, ctx, path)
	local m      = ctx.machine
	local folder = ctx.folder
	local rev    = tern.kv.get("jj-open-" .. folder)
	if not rev or not folder or not m then return end

	-- Show spinner immediately.
	local spinner = build_view(rev, path, nil, nil)
	local pane    = D.find_canvas(cx)

	if pane then
		cur = { rev = rev, path = path, folder = folder, pane = pane }
		pcall(function()
			cx.canvas:set(pane, {
				title = "jj diff",
				about = path .. " · " .. rev,
				view  = spinner,
			})
		end)
	else
		local new_pane, err = cx.canvas:open({
			title  = "jj diff",
			about  = path .. " · " .. rev,
			view   = spinner,
			how    = "beside",
			target = ctx.content,
			focus  = false,
		})
		if not new_pane then
			pcall(function() cx:toast("error", "Cannot open diff canvas", err or "") end)
			return
		end
		pane = new_pane
		cur  = { rev = rev, path = path, folder = folder, pane = pane }
	end

	-- Fetch the diff asynchronously; update the canvas when it arrives.
	local argv = JJ.argv({ "diff", "-r", rev, "--git", "--", JJ.fileset(path) })
	E.run(m, argv, { cwd = folder, timeout_ms = 30000 }, function(r, cx2)
		-- Guard against a newer file being shown while this was in flight.
		if not cur or cur.rev ~= rev or cur.path ~= path then return end
		if not cx2 then return end
		local text     = r.ok and r.stdout or nil
		local diff_err = (not r.ok) and (r.stderr:gsub("%s+$", "")) or nil
		cur.text     = text
		cur.diff_err = diff_err
		local view   = build_view(rev, path, text, diff_err)
		pcall(function() cx2.canvas:set(cur.pane, { view = view }) end)
	end)
end

-- D.refresh_mode: rebuild the canvas view in place after a mode toggle.
-- Called from the action handler; has cx from the action event.
function D.refresh_mode(cx, folder)
	if not cur or cur.folder ~= folder then return end
	local view = build_view(cur.rev, cur.path, cur.text, cur.diff_err)
	pcall(function() cx.canvas:set(cur.pane, { view = view }) end)
end

return D
