--!nonstrict
-- remote/requirements.luau
-- Pre-flight checks before opening PR Guide on a target machine.
--
-- R.ensurePlugin(cx, target, info, job, done(c, err?))
--   cx: window context (for the install-consent picker).
--   info: { id, url, dir?, localDir? }
--   Local target: if absent, report "not installed on this Mac" (it must be linked manually).
--   Remote target: check consent in kv "prguide-consent-<targetId>"; if granted, install;
--   if not, ask once with cx:pick("Install / Cancel"); remember answer per target.
--   Install: git clone/fetch on TARGET, git checkout <local HEAD>, tern plugin link; re-verify.
--
-- R.ensureGh(target, cx, done(c, err?))
--   gh auth status on target; on failure opens gh-auth-login terminal.
--
-- R.findCheckout(target, slug, cx, done(c, path?))
--   Find owner/repo checkout on target.
--   Strategies: (1) kv "checkouts" override; (2) TARGET $HOME/<repo> and $HOME/<repo>-dev
--   probed via exec (returns pwd -P path); (3) session vcs-probe cache; (4) nil/$HOME.
--   matchesSlug: "owner/repo" ≡ "owner/repo-dev" built-in + kv "repo-aliases".
--
-- (no dead-code helpers)

local exec     = require("../core/exec")
local jobs     = require("../core/jobs")
local machines = require("../core/machines")

local R = {}

-- ── Slug helpers ─────────────────────────────────────────────────────────────

local function normSlug(s)
	if not s then return "" end
	-- strip .git suffix, trailing slash, lowercase
	return s:lower():gsub("%.git$", ""):gsub("/$", "")
end

-- Parse any remote URL form → "owner/repo" lowercase, no .git.
-- Handles: git@github.com:owner/repo.git
--          https://github.com/owner/repo
--          https://github.com/owner/repo/
--          owner/repo  (bare)
local function parseRemote(remote)
	local s = normSlug(remote)
	-- git@ or https:// github.com URL: take everything after "github.com:" or "github.com/"
	local after = s:match("github%.com[:/](.+)$")
	if after then return after end
	-- Generic HTTPS/SSH: last two slash-separated non-empty segments (no colon)
	local two = s:match("([^/:]+/[^/:]+)$")
	if two then return two end
	-- Already bare owner/repo
	if s:match("^[^/]+/[^/]+$") then return s end
	return nil
end

-- Return true if `remote` (URL or bare slug) refers to the same repo as `slug`.
-- Built-in equivalence: "owner/repo" ↔ "owner/repo-dev" (both directions).
-- Extended by kv "repo-aliases" = { ["owner/repo"] = "owner/repo-alias", ... }.
local function matchesSlug(remote, slug)
	local ns = normSlug(slug)
	local nr = parseRemote(remote)
	if not nr then return false end
	if nr == ns then return true end
	local owner, repo = ns:match("^([^/]+)/(.+)$")
	if owner and repo then
		if nr == owner .. "/" .. repo .. "-dev" then return true end
		if nr == owner .. "/" .. repo:gsub("%-dev$", "") then return true end
	end
	local aliases = tern.kv.get("repo-aliases") or {}
	for a, b in aliases do
		if normSlug(a) == ns and normSlug(b) == nr then return true end
		if normSlug(b) == ns and normSlug(a) == nr then return true end
	end
	return false
end

local function checkoutKey(targetId, slug)
	return targetId .. "|" .. normSlug(slug)
end

-- ── ensurePlugin ──────────────────────────────────────────────────────────────

-- Push the LOCAL plugin clone to TARGET via git-over-SSH and link it.
-- Uses exec + GIT_SSH_COMMAND with the same ControlMaster options as core/exec
-- so the already-established ControlMaster socket is reused.
-- info: { id, dir?, localDir? }   (url no longer needed)
local function doInstall(cx, target, info, job, done)
	local local_   = machines.localMachine()
	local localDir = info.localDir
		or (tern.getenv("HOME") .. "/.dots/.config/tern/plugins/" .. (info.dir or info.id))
	local dir = info.dir or info.id

	-- Update the job step label now.
	if job and job.step <= #job.steps then
		job.steps[job.step].label = "Installing PR Guide on " .. target.label
		jobs.redraw()
	end

	-- Step 1: local HEAD commit (what we'll push).
	exec.run(local_, { "git", "-C", localDir, "rev-parse", "HEAD" },
		{ timeout_ms = 5000 }, function(r, c)
		if not r.ok then
			local msg = "could not read local " .. info.id .. " commit: " .. r.why
			if job then jobs.finish(c, job, msg) end
			return done(c, msg)
		end
		-- commit used only for verification below

		-- Step 2: get TARGET's $HOME (so we build the absolute remote path).
		exec.script(target.machine, 'printf "%s" "$HOME"', {},
			{ timeout_ms = 5000 }, function(r2, c2)
			if not r2.ok or r2.stdout == "" then
				if job then jobs.finish(c2, job, "could not read $HOME on " .. target.label) end
				return done(c2, "could not read $HOME on " .. target.label)
			end
			local remoteHome = r2.stdout:match("^%s*(.-)%s*$")
			local remoteDir  = remoteHome .. "/.config/tern/plugins/" .. dir
			local alias      = target.machine.alias  -- e.g. "arclet_pr-universe.ssh"

			-- Step 3: prepare a bare-ish git repo on TARGET (init if absent, allow non-ff push).
			local prepScript = table.concat({
				'DIR="$1"',
				'[ -d "$DIR/.git" ] || git init -q "$DIR"',
				'git -C "$DIR" config receive.denyCurrentBranch ignore',
			}, "\n")
			exec.script(target.machine, prepScript, { remoteDir },
				{ timeout_ms = 10000 }, function(r3, c3)
				if not r3.ok then
					if job then jobs.finish(c3, job, "could not prepare remote dir: " .. r3.why) end
					return done(c3, r3.why)
				end

				-- Step 4: push from local to target using GIT_SSH_COMMAND with ControlMaster.
				-- The push URL uses the SSH alias directly: alias:absolute-path.
				local ctlDir = "/tmp/arclets-" .. (tern.getenv("USER") or "unknown")
				local sshFlags = "-o BatchMode=yes -o ConnectTimeout=10"
					.. " -o ControlMaster=auto -o 'ControlPath=" .. ctlDir .. "/%C'"
					.. " -o ControlPersist=300 -o LogLevel=ERROR"
				-- We pass all four args positionally so shell quoting is handled by exec.
				local pushScript = table.concat({
					'export GIT_SSH_COMMAND="/usr/bin/ssh $1"',
					'git -C "$2" push --force "$3:$4" HEAD:refs/heads/prguide-sync',
				}, "\n")
				exec.script(local_, pushScript,
					{ sshFlags, localDir, alias, remoteDir },
					{ timeout_ms = 60000 }, function(r4, c4)
					if not r4.ok then
						if job then jobs.finish(c4, job, "push to " .. target.label .. " failed: " .. r4.why) end
						return done(c4, r4.why)
					end

					-- Step 5: checkout the pushed branch and link.
					local linkScript = table.concat({
						'DIR="$1"',
						'git -C "$DIR" checkout -q --force prguide-sync',
						'tern plugin link "$DIR"',
					}, "\n")
					exec.script(target.machine, linkScript, { remoteDir },
						{ timeout_ms = 30000 }, function(r5, c5)
						if not r5.ok then
							if job then jobs.finish(c5, job, "checkout/link failed: " .. r5.why) end
							return done(c5, r5.why)
						end

						-- Step 6: re-verify readiness.
						exec.run(target.machine, { "tern", "plugin", "list", "--json" },
							{ timeout_ms = 15000 }, function(r6, c6)
							local ok2, data = pcall(tern.json.decode, r6.stdout)
							local plugins   = ok2 and type(data) == "table" and data.plugins or {}
							for _, p in plugins do
								if p.id == info.id and (p.status == "ready" or p.status == "active") then
									return done(c6, nil)
								end
							end
							local msg = info.id .. " installed but not ready on " .. target.label
							if job then jobs.finish(c6, job, msg) end
							done(c6, msg)
						end)
					end)
				end)
			end)
		end)
	end)
end

-- cx: window context for the install-consent picker.
function R.ensurePlugin(cx, target, info, job, done)
	exec.run(target.machine, { "tern", "plugin", "list", "--json" }, { timeout_ms = 15000 }, function(r, c)
		if not r.ok then
			local msg = "cannot check plugins on " .. target.label .. ": " .. r.why
			if job then jobs.finish(c, job, msg) end
			return done(c, msg)
		end
		local ok, data = pcall(tern.json.decode, r.stdout)
		local plugins  = ok and type(data) == "table" and data.plugins or {}
		local found    = false
		for _, p in plugins do
			if p.id == info.id and (p.status == "ready" or p.status == "active") then
				found = true; break
			end
		end

		-- Plugin absent or not ready.
		if not found then
			if target.machine.kind == "local" then
				local msg = "PR Guide not installed on this Mac — link the tern-pr-guide plugin"
				if job then jobs.finish(c, job, msg) end
				return done(c, msg)
			end
			-- Remote: check per-target consent in kv.
			local consentKey = "prguide-consent-" .. target.id
			if tern.kv.get(consentKey) == "granted" then
				return doInstall(c, target, info, job, done)
			end
			-- Ask once.
			local pickCx = c or cx
			pickCx:pick({
				items = {
					{ label = "Install",
					  detail = "push tern-pr-guide from this Mac and link it on " .. target.label },
					{ label = "Cancel",
					  detail = "skip — PR Guide will not open" },
				},
				placeholder = "PR Guide not installed on " .. target.label,
				icon = "plug",
				action = "use",
			}):next(function(item, _, c2)
				if not item or item.label ~= "Install" then
					local msg = "PR Guide not installed on " .. target.label
					if job then jobs.finish(c2 or c, job, msg) end
					return done(c2 or c, msg)
				end
				tern.kv.set(consentKey, "granted")
				doInstall(c2, target, info, job, done)
			end)
			return
		end

		-- Plugin is ready. Check for stale install (local HEAD differs from remote HEAD).
		-- If stale and consent already granted, sync silently.
		if target.machine.kind == "local" then
			return done(c, nil)  -- Local Mac: don't manage versions via push
		end
		local local_   = machines.localMachine()
		local localDir = info.localDir
			or (tern.getenv("HOME") .. "/.dots/.config/tern/plugins/" .. (info.dir or info.id))
		local dir = info.dir or info.id
		exec.run(local_, { "git", "-C", localDir, "rev-parse", "HEAD" },
			{ timeout_ms = 5000 }, function(rL, _)
			local localHead = rL.ok and rL.stdout:match("^(%x+)")
			if not localHead then return done(c, nil) end  -- can't read local HEAD → skip stale check
			-- Read remote HEAD via shell ($HOME expands on target).
			exec.script(target.machine,
				'git -C "$HOME/.config/tern/plugins/$1" rev-parse HEAD 2>/dev/null || echo none',
				{ dir }, { timeout_ms = 5000 }, function(rR, c2)
				local remoteHead = rR.stdout:match("^(%x+)")
				if remoteHead == localHead then
					return done(c2 or c, nil)  -- up to date
				end
				-- Stale: consent was already granted; push the update silently.
				tern.kv.set("prguide-consent-" .. target.id, "granted")
				doInstall(c2 or c, target, info, job, done)
			end)
		end)
	end)
end

-- ── ensureGh ─────────────────────────────────────────────────────────────────

function R.ensureGh(target, cx, done)
	exec.run(target.machine, { "gh", "auth", "status" }, { timeout_ms = 10000 }, function(r, c)
		local out = r.stdout .. r.stderr
		if r.ok or out:find("Logged in", 1, true) or out:find("\xE2\x9C\x93", 1, true) then
			return done(c, nil)
		end
		local hostId = if target.machine.kind == "local" then "local" else target.hostId
		pcall(function()
			local tc = c or cx
			tc.hosts:terminal(hostId, { command = "gh auth login" })
		end)
		done(c, "Sign in to GitHub on " .. target.label
			.. " (a terminal tab has been opened for you)")
	end)
end

-- ── findCheckout ─────────────────────────────────────────────────────────────

-- Probe $HOME/<shortName> on the TARGET via exec.
-- Script prints pwd -P (absolute path) on the first line, then remote URLs.
-- Returns the absolute path if any remote matches slug, else nil.
local function probeCandidate(target, shortName, slug, cb)
	local script = table.concat({
		'DIR="$HOME/$1"; cd "$DIR" 2>/dev/null || exit 1',
		'pwd -P',
		'git remote -v 2>/dev/null | awk \'{print $2}\' | sort -u',
		-- jj remotes via config (best-effort, ignore errors)
		'jj config list 2>/dev/null '
			.. '| grep -E "\\.(url|remote)\\s*=" '
			.. '| sed \'s/.*=[ ]*//;s/"//g\' || true',
	}, "\n")
	exec.script(target.machine, script, { shortName }, { timeout_ms = 8000 }, function(r, c)
		if not r.ok or r.stdout == "" then return cb(nil, c) end
		local lines = {}
		for l in r.stdout:gmatch("[^\n]+") do
			l = l:match("^%s*(.-)%s*$")
			if l ~= "" then table.insert(lines, l) end
		end
		if #lines == 0 then return cb(nil, c) end
		local abspath = lines[1]  -- first line = pwd -P
		for i = 2, #lines do
			if matchesSlug(lines[i], slug) then return cb(abspath, c) end
		end
		cb(nil, c)
	end)
end

function R.findCheckout(target, slug, cx, done)
	-- Strategy 1: explicit kv override.
	local key    = checkoutKey(target.id, slug)
	local cached = (tern.kv.get("checkouts") or {})[key]
	if cached then return done(nil, cached) end

	-- Strategy 2: TARGET's $HOME/<repo> and $HOME/<repo>-dev.
	-- Uses probeCandidate which runs entirely on the target, so $HOME is the target's home.
	local short = (slug:match("/(.+)$") or slug):lower():gsub("%-dev$", "")
	local cands = { short, short .. "-dev" }

	local i = 0
	local function tryCands(lastC)
		i += 1
		if i > #cands then
			-- Strategy 3: session folders from vcs-probe cache.
			local cache = require("../core/cache")
			local cc = lastC or cx
			for _, s in cc.sessions:list() do
				local isTarget = (target.machine.kind == "local" and not s.host)
					or (s.host == target.hostId)
				if isTarget then
					local folder = machines.sessionFolder(cc, s.id)
					if folder then
						local probe = cache.get("vcs-probe",
							{ machine = target.machine, folder = folder, machineId = target.machine.id })
						if probe and type(probe.repos) == "table" then
							for _, rr in probe.repos do
								if type(rr) == "string" and matchesSlug(rr, slug) then
									return done(lastC, probe.root or folder)
								end
							end
						end
					end
				end
			end
			-- Strategy 4: nil → caller uses $HOME.
			return done(lastC, nil)
		end
		probeCandidate(target, cands[i], slug, function(path, c)
			if path then return done(c, path) end
			tryCands(c)
		end)
	end
	tryCands(nil)
end

return R
