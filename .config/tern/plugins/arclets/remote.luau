--!strict
-- Runs a command on the machine a session lives on: this Mac, or a remote Tern host over SSH
-- (Tern names remote hosts by their SSH alias, such as arca.ssh or arclet_<name>.ssh). Every
-- command is an argv list; over SSH each argument is single-quoted, so nothing is shell text.

local R = {}

-- Non-interactive shells, and Tern started from the Dock, miss the folders Nix (nix-darwin's
-- per-user profile too), mise and installers use.
local PATH = "/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"

function R.quote(s: string): string
	return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- `host` is nil for this Mac, else an SSH alias. `opts.cwd` is a folder on that machine.
function R.run(host: string?, argv: { string }, opts: { cwd: string?, timeout_ms: number? }, cb: (r: any, cx: any) -> ())
	local timeout = opts.timeout_ms or 30000
	local cmd: { string }
	if host then
		local words = {}
		for _, a in argv do table.insert(words, R.quote(a)) end
		local script = 'export PATH="' .. PATH .. ':$PATH"; '
			.. (if opts.cwd then "cd " .. R.quote(opts.cwd) .. " || exit 97; " else "")
			.. "exec " .. table.concat(words, " ")
		-- One shared connection per host keeps polls fast; BatchMode never waits on a prompt.
		cmd = { "/usr/bin/ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
			"-o", "ControlMaster=auto", "-o", "ControlPath=/tmp/arclets-ssh-%C", "-o", "ControlPersist=300",
			"-o", "LogLevel=ERROR", host, script }
	else
		cmd = { "/bin/sh", "-c", 'PATH="' .. PATH .. ':$PATH" exec "$@"', "sh", table.unpack(argv) }
	end
	local ok, err = pcall(tern.process.run, cmd, { timeout_ms = timeout, cwd = if host then nil else opts.cwd }, cb)
	if not ok then
		cb({ status = -1, stdout = "", stderr = tostring(err), timed_out = false }, nil)
	end
end

-- A shell script run with positional arguments ($1, $2, …) on the session's machine.
function R.script(host: string?, script: string, args: { string }, opts: { cwd: string?, timeout_ms: number? }, cb: (r: any, cx: any) -> ())
	R.run(host, { "/bin/sh", "-c", script, "sh", table.unpack(args) }, opts, cb)
end

return R
