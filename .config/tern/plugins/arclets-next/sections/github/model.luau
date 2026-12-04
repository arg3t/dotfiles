--!nonstrict
-- GitHub section: model function — reads review-PRs, my-PRs, and pinned-PR caches.
local github = require("../../services/github")

local M = {}

function M.model(_cx, _ctx)
	local reviewVal, reviewSt = github.getReviewPRs()
	local mineVal,   mineSt   = github.getMyPRs()

	-- Pinned: kv "gh-pinned" = {[url]={url=url}} dict
	local pinnedMap = tern.kv.get("gh-pinned") or {}
	local pinnedList = {}
	local pinnedUrls = {}
	for url in pinnedMap do
		pinnedUrls[url] = true
		local liveVal, liveSt = github.getLivePR(url)
		table.insert(pinnedList, {
			url     = url,
			live    = liveVal,
			loading = liveSt.loading,
			err     = liveSt.err,
		})
	end

	local function filterPinned(prs)
		if not prs then return nil end
		local out = {}
		for _, pr in prs do
			if not pinnedUrls[pr.url] then table.insert(out, pr) end
		end
		return out
	end

	return {
		pinned = pinnedList,
		review = { prs = filterPinned(reviewVal and reviewVal.prs), loading = reviewSt.loading, err = reviewSt.err },
		mine   = { prs = filterPinned(mineVal   and mineVal.prs),   loading = mineSt.loading,   err = mineSt.err },
	}
end

return M
