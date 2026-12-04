--!strict
-- Typed tern.kv accessors. Keep every existing key name unchanged.
-- All keys are read/written only through this module after the refactor.

local S = {}

-- ---- Helpers ---------------------------------------------------------------

local function records(key: string): { [string]: any }
	local v = tern.kv.get(key)
	return if type(v) == "table" then v else {}
end

-- ---- panel-open (boolean, default true) ------------------------------------

function S.getPanelOpen(): boolean
	return tern.kv.get("panel-open") ~= false
end

function S.setPanelOpen(v: boolean): ()
	tern.kv.set("panel-open", v)
end

-- ---- section ("workspaces" | "arclets") ------------------------------------

function S.getSection(): string
	return if tern.kv.get("section") == "arclets" then "arclets" else "workspaces"
end

function S.setSection(v: string): ()
	tern.kv.set("section", v)
end

-- ---- ws-order ({ number }) -------------------------------------------------

function S.getWsOrder(): { number }
	local v = tern.kv.get("ws-order")
	return if type(v) == "table" then v else {}
end

function S.setWsOrder(ids: { number }): ()
	tern.kv.set("ws-order", ids)
end

-- ---- open ({ [string]: boolean }) ------------------------------------------

function S.getOpen(): { [string]: any }
	return records("open")
end

function S.setOpen(t: { [string]: any }): ()
	tern.kv.set("open", t)
end

-- ---- icebox ({ [string]: boolean }) ----------------------------------------

function S.getIcebox(): { [string]: any }
	return records("icebox")
end

function S.setIcebox(t: { [string]: any }): ()
	tern.kv.set("icebox", t)
end

-- ---- show-icebox (boolean) -------------------------------------------------

function S.getShowIcebox(): boolean
	return tern.kv.get("show-icebox") == true
end

function S.setShowIcebox(v: boolean): ()
	tern.kv.set("show-icebox", v)
end

-- ---- unseen ({ [string]: "done"|"failed" }) --------------------------------

function S.getUnseen(): { [number]: string }
	local saved = tern.kv.get("unseen")
	local out: { [number]: string } = {}
	if type(saved) == "table" then
		for k, v in saved do
			local id = tonumber(k)
			if id then out[id] = v end
		end
	end
	return out
end

function S.setUnseen(t: { [string]: any }?): ()
	tern.kv.set("unseen", t)
end

-- ---- agents ({ [string]: string }) -----------------------------------------
-- Maps "local" or ssh alias -> agent command ("omp", "claude", …).

function S.getAgents(): { [string]: string }
	return records("agents")
end

function S.getAgent(alias: string?): string
	local all = S.getAgents()
	local cmd = all[alias or "local"]
	return if type(cmd) == "string" and cmd ~= "" then cmd else "omp"
end

function S.setAgents(t: { [string]: any }): ()
	tern.kv.set("agents", t)
end

-- ---- autostart_at (number) -------------------------------------------------

function S.getAutostartAt(): number?
	local v = tern.kv.get("autostart_at")
	return if type(v) == "number" then v else nil
end

function S.setAutostartAt(t: number): ()
	tern.kv.set("autostart_at", t)
end

-- ---- jira-site / jira-email ------------------------------------------------

function S.getJiraSite(): string?
	local s = tern.kv.get("jira-site")
	return if type(s) == "string" and s ~= "" then s else nil
end

function S.setJiraSite(v: string): ()
	tern.kv.set("jira-site", v)
end

function S.getJiraEmail(): string?
	local v = tern.kv.get("jira-email")
	return if type(v) == "string" then v else nil
end

function S.setJiraEmail(v: string): ()
	tern.kv.set("jira-email", v)
end

-- ---- picker-start (string) -------------------------------------------------

function S.getPickerStart(): string?
	local v = tern.kv.get("picker-start")
	return if type(v) == "string" and tern.fs.exists(v) then v else nil
end

function S.setPickerStart(v: string): ()
	tern.kv.set("picker-start", v)
end

-- ---- panel-share (any) -----------------------------------------------------
-- Kept as passthrough; value is opaque (used by Tern remote share feature).

function S.getPanelShare(): any
	return tern.kv.get("panel-share")
end

function S.setPanelShare(v: any): ()
	tern.kv.set("panel-share", v)
end

return S
