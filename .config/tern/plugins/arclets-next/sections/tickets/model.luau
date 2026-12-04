--!nonstrict
-- Tickets section: model function — reads Linear and Jira my-issues caches.
local tickets = require("../../services/tickets")

local M = {}

function M.model(_cx, _ctx)
	local linearVal, linearSt = tickets.getLinearIssues()
	local jiraVal,   jiraSt   = tickets.getJiraIssues()

	-- "connected" derived from cache state, not the token table (which is only
	-- populated after at least one fetch in this window run).
	-- • If we have data, or are loading, or got any error except "no Linear token" → connected.
	-- • "no Linear token" from the run callback is the definitive not-connected signal.
	local linearConnected = linearVal ~= nil
		or linearSt.loading == true
		or (linearSt.err ~= nil and linearSt.err ~= "no Linear token")

	return {
		linear = {
			issues  = linearVal and linearVal.issues,
			loading = linearSt.loading,
			err     = linearSt.err,
		},
		jira = {
			issues  = jiraVal and jiraVal.issues,
			loading = jiraSt.loading,
			err     = jiraSt.err,
		},
		linear_connected = linearConnected,
		jira_connected   = tickets.jiraConnected(),
	}
end

return M
