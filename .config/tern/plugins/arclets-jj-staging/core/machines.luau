--!strict
-- Machine descriptors: local Mac or a remote SSH host.
-- M.localMachine()            -> Machine (id = "local")
-- M.ofHost(cx, hostId)        -> Machine?
-- M.ofSession(cx, sessionId)  -> (Machine?, string?)  machine + folder
--
-- sessionFolder uses the same layout-tree traversal as ws.luau (leaves of
-- cx.session:layout(tabId).root), iterating each tab in session order, taking
-- the first pane with a non-empty cwd.  Canvas panes (the sidebar) have no cwd
-- so they are naturally skipped by the `p.cwd ~= ""` guard.

local M = {}

export type Machine = {
	id:    string,           -- "local" or the SSH alias (e.g. "arca.ssh")
	kind:  "local" | "ssh",
	alias: string?,          -- SSH alias; nil for local
	label: string,           -- human label ("this Mac" or short arclet name)
}

function M.localMachine(): Machine
	return { id = "local", kind = "local", alias = nil, label = "this Mac" }
end

function M.ofHost(cx: any, hostId: any): Machine?
	for _, h in cx.hosts:list() do
		if h.id == hostId then
			if h.kind ~= "remote" then return M.localMachine() end
			local alias: string = h.name
			local label = alias:match("^arclet_([a-z0-9%-]+)%.ssh$") or alias
			return { id = alias, kind = "ssh", alias = alias, label = label }
		end
	end
	return nil
end

local HOME = tern.getenv("HOME") or "/"

-- Flattens a layout tree into its leaf pane ids, left-to-right / top-to-bottom.
-- This is the same helper ws.luau uses internally.
local function leaves(tree: any, out: { any }?): { any }
	out = out or {}
	if not tree then return out :: { any } end
	if tree.pane then table.insert(out :: { any }, tree.pane); return out :: { any } end
	leaves(tree[1], out)
	leaves(tree[2], out)
	return out :: { any }
end

-- Returns the first non-empty cwd across all panes of the session, using the
-- layout tree so the order matches what the user sees.  Exported so ws.luau can
-- share it instead of duplicating the logic.
function M.sessionFolder(cx: any, sessionId: any): string
	local s: any = nil
	for _, ses in cx.session:sessions() do
		if ses.id == sessionId then s = ses; break end
	end
	if not s then return HOME end
	for _, tabId in (s.tabs or {}) do
		local layout = cx.session:layout(tabId)
		for _, pid in leaves(layout and layout.root) do
			local p = cx.session:pane(pid)
			if p and p.cwd and p.cwd ~= "" then return p.cwd end
		end
	end
	return HOME
end

function M.ofSession(cx: any, sessionId: any): (Machine?, string?)
	local hostId: any = nil
	for _, s in cx.sessions:list() do
		if s.id == sessionId then hostId = s.host; break end
	end
	local machine = if hostId then M.ofHost(cx, hostId) else M.localMachine()
	local folder = M.sessionFolder(cx, sessionId)
	return machine, folder
end

return M
