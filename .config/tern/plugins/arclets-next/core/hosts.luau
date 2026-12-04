--!nonstrict
-- Host ↔ Machine binding helpers.
-- Pure functions; cx is always passed in, never captured.
-- Arclet-alias convention (arclet_<name>.ssh) lives in remote/providers/arclet.luau.

local H = {}

-- Return the first connected host whose name equals `al`, or nil.
function H.find(cx, al)
	for _, h in cx.hosts:list() do
		if h.kind == "remote" and h.state == "connected" and h.name == al then return h end
	end
	return nil
end

-- True if any host entry (connected or saved) has name == al.
function H.saved(cx, al)
	for _, h in cx.hosts:list() do
		if h.kind == "remote" and h.name == al then return true end
	end
	return false
end

-- Disconnect all stale (not keepId, not connected) entries for alias al.
function H.forgetStale(cx, keepId, al)
	for _, h in cx.hosts:list() do
		if h.kind == "remote" and h.name == al and h.id ~= keepId and h.state ~= "connected" then
			pcall(cx.hosts.disconnect, cx.hosts, h.id)
		end
	end
end

-- Switch to hostId then call fn(c) in a fresh timer(250) callback.
-- The callback receives its own cx — never use the caller's cx inside fn.
-- Matches the pattern used by Workspaces openWorkspace and PR Guide.
function H.switchThen(cx, hostId, fn)
	pcall(function() cx.hosts:switch(hostId) end)
	tern.timer(250, function(c)
		if not c then return end
		fn(c)
	end)
end

return H
