--!nonstrict
-- Tickets section: pure render of Linear and Jira my-issues.
-- header(data) → arc.header row for draw.luau above the section bar.
-- render(data) → content nodes below the section bar.

local ui     = tern.ui
local shared = require("../../sections/shared")
local V      = {}

-- ago() lives in sections/shared.luau
local function ago(iso) return shared.ago(iso) end

local function countOf(model)
	local n = 0
	if model and model.linear and model.linear.issues then n = n + #model.linear.issues end
	if model and model.jira   and model.jira.issues   then n = n + #model.jira.issues   end
	return n
end

-- ── header ────────────────────────────────────────────────────────────────────────

function V.header(model)
	local count = model and countOf(model) or 0
	local titleNode = ui.node("text", { key = "title", text = "TICKETS", tone = "muted", grow = 1 })

	local children = { titleNode }
	if count > 0 then
		table.insert(children, ui.text({ ui.span(tostring(count), "accent") }))
	end
	table.insert(children, ui.node("icon", { key = "refresh", name = "repeat", tone = "muted",
		title = "Refresh tickets", aria = "Refresh", actions = { click = "tickets:refresh" } }))

	return ui.node("row", { key = "header", role = "arc.header" }, children)
end

-- ── helpers ───────────────────────────────────────────────────────────────────────

local function issueRow(key, id, title, state, updatedAt, url)
	local titleNode = ui.text({ ui.span(title or "", nil) })
	titleNode.p.grow     = 1
	titleNode.p.truncate = "end"
	return ui.node("row", { key = key, role = "arc.tk.row",
		actions = { click = "tickets:open=" .. (url or "") } }, {
		ui.text({ ui.span(id or "", "accent") }),
		titleNode,
		ui.text({ ui.span(state or "", "muted") }),
		ui.text({ ui.span(ago(updatedAt), "muted") }),
	})
end

local function sourceHeader(key, label)
	local t = ui.text({ ui.span(label, nil) })
	t.p.key  = key
	t.p.role = "arc.tk.source"
	return t
end

local function noteText(key, text)
	local t = ui.text({ ui.span(text, "muted") })
	t.p.key  = key
	t.p.role = "arc.note"
	return t
end

local function tokenRejected(nodes, keyPrefix, message, reconnectAct)
	table.insert(nodes, noteText(keyPrefix .. "rej", message))
	table.insert(nodes, ui.node("row", { key = keyPrefix .. "btn", role = "arc.note" }, {
		ui.button("Reconnect…", { size = "sm", actions = { click = "tickets:" .. reconnectAct } }),
	}))
end

-- ── render ────────────────────────────────────────────────────────────────────────

function V.render(model)
	local nodes = {}

	if not model.linear_connected and not model.jira_connected then
		table.insert(nodes, noteText("empty", "Not connected to Jira or Linear."))
		table.insert(nodes, ui.node("row", { key = "btns", role = "arc.note" }, {
			ui.button("Connect Jira…",   { size = "sm", actions = { click = "tickets:connect_jira"   } }),
			ui.button("Connect Linear…", { size = "sm", actions = { click = "tickets:connect_linear" } }),
		}))
		return nodes
	end

	if model.linear_connected then
		table.insert(nodes, sourceHeader("lhdr", "LINEAR"))
		if model.linear.err == "linear-token-rejected" then
			tokenRejected(nodes, "l", "Linear token rejected.", "connect_linear")
		elseif model.linear.err and model.linear.err ~= "no Linear token" then
			table.insert(nodes, noteText("lerr", model.linear.err))
		elseif model.linear.issues then
			if #model.linear.issues == 0 then
				table.insert(nodes, noteText("lnone", "No open issues assigned to you."))
			end
			for i, issue in model.linear.issues do
				local state = issue.state and issue.state.name or ""
				table.insert(nodes, issueRow("l" .. i, issue.identifier, issue.title, state, issue.updatedAt, issue.url))
			end
		elseif model.linear.loading then
			table.insert(nodes, noteText("lload", "Loading…"))
		end
	end

	if model.jira_connected then
		table.insert(nodes, sourceHeader("jhdr", "JIRA"))
		if model.jira.err == "jira-token-rejected" then
			tokenRejected(nodes, "j", "Jira token rejected.", "connect_jira")
		elseif model.jira.err and model.jira.err ~= "Jira not connected" then
			table.insert(nodes, noteText("jerr", model.jira.err))
		elseif model.jira.issues then
			if #model.jira.issues == 0 then
				table.insert(nodes, noteText("jnone", "No open issues assigned to you."))
			end
			for i, issue in model.jira.issues do
				table.insert(nodes, issueRow("j" .. i, issue.key, issue.summary, issue.status, issue.updated, issue.url))
			end
		elseif model.jira.loading then
			table.insert(nodes, noteText("jload", "Loading…"))
		end
	end

	return nodes
end

return V
