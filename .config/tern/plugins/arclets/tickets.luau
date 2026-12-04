--!nonstrict
-- Tickets named by a bookmark, branch, workspace or session (ENG-123), looked up in Linear (GraphQL)
-- and Jira Cloud (REST) from this Mac with your tokens, which live in the macOS keychain
-- (tern.secrets). A key whose prefix is one of your Linear teams goes to Linear, any other to Jira.
local T = {}

local TTL_MS = 10 * 60 * 1000
local cache = {} -- key -> { at, info | false, inflight }
local linearTeams = nil -- set of team keys, once fetched
local tokens = {} -- name -> string | false, read once from the keychain
local hooks = { redraw = function() end }

function T.init(h) hooks = h end

-- The first ABC-123 in any of the texts (not chore/stage-1: the prefix is upper case).
function T.keyOf(...)
	for _, text in { ... } do
		if type(text) == "string" then
			local key = text:match("%f[%w](%u[%u%d]*%-%d+)%f[%W]")
			if key then return key end
			-- Branches and workspaces are often lower case: eng-123-fix.
			key = text:match("%f[%w](%a[%a%d]*%-%d+)%f[%W]")
			if key and key:match("%a%a") then return key:upper() end
		end
	end
	return nil
end

local function token(name, cb)
	if tokens[name] ~= nil then return cb(tokens[name] or nil) end
	tern.secrets.get(name):next(function(v)
		tokens[name] = if type(v) == "string" and v ~= "" then v else false
		cb(tokens[name] or nil)
	end)
end

function T.jiraSite()
	local s = tern.kv.get("jira-site")
	return if type(s) == "string" and s ~= "" then s else nil
end

local function linear(query, variables, cb)
	token("linear-token", function(tok)
		if not tok then return cb(nil, "no Linear token") end
		tern.fetch("https://api.linear.app/graphql", {
			method = "POST",
			headers = { ["Content-Type"] = "application/json", Authorization = tok },
			body = tern.json.encode({ query = query, variables = variables or {} }),
			timeout_ms = 15000,
		}, function(r)
			if r.error or r.status ~= 200 then return cb(nil, r.error or ("Linear answered " .. r.status)) end
			local ok, data = pcall(tern.json.decode, r.body)
			if not ok or type(data) ~= "table" then return cb(nil, "Linear sent unexpected data") end
			cb(data.data, nil)
		end)
	end)
end

local function teams(cb)
	if linearTeams then return cb(linearTeams) end
	linear("query { teams(first: 250) { nodes { key } } }", nil, function(data)
		local set = {}
		for _, t in (data and data.teams and data.teams.nodes) or {} do set[t.key] = true end
		if data then linearTeams = set end
		cb(set)
	end)
end

local function fromLinear(key, cb)
	linear("query($id: String!) { issue(id: $id) { identifier title url state { name type } } }", { id = key }, function(data, err)
		local i = data and data.issue
		if not i then return cb(nil, err) end
		cb({ source = "linear", key = i.identifier, title = i.title, url = i.url,
			status = i.state and i.state.name, done = i.state and (i.state.type == "completed" or i.state.type == "canceled") })
	end)
end

local function fromJira(key, cb)
	local site, email = T.jiraSite(), tern.kv.get("jira-email")
	if not site or type(email) ~= "string" then return cb(nil, "Jira is not set up") end
	token("jira-token", function(tok)
		if not tok then return cb(nil, "no Jira token") end
		tern.fetch("https://" .. site .. "/rest/api/3/issue/" .. key .. "?fields=summary,status", {
			headers = { Accept = "application/json", Authorization = "Basic " .. tern.base64.encode(email .. ":" .. tok) },
			timeout_ms = 15000,
		}, function(r)
			if r.error or r.status ~= 200 then return cb(nil, r.error or ("Jira answered " .. r.status)) end
			local ok, data = pcall(tern.json.decode, r.body)
			local f = ok and type(data) == "table" and data.fields
			if not f then return cb(nil, "Jira sent unexpected data") end
			local cat = f.status and f.status.statusCategory and f.status.statusCategory.key
			cb({ source = "jira", key = data.key or key, title = f.summary, url = "https://" .. site .. "/browse/" .. (data.key or key),
				status = f.status and f.status.name, done = cat == "done" })
		end)
	end)
end

-- The ticket for `key` from the cache (nil while unknown, false when neither service has it);
-- a miss starts a lookup that redraws when it lands.
function T.get(key)
	if not key then return nil end
	local e = cache[key]
	if e and (e.inflight or tern.now() - e.at < TTL_MS) then return e.info end
	e = e or { info = nil }
	e.inflight, e.at = true, tern.now()
	cache[key] = e
	local function done(info)
		e.inflight, e.at = false, tern.now()
		e.info = info or false
		hooks.redraw()
	end
	teams(function(set)
		local prefix = key:match("^(%u[%u%d]*)%-")
		if set[prefix] then return fromLinear(key, function(info) done(info) end) end
		fromJira(key, function(info)
			if info then return done(info) end
			-- Not in Jira (or no Jira): Linear may still know it.
			fromLinear(key, function(info2) done(info2) end)
		end)
	end)
	return e.info
end

-- A ticket's URL without a lookup, for links before the details arrive.
function T.guessUrl(key)
	local site = T.jiraSite()
	return if site then "https://" .. site .. "/browse/" .. key else nil
end

-- Setup -----------------------------------------------------------------------------------------

local function ask(cx, opts, fn)
	cx:prompt(opts):next(function(v, _, c)
		if c and v ~= nil then fn(c, (v:gsub("^%s+", ""):gsub("%s+$", ""))) end
	end)
end

-- A token: what you typed or pasted, or the clipboard's text. The field starts with the word
-- "clipboard" selected, so copying the token and pressing ↵ works even where pasting into
-- Tern's prompt does not (an empty field does not submit).
local CLIPBOARD = "clipboard"
local function askToken(cx, placeholder, fn)
	ask(cx, { value = CLIPBOARD, placeholder = placeholder, icon = "lock", action = "save" }, function(c, tok)
		if tok ~= "" and tok ~= CLIPBOARD then return fn(c, tok) end
		tern.process.run({ "/usr/bin/pbpaste" }, { timeout_ms = 5000 }, function(r, c2)
			local clip = ((r.stdout or ""):gsub("^%s+", ""):gsub("%s+$", ""))
			if not c2 then return end
			if clip == "" or clip:find("%s") then return c2:toast("error", "No token on the clipboard", "Copy the token, then try again") end
			fn(c2, clip)
		end)
	end)
end

function T.setupJira(cx)
	ask(cx, { value = T.jiraSite() or "databricks.atlassian.net", placeholder = "Jira site (your-company.atlassian.net)", icon = "server", action = "next" }, function(c, site)
		site = site:gsub("^https?://", ""):gsub("/.*$", "")
		if site == "" then return end
		local mail = tern.kv.get("jira-email")
		ask(c, { value = if type(mail) == "string" then mail else "", placeholder = "Your Atlassian account email", icon = "user", action = "next" }, function(c2, email)
			if email == "" then return end
			askToken(c2, "Jira API token (id.atlassian.com → Security → API tokens)", function(_, tok)
				-- Check the token before keeping it. A cx is valid only in the callback that got it,
				-- so every step below uses its own.
				tern.fetch("https://" .. site .. "/rest/api/3/myself", {
					headers = { Accept = "application/json", Authorization = "Basic " .. tern.base64.encode(email .. ":" .. tok) },
					timeout_ms = 15000,
				}, function(r, c4)
					if r.error or r.status ~= 200 then
						if c4 then c4:toast("error", "Jira did not accept that token", r.error or ("HTTP " .. r.status .. " from " .. site)) end
						return
					end
					local ok, me = pcall(tern.json.decode, r.body)
					local who = (ok and type(me) == "table" and me.displayName) or email
					tern.kv.set("jira-site", site)
					tern.kv.set("jira-email", email)
					tern.secrets.set("jira-token", tok):next(function(_, err, c5)
						tokens["jira-token"] = nil
						table.clear(cache)
						if c5 then
							if err then c5:toast("error", "Could not store the Jira token", tostring(err))
							else c5:toast("success", "Jira connected", who .. " on " .. site) end
						end
						hooks.redraw()
					end)
				end)
			end)
		end)
	end)
end

function T.setupLinear(cx)
	askToken(cx, "Linear personal API key (Settings → Account → Security & access)", function(_, tok)
		tern.fetch("https://api.linear.app/graphql", {
			method = "POST",
			headers = { ["Content-Type"] = "application/json", Authorization = tok },
			body = tern.json.encode({ query = "query { viewer { name } }" }),
			timeout_ms = 15000,
		}, function(r, c2)
			local ok, data = pcall(tern.json.decode, r.body or "")
			local name = ok and type(data) == "table" and data.data and data.data.viewer and data.data.viewer.name
			if r.error or r.status ~= 200 or not name then
				if c2 then c2:toast("error", "Linear did not accept that key", r.error or ("HTTP " .. r.status)) end
				return
			end
			tern.secrets.set("linear-token", tok):next(function(_, err, c3)
				tokens["linear-token"], linearTeams = nil, nil
				table.clear(cache)
				if c3 then
					if err then c3:toast("error", "Could not store the Linear key", tostring(err))
					else c3:toast("success", "Linear connected", name) end
				end
				hooks.redraw()
			end)
		end)
	end)
end

return T
