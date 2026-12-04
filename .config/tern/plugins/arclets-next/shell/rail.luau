--!nonstrict
-- Sidebar rail: places and maintains the full-height left column at SHARE.
-- Exports: R.follow(cx), R.ours(cx) -> (set, byTab), R.firstContent, R.shownTab,
--          R.wantPanel (boolean), R.setWantPanel(v), R.leaves.
-- Follows the Kai (github.com/Yupmoh/tern-plugins, MIT) placement pattern.

local R = {}

local PLUGIN = tern.plugin.id
local TITLE  = "Arclets"
local ABOUT  = "Workspaces and Arclets sidebar. Clicks switch sessions, tabs and panes, reorder and move them, and start, stop and set up Arclets as Tern hosts."
local SHARE  = 0.18
local PENDING_MS = 10000

local pending  = {}   -- pane -> { at, tab }
local openedAt = {}   -- tab  -> tern.now() at our last open there
local rendered = {}   -- pane -> last rendered data signature
local rebuilding = {}
local placed = {}

R.wantPanel = tern.kv.get("panel-open") ~= false

function R.setWantPanel(v)
	R.wantPanel = v
	tern.kv.set("panel-open", v)
end

-- ---- Helpers shared with draw.luau -----------------------------------------

local function leaves(tree, out)
	out = out or {}
	if not tree then return out end
	if tree.pane then table.insert(out, tree.pane) return out end
	leaves(tree[1], out)
	leaves(tree[2], out)
	return out
end

R.leaves = leaves

local problem = nil
local reportFn = function(_cx, _err) end
function R.setReport(fn) reportFn = fn end
local function report(cx, text)
	problem = tostring(text)
	tern.log.warn(PLUGIN .. ": " .. problem)
	pcall(function() cx:toast("error", tern.plugin.name, if #problem <= 80 then problem else "See Tern's log for details.") end)
	reportFn(cx, problem)
end

-- ---- ours ------------------------------------------------------------------

function R.ours(cx)
	local set, byTab = {}, {}
	for _, c in cx.canvas:list() do
		local info = c.owner == PLUGIN and cx.session:pane(c.pane)
		if info and (info.floating or c.title == "Workspaces" or c.title == "Arclets input") then
			cx.layout:close(c.pane)
			rendered[c.pane] = nil
		elseif c.owner == PLUGIN and c.title == TITLE then
			pending[c.pane] = nil
			set[c.pane] = true
			local tab = cx.session:tab_of(c.pane)
			if tab and not byTab[tab] then
				byTab[tab] = c.pane
			elseif tab then
				cx.layout:close(c.pane)
				rendered[c.pane] = nil
			end
		end
	end
	for pane, p in pending do
		if tern.now() - p.at > PENDING_MS then
			pending[pane] = nil
		else
			set[pane] = true
			local tab = cx.session:tab_of(pane) or p.tab
			byTab[tab] = byTab[tab] or pane
		end
	end
	return set, byTab
end

function R.shownTab(cx)
	local focused = cx.session:focused()
	return focused and cx.session:tab_of(focused)
end

function R.firstContent(cx, tab, own)
	local layout = cx.session:layout(tab)
	for _, p in leaves(layout and layout.root) do
		if not own[p] then return p end
	end
	return nil
end

-- ---- rendered cache (for draw.luau) ----------------------------------------

function R.getRendered(pane) return rendered[pane] end
function R.setRendered(pane, sig) rendered[pane] = sig end
function R.clearRendered(pane) rendered[pane] = nil end

-- ---- Rail placement --------------------------------------------------------

local function railShare(cx, tab, pane)
	local layout = cx.session:layout(tab)
	local root = layout and layout.root
	if root and root.split == "right" and root[1] and root[1].pane == pane then return root.ratio end
	return nil
end

local function steer(cx, leaf, dir, want, measure, sign)
	sign = sign or 1
	local r = measure()
	if not (want and r and leaf) then return end
	local step = math.floor((want - r) * 150 + 0.5)
	for _ = 1, 8 do
		if math.abs(r - want) < 0.006 or step == 0 then return end
		if not cx.layout:resize(leaf, dir, sign * step) then return end
		local after = measure()
		if not after or after == r then return end
		step = math.floor((want - after) * step / (after - r) + 0.5)
		r = after
	end
end

local function firstLeaf(tree) return leaves(tree)[1] end
local function lastLeaf(tree)
	while tree and not tree.pane do tree = tree[2] end
	return tree and tree.pane
end

local function prune(tree, skip)
	if not tree then return nil end
	if tree.pane then return if tree.pane == skip then nil else tree end
	local a, b = prune(tree[1], skip), prune(tree[2], skip)
	if a and b then return { split = tree.split, ratio = tree.ratio, a, b } end
	return a or b
end

local function expand(cx, node)
	if not node or node.pane then return end
	cx.layout:move(firstLeaf(node[2]), firstLeaf(node[1]), node.split, { focus = false })
	expand(cx, node[1])
	expand(cx, node[2])
end

local function nodeAt(tree, path)
	for _, i in path do tree = tree and tree[i] end
	return tree
end

local function restoreRatios(cx, tab, node, path)
	if not node or node.pane then return end
	local function measure()
		local layout = cx.session:layout(tab)
		local now = layout and nodeAt(layout.root, path)
		return now and not now.pane and now.ratio or nil
	end
	steer(cx, lastLeaf(node[1]), node.split, node.ratio, measure)
	local r = measure()
	if r and node.ratio and math.abs(r - node.ratio) > 0.01 then
		steer(cx, firstLeaf(node[2]), if node.split == "right" then "left" else "up", node.ratio, measure, -1)
	end
	local first, second = table.clone(path), table.clone(path)
	table.insert(first, 1)
	table.insert(second, 2)
	restoreRatios(cx, tab, node[1], first)
	restoreRatios(cx, tab, node[2], second)
end

local function rebuild(cx, tab, pane)
	if R.shownTab(cx) ~= tab then return nil end
	local layout = cx.session:layout(tab)
	local tree = layout and prune(layout.root, pane)
	if not tree then return nil end
	local list = leaves(tree)
	local session
	for _, info in cx.session:tabs() do
		if info.id == tab then session = info.session end
	end
	if #list > 1 then
		local scratch = cx.layout:move_to_new_tab(list[2], session, { focus = false })
		if not scratch then return nil end
		for i = 3, #list do cx.layout:move_to_tab(list[i], scratch, { focus = false }) end
	end
	cx.layout:close(pane)
	rendered[pane], pending[pane] = nil, nil
	local opened, err = cx.canvas:open({
		title = TITLE, about = ABOUT, focus = false, target = list[1], dir = "left", ratio = SHARE,
		view = tern.ui.col({ tern.ui.text({ tern.ui.span("Loading…", "muted") }) }),
	})
	if opened then
		pending[opened], openedAt[tab] = { at = tern.now(), tab = tab }, tern.now()
	else
		report(cx, err or "Could not open the sidebar")
	end
	expand(cx, tree)
	if layout.focus and layout.focus ~= pane and cx.session:pane(layout.focus) then cx.layout:focus(layout.focus) end
	return tree
end

local function ensureRail(cx, tab, pane)
	if rebuilding[tab] then return false end
	local r = railShare(cx, tab, pane)
	if r and math.abs(r - SHARE) < 0.0005 then placed[tab] = true; return true end
	if r and placed[tab] then
		if math.abs(r - SHARE) > 0.006 then
			steer(cx, pane, "right", SHARE, function() return railShare(cx, tab, pane) end)
		end
		return true
	end
	rebuilding[tab] = true
	tern.timer(0, function(c)
		if not c then rebuilding[tab] = nil; return end
		local ok, tree = pcall(rebuild, c, tab, pane)
		if not ok then report(c, tree) end
		tern.timer(0, function(c2)
			rebuilding[tab] = nil
			if ok and tree then placed[tab] = true end
			if c2 and ok and tree then pcall(restoreRatios, c2, tab, tree, { 2 }) end
		end)
	end)
	return false
end

-- ---- follow ----------------------------------------------------------------

function R.follow(cx)
	local own, byTab = R.ours(cx)
	for tab, pane in byTab do
		if not R.firstContent(cx, tab, own) and not rebuilding[tab] then
			cx.layout:close(pane)
			rendered[pane] = nil
		end
	end
	if not R.wantPanel then return end
	local tab = R.shownTab(cx)
	if not tab then return end
	if own[cx.session:focused() or -1] then
		local content = R.firstContent(cx, tab, own)
		if content then cx.layout:focus(content) end
	end
	local pane = byTab[tab]
	if pane then ensureRail(cx, tab, pane); return end
	if openedAt[tab] and tern.now() - openedAt[tab] < PENDING_MS then return end
	local target = R.firstContent(cx, tab, own)
	if not target then return end
	openedAt[tab] = tern.now()
	local opened, err = cx.canvas:open({
		title = TITLE, about = ABOUT, focus = false, target = target, dir = "left", ratio = SHARE,
		view = tern.ui.col({ tern.ui.text({ tern.ui.span("Loading…", "muted") }) }),
	})
	if opened then pending[opened] = { at = tern.now(), tab = tab } else report(cx, err or "Could not open the sidebar") end
end

return R
