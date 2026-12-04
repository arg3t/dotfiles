--!nonstrict
-- view.luau: pure render — takes model data, returns a plain array of nodes.
-- No side-effects; no tern.kv reads (all state is in `data`).

local ui = tern.ui
local G  = require("./sections/jj/graph")

local MAX_COLS   = 32
local STATUS_TONE = { A = "success", M = "warning", D = "error", R = "info", C = "info" }

local function btn(label, act, quiet)
	return ui.button(label, {
		size    = "sm",
		variant = quiet ~= false and "quiet" or nil,
		actions = { click = "jj:" .. act },
	})
end

local function render(data)
	if not data then
		return { ui.text({ ui.span("Loading…", "muted") }) }
	end

	local nodes = {}

	-- ── Header row ──────────────────────────────────────────────────────────────
	local title = ui.text({
		ui.span(data.repo_name or "jj", "strong"),
		ui.span("  " .. (data.machine_label or ""), "dim"),
	})
	title.p.grow     = 1
	title.p.truncate = "end"

	local bar = { title }
	if data.offline then
		table.insert(bar, ui.badge("offline", "warning"))
	end
	if data.err and data.loading then
		table.insert(bar, ui.badge("error", "error"))
	end
	if data.busy then
		local sp = ui.node("spinner", { style = "dots", label = { ui.span(data.busy, "muted") } })
		table.insert(bar, sp)
	else
		table.insert(bar, btn("↻", "refresh"))
		table.insert(bar, btn("Fetch", "fetch"))
		table.insert(bar, btn("Undo", "undo"))
	end
	table.insert(nodes, ui.row(bar))

	-- ── Move-mode banner ────────────────────────────────────────────────────────
	if data.moving then
		local mv = ui.text({
			ui.span("Moving ", "muted"),
			ui.span(data.moving, "mono accent"),
			ui.span(" · click new parent  Alt-click inserts after", "muted"),
		})
		mv.p.grow     = 1
		mv.p.truncate = "end"
		table.insert(nodes, ui.row({ mv, btn("Cancel", "cancel") }))
	end

	-- ── Error state (no rows) ───────────────────────────────────────────────────
	if data.err and #data.rows == 0 then
		table.insert(nodes, ui.text({ ui.span(data.err, "error") }))
		return nodes
	end

	-- ── Graph width ─────────────────────────────────────────────────────────────
	local width = 1
	for _, row in data.rows do
		width = math.max(width, math.min(#row.cells, MAX_COLS))
	end

	-- ── Graph rows + inline expanded files ──────────────────────────────────────
	local graph_kids = {}

	for i, row in data.rows do
		table.insert(graph_kids, G.graph_row(data.rows, i, width, data.open, data.moving))

		-- Inline file list for the selected (open) change.
		if row.id and row.id == data.open then
			local file_kids = {}

			if data.files_loading and not data.files then
				table.insert(file_kids, ui.node("spinner", { style = "dots" }))
			elseif data.files_err then
				table.insert(file_kids, ui.text({ ui.span(data.files_err, "error") }))
			elseif data.files then
				if #data.files.files == 0 then
					table.insert(file_kids, ui.text({ ui.span("No changes.", "muted") }))
				else
					for _, f in data.files.files do
						local tone = STATUS_TONE[f.status] or "muted"
						local ft   = ui.text({
							ui.span(f.status, "mono strong " .. tone),
							"  ",
							ui.span(f.shown, "path"),
						})
						ft.p.key      = "fi:" .. f.path
						ft.p.truncate = "end"
						ft.p.actions  = { click = "jj:file=" .. f.path }
						table.insert(file_kids, ft)
					end
				end
			end

			if #file_kids > 0 then
				table.insert(graph_kids, ui.el("div", {
					class = "arc-jj-files",
					key   = "files-" .. row.id,
				}, file_kids))
			end
		end
	end

	-- ── Truncation note ─────────────────────────────────────────────────────────
	if data.total_rows > #data.rows then
		local more = data.total_rows - #data.rows
		table.insert(graph_kids, ui.el("div", {
			class = "arc-jj-row arc-jj-thin",
			key   = "more",
		}, {
			ui.text({ ui.span("… " .. more .. " more", "dim") }),
		}))
	end

	-- Wrap graph in a role=arc.jj container for CSS scoping.
	table.insert(nodes, ui.el("div", {
		class = "arc-jj-graph",
		role  = "arc.jj",
	}, graph_kids))

	return nodes
end

return { render = render }
