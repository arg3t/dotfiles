--!nonstrict
-- What a session's folder holds, read on the session's machine (remote.luau): a jj workspace
-- (change, bookmarks, conflicts, last snapshot's diff stat, remotes) or a git checkout (branch,
-- changes, ahead/behind). jj runs with --ignore-working-copy, so a probe never snapshots the
-- working copy: in a big repo a snapshot takes seconds and starts tracking new files, which is
-- your jj's job. The dirty mark therefore shows the working copy as of your last jj command.
-- Also adds and forgets jj workspaces.
local remote = require("./remote")

local V = {}

local TEMPLATE = 'if(current_working_copy, "@", "-") ++ "\\t" ++ change_id.shortest(8) ++ "\\t" ++ commit_id.short(8)'
	.. ' ++ "\\t" ++ if(conflict, "C", "-") ++ "\\t" ++ if(empty, "E", "-")'
	.. ' ++ "\\t" ++ local_bookmarks.map(|b| b.name()).join(",") ++ "\\t" ++ working_copies'
	.. ' ++ "\\t" ++ description.first_line() ++ "\\n"'

local PROBE = [[
cd "$1" 2>/dev/null || { echo "vcs	none"; exit 0; }
if root=$(jj --ignore-working-copy root 2>/dev/null); then
	echo "vcs	jj"; echo "root	$root"
	jj --ignore-working-copy log -r '@ | heads(::@ & bookmarks())' --no-graph -T "$2" 2>/dev/null | sed 's/^/rev	/'
	jj --ignore-working-copy diff --stat -r @ 2>/dev/null | tail -n 1 | sed 's/^/stat	/'
	jj --ignore-working-copy git remote list 2>/dev/null | sed 's/^/remote	/'
	(cd "$root" && jj --ignore-working-copy workspace list 2>/dev/null) | sed -n 's/^\([^:]*\): \. .*/wsname	\1/p'
	if [ -f "$root/.jj/repo" ]; then echo "secondary	1"; fi
elif root=$(git rev-parse --show-toplevel 2>/dev/null); then
	echo "vcs	git"; echo "root	$root"
	git status --porcelain=v2 --branch 2>/dev/null | sed 's/^/git	/'
	git remote -v 2>/dev/null | awk '$3 == "(fetch)" { print "remote	" $1 " " $2 }'
else
	echo "vcs	none"
fi
]]

local function split(s, sep)
	local out = {}
	for part in (s .. sep):gmatch("(.-)" .. sep) do table.insert(out, part) end
	return out
end

-- github.com:owner/repo(.git) or github.com/owner/repo(.git) → "owner/repo".
function V.github(url)
	local slug = url:match("github%.com[:/]([%w%._%-]+/[%w%._%-]+)")
	return slug and (slug:gsub("%.git$", ""))
end

local function parse(stdout)
	local info = { vcs = "none", bookmarks = {}, repos = {}, changes = {} }
	local seenRepo = {}
	for line in stdout:gmatch("[^\n]+") do
		local kind, rest = line:match("^(%a+)\t(.*)$")
		if kind == "vcs" then info.vcs = rest
		elseif kind == "root" then info.root = rest
		elseif kind == "rev" then
			local f = split(rest, "\t")
			if f[1] == "@" then
				info.change, info.commit = f[2], f[3]
				info.conflict, info.empty = f[4] == "C", f[5] == "E"
				info.workspace = (f[7] or ""):match("^([^@%s]+)@")
				info.desc = f[8] ~= "" and f[8] or nil
			elseif f[8] and f[8] ~= "" and not info.headDesc then
				-- The bookmarked change below @: its description often names the ticket.
				info.headDesc = f[8]
			end
			for _, b in split(f[6] or "", ",") do
				if b ~= "" and not table.find(info.bookmarks, b) then table.insert(info.bookmarks, b) end
			end
		elseif kind == "wsname" then info.workspace = rest
		elseif kind == "secondary" then info.secondary = true
		elseif kind == "stat" then
			info.changes.files = tonumber(rest:match("(%d+) files? changed"))
			info.changes.added = tonumber(rest:match("(%d+) insertions?"))
			info.changes.deleted = tonumber(rest:match("(%d+) deletions?"))
		elseif kind == "remote" then
			local slug = V.github(rest:match("%S+%s+(%S+)") or "")
			if slug and not seenRepo[slug] then seenRepo[slug] = true table.insert(info.repos, slug) end
		elseif kind == "git" then
			local head = rest:match("^# branch%.head (.+)$")
			local ahead, behind = rest:match("^# branch%.ab %+(%d+) %-(%d+)$")
			if head then info.branch = if head == "(detached)" then nil else head
			elseif ahead then info.ahead, info.behind = tonumber(ahead), tonumber(behind)
			elseif rest:match("^u ") then info.conflict = true
			elseif rest:match("^[12?] ") then
				info.dirty = true
				local kind2 = rest:sub(1, 1)
				if kind2 == "?" then info.changes.untracked = true else info.changes.edited = true end
			end
		end
	end
	if info.vcs == "jj" then info.dirty = not info.empty and info.change ~= nil end
	return info
end

-- Reads `path` on `host` (nil: this Mac); cb(info) with info.vcs "jj" | "git" | "none", or
-- cb(nil, why) when the machine could not be reached.
function V.probe(host, path, cb)
	remote.script(host, PROBE, { path, TEMPLATE }, { timeout_ms = 20000 }, function(r, cx)
		if r.status ~= 0 then return cb(nil, r.timed_out and "timed out" or ((r.stderr or ""):gsub("%s+$", "")), cx) end
		cb(parse(r.stdout or ""), nil, cx)
	end)
end

-- A jj workspace name: what `jj workspace add --name` and our folders accept.
V.NAME = "^[%w][%w%._%-]*$"

local function why(r)
	return (((if r.stderr ~= "" then r.stderr else r.stdout) or ""):gsub("%s+$", ""))
end

-- Adds workspace `name` beside the repo's root (<root>-<name>) at revision `base`, on `host`.
-- cb(path) or cb(nil, why).
function V.addWorkspace(host, root, name, base, cb)
	if not name:match(V.NAME) then return cb(nil, "names may use letters, digits, '.', '_' and '-'") end
	local path = root .. "-" .. name
	local script = [[
[ -e "$3" ] && { echo "$3 already exists" >&2; exit 3; }
cd "$1" && jj workspace add --name "$2" -r "$4" "$3"
]]
	remote.script(host, script, { root, name, path, base }, { timeout_ms = 120000 }, function(r, cx)
		if r.status ~= 0 then return cb(nil, why(r), cx) end
		cb(path, nil, cx)
	end)
end

-- Forgets workspace `name` and deletes its folder, after checking again, on that machine, that
-- the folder is that secondary workspace (its .jj/repo is a file pointing at the main repo, not
-- the repo itself), that it is not "default", and that its working copy has no changes.
function V.removeWorkspace(host, path, name, cb)
	local script = [[
set -e
[ "$2" != default ] || { echo "the default workspace stays" >&2; exit 3; }
[ -f "$1/.jj/repo" ] || { echo "$1 is not a secondary jj workspace" >&2; exit 3; }
cd "$1"
jj workspace list | grep -q "^$2: " || { echo "no workspace named $2" >&2; exit 3; }
[ -z "$(jj diff --summary -r @)" ] || { echo "the workspace has changes; commit or abandon them first" >&2; exit 3; }
jj workspace forget "$2"
cd /
rm -rf -- "$1"
]]
	remote.script(host, script, { path, name }, { timeout_ms = 120000 }, function(r, cx)
		if r.status ~= 0 then return cb(false, why(r), cx) end
		cb(true, nil, cx)
	end)
end

V.parse = parse
return V
