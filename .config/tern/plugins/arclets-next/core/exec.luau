--!strict
-- E.run / E.script: run a command on a Machine (local or ssh). Never raises.
-- unreachable = true only on ssh machines: exit 255 or timeout with no output.
-- PATH resolved once per machine via `$SHELL -lic` (markers \036…\036), cached.
-- ControlMaster: /tmp/arclets-<USER>/%C created inline at each ssh launch (umask 077).
-- Max 4 in flight per machine, FIFO queue; slot counted correctly on dequeue.
local machines = require("./machines")
export type Machine = machines.Machine

local E = {}

-- ----- Result type ----------------------------------------------------------

export type Result = {
	ok: boolean,
	status: number,
	stdout: string,
	stderr: string,
	timed_out: boolean,
	unreachable: boolean,
	why: string,
}

-- kind must be passed so we never mark local commands unreachable.
local function result(r: any, kind: "local" | "ssh"): Result
	local to = r.timed_out == true
	-- Unreachable only for ssh: exit 255 (ssh itself failed), or timeout with
	-- completely empty output (the ssh process never got a reply at all).
	local unr = kind == "ssh" and (r.status == 255 or (to and r.stdout == "" and r.stderr == ""))
	local text = (if r.stderr ~= "" then r.stderr else r.stdout or ""):gsub("%s+$", "")
	return {
		ok          = r.status == 0,
		status      = r.status or -1,
		stdout      = r.stdout or "",
		stderr      = r.stderr or "",
		timed_out   = to,
		unreachable = unr,
		why = if to then "timed out"
		      elseif unr then "host unreachable"
		      else text:sub(-300),
	}
end

-- ----- ControlMaster socket dir ---------------------------------------------
-- Based on USER (present in the env), not UID (shell variable, usually absent).
-- The directory is created inline with every ssh call so it exists before ssh
-- tries to place a socket there. See sshWrapper() below.

local CTL_DIR = "/tmp/arclets-" .. (tern.getenv("USER") or "unknown")

-- Wraps an ssh argv so the ctl dir is created (umask 077) before ssh runs.
-- argv must be the full ssh argument list starting with "-o BatchMode…".
local function sshWrapper(argv: { string }): { string }
	-- /bin/sh -c 'umask 077; mkdir -p "$1" || exit 255; shift; exec /usr/bin/ssh "$@"' sh <CTL_DIR> <argv…>
	local cmd = { "/bin/sh", "-c",
		'umask 077; mkdir -p "$1" || exit 255; shift; exec /usr/bin/ssh "$@"',
		"sh", CTL_DIR }
	for _, a in argv do table.insert(cmd, a) end
	return cmd
end

-- ----- PATH resolution (once per machine) -----------------------------------

local FALLBACK_PATH = "/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin"
	.. ":$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin"
	.. ":$HOME/.local/bin:$HOME/.cargo/bin"
	.. ":/opt/homebrew/bin:/usr/local/bin"

local pathCache: { [string]: string } = {}
local pathInflight: { [string]: boolean } = {}
local pathWaiters: { [string]: { (string) -> () } } = {}

local function pathFor(m: Machine, cb: (string) -> ()): ()
	local id = m.id
	if pathCache[id] then return cb(pathCache[id]) end
	if not pathWaiters[id] then pathWaiters[id] = {} end
	table.insert(pathWaiters[id], cb)
	if pathInflight[id] then return end
	pathInflight[id] = true

	local marker = "\036"
	local script = 'printf "' .. marker .. '%s' .. marker .. '" "$PATH"'
	local argv: { string }
	if m.kind == "ssh" then
		argv = sshWrapper({
			"-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
			"-o", "ControlMaster=auto", "-o", "ControlPath=" .. CTL_DIR .. "/%C",
			"-o", "ControlPersist=300", "-o", "LogLevel=ERROR",
			m.alias :: string,
			"exec \"$SHELL\" -lic " .. E.quote(script),
		})
	else
		local shell = tern.getenv("SHELL") or "/bin/sh"
		argv = { shell, "-lic", script }
	end

	local ok, err = pcall(tern.process.run, argv, { timeout_ms = 15000 }, function(r)
		pathInflight[id] = nil
		local path = (r.stdout or ""):match(marker .. "([^" .. marker .. "]+)" .. marker) or FALLBACK_PATH
		pathCache[id] = path
		local waiters = pathWaiters[id] or {}
		pathWaiters[id] = nil
		for _, w in waiters do w(path) end
	end)
	if not ok then
		tern.log.warn("arclets exec: PATH resolve failed: " .. tostring(err))
		pathInflight[id] = nil
		pathCache[id] = FALLBACK_PATH
		local waiters = pathWaiters[id] or {}
		pathWaiters[id] = nil
		for _, w in waiters do w(FALLBACK_PATH) end
	end
end

-- ----- Concurrency queue (max 4 per machine) --------------------------------

local inflight: { [string]: number } = {}
local queues:   { [string]: { () -> () } } = {}
local MAX = 4

-- Forward declaration needed because withSlot and dequeue call each other
-- indirectly via releaseSlot → dequeue.
local dequeue: (string) -> ()

local function withSlot(id: string, fn: () -> ()): ()
	if (inflight[id] or 0) < MAX then
		inflight[id] = (inflight[id] or 0) + 1
		fn()
	else
		if not queues[id] then queues[id] = {} end
		table.insert(queues[id], fn)
	end
end

local function releaseSlot(id: string): ()
	inflight[id] = math.max(0, (inflight[id] or 1) - 1)
	dequeue(id)
end

-- Claim a slot for the next queued fn, then run it.
dequeue = function(id: string): ()
	local q = queues[id]
	if not q or #q == 0 then return end
	local fn = table.remove(q, 1)
	inflight[id] = (inflight[id] or 0) + 1  -- claim the slot before calling fn
	fn()
end

-- ----- Core run -------------------------------------------------------------

function E.quote(s: string): string
	return "'" .. s:gsub("'", "'\\''") .. "'"
end

type Opts = { cwd: string?, timeout_ms: number?, stdin: string? }?

function E.run(m: Machine, argv: { string }, opts: Opts, cb: (Result, any?) -> ()): ()
	-- Guard: reject anything that is not a properly typed Machine.
	-- Passing a Target ({id,label,machine,hostId}) instead of a Machine silently
	-- fell through to local before this check was added.
	if m.kind ~= "local" and m.kind ~= "ssh" then
		local why = "exec: not a Machine (kind=" .. tostring(m.kind) .. ")"
		tern.log.warn("arclets " .. why)
		tern.timer(0, function(c) cb({
			ok = false, status = -1, stdout = "", stderr = why,
			timed_out = false, unreachable = false, why = why,
		} :: Result, c) end)
		return
	end
	if m.kind == "ssh" and (not m.alias or m.alias == "") then
		local why = "exec: ssh Machine has no alias"
		tern.log.warn("arclets " .. why)
		tern.timer(0, function(c) cb({
			ok = false, status = -1, stdout = "", stderr = why,
			timed_out = false, unreachable = false, why = why,
		} :: Result, c) end)
		return
	end
	local timeout = (opts and opts.timeout_ms) or 30000
	local cwd = opts and opts.cwd
	local id = m.id
	local kind = m.kind

	withSlot(id, function()
		pathFor(m, function(path: string)
			local cmd: { string }
			if kind == "ssh" then
				local words = {}
				for _, a in argv do table.insert(words, E.quote(a)) end
				local script = 'export PATH="' .. path .. ':$PATH"; '
					.. (if cwd then "cd " .. E.quote(cwd) .. " || exit 97; " else "")
					.. "exec " .. table.concat(words, " ")
				cmd = sshWrapper({
					"-o", "BatchMode=yes",
					"-o", "ConnectTimeout=10",
					"-o", "ControlMaster=auto",
					"-o", "ControlPath=" .. CTL_DIR .. "/%C",
					"-o", "ControlPersist=300",
					"-o", "LogLevel=ERROR",
					m.alias :: string,
					script,
				})
			else
				cmd = { "/bin/sh", "-c", 'export PATH="' .. path .. ':$PATH"; exec "$@"', "sh",
					table.unpack(argv) }
			end
			local pOpts: { timeout_ms: number, cwd: string? } = {
				timeout_ms = timeout,
				cwd = if kind == "local" then cwd else nil,
			}
			local ok, err = pcall(tern.process.run, cmd, pOpts, function(r, cx)
				releaseSlot(id)
				cb(result(r, kind), cx)
			end)
			if not ok then
				releaseSlot(id)
				cb({
					ok = false, status = -1, stdout = "", stderr = tostring(err),
					timed_out = false, unreachable = false,
					why = tostring(err):sub(-300),
				} :: Result, nil)
			end
		end)
	end)
end

function E.script(m: Machine, sh: string, args: { string }, opts: Opts, cb: (Result, any?) -> ()): ()
	E.run(m, { "/bin/sh", "-c", sh, "sh", table.unpack(args) }, opts, cb)
end

return E
