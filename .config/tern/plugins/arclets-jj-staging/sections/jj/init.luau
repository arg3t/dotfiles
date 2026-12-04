--!nonstrict
-- sections/jj/init.luau: returns the section contract consumed by the arclets framework.
-- The framework calls model(cx,ctx) to build a JSON-encodable snapshot, render(data) to
-- produce nodes, action(cx,act,value,ev,ctx) for all canvas events, and activate(cx,ctx)
-- whenever this section's tab is shown or the session switches.

local Mod  = require("./sections/jj/model")
local View = require("./sections/jj/view")
local Act  = require("./sections/jj/actions")
local JJ   = require("./services/jj")

return {
	id     = "jj",
	title  = "jj",
	icon   = "branch",

	-- model: reads C.get + tern.kv; returns JSON-encodable data; must be fast.
	model = Mod.model,

	-- render: pure; takes model data; returns flat array of nodes for the section body.
	render = View.render,

	-- action: called for sidebar clicks and for canvas_action events from the "jj diff" canvas.
	-- Returns true when the event was consumed.
	action = Act.action,

	-- activate: called when the user switches to this section's tab or switches sessions.
	-- Snapshots the working copy then invalidates all cached jj data so the next model
	-- call fetches fresh data. Polls NEVER snapshot; only activate and mutations do.
	activate = function(cx, ctx)
		if not ctx or not ctx.machine or not ctx.folder then return end
		local m, folder = ctx.machine, ctx.folder
		JJ.snapshot(m, folder, function()
			JJ.invalidate(m, folder)
		end)
	end,
}
