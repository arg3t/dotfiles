--!nonstrict
-- Your pull requests per GitHub repository, from `gh` on this Mac, matched to a
-- session by its bookmarks or branch.  Uses core/cache; cache is initialized by ws.luau.
local exec = require("../core/exec")
local machines = require("../core/machines")
local cache = require("../core/cache")

local P = {}
local local_ = machines.localMachine()

cache.define("pr", {
	ttl_ms = 2 * 60 * 1000,
	key = function(slug) return "pr|" .. slug end,
	machine = function(_) return local_ end,
	run = function(slug, done)
		exec.run(local_, { "gh", "pr", "list", "-R", slug,
			"--author", "@me", "--state", "all", "--limit", "100",
			"--json", "number,title,state,isDraft,headRefName,url,updatedAt,headRefOid" },
			{ timeout_ms = 30000 }, function(r)
			if not r.ok then return done(nil, r.why, r.unreachable) end
			local ok, list = pcall(tern.json.decode, r.stdout)
			if not ok or type(list) ~= "table" then return done(nil, "gh: unexpected output") end
			local byHead = {}
			for _, pr in list do
				local prev = byHead[pr.headRefName]
				if not prev or (pr.updatedAt or "") > (prev.updatedAt or "") then
					byHead[pr.headRefName] = {
						number = pr.number, title = pr.title, url = pr.url, head = pr.headRefName, sha = pr.headRefOid,
						repo = slug, state = if pr.isDraft and pr.state == "OPEN" then "draft" else string.lower(pr.state or ""),
						updatedAt = pr.updatedAt,
					}
				end
			end
			done(byHead, nil, false)
		end)
	end,
})

function P.init(_h) end  -- noop; cache initialized once by ws.init

-- The newest PR whose head is one of `heads`, in any of `repos`.
function P.find(repos, heads)
	local best = nil
	for _, slug in repos or {} do
		local byHead, _ = cache.get("pr", slug)
		if byHead then
			for _, h in heads or {} do
				local pr = byHead[h]
				if pr and (not best or (pr.updatedAt or "") > (best.updatedAt or "")) then best = pr end
			end
		end
	end
	return best
end

function P.refresh()
	cache.invalidate("pr")
end

return P
