--!nonstrict
-- Draw loop: model → render → canvas:set.  A draw is two callbacks (each ≤50 ms):
-- the model runs first (signature check), then view+canvas:set in the next timer(0).
-- D.redraw()            -- schedule a draw (via timer, for event-driven redraws)
-- D.draw(cx)            -- immediate draw (called directly in followAndDraw for fast response)
-- D.init(rail, router, wsSect, arcletsSect) -- wire up once

local D = {}

local rail   -- shell/rail.luau
local router -- shell/router.luau
local wsSect    -- sections/workspaces (for model, modelLight, header)
local arcSect   -- sections/arclets    (for nameSessions, header)

local problem = nil
local function report(cx, text)
	problem = tostring(text)
	tern.log.warn("arclets: " .. problem)
	pcall(function() cx:toast("error", "Arclets", if #problem <= 80 then problem else "See Tern's log for details.") end)
end

function D.init(r, rt, ws, arc)
	rail = r; router = rt; wsSect = ws; arcSect = arc
end

-- ---- Model -----------------------------------------------------------------

local function buildModel(cx)
	local sectionId = router.currentSection()
	local ctx = router.buildCtx(cx, (rail.ours(cx)))
	pcall(arcSect.nameSessions, cx)

	-- When Workspaces is shown, run the full model (renders session list).
	-- For all other sections, use the fast model (O(agents), updates W.waiting only)
	-- to avoid exceeding the 50 ms timer budget on large workspaces (100+ sessions).
	local wsData
	if sectionId == "workspaces" then
		wsData = wsSect.model(cx, ctx)
	else
		pcall(wsSect.modelLight, cx)
		-- wsData stays nil; renderView only needs it for the Workspaces section.
	end

	-- Active section model (workspaces already ran when active).
	local activeData = wsData
	if sectionId ~= "workspaces" then
		for _, s in router.sections() do
			if s.id == sectionId then
				local ok, d = pcall(s.model, cx, ctx)
				if ok then activeData = d end
				break
			end
		end
	end
	return { section = sectionId, ws = wsData, active = activeData, ctx = ctx }
end

-- ---- Signature -------------------------------------------------------------
-- tern.json.encode is the exact, lossless signature (0.1–0.2 ms, not the budget
-- problem).  modelSig was a lossy hash that missed same-count changes (rebase,
-- describe, tab/branch/agent-state, PR title/state, etc.) — reverted.
-- The budget wins come from modelLight (non-ws tabs) and direct draw in followAndDraw.

-- ---- Render ----------------------------------------------------------------

local function renderView(data)
	local children = {}
	local sectionId = data.section
	local activeSect = wsSect  -- default to workspaces
	for _, s in router.sections() do
		if s.id == sectionId then activeSect = s; break end
	end
	if activeSect.header then
		table.insert(children, activeSect.header(data.active))
	end
	table.insert(children, router.sectionBar(sectionId))
	for _, n in activeSect.render(data.active) do table.insert(children, n) end
	return tern.ui.node("col", { key = "s", role = "arc.root" }, children)
end

-- ---- Draw loop -------------------------------------------------------------

local pendingDraw = nil

function D.draw(cx)
	local _, byTab = rail.ours(cx)
	local tab = rail.shownTab(cx)
	local pane = tab and byTab[tab]
	if not pane then return end
	local data = buildModel(cx)
	local signature = tern.json.encode(data)
	if rail.getRendered(pane) == signature then return end
	local first = pendingDraw == nil
	pendingDraw = { pane = pane, data = data, signature = signature }
	if not first then return end
	tern.timer(0, function(c)
		local job = pendingDraw
		pendingDraw = nil
		if not c or not job then return end
		local ok, err = pcall(function()
			c.canvas:set(job.pane, { view = renderView(job.data) })
			rail.setRendered(job.pane, job.signature)
		end)
		if not ok and not tostring(err):find("not a canvas", 1, true) and problem ~= tostring(err) then
			report(c, err)
		end
	end)
end

local drawQueued = false
function D.redraw()
	if drawQueued then return end
	drawQueued = true
	tern.timer(0, function(cx)
		drawQueued = false
		if not cx then return end
		local ok, err = pcall(D.draw, cx)
		if not ok and problem ~= tostring(err) then report(cx, err) end
	end)
end

return D
