--!nonstrict
-- remote/placement.luau
-- Determines WHERE a given purpose (e.g. "review") runs for a given repo + PR.
--
-- KV "placement": {
--   default              = spec?,
--   review               = spec?,
--   ["review:owner/repo"] = spec?,    -- per-repo override (key still uses slug only)
-- }
-- spec = { provider = "local"|"ssh"|"arclet", alias?, name?, profile? }
--   {repo}   → sanitized short repo name (lowercase [a-z0-9_-], dots→dash)
--   {number} → PR number as string
--
-- Arclet name rules (from `arclet new --help`):
--   charset: [A-Za-z0-9_-]   (dots NOT allowed)
--   max length: 64 chars
--   Sanitize {repo}: lowercase, replace [^a-z0-9_-] → "-", collapse "---"→"-",
--   trim leading/trailing "-"/"_", then truncate so pr-<repo>-<number> ≤ 64 chars.
--
-- P.seed()                   seed defaults if "placement" kv absent; migrate old spec
-- P.resolve(purpose, ctx)    ctx = { slug, number? }
-- P.resolveProvider(spec)    → provider module
-- P.profileByName(name)      → Profile? from profiles.json
-- P.choosePlacer(cx)         open picker and write placement.review

local common = require("../common")

local P = {}

local DEFAULT_PLACEMENT = {
	review  = { provider = "arclet", name = "pr-{repo}-{number}", profile = "{repo}" },
	default = { provider = "local" },
}

-- Sanitize a repo short name for use in an Arclet name.
-- Output: lowercase, only [a-z0-9_-], no leading/trailing dashes.
local function sanitizeRepo(slug)
	local short = (slug:match("/(.+)$") or slug):lower()
	short = short:gsub("[^a-z0-9_%-%_]", "-")  -- replace disallowed (incl. dots)
	short = short:gsub("%-%-+", "-")            -- collapse consecutive dashes
	short = short:gsub("^[%-%_]+", ""):gsub("[%-%_]+$", "")
	return short
end

-- Expand {repo} and {number} templates in a spec.
-- ctx = { slug = "owner/repo", number = "2975418" }
-- For the "name" field: substitutes sanitized repo (dots/invalid → "-") and enforces
-- the 64-char Arclet name limit by computing the budget from the template itself.
local function expand(spec, ctx)
	if not spec then return spec end
	local slug   = ctx and ctx.slug   or ""
	local number = tostring(ctx and ctx.number or "")
	local sanitized = sanitizeRepo(slug)
	local out = {}
	for k, v in spec do
		if type(v) == "string" then
			if k == "name" then
				-- Budget = 64 minus the fixed parts (template with {repo}="" + number in).
				local withoutRepo = v:gsub("{repo}", ""):gsub("{number}", number)
				local budget = 64 - #withoutRepo
				local repo = sanitized
				if budget <= 0 then
					repo = ""
				elseif #repo > budget then
					repo = repo:sub(1, budget):gsub("[%-%_]+$", "")
				end
				out[k] = v:gsub("{repo}", repo):gsub("{number}", number)
			else
				out[k] = v:gsub("{repo}", sanitized):gsub("{number}", number)
			end
		else
			out[k] = v
		end
	end
	return out
end

-- Seed placement kv with defaults only if it has never been set.
-- Migration: if placement.review.name == "pr-{repo}" (old per-repo default),
-- upgrade it to "pr-{repo}-{number}" so existing users get per-PR Arclets.
function P.seed()
	local pl = tern.kv.get("placement")
	if pl == nil then
		tern.kv.set("placement", DEFAULT_PLACEMENT)
		return
	end
	-- Migrate old per-repo default to per-PR default (name only; leave any
	-- user-chosen provider/profile/alias alone).
	if type(pl.review) == "table" and pl.review.name == "pr-{repo}" then
		pl.review.name = "pr-{repo}-{number}"
		tern.kv.set("placement", pl)
	end
end

-- Resolve a placement spec for (purpose, ctx).
-- ctx = { slug = "owner/repo", number = "2975418" }
-- Lookup order: ["<purpose>:<slug>"] → [purpose] → ["default"] → {provider="local"}
-- Per-repo override key uses slug only (not number), so all PRs of a repo share an override.
function P.resolve(purpose, ctx)
	local slug = ctx and ctx.slug or ""
	local pl   = tern.kv.get("placement") or {}
	local spec = pl[purpose .. ":" .. slug]
		or pl[purpose]
		or pl["default"]
		or { provider = "local" }
	return expand(spec, ctx)
end

-- Return the provider module for a spec.
function P.resolveProvider(spec)
	local kind = spec and spec.provider or "local"
	if kind == "arclet" then return require("./providers/arclet")
	elseif kind == "ssh"    then return require("./providers/ssh")
	else                         return require("./providers/local") end
end

-- Find a profile by name in profiles.json (case-insensitive).
function P.profileByName(name)
	if not name or name == "" then return nil end
	local profiles, _ = common.load_profiles()
	for _, p in profiles do
		if p.name:lower() == name:lower() then return p end
	end
	return nil
end

-- Open the "where do PR reviews run?" picker and write placement.review.
function P.choosePlacer(cx)
	local items = {
		{ label = "This Mac",
		  detail = "open PR Guide locally",
		  spec  = { provider = "local" } },
	}
	for _, h in cx.hosts:list() do
		if h.kind == "remote" then
			table.insert(items, {
				label  = h.name,
				detail = "remote Tern host (" .. h.state .. ")",
				spec   = { provider = "ssh", alias = h.name },
			})
		end
	end
	table.insert(items, {
		label  = "Arclet per PR  (pr-<repo>-<number>)",
		detail = "one Arclet per PR; reopening the same PR reuses its Arclet",
		spec   = { provider = "arclet", name = "pr-{repo}-{number}", profile = "{repo}" },
	})

	-- Mark the current selection.
	local current = (tern.kv.get("placement") or {}).review
	if current then
		for _, it in items do
			local s = it.spec
			it.current = s.provider == current.provider
				and s.alias == current.alias
				and s.name  == current.name
		end
	end

	cx:pick({ items = items, placeholder = "Where should PR reviews run?",
		icon = "cloud", action = "use" })
		:next(function(item, _, c)
		if not item or not c then return end
		local pl = tern.kv.get("placement") or {}
		pl.review = item.spec
		tern.kv.set("placement", pl)
		common.notify(c, "success", "PR review placement set", item.label)
	end)
end

return P
