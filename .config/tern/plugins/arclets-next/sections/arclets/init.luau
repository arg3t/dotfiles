--!nonstrict
-- Arclets section: Section contract + window.luau exports.
-- No top-level requires: window.luau passes model/view/actions via build().

local function build(model, view, actions)
	local section = {
		id       = "arclets",
		title    = "Arclets",
		icon     = "server",
		model    = model.model,
		render   = view.render,
		action   = actions.action,
		header   = view.header,
		activate = function(cx, ctx) model.setSection("arclets") end,
	}
	-- Extra exports used by window.luau and the plugin coordinator.
	section.nameSessions = model.nameSessions
	section.autostart    = model.autostart
	section.setSection   = model.setSection
	section.section      = model.section
	section.newArclet    = actions.newArclet
	section.startAll     = actions.startAll
	section.init         = model.init  -- window.luau calls init(hooks) to wire redraw/later
	return section
end

return { build = build }
