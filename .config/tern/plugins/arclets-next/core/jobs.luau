--!nonstrict
-- Generic step-tracked async jobs (the Arclets "ops" system, extracted).
-- The Arclets section reads J.list() and J.busy for its model.
--
-- J.init({redraw, later, refresh})   wire hooks (called by arclets model.init)
-- J.new(id, title, first, note?, extras?)  create a job, return it
-- J.get(id)                               look up an existing job
-- J.finish(cx, job, err?, title?, sub?)   complete; auto-drop after 4 s on success
-- J.drop(id)                              remove immediately
-- J.list()                                JSON-encodable array for the view
-- J.redraw()                              call the redraw hook
-- J.busy                                  { entityId → status string }

local J = {}

local hooks = {
	redraw  = function() end,
	later   = function(ms, fn) tern.timer(ms, fn) end,
	refresh = function() end,
}

-- Mutable job tables (module-private).
J.busy   = {}  -- entityId -> "starting…" / "setting up…" / etc.
local ops      = {}  -- id -> job
local opOrder  = {}  -- ordered list of ids

function J.init(h)
	hooks = h
end

function J.redraw()
	hooks.redraw()
end

-- Look up an existing job by id. Returns nil if no such job.
function J.get(id)
	return ops[id]
end

-- Create (or re-create if finished) a job.
-- first:  label for the first step
-- note:   optional detail string for the first step
-- extras: optional array of {label, line?} appended after the first step
function J.new(id, title, first, note, extras)
	local steps = { { label = first, detail = note } }
	if extras then
		for _, s in extras do table.insert(steps, { label = s.label, line = s.line }) end
	end
	local job = { id = id, title = title, steps = steps, step = 1, finished = false }
	if not ops[id] then table.insert(opOrder, id) end
	ops[id] = job
	return job
end

function J.drop(id)
	ops[id] = nil
	for i, x in opOrder do
		if x == id then table.remove(opOrder, i); break end
	end
end

-- Mark a job done (or failed). Clears the entity's busy flag, toasts,
-- schedules auto-drop on success, calls the refresh hook, then redraws.
function J.finish(cx, job, err, title, sub)
	job.finished = true
	job.err      = err
	if job.name then J.busy[job.name] = nil end
	if err then
		pcall(function() cx:toast("error", "Failed: " .. job.title, err) end)
	else
		job.step = #job.steps + 1
		if title then pcall(function() cx:toast("success", title, sub) end) end
		hooks.later(4000, function()
			if ops[job.id] == job then J.drop(job.id); hooks.redraw() end
		end)
	end
	hooks.refresh()
	hooks.redraw()
end

-- Returns an array of JSON-encodable job snapshots for the view.
function J.list()
	local out = {}
	for _, id in opOrder do
		local job = ops[id]
		if job then
			local steps = {}
			for i, s in job.steps do
				local st = if i < job.step then "done"
					elseif i == job.step then (if job.err then "fail" else "run")
					else "todo"
				table.insert(steps, {
					label  = s.label,
					detail = if st == "fail" then job.err else s.detail,
					status = st,
				})
			end
			table.insert(out, {
				id       = job.id,
				title    = job.title,
				steps    = steps,
				finished = job.finished,
				err      = job.err,
			})
		end
	end
	return out
end

return J
