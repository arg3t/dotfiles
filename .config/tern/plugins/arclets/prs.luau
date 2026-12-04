--!nonstrict
-- Your pull requests per GitHub repository, from `gh` on this Mac (it is signed in; remote hosts
-- need not be), matched to a session by its bookmarks or branch.
local remote = require("./remote")

local P = {}

local TTL_MS = 2 * 60 * 1000
local cache = {} -- "owner/repo" -> { at, inflight, byHead = { head -> pr } }
local hooks = { redraw = function() end }

function P.init(h) hooks = h end

local function load(slug)
	local e = cache[slug]
	if e and (e.inflight or tern.now() - e.at < TTL_MS) then return e end
	e = e or { byHead = {} }
	e.inflight, e.at = true, tern.now()
	cache[slug] = e
	remote.run(nil, { "gh", "pr", "list", "-R", slug, "--author", "@me", "--state", "all", "--limit", "100",
		"--json", "number,title,state,isDraft,headRefName,url,updatedAt,headRefOid" }, { timeout_ms = 30000 }, function(r)
		e.inflight, e.at = false, tern.now()
		if r.status ~= 0 then return end
		local ok, list = pcall(tern.json.decode, r.stdout)
		if not ok or type(list) ~= "table" then return end
		local byHead = {}
		for _, pr in list do
			local prev = byHead[pr.headRefName]
			-- One head can have several PRs (a closed one, then a new one): the newest wins.
			if not prev or (pr.updatedAt or "") > (prev.updatedAt or "") then
				byHead[pr.headRefName] = {
					number = pr.number, title = pr.title, url = pr.url, head = pr.headRefName, sha = pr.headRefOid,
					repo = slug, state = if pr.isDraft and pr.state == "OPEN" then "draft" else string.lower(pr.state or ""),
					updatedAt = pr.updatedAt,
				}
			end
		end
		e.byHead = byHead
		hooks.redraw()
	end)
	return e
end

-- The newest PR whose head is one of `heads`, in any of `repos`; nil while unknown or none.
function P.find(repos, heads)
	local best = nil
	for _, slug in repos or {} do
		local e = load(slug)
		for _, h in heads or {} do
			local pr = e.byHead[h]
			if pr and (not best or (pr.updatedAt or "") > (best.updatedAt or "")) then best = pr end
		end
	end
	return best
end

-- Forgets the lists, so the next model asks GitHub again (↻).
function P.refresh()
	for _, e in cache do e.at = 0 end
end

return P
