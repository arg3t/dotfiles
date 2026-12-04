--!nonstrict
-- Shared UI helpers used by multiple sections.
-- Loaded via require("../../sections/shared") from any sections/X/ file.

local ui = tern.ui
local M  = {}

-- Returns a hover quick-action icon button (role="arc.btn").
-- base.css hides it (width=0, opacity=0) and reveals it when the parent row is hovered.
-- sectionId: the section prefix for the action (e.g. "workspaces", "github").
function M.quick(sectionId, key, icon, action, title)
	return ui.node("icon", {
		key  = key, name = icon, role = "arc.btn",
		title = title, aria = title,
		actions = { click = sectionId .. ":" .. action },
	})
end

-- Format an ISO 8601 timestamp as a human-readable age ("now", "5m", "3h", "2d", "1mo").
function M.ago(iso)
	if not iso or iso == "" then return "" end
	local y, mo, d, h, mi, s = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d*)")
	if not y then return iso:sub(1, 10) or "" end
	y, mo, d, h, mi, s = tonumber(y), tonumber(mo), tonumber(d), tonumber(h), tonumber(mi), tonumber(s) or 0
	local mdays = {31,28,31,30,31,30,31,31,30,31,30,31}
	local days = (y - 1970) * 365 + math.floor((y - 1969) / 4)
	for i = 1, mo - 1 do days = days + (mdays[i] or 30) end
	days = days + d - 1
	local epochSec = days * 86400 + h * 3600 + mi * 60 + s
	local diffSec  = math.max(0, math.floor(tern.now() / 1000) - epochSec)
	if diffSec < 60        then return "now"
	elseif diffSec < 3600  then return math.floor(diffSec / 60) .. "m"
	elseif diffSec < 86400 then return math.floor(diffSec / 3600) .. "h"
	elseif diffSec < 86400 * 30 then return math.floor(diffSec / 86400) .. "d"
	else return math.floor(diffSec / (86400 * 30)) .. "mo" end
end

return M
