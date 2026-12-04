--!nonstrict
-- Local provider: this Mac, always ready.
-- spec = {} (no fields required)
-- done(c, target?, err?) — c is the cx passed in (local calls are synchronous)

local machines = require("../../core/machines")

local P = {}
P.kind = "local"

local function makeTarget()
	local m = machines.localMachine()
	return { id = "local", label = "this Mac", machine = m, hostId = nil }
end

function P.status(_cx, _spec)
	return { state = "ready", target = makeTarget() }
end

function P.ensure(cx, _spec, _job, done)
	done(cx, makeTarget(), nil)
end

return P
