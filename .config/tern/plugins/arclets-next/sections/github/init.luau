--!nonstrict
-- GitHub section: build() factory wired by window.luau.
-- No top-level requires; all deps arrive via parameters.
local function build(model, view, actions, svc)
	return {
		id     = "github",
		title  = "GitHub",
		icon   = "eye",
		model  = model.model,
		render = view.render,

		header = view.header,
		action = actions.action,
		svc    = svc,
	}
end

return { build = build }
