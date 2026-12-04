--!nonstrict
-- jj section: Section contract.
-- No top-level requires: window.luau passes model/view/actions/jj via build().

local function build(model, view, actions, jj)
	return {
		id     = "jj",
		title  = "jj",
		icon   = "branch",

		model  = model.model,
		render = view.render,

		header = view.header,
		action = actions.action,

		-- activate: snapshots the working copy then invalidates cached jj data.
		-- Polls NEVER snapshot; only activate and mutations do.
		activate = function(cx, ctx)
			if not ctx or not ctx.machine or not ctx.folder then return end
			-- Skip snapshot when vcs-probe has confirmed this is not a jj repo.
			if ctx.probe and ctx.probe.vcs ~= "jj" then return end
			local m, folder = ctx.machine, ctx.folder
			jj.snapshot(m, folder, function()
				jj.invalidate(m, folder)
			end)
		end,
	}
end

return { build = build }
