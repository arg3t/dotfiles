--!nonstrict
-- Shared "make an SSH alias a connected Tern host" chain.
-- No Arclet knowledge here; alias is passed in.
--
-- done callbacks carry a fresh cx as the first argument: done(c, host?, err?)
-- so callers never touch a stale window context after a long async step.
--
-- job.noAutoFinish = true  prevents bootstrap calling jobs.finish on success
-- (used by multi-step callers like the PR Guide flow that track more steps).
-- Error paths always call jobs.finish regardless of noAutoFinish.
--
-- B.SETUP_STEPS  – progress step table
-- B.run(cx, al, job, {go}, done(c, host?, err?))   full chain
-- B.connect(cx, al, job, {go}, done(c, host?, err?))  skip setup if already connected

local exec  = require("../core/exec")
local hosts = require("../core/hosts")
local jobs  = require("../core/jobs")

local B = {}
local local_ = (require("../core/machines")).localMachine()

local SETUP_POLL_MS = 400

B.SETUP_STEPS = {
	{ label = "Logging in over SSH",     line = "Logging in over SSH" },
	{ label = "Looking around",          line = "Looking around" },
	{ label = "Installing Tern",         line = "Installing Tern" },
	{ label = "Starting Tern's service", line = "Starting Tern's service" },
	{ label = "Finding the way there",   line = "Finding the way there" },
	{ label = "Checking Tern's service" },
	{ label = "Connecting this window" },
}

-- Parse progress from a `tern remote setup` log file.
local function readLog(job, path, first)
	local ok, text = pcall(tern.fs.read, path, 256 * 1024)
	if not ok then return nil end
	local cur = first
	for line in text:gmatch("[^\n]+") do
		local note = line:match("^  (%S.*)$")
		if note then
			job.steps[cur].detail = note:sub(1, 200)
		else
			for i = first, #job.steps do
				local want = job.steps[i].line
				if want and line:sub(1, #want) == want then cur = i end
			end
		end
	end
	job.step = math.max(job.step, cur)
	return text
end

-- Restart tern-remote if its binary on disk was replaced (happens right after first boot).
local CHECK_SERVICE = 'p=$(systemctl --user show -p MainPID --value tern-remote 2>/dev/null); '
	.. 'case "$(readlink /proc/$p/exe 2>/dev/null)" in '
	.. '*"(deleted)") systemctl --user restart tern-remote && sleep 2 && echo restarted ;; '
	.. '*) echo ok ;; esac'

local function checkService(al, cb)
	local m = { id = al, kind = "ssh", alias = al, label = al }
	exec.script(m, CHECK_SERVICE, {}, { timeout_ms = 60000 }, function(r, c)
		if not r.ok then
			cb("could not check: " .. r.why, c)
		elseif r.stdout:find("restarted", 1, true) then
			cb("restarted it (program replaced)", c)
		else
			cb("running", c)
		end
	end)
end

-- Add the host address from setup; retry once if the first session-start fails.
-- done(c, host?, err?) — c is always a fresh cx from the async chain.
local function connectHost(cx, job, al, go, address, retried, done)
	job.step = #job.steps
	jobs.redraw()
	if not cx then
		jobs.finish(cx, job, "the window closed before it could connect")
		return done(cx, nil, "window closed")
	end
	local before = cx.hosts:current().id
	local ok, err = pcall(function()
		cx.hosts:add(address):next(function(added, err2, c)
			if (err2 or not added) and not retried
				and tostring(err2):find("could not start", 1, true) then
				job.step = #job.steps - 1
				jobs.redraw()
				return checkService(al, function(detail, c2)
					job.steps[#job.steps - 1].detail = detail
					connectHost(c2, job, al, go, address, true, done)
				end)
			end
			if err2 or not added then
				jobs.finish(c, job, err2 or "no host")
				return done(c, nil, tostring(err2 or "no host"))
			end
			if c then
				hosts.forgetStale(c, added.id, al)
				if go then c.hosts:switch(added.id)
				else pcall(c.hosts.switch, c.hosts, before) end
			end
			-- Respect noAutoFinish: skip success toast/auto-drop if caller wants to continue.
			if not job.noAutoFinish then
				local label = (if go then "Connected to " else "Added ") .. al
					.. (if go then "" else " as a Tern host")
				jobs.finish(c, job, nil, label)
			end
			done(c, added, nil)
		end)
	end)
	if not ok then
		jobs.finish(cx, job, tostring(err))
		done(cx, nil, tostring(err))
	end
end

-- Log-polled `tern remote setup`, then checkService, then connectHost.
local function runSetup(job, al, go, done)
	local first = job.step
	local log = tern.plugin.data .. "/setup-" .. al .. ".log"
	pcall(tern.fs.remove, log)
	local running = true
	local function tick()
		if not running then return end
		readLog(job, log, first)
		jobs.redraw()
		tern.timer(SETUP_POLL_MS, tick)
	end
	exec.script(local_, 'exec tern remote setup "$1" >"$2" 2>&1', { al, log },
		{ timeout_ms = 300000 }, function(r, cx)
		running = false
		local text = readLog(job, log, first) or ""
		local address = text:match("\nAdded %S+ %(([^)]+)%) to your hosts")
		if not r.ok or not address then
			local last = (text:gsub("%s+$", "")):match("([^\n]*)$")
			job.steps[job.step].detail = nil
			local msg = if r.timed_out then "timed out"
				else (last ~= "" and last or "tern remote setup failed")
			jobs.finish(cx, job, msg)
			return done(cx, nil, msg)
		end
		job.step = #job.steps - 1
		jobs.redraw()
		checkService(al, function(detail, c2)
			job.steps[#job.steps - 1].detail = detail
			connectHost(c2, job, al, go, address, false, done)
		end)
	end)
	tick()
end

-- Full setup: tern remote setup → checkService → connectHost.
function B.run(cx, al, job, opts, done)
	runSetup(job, al, opts and opts.go or false, done)
end

-- Connect-only: skip setup, add the existing saved address directly.
-- Falls back to full setup if no saved entry is found.
function B.connect(cx, al, job, opts, done)
	local go = opts and opts.go or false
	local h = hosts.find(cx, al)
	if h then
		if go then pcall(function() cx.hosts:switch(h.id) end) end
		done(cx, h, nil)
		return
	end
	runSetup(job, al, go, done)
end

return B
