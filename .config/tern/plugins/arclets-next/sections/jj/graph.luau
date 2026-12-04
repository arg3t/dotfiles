--!nonstrict
-- graph.luau: renders one jj graph row (glyph box + description + badges + meta).
-- Ported from jj/host.luau; class prefix changed jj- → arc-jj-, actions get jj: prefix.

local ui = tern.ui

-- CSS segment names per jj curved-style glyph.
local SEGMENTS = {
	["│"] = { "v" },
	["─"] = { "h" },
	["├"] = { "v", "hr" },
	["┤"] = { "v", "hl" },
	["┼"] = { "v", "h" },
	["┬"] = { "vd", "h" },
	["┴"] = { "vu", "h" },
	["╮"] = { "cld" },
	["╭"] = { "crd" },
	["╯"] = { "cul" },
	["╰"] = { "cur" },
	["~"] = { "el" },
}
-- Which glyphs connect upward / downward to their neighbor.
local UP   = { ["│"]=true, ["├"]=true, ["┤"]=true, ["┼"]=true, ["┴"]=true, ["╯"]=true, ["╰"]=true, ["~"]=true }
local DOWN = { ["│"]=true, ["├"]=true, ["┤"]=true, ["┼"]=true, ["┬"]=true, ["╮"]=true, ["╭"]=true }

-- Corner glyphs and the elbow CSS class + direction they extend the run.
-- { dir, css_class }: dir = +1 right, -1 left
local CORNER = { ["╯"]={-1,"cul"}, ["╮"]={-1,"cld"}, ["╭"]={1,"crd"}, ["╰"]={1,"cur"} }
-- Stub kinds that the run end cell should NOT draw (the elbow draws the border instead).
local STUBS  = { hr = true, hl = true }
-- ponytail: 32-cell cap (16 lanes); wider graphs stack at the edge.
local MAX_COLS = 32

local function is_node(g) return g ~= nil and g ~= " " and SEGMENTS[g] == nil end
local function has(flags, f) return type(flags) == "string" and flags:find(f, 1, true) ~= nil end

-- graph_box: turns one row's glyph cells into positioned CSS shapes.
-- Each cell becomes an arc-jj-c span; corners draw the whole horizontal run as an elbow.
local function graph_box(rows, i, width)
	local row = rows[i]
	local cs  = row.cells
	local n   = math.min(#cs, MAX_COLS)

	local segs = {}  -- cell index → list of shape spans
	local function seg(c, kind, lane)
		segs[c] = segs[c] or {}
		table.insert(segs[c], ui.el("span", { class = "arc-jj-s arc-jj-" .. kind .. " arc-jj-k" .. (lane % 8) }))
	end

	local covered = {}  -- cells that a corner elbow already draws
	local bare    = {}  -- run-end cells whose stub the elbow replaces

	-- First pass: detect corners and mark the run they extend.
	for c = 1, n do
		local corner = CORNER[cs[c]]
		if corner then
			local dir = corner[1]
			local j   = c + dir
			while cs[j] == "─" do covered[j] = true; j = j + dir end
			bare[j] = true
			-- The elbow element sits in the leftmost cell of the run and spans the width.
			seg(math.min(c, j), corner[2] .. " arc-jj-w" .. math.abs(c - j), (c - 1) // 2)
		end
	end

	-- Second pass: draw lines, stubs, node dots.
	for c = 1, n do
		local g    = cs[c]
		local lane = (c - 1) // 2
		if g == " " or covered[c] or CORNER[g] then
			-- nothing
		elseif SEGMENTS[g] then
			for _, kind in SEGMENTS[g] do
				if not (bare[c] and STUBS[kind]) then
					seg(c, kind, lane)
				end
			end
		else
			-- Node glyph: draw connector stubs and a dot.
			local above = rows[i - 1] and rows[i - 1].cells[c]
			local below = rows[i + 1] and rows[i + 1].cells[c]
			if DOWN[above] or is_node(above) then seg(c, "vu", lane) end
			if UP[below]   or is_node(below) then seg(c, "vd", lane) end
			local f    = row.flags or ""
			local look = if has(f, "c") then " arc-jj-conf"
				elseif has(f, "@") then " arc-jj-wc"
				elseif has(f, "i") then " arc-jj-imm"
				else ""
			seg(c, "dot" .. look, lane)
		end
	end

	-- Build cell spans.
	local kids = {}
	for c = 1, n do
		if segs[c] then
			table.insert(kids, ui.el("span", { class = "arc-jj-c arc-jj-x" .. (c - 1) }, segs[c]))
		end
	end
	return ui.el("div", { class = "arc-jj-g arc-jj-w" .. width }, kids)
end

-- change_menu: right-click menu for a change row.
local function change_menu(row)
	local id     = row.id
	local frozen = has(row.flags, "i")
	local function item(act, label, extra)
		local it = { id = "jj:" .. act .. "=" .. id, label = label }
		if extra then for k, v in extra do it[k] = v end end
		return it
	end
	local lock = if frozen then "Immutable — cannot rewrite" else false
	return {
		{ header = id },
		item("new",          "New change here"),
		item("edit",         "Edit this change",        { disabled = lock }),
		item("describe",     "Describe…",               { disabled = lock }),
		"-",
		item("squash",       "Squash into parent",      { disabled = lock }),
		item("split",        "Split…",                  { disabled = lock }),
		item("move",         "Move…",                   { disabled = lock,
			detail = "Then click the new parent; Alt-click inserts after it" }),
		item("rebase_trunk", "Rebase on trunk",         { disabled = lock }),
		item("duplicate",    "Duplicate"),
		item("revert",       "Revert (-B @)"),
		"-",
		item("push",         "Push (create bookmark)",  { disabled = lock }),
		"-",
		item("abandon",      "Abandon",                 { danger = true, disabled = lock }),
		item("abandon_tree", "Abandon with descendants", { danger = true, disabled = lock }),
	}
end

-- graph_row: one full row — glyph box, description, workspace/bookmark/tag badges, meta.
-- sel    = currently selected change id (shown with pick mark)
-- moving = change id being moved (shown with drop mark on others)
local function graph_row(rows, i, width, sel, moving)
	local row = rows[i]

	-- Graph-only rows (edge lines, elision).
	if not row.id or row.id == "" then
		local kids = { graph_box(rows, i, width) }
		if row.label then
			table.insert(kids, ui.text({ ui.span(row.label, "dim em") }))
		end
		return ui.el("div", {
			class = if row.label then "arc-jj-row" else "arc-jj-row arc-jj-thin",
			key   = "g" .. i,
		}, kids)
	end

	local flags = row.flags or ""

	-- Description text.
	local desc
	if row.desc ~= "" then
		desc = ui.text({ ui.span(row.desc, if has(flags, "@") then "strong" else nil) })
	else
		desc = ui.text({ ui.span(
			if has(flags, "e") then "(empty)" else "(no description)", "muted em") })
	end
	desc.p.truncate = "end"
	desc.p.grow     = 1
	desc.p.min      = { w = "14ch" }

	local kids = { graph_box(rows, i, width), desc }

	-- Workspace badges (accent).
	for w in (row.workspaces or ""):gmatch("%S+") do
		table.insert(kids, ui.badge(w .. "@", "accent"))
	end
	-- Bookmark badges (success).
	for b in (row.bookmarks or ""):gmatch("%S+") do
		table.insert(kids, ui.badge(b, "success"))
	end
	-- Tag badges (info).
	for t in (row.tags or ""):gmatch("%S+") do
		table.insert(kids, ui.badge(t, "info"))
	end
	-- Conflict badge (error).
	if has(flags, "c") then
		table.insert(kids, ui.badge("conflict", "error"))
	end

	-- Meta: id + author + ago.
	local meta = ui.text({
		ui.span(row.id, "mono"),
		ui.span(
			"  " .. (if row.author ~= "" then row.author .. " · " else "") .. (row.ago or ""),
			"dim"),
	})
	meta.p.truncate = "end"
	meta.p.shrink   = 6
	table.insert(kids, meta)

	-- ponytail: row key includes index to handle divergent changes with repeated ids.
	return ui.el("div", {
		class   = if has(flags, "i") then "arc-jj-row arc-jj-frozen" else "arc-jj-row",
		key     = row.id .. ":" .. tostring(i),
		title   = row.commit,
		role    = "arc.jj.row",
		actions = {
			click    = "jj:sel="   .. row.id,
			dblclick = "jj:edit="  .. row.id,
			menu     = change_menu(row),
		},
		mark = if moving == row.id then "drop"
			elseif sel == row.id then "pick"
			else nil,
	}, kids)
end

return { graph_box = graph_box, graph_row = graph_row }
