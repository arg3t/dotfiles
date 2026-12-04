--!nonstrict
-- Workspaces section: Section contract + window.luau exports.
-- No top-level requires: window.luau passes model/view/actions via build().
-- This avoids fixture-harness path-resolution quirks with init.luau files.

local function build(model, view, actions)
	local S = {
		id      = "workspaces",
		title   = "Workspaces",
		icon    = "users",
		model   = model.model,
		render  = view.render,
		action  = actions.action,
		-- header() is called by the draw shell, not part of the core Section contract.
		header  = view.header,
	}
	-- Extra exports for window.luau / shell/ to call directly.
	S.init          = model.init
	S.gotoIndex     = model.gotoIndex
	S.attention     = model.attention
	S.refreshAll    = model.refreshAll
	S.createWorkspace = model.createWorkspace
	S.findRow       = model.findRow
	S.sessionNames  = model.sessionNames
	S.row           = model.row
	S.agentFor      = model.agentFor
	S.leaves        = model.leaves
	S.waiting       = 0  -- updated by model.model each draw; read as W.waiting
	-- Callback so window.luau can read the live counter:
	S.getWaiting    = function() return model.waiting end
	return S
end

return { build = build }
