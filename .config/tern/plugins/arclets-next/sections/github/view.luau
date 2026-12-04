--!nonstrict
-- GitHub section: review-requested PRs and your open PRs.
-- header(data) → arc.header row above the section bar.
-- render(data) → two-line PR rows: line 1 = icon·title·age, line 2 = avatar/repo/labels.

local ui     = tern.ui
local shared = require("../../sections/shared")
local V      = {}

-- Quick hover-action button (revealed on row hover via arc.btn CSS rules).
local function quick(key, icon, action, title)
	return shared.quick("github", key, icon, action, title)
end

-- Review status chip for "Yours" PRs (reviewDecision + latestReviews from GraphQL).
local function reviewStatus(pr)
	local decision  = pr.reviewDecision
	local reviews   = pr.reviews or {}
	local requested = pr.requested or 0
	local hasChanges, hasApproval, hasComment = false, false, false
	local reviewers = {}
	for _, r in reviews do
		if r.state == "CHANGES_REQUESTED" then hasChanges = true
		elseif r.state == "APPROVED" then hasApproval = true
		elseif r.state == "COMMENTED" then hasComment = true end
		if r.author and r.author.login then table.insert(reviewers, r.author.login) end
	end
	local tone, label
	if hasChanges or decision == "CHANGES_REQUESTED" then tone, label = "error", "Changes requested"
	elseif hasApproval or decision == "APPROVED" then tone, label = "success", "Approved"
	elseif requested > 0 or decision == "REVIEW_REQUIRED" then tone, label = "warning", "Review required"
	elseif hasComment then tone, label = "info", "Commented"
	else return nil, {} end
	return ui.badge(label, tone), reviewers
end

-- ago() is now shared.ago (sections/shared.luau)
local function ago(iso) return shared.ago(iso) end

-- repo slug → short name (drop org prefix)
local function repoName(pr)
	local r = pr.repository
	local full = (type(r) == "table" and (r.nameWithOwner or r.name)) or (type(r) == "string" and r) or "?"
	return full:match("/(.+)$") or full
end

-- Stable tone per repo name for colored badges.
-- Only info/accent for repo badges: success/warning/error are reserved for review status chips.
local REPO_TONES = { "info", "accent" }
local function repoTone(name)
	local sum = 0
	for i = 1, #name do sum = sum + name:byte(i) end
	return REPO_TONES[(sum % #REPO_TONES) + 1]
end


-- ── header ────────────────────────────────────────────────────────────────────

function V.header(model)
	local pinnedCount = model and model.pinned and #model.pinned or 0
	local reviewCount = (model and model.review and model.review.prs) and #model.review.prs or 0
	local mineCount   = (model and model.mine   and model.mine.prs)   and #model.mine.prs   or 0

	local titleNode = ui.node("text", { key = "title", text = "GITHUB", tone = "muted", grow = 1 })
	titleNode.p.shrink = 0  -- never crush the title below "GITHUB"; summary truncates instead

	local children = { titleNode }
	-- Only show non-zero counts to keep the summary short; 0 pinned is too wide.
	local summaryParts = {}
	if pinnedCount > 0 then table.insert(summaryParts, tostring(pinnedCount) .. " pinned") end
	if reviewCount > 0 then table.insert(summaryParts, tostring(reviewCount) .. " review") end
	if mineCount   > 0 then table.insert(summaryParts, tostring(mineCount)   .. " mine")   end
	if #summaryParts > 0 then
		local t = ui.text({ ui.span(table.concat(summaryParts, " / "), "muted") })
		t.p.shrink   = 4
		t.p.truncate = "end"
		table.insert(children, t)
	end
	table.insert(children, ui.node("icon", { key = "refresh", name = "repeat", tone = "muted",
		title = "Refresh GitHub PRs", aria = "Refresh", actions = { click = "github:refresh" } }))

	return ui.node("row", { key = "header", role = "arc.header" }, children)
end

-- ── two-line PR row ────────────────────────────────────────────────────────────

local function prRow(key, pr, isReview)
	local repo  = repoName(pr)
	local login = nil
	if pr.author then
		login = type(pr.author) == "table" and pr.author.login or tostring(pr.author)
	end

	-- ── Line 1: icon · title (grow) · age ─────────────────────────────────────
	local iconName = isReview and "eye" or "merge"
	local iconTone = pr.isDraft and "muted" or (isReview and "accent" or "success")
	local leadIcon = ui.node("icon", { key = "ic", name = iconName, tone = iconTone })
	leadIcon.p.shrink = 0

	local titleNode = ui.text({ ui.span(pr.title or "", nil) })
	titleNode.p.grow     = 1
	titleNode.p.truncate = "end"

	local ageNode = ui.text({ ui.span(ago(pr.updatedAt), "muted") })
	ageNode.p.shrink = 0

	local url = pr.url or ""
	local line1 = ui.node("row", { key = "l1" }, {
		leadIcon, titleNode, ageNode,
		quick("pin",   "pin",           "pin=" .. url,   "Pin"),
		quick("ext",   "open",           "open=" .. url,  "Open in browser"),
		quick("guide", "sparkle",       "guide=" .. url, "Open in PR Guide"),
	})

	-- ── Line 2: avatar · repo#N · review chip · reviewer avatars ────────────
	local meta = {}

	if isReview and login then
		local av = ui.node("avatar", { key = "av", text = login, seed = login,
			size = "xs", title = login })
		av.p.shrink = 0
		table.insert(meta, av)
	end

	-- repo#N badge
	table.insert(meta, ui.badge(repo .. "#" .. (pr.number or "?"), repoTone(repo)))

	-- Comment count
	local comments = (type(pr.commentsCount) == "number" and pr.commentsCount > 0)
		and pr.commentsCount or nil
	if comments then
		local msgIcon = ui.node("icon", { key = "cmic", name = "message-circle", tone = "muted" })
		msgIcon.p.shrink = 0
		local cntTxt = ui.text({ ui.span(tostring(comments), "muted") })
		cntTxt.p.shrink = 0
		table.insert(meta, msgIcon)
		table.insert(meta, cntTxt)
	end

	-- Review status chip (Yours group only; from GraphQL reviewDecision + latestReviews).
	if not isReview then
		local chip, reviewers = reviewStatus(pr)
		if chip then
			table.insert(meta, chip)
			for i, rlogin in reviewers do
				if i > 3 then break end
				local av = ui.node("avatar", { key = "rvr" .. i, text = rlogin, seed = rlogin,
					size = "xs", title = rlogin })
				av.p.shrink = 0
				table.insert(meta, av)
			end
		end
	end

	local line2 = ui.node("row", { key = "l2", role = "arc.gh.meta" }, meta)

	-- Full tooltip: repo#N + title
	local slug = (type(pr.repository) == "table"
		and (pr.repository.nameWithOwner or pr.repository.name))
		or (type(pr.repository) == "string" and pr.repository) or repo
	local tooltip = slug .. "#" .. (pr.number or "?") .. ": " .. (pr.title or "")

	-- Outer column: clickable, hover buttons revealed by arc.gh.row:hover CSS.
	return ui.node("col", {
		key     = key,
		role    = "arc.gh.row",
		title   = tooltip,
		actions = { click = "github:open=" .. url,
			menu = {
				{ id = "github:pin="   .. url, label = "Pin" },
				{ id = "github:guide=" .. url, label = "Open in PR Guide" },
			} },
	}, { line1, line2 })
end

-- ── helpers / pin helpers ─────────────────────────────────────────────────────

local function pinMenu(url, isPinned)
	if isPinned then return { { id = "github:unpin=" .. url, label = "Unpin" } }
	else return { { id = "github:pin=" .. url, label = "Pin" } } end
end

local function pinRow(key, entry)
	local url  = entry.url or ""
	local live = entry.live

	-- Line 1: icon · title/url (grow) · age
	local iconName, iconTone
	if not live then
		iconName, iconTone = "merge", "muted"
	elseif live.state == "MERGED" then
		iconName, iconTone = "merge", "accent"
	elseif live.state == "CLOSED" then
		iconName, iconTone = "x", "error"
	elseif live.isDraft then
		iconName, iconTone = "merge", "muted"
	else
		iconName, iconTone = "merge", "success"
	end

	local leadIcon = ui.node("icon", { key = "ic", name = iconName, tone = iconTone })
	leadIcon.p.shrink = 0

	-- Use stored title as fallback when live fetch failed; entry.stored populated at pin time.
	-- For old pins (only url stored), derive repo#N from the URL as a readable fallback.
	local stored  = entry.stored or {}
	local function urlFallback()
		local owner, repo, num = url:match("github%.com/([^/]+)/([^/]+)/pull/(%d+)")
		if owner and repo and num then return owner:match("[^/]+$") .. "/" .. repo .. "#" .. num end
		return url
	end
	local titleStr = live and (live.title or url)
		or (stored.title and stored.title ~= "" and stored.title or urlFallback())
	local titleNode = ui.text({ ui.span(titleStr, nil) })
	titleNode.p.grow     = 1
	titleNode.p.truncate = "end"

	local ageNode = ui.text({ ui.span(live and ago(live.updatedAt) or "", "muted") })
	ageNode.p.shrink = 0

	local line1 = ui.node("row", { key = "l1" }, {
		leadIcon, titleNode, ageNode,
		quick("unpin", "pin",           "unpin=" .. url,  "Unpin"),
		quick("ext",   "open",           "open=" .. url,   "Open in browser"),
		quick("guide", "sparkle",       "guide=" .. url,  "Open in PR Guide"),
	})

	-- Line 2: repo#N badge (matches other rows); no draft badge (icon conveys it);
	-- no comment count (gh pr view no longer fetches commentsCount).
	local meta = {}
	if live then
		local repo = repoName(live)
		table.insert(meta, ui.badge(repo .. "#" .. (live.number or "?"), repoTone(repo)))
	elseif entry.err then
		-- Live fetch failed; show stored repo#N + muted warning badge.
		if stored.repo and stored.number then
			table.insert(meta, ui.badge(stored.repo .. "#" .. stored.number, repoTone(stored.repo or "")))
		end
		table.insert(meta, ui.badge("⚠", "warning"))
	elseif entry.loading then
		table.insert(meta, ui.badge("loading…", "muted"))
	end
	local line2 = ui.node("row", { key = "l2", role = "arc.gh.meta" }, meta)

	local tooltip
	if live then
		local rname = (live.repository and (type(live.repository) == "table"
			and (live.repository.nameWithOwner or live.repository.name) or live.repository)) or ""
		tooltip = rname .. "#" .. (live.number or "?") .. ": " .. (live.title or "")
	elseif stored.repo and stored.number then
		tooltip = stored.repo .. "#" .. stored.number .. (stored.title and (": " .. stored.title) or "")
	else
		tooltip = url
	end

	return ui.node("col", {
		key     = key,
		role    = "arc.gh.row",
		title   = tooltip,
		actions = { click = "github:open=" .. url,
			menu = {
				pinMenu(url, true)[1],
				{ id = "github:guide=" .. url, label = "Open in PR Guide" },
			} },
	}, { line1, line2 })
end

local function groupHeader(key, label, count)
	local spans = { ui.span(label, nil) }
	if count and count > 0 then
		table.insert(spans, ui.span("  " .. tostring(count), "accent"))
	end
	local t = ui.text(spans)
	t.p.key  = key
	t.p.role = "arc.gh.source"
	return t
end

local function noteText(key, text)
	local t = ui.text({ ui.span(text, "muted") })
	t.p.key  = key
	t.p.role = "arc.note"
	return t
end

local function renderGroup(nodes, keyPrefix, group, isReview, emptyText, headerLabel)
	local count = group.prs and #group.prs or nil
	table.insert(nodes, groupHeader(keyPrefix .. "hdr", headerLabel, count))
	if group.err then
		table.insert(nodes, noteText(keyPrefix .. "err",  group.err))
		table.insert(nodes, noteText(keyPrefix .. "hint", "Run `gh auth login` in a terminal."))
	elseif group.prs then
		if #group.prs == 0 then
			table.insert(nodes, noteText(keyPrefix .. "none", emptyText))
		end
		for i, pr in group.prs do
			table.insert(nodes, prRow(keyPrefix .. i, pr, isReview))
		end
	elseif group.loading then
		table.insert(nodes, noteText(keyPrefix .. "load", "Loading…"))
	end
end

-- ── render ─────────────────────────────────────────────────────────────────────

function V.render(model)
	local nodes = {}

	-- Pinned group
	if model.pinned and #model.pinned > 0 then
		table.insert(nodes, groupHeader("pinhdr", "Pinned", #model.pinned))
		for i, entry in model.pinned do
			table.insert(nodes, pinRow("pin" .. i, entry))
		end
	end

	renderGroup(nodes, "rv", model.review, true,  "No PRs awaiting your review.", "Needs review")
	renderGroup(nodes, "my", model.mine,   false, "No open PRs.",                  "Yours")
	return nodes
end

return V
