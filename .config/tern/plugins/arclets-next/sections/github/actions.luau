--!nonstrict
-- GitHub section: action handler — refresh, open, pin, unpin, guide.
local github    = require("../../services/github")
local machines  = require("../../core/machines")
local cache     = require("../../core/cache")
local hosts     = require("../../core/hosts")
local jobs      = require("../../core/jobs")
local common    = require("../../common")
local placement = require("../../remote/placement")
local R         = require("../../remote/requirements")

local A = {}

-- repo slug from repository field (mirrors view.luau helper).
local function repoSlug(pr)
	local r = pr.repository
	local full = (type(r) == "table" and (r.nameWithOwner or r.name)) or (type(r) == "string" and r) or ""
	return full:match("/(.+)$") or full
end

-- Extract "owner/repo" from a github.com PR URL.
local function ownerRepoFromUrl(url)
	local owner, repo = url:match("github%.com/([^/]+)/([^/]+)/pull/")
	if owner and repo then return owner .. "/" .. repo end
	return nil
end

-- Open the prguide.guide block on the current host.
local function openBlock(c, url, repoPath)
	local ok, err = pcall(function()
		c:new_block("prguide.guide", { "pr=" .. url, "repo=" .. repoPath }, "tab")
	end)
	if not ok then
		common.notify(c, "error", "PR Guide block failed to open", tostring(err))
	end
end

-- Full guide flow after a target is ready:
--   ensurePlugin → ensureGh → findCheckout → switch to target host → openBlock.
-- Every step uses its own callback's cx.
local PRGUIDE_INFO = {
	id  = "prguide",
	dir = "tern-pr-guide",
}
local function openGuide(c, job, target, url, slug)
	R.ensurePlugin(c, target, PRGUIDE_INFO, job, function(c2, pluginErr)
		if pluginErr then return end  -- jobs.finish already called
		R.ensureGh(target, c2, function(c3, ghErr)
			if ghErr then
				jobs.finish(c3 or c2, job, ghErr)
				return
			end
			R.findCheckout(target, slug, c3, function(c4, path)
				local repoPath = path or tern.getenv("HOME") or "/"
				jobs.finish(c4 or c3, job, nil, "Opening PR Guide")
				if target.hostId then
					hosts.switchThen(c4 or c3, target.hostId, function(c5)
						openBlock(c5, url, repoPath)
					end)
				else
					openBlock(c4 or c3, url, repoPath)
				end
			end)
		end)
	end)
end

function A.action(cx, act, value, _ev, _ctx)
	if act == "refresh" then
		github.refresh(); github.refreshPinned(); return true

	elseif act == "open" then
		if value and value ~= "" then pcall(function() cx:open(value) end) end
		return true

	elseif act == "pin" then
		if value and value ~= "" then
			local p = tern.kv.get("gh-pinned") or {}
			local stored = { url = value }
			local function tryList(val)
				if not val then return false end
				for _, pr in (val.prs or {}) do
					if pr.url == value then
						stored = { url = value, repo = repoSlug(pr), number = pr.number, title = pr.title }
						return true
					end
				end
				return false
			end
			local rv, _ = github.getReviewPRs()
			if not tryList(rv) then
				local mv, _ = github.getMyPRs()
				tryList(mv)
			end
			p[value] = stored
			tern.kv.set("gh-pinned", p)
		end
		return true

	elseif act == "unpin" then
		if value and value ~= "" then
			local p = tern.kv.get("gh-pinned") or {}
			p[value] = nil
			tern.kv.set("gh-pinned", p)
		end
		return true

	elseif act == "guide" then
		local url    = value or ""; if url == "" then return true end
		local slug   = ownerRepoFromUrl(url)
		local number = url:match("/pull/(%d+)") or ""
		local repo   = (slug or ""):match("/(.+)$") or (slug or "")
		placement.seed()
		local ctx      = { slug = slug, number = number }
		local spec     = placement.resolve("review", ctx)
		local provider = placement.resolveProvider(spec)
		local profile  = spec.profile and placement.profileByName(spec.profile) or nil
		local fullSpec = { name = spec.name, profile = profile, alias = spec.alias, go = true }
		-- Per-PR job ID so two PRs of one repo can open concurrently.
		local safeSlug = (slug or url):lower():gsub("[^a-z0-9]", "-")
		local jobId    = ("guide-" .. safeSlug .. "-" .. number):sub(1, 60)
		local existing = jobs.get(jobId)
		if existing and not existing.finished then common.notify(cx, "info", "PR Guide is opening\xe2\x80\xa6"); return true end
		local jobTitle = "Open PR Guide \xc2\xb7 " .. repo .. "#" .. number
		local extras = {}
		if spec.provider == "arclet" or spec.provider == "ssh" then
			for _, s in (require("../../remote/bootstrap").SETUP_STEPS) do table.insert(extras, s) end
		end
		for _, lbl in { "Checking PR Guide plugin", "Checking GitHub sign-in", "Finding repository", "Opening PR Guide" } do
			table.insert(extras, { label = lbl })
		end
		local job = jobs.new(jobId, jobTitle, "Getting ready", nil, extras)
		job.noAutoFinish = true
		jobs.redraw()
		provider.ensure(cx, fullSpec, job, function(c, target, err)
			if err then return end
			job.step = math.max(job.step, #extras - 3)
			jobs.redraw()
			openGuide(c, job, target, url, slug or "")
		end)
		return true
	end
	return false
end

return A
