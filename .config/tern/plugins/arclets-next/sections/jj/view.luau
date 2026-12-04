--!nonstrict
-- view.luau: pure render — takes model data, returns a plain array of nodes.
-- No side-effects; no tern.kv reads (all state is in `data`).
-- header(data) → the arc.header row, rendered above the section bar by draw.luau.
-- render(data) → content nodes below the section bar.

local ui = tern.ui
local G  = require("../../sections/jj/graph")

local MAX_COLS   = 32
local STATUS_TONE = { A = "success", M = "warning", D = "error", R = "info", C = "info" }

-- Small icon button used in the move-mode cancel row (not in the header).
local function btn(label, act)
	return ui.button(label, { size = "sm", variant = "quiet", actions = { click = "jj:" .. act } })
end

-- ── header ──────────────────────────────────────────────────────────────────────

local function header(data)
	local repoName = data and data.repo_name or ""
	local machineLabel = data and data.machine_label or ""
	local titleSpans = { ui.span("JJ") }
	if repoName ~= "" then
		table.insert(titleSpans, ui.span("  ·  " .. repoName))
	end
	if machineLabel ~= "" and machineLabel ~= "this Mac" then
		-- dim tone on the machine span is intentional (secondary info)
		table.insert(titleSpans, ui.span("  " .. machineLabel, "dim"))
	end
	local titleNode = ui.text(titleSpans)
	titleNode.p.key      = "title"
	titleNode.p.tone     = "muted"   -- tone on node, same as Workspaces/Arclets
	titleNode.p.grow     = 1
	titleNode.p.truncate = "end"

	local children = { titleNode }

	if data and data.offline then
		table.insert(children, ui.badge("offline", "warning"))
	end
	if data and data.busy then
		table.insert(children, ui.node("spinner", { key = "busy", style = "dots", tone = "muted" }))
	else
		table.insert(children, ui.node("icon", { key = "refresh", name = "repeat",  tone = "muted",
			title = "Refresh (jj log)", aria = "Refresh", actions = { click = "jj:refresh" } }))
		table.insert(children, ui.node("icon", { key = "fetch",   name = "download", tone = "muted",
			title = "Git fetch",        aria = "Fetch",   actions = { click = "jj:fetch"   } }))
		table.insert(children, ui.node("icon", { key = "undo",    name = "revert",   tone = "muted",
			title = "Undo last operation", aria = "Undo", actions = { click = "jj:undo"    } }))
	end

	return ui.node("row", { key = "header", role = "arc.header" }, children)
end

-- ── render ────────────────────────────────────────────────────────────────────────

local function render(data)
	if not data then
		return { ui.text({ ui.span("Loading…", "muted") }) }
	end

	local nodes = {}

	-- ── Move-mode banner ──────────────────────────────────────────────────────────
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

	-- ── Error state (no rows) ─────────────────────────────────────────────────────
	if data.err and #data.rows == 0 then
		table.insert(nodes, ui.text({ ui.span(data.err, "error") }))
		return nodes
	end

	-- ── Graph width ────────────────────────────────────────────────────────────────
	local width = 1
	for _, row in data.rows do
		width = math.max(width, math.min(#row.cells, MAX_COLS))
	end

	-- ── Graph rows + inline expanded files ────────────────────────────────────────
	local graph_kids = {}

	for i, row in data.rows do
		table.insert(graph_kids, G.graph_row(data.rows, i, width, data.open, data.moving))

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

	-- ── Truncation note ────────────────────────────────────────────────────────────
	if data.total_rows > #data.rows then
		local more = data.total_rows - #data.rows
		table.insert(graph_kids, ui.el("div", {
			class = "arc-jj-row arc-jj-thin",
			key   = "more",
		}, {
			ui.text({ ui.span("… " .. more .. " more", "dim") }),
		}))
	end

	table.insert(nodes, ui.el("div", {
		class = "arc-jj-graph",
		role  = "arc.jj",
	}, graph_kids))

	return nodes
end

return { render = render, header = header }
