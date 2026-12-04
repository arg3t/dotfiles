--!strict
-- Machine descriptors: local Mac or a remote SSH host.
-- M.localMachine()            -> Machine (id = "local")
-- M.ofHost(cx, hostId)        -> Machine?
-- M.ofSession(cx, sessionId)  -> (Machine?, string?)  machine + folder
--
-- sessionFolder walks cx.session:layout(tabId).root (integer-keyed split tree:
-- {split,ratio,[1]=left,[2]=right} or {pane=N} for leaves) and returns the first
-- non-empty cwd found in a non-canvas pane.  Canvas panes inherit the cwd of the
-- context where they were opened (the session's starting directory), NOT the
-- current terminal cwd, so they must be excluded via cx.canvas:list().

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
-- Layout tree shape (from empirical logging): integer-keyed split nodes
-- {split="right"|"down", ratio=R, [1]=sub, [2]=sub} and leaf nodes {pane=N}.
local function leaves(tree: any, out: { any }?): { any }
	out = out or {}
	if not tree then return out :: { any } end
	if tree.pane then table.insert(out :: { any }, tree.pane); return out :: { any } end
	leaves(tree[1], out)
	leaves(tree[2], out)
	return out :: { any }
end

-- Returns the first non-empty cwd across all non-canvas panes of the session,
-- using the layout tree so order matches what the user sees.
function M.sessionFolder(cx: any, sessionId: any): string
	-- Build a set of canvas pane ids to skip.  Canvas panes have the cwd of the
	-- session at the time they were opened (not the current terminal cwd).
	local canvasPanes: { [any]: boolean } = {}
	for _, info in cx.canvas:list() do canvasPanes[info.pane] = true end

	local s: any = nil
	for _, ses in cx.session:sessions() do
		if ses.id == sessionId then s = ses; break end
	end
	if not s then return HOME end
	for _, tabId in (s.tabs or {}) do
		local layout = cx.session:layout(tabId)
		for _, pid in leaves(layout and layout.root) do
			if not canvasPanes[pid] then
				local p = cx.session:pane(pid)
				if p and p.cwd and p.cwd ~= "" then return p.cwd end
			end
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
