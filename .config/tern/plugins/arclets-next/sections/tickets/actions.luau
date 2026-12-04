--!nonstrict
-- Tickets section: action handler. Act arrives without the "tickets:" prefix.
local tickets = require("../../services/tickets")

local A = {}

function A.action(cx, act, value, _ev, _ctx)
	if act == "refresh" then
		tickets.refreshIssues()
		return true
	elseif act == "open" then
		if value and value ~= "" then pcall(function() cx:open(value) end) end
		return true
	elseif act == "connect_jira" then
		tickets.setupJira(cx)
		return true
	elseif act == "connect_linear" then
		tickets.setupLinear(cx)
		return true
	end
	return false
end

return A
