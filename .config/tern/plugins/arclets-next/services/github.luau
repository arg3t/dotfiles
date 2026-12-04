--!nonstrict
-- GitHub pull requests: PRs awaiting your review and PRs you authored.
-- Uses `gh` CLI on the local machine; requires `gh auth login`.
local exec = require("../core/exec")
local machines = require("../core/machines")
local cache = require("../core/cache")

local GH = {}
local local_ = machines.localMachine()

cache.define("gh-review-prs", {
	ttl_ms = 2 * 60 * 1000,
	key = function(_) return "gh-review-prs" end,
	machine = function(_) return local_ end,
	run = function(_, done)
		exec.run(local_, { "gh", "search", "prs", "--review-requested=@me", "--state=open",
			"--limit=100", "--json", "number,title,repository,url,isDraft,updatedAt,author,commentsCount" },
			{ timeout_ms = 30000 }, function(r)
			if not r.ok then return done(nil, r.why or "gh error", r.unreachable) end
			local ok, list = pcall(tern.json.decode, r.stdout)
			if not ok or type(list) ~= "table" then return done(nil, "gh: unexpected output") end
			done({ prs = list }, nil, false)
		end)
	end,
})

-- gh-my-prs uses gh api graphql so we get reviewDecision, latestReviews, etc.
-- Verified: gh api graphql -f "query={search(query:\"is:pr is:open author:@me\",...) ...}"
-- returns 7 PRs with keys: number,title,url,isDraft,updatedAt,repository,
--   reviewDecision,latestReviews,reviewRequests,comments.
local GQL_MY_PRS = '{ search(query: "is:pr is:open author:@me", type: ISSUE, first: 50) '
	.. '{ nodes { ... on PullRequest { number title url isDraft updatedAt '
	.. 'repository { nameWithOwner } reviewDecision '
	.. 'latestReviews(first: 10) { nodes { author { login } state } } '
	.. 'reviewRequests(first: 1) { totalCount } '
	.. 'comments { totalCount } } } } }'

cache.define("gh-my-prs", {
	ttl_ms = 2 * 60 * 1000,
	key = function(_) return "gh-my-prs" end,
	machine = function(_) return local_ end,
	run = function(_, done)
		exec.run(local_, { "gh", "api", "graphql", "-f", "query=" .. GQL_MY_PRS },
			{ timeout_ms = 30000 }, function(r)
			if not r.ok then return done(nil, r.why or "gh error", r.unreachable) end
			local ok, res = pcall(tern.json.decode, r.stdout)
			if not ok or type(res) ~= "table" then return done(nil, "gh: unexpected output") end
			local nodes = res.data and res.data.search and res.data.search.nodes or {}
			local prs = {}
			for _, pr in nodes do
				if pr.number then  -- filter out non-PR nodes (type guard)
					table.insert(prs, {
						number         = pr.number,
						title          = pr.title,
						url            = pr.url,
						isDraft        = pr.isDraft,
						updatedAt      = pr.updatedAt,
						repository     = pr.repository,  -- { nameWithOwner }
						reviewDecision = pr.reviewDecision,
						reviews        = pr.latestReviews and pr.latestReviews.nodes or {},
						requested      = pr.reviewRequests and pr.reviewRequests.totalCount or 0,
						commentsCount  = pr.comments and pr.comments.totalCount or 0,
					})
				end
			end
			done({ prs = prs }, nil, false)
		end)
	end,
})

cache.define("gh-pr-live", {
	ttl_ms = 2 * 60 * 1000,
	key = function(url) return "gh-pr-live|" .. url end,
	machine = function(_) return local_ end,
	run = function(url, done)
		-- `repository` is not a valid `gh pr view` field (it exists in `gh search prs`).
		-- Derive owner/repo from the URL: github.com/<owner>/<repo>/pull/<n>.
		exec.run(local_, { "gh", "pr", "view", url, "--json",
			"number,title,state,isDraft,url,updatedAt,author" },
			{ timeout_ms = 30000 }, function(r)
			if not r.ok then return done(nil, r.why or "gh error", r.unreachable) end
			local ok, pr = pcall(tern.json.decode, r.stdout)
			if not ok or type(pr) ~= "table" then return done(nil, "gh: unexpected output") end
			-- Attach a synthetic repo field derived from the URL so consumers can show it.
			local owner, repo = url:match("github%.com/([^/]+)/([^/]+)/pull/")
			if owner and repo then pr.repository = owner .. "/" .. repo end
			done(pr, nil, false)
		end)
	end,
})

function GH.getReviewPRs() local v, m = cache.get("gh-review-prs", {}); return v, m end
function GH.getMyPRs()     local v, m = cache.get("gh-my-prs",     {}); return v, m end
function GH.getLivePR(url) local v, m = cache.get("gh-pr-live", url);   return v, m end
function GH.refresh()      cache.invalidate("gh-review-prs"); cache.invalidate("gh-my-prs") end
function GH.refreshPinned() cache.invalidate("gh-pr-live") end

return GH
