--!nonstrict
-- jj service: cache kind definitions, output parsing, and command helpers.
-- All jj runs go through E.run, which resolves PATH via the machine's login shell (local)
-- or an SSH multiplexed connection (remote). Never raises; never snapshots the working copy
-- except when JJ.snapshot is called explicitly.

local E = require("../core/exec")
local C = require("../core/cache")

local JJ = {}

local RS, US = "\x1e", "\x1f"
JJ.RS, JJ.US = RS, US
JJ.MAX_DIFF = 200000

-- jj log template: RS-prefixed fields per change, one line each.
local TEMPLATE = '"\\x1e" ++ change_id.shortest(8) ++ "\\x1f" ++ commit_id.short(8) ++ "\\x1f"'
	.. ' ++ description.first_line() ++ "\\x1f" ++ author.email().local() ++ "\\x1f"'
	.. ' ++ bookmarks.join(" ")'
	.. ' ++ "\\x1f" ++ if(current_working_copy, "@") ++ if(conflict, "c") ++ if(empty, "e") ++ if(immutable, "i")'
	.. ' ++ "\\x1f" ++ committer.timestamp().ago()'
	.. ' ++ "\\x1f" ++ tags.join(" ")'
	.. ' ++ "\\x1f" ++ working_copies.map(|w| w.name()).join(" ") ++ "\\n"'

-- Glyph set for graph-only detection (everything that is NOT a node glyph).
local GRAPH_GLYPHS = {
	["│"]=true, ["─"]=true, ["├"]=true, ["┤"]=true, ["┼"]=true,
	["┬"]=true, ["┴"]=true, ["╮"]=true, ["╭"]=true, ["╯"]=true, ["╰"]=true,
	["~"]=true, [" "]=true,
}

-- Split a graph prefix string into per-cell glyphs (trailing spaces dropped).
-- On graph-only lines (no RS marker), text after the glyph area becomes `label`.
local function cells(prefix, graph_only)
	local out, label = {}, nil
	for _, code in utf8.codes(prefix) do
		local g = utf8.char(code)
		if graph_only and label == nil and not GRAPH_GLYPHS[g] then
			label = ""
		end
		if label ~= nil then
			label = label .. g
		else
			table.insert(out, g)
		end
	end
	while out[#out] == " " do table.remove(out) end
	return out, label
end

-- parse(out) → rows[]; each row is either a change row (with .id) or a graph-only row.
function JJ.parse(out)
	local rows = {}
	for line in (out .. "\n"):gmatch("([^\n]*)\n") do
		local at = line:find(RS, 1, true)
		if at then
			-- Change row: split fields on US
			local f = {}
			for part in (line:sub(at + 1) .. US):gmatch("(.-)" .. US) do
				table.insert(f, part)
			end
			table.insert(rows, {
				cells     = cells(line:sub(1, at - 1), false),
				id        = f[1] or "",
				commit    = f[2] or "",
				desc      = f[3] or "",
				author    = f[4] or "",
				bookmarks = f[5] or "",
				flags     = f[6] or "",
				ago       = f[7] or "",
				tags      = f[8] or "",
				workspaces= f[9] or "",
			})
		else
			-- Graph-only row (edge, elision, empty)
			local cs, lbl = cells(line, true)
			table.insert(rows, { cells = cs, label = lbl })
		end
	end
	-- Drop a trailing empty row from the final newline
	if rows[#rows] and #rows[#rows].cells == 0 and not rows[#rows].id then
		table.remove(rows)
	end
	return rows
end

-- parse_summary(text) → files[]; each file has .status, .shown, .path (rename → right side).
function JJ.parse_summary(text)
	local files = {}
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		local status, shown = line:match("^(%u) (.+)$")
		if status then
			-- Rename/copy `{a => b}` → keep the destination
			local path = shown:gsub("{(.-) => (.-)}", "%2"):gsub("//", "/")
			table.insert(files, { status = status, shown = shown, path = path })
		end
	end
	return files
end

-- Standard jj argv: adds --no-pager --color never before the caller's args.
function JJ.argv(args)
	local out = { "jj", "--no-pager", "--color", "never" }
	for _, a in args do table.insert(out, a) end
	return out
end

-- fileset(path) → jj file:"…" literal with backslash/quote escaped.
function JJ.fileset(path)
	return 'file:"' .. path:gsub('[\\"]', function(c) return "\\" .. c end) .. '"'
end

-- ── Cache kinds ────────────────────────────────────────────────────────────────

-- jj.op: last operation id, 3 s TTL, cheap poll to detect repo changes.
C.define("jj.op", {
	ttl_ms  = 3000,
	key     = function(a) return a.machine.id .. ":" .. a.folder end,
	machine = function(a) return a.machine end,
	run = function(a, done)
		E.run(a.machine,
			JJ.argv({ "op", "log", "-n1", "--no-graph", "--ignore-working-copy", "-T", "id.short()" }),
			{ cwd = a.folder, timeout_ms = 10000 },
			function(r)
				if r.ok then done(r.stdout:gsub("%s+$", ""), nil, false)
				else done(nil, r.stderr, r.unreachable) end
			end)
	end,
})

-- jj.log: change tree, keyed by (machine, folder, op_id) so it refetches only when op changes.
-- ttl_ms is long; the effective invalidation comes from the op_id key change.
C.define("jj.log", {
	ttl_ms  = 86400000,
	key     = function(a) return a.machine.id .. ":" .. a.folder .. ":" .. (a.op_id or "none") end,
	machine = function(a) return a.machine end,
	run = function(a, done)
		E.run(a.machine,
			JJ.argv({ "log", "--config", "ui.graph.style=curved", "--ignore-working-copy", "-T", TEMPLATE }),
			{ cwd = a.folder, timeout_ms = 30000 },
			function(r)
				if r.ok then done({ rows = JJ.parse(r.stdout) }, nil, false)
				else done(nil, r.stderr, r.unreachable) end
			end)
	end,
})

-- jj.files: description + summary file list for one revision.
C.define("jj.files", {
	ttl_ms  = 30000,
	key     = function(a) return a.machine.id .. ":" .. a.folder .. ":" .. a.rev end,
	machine = function(a) return a.machine end,
	run = function(a, done)
		E.run(a.machine,
			JJ.argv({ "log", "-r", a.rev, "--no-graph", "--summary", "-T", 'description ++ "\\x1e\\n"' }),
			{ cwd = a.folder, timeout_ms = 30000 },
			function(r)
				if r.ok then
					local at = r.stdout:find(RS, 1, true) or (#r.stdout + 1)
					done({ desc = r.stdout:sub(1, at - 1), files = JJ.parse_summary(r.stdout:sub(at + 2)) }, nil, false)
				else done(nil, r.stderr, r.unreachable) end
			end)
	end,
})

-- ── Helpers used by other section modules ──────────────────────────────────────

-- snapshot: runs `jj log -r @` purely for its side-effect of snapshotting the working copy.
-- Polls NEVER snapshot; call this from activate() and mutation callbacks.
function JJ.snapshot(m, folder, cb)
	E.run(m,
		JJ.argv({ "log", "-r", "@", "--no-graph", "-T", "" }),
		{ cwd = folder, timeout_ms = 30000 },
		cb or function() end)
end

-- invalidate: marks all jj cache entries for this (machine, folder) stale.
function JJ.invalidate(m, folder)
	local mid = m.id
	C.invalidate("jj.op",    function(a) return a.machine.id == mid and a.folder == folder end)
	C.invalidate("jj.log",   function(a) return a.machine.id == mid and a.folder == folder end)
	C.invalidate("jj.files", function(a) return a.machine.id == mid and a.folder == folder end)
end

return JJ
