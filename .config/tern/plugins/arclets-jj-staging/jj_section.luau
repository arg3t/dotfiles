--!nonstrict
-- jj_section.luau — harness-only amalgam.
-- All section modules inlined so the fixture system's flat require constraint is satisfied.
-- The staged files in sections/jj/ and services/jj.luau are the real deliverable;
-- this file exists only for the test harness.

local E  = require("./core/exec")
local C  = require("./core/cache")

-- ══════════════════════════════════════════════════════════════════════════════
-- services/jj (inline)
-- ══════════════════════════════════════════════════════════════════════════════

local JJ = {}

local RS, US = "\x1e", "\x1f"
JJ.RS, JJ.US = RS, US
JJ.MAX_DIFF = 200000

local TEMPLATE = '"\\x1e" ++ change_id.shortest(8) ++ "\\x1f" ++ commit_id.short(8) ++ "\\x1f"'
	.. ' ++ description.first_line() ++ "\\x1f" ++ author.email().local() ++ "\\x1f"'
	.. ' ++ bookmarks.join(" ")'
	.. ' ++ "\\x1f" ++ if(current_working_copy, "@") ++ if(conflict, "c") ++ if(empty, "e") ++ if(immutable, "i")'
	.. ' ++ "\\x1f" ++ committer.timestamp().ago()'
	.. ' ++ "\\x1f" ++ tags.join(" ")'
	.. ' ++ "\\x1f" ++ working_copies.map(|w| w.name()).join(" ") ++ "\\n"'

local GRAPH_GLYPHS = {
	["│"]=true,["─"]=true,["├"]=true,["┤"]=true,["┼"]=true,
	["┬"]=true,["┴"]=true,["╮"]=true,["╭"]=true,["╯"]=true,["╰"]=true,["~"]=true,[" "]=true,
}

local function cells(prefix, graph_only)
	local out, label = {}, nil
	for _, code in utf8.codes(prefix) do
		local g = utf8.char(code)
		if graph_only and label == nil and not GRAPH_GLYPHS[g] then label = "" end
		if label ~= nil then label = label .. g else table.insert(out, g) end
	end
	while out[#out] == " " do table.remove(out) end
	return out, label
end

function JJ.parse(out)
	local rows = {}
	for line in (out .. "\n"):gmatch("([^\n]*)\n") do
		local at = line:find(RS, 1, true)
		if at then
			local f = {}
			for part in (line:sub(at + 1) .. US):gmatch("(.-)" .. US) do table.insert(f, part) end
			table.insert(rows, {
				cells=cells(line:sub(1,at-1),false), id=f[1] or "", commit=f[2] or "",
				desc=f[3] or "", author=f[4] or "", bookmarks=f[5] or "", flags=f[6] or "",
				ago=f[7] or "", tags=f[8] or "", workspaces=f[9] or "",
			})
		else
			local cs, lbl = cells(line, true)
			table.insert(rows, { cells=cs, label=lbl })
		end
	end
	if rows[#rows] and #rows[#rows].cells == 0 and not rows[#rows].id then table.remove(rows) end
	return rows
end

function JJ.parse_summary(text)
	local files = {}
	for line in (text.."\n"):gmatch("([^\n]*)\n") do
		local status, shown = line:match("^(%u) (.+)$")
		if status then
			local path = shown:gsub("{(.-) => (.-)}", "%2"):gsub("//", "/")
			table.insert(files, { status=status, shown=shown, path=path })
		end
	end
	return files
end

function JJ.argv(args)
	local out = {"jj","--no-pager","--color","never"}
	for _, a in args do table.insert(out, a) end
	return out
end

function JJ.fileset(path)
	return 'file:"' .. path:gsub('[\\"]', function(c) return "\\"..c end) .. '"'
end

C.define("jj.op", {
	ttl_ms=3000, key=function(a) return a.machine.id..":"..a.folder end,
	machine=function(a) return a.machine end,
	run=function(a, done)
		E.run(a.machine, JJ.argv({"op","log","-n1","--no-graph","--ignore-working-copy","-T","id.short()"}),
			{cwd=a.folder,timeout_ms=10000}, function(r)
				if r.ok then done(r.stdout:gsub("%s+$",""), nil, false) else done(nil, r.stderr, r.unreachable) end
			end)
	end,
})

C.define("jj.log", {
	ttl_ms=86400000, key=function(a) return a.machine.id..":"..a.folder..":"..(a.op_id or "none") end,
	machine=function(a) return a.machine end,
	run=function(a, done)
		E.run(a.machine, JJ.argv({"log","--config","ui.graph.style=curved","--ignore-working-copy","-T",TEMPLATE}),
			{cwd=a.folder,timeout_ms=30000}, function(r)
				if r.ok then done({rows=JJ.parse(r.stdout)}, nil, false) else done(nil, r.stderr, r.unreachable) end
			end)
	end,
})

C.define("jj.files", {
	ttl_ms=30000, key=function(a) return a.machine.id..":"..a.folder..":"..a.rev end,
	machine=function(a) return a.machine end,
	run=function(a, done)
		E.run(a.machine, JJ.argv({"log","-r",a.rev,"--no-graph","--summary","-T",'description ++ "\\x1e\\n"'}),
			{cwd=a.folder,timeout_ms=30000}, function(r)
				if r.ok then
					local at = r.stdout:find(RS,1,true) or (#r.stdout+1)
					done({desc=r.stdout:sub(1,at-1), files=JJ.parse_summary(r.stdout:sub(at+2))}, nil, false)
				else done(nil, r.stderr, r.unreachable) end
			end)
	end,
})

function JJ.snapshot(m, folder, cb)
	E.run(m, JJ.argv({"log","-r","@","--no-graph","-T",""}), {cwd=folder,timeout_ms=30000}, cb or function() end)
end

function JJ.invalidate(m, folder)
	local mid = m.id
	C.invalidate("jj.op",    function(a) return a.machine.id==mid and a.folder==folder end)
	C.invalidate("jj.log",   function(a) return a.machine.id==mid and a.folder==folder end)
	C.invalidate("jj.files", function(a) return a.machine.id==mid and a.folder==folder end)
end

-- ══════════════════════════════════════════════════════════════════════════════
-- sections/jj/graph (inline)
-- ══════════════════════════════════════════════════════════════════════════════

local ui = tern.ui

local SEGMENTS = {
	["│"]={"v"},["─"]={"h"},["├"]={"v","hr"},["┤"]={"v","hl"},["┼"]={"v","h"},
	["┬"]={"vd","h"},["┴"]={"vu","h"},["╮"]={"cld"},["╭"]={"crd"},["╯"]={"cul"},["╰"]={"cur"},["~"]={"el"},
}
local UP   = {["│"]=true,["├"]=true,["┤"]=true,["┼"]=true,["┴"]=true,["╯"]=true,["╰"]=true,["~"]=true}
local DOWN = {["│"]=true,["├"]=true,["┤"]=true,["┼"]=true,["┬"]=true,["╮"]=true,["╭"]=true}
local CORNER = {["╯"]={-1,"cul"},["╮"]={-1,"cld"},["╭"]={1,"crd"},["╰"]={1,"cur"}}
local STUBS = {hr=true,hl=true}
local MAX_COLS = 32

local function is_node(g) return g~=nil and g~=" " and SEGMENTS[g]==nil end
local function has(flags,f) return type(flags)=="string" and flags:find(f,1,true)~=nil end

local function graph_box(rows, i, width)
	local row = rows[i]; local cs = row.cells; local n = math.min(#cs, MAX_COLS)
	local segs = {}
	local function seg(c, kind, lane)
		segs[c] = segs[c] or {}
		table.insert(segs[c], ui.el("span", {class="arc-jj-s arc-jj-"..kind.." arc-jj-k"..(lane%8)}))
	end
	local covered, bare = {}, {}
	for c = 1, n do
		local corner = CORNER[cs[c]]
		if corner then
			local dir = corner[1]; local j = c+dir
			while cs[j]=="─" do covered[j]=true; j=j+dir end
			bare[j]=true
			seg(math.min(c,j), corner[2].." arc-jj-w"..math.abs(c-j), (c-1)//2)
		end
	end
	for c = 1, n do
		local g = cs[c]; local lane = (c-1)//2
		if g==" " or covered[c] or CORNER[g] then -- skip
		elseif SEGMENTS[g] then
			for _, kind in SEGMENTS[g] do
				if not (bare[c] and STUBS[kind]) then seg(c, kind, lane) end
			end
		else
			local above = rows[i-1] and rows[i-1].cells[c]
			local below = rows[i+1] and rows[i+1].cells[c]
			if DOWN[above] or is_node(above) then seg(c,"vu",lane) end
			if UP[below]   or is_node(below) then seg(c,"vd",lane) end
			local f = row.flags or ""
			local look = if has(f,"c") then " arc-jj-conf" elseif has(f,"@") then " arc-jj-wc" elseif has(f,"i") then " arc-jj-imm" else ""
			seg(c, "dot"..look, lane)
		end
	end
	local kids = {}
	for c = 1, n do
		if segs[c] then table.insert(kids, ui.el("span",{class="arc-jj-c arc-jj-x"..(c-1)},segs[c])) end
	end
	return ui.el("div",{class="arc-jj-g arc-jj-w"..width},kids)
end

local function change_menu(row)
	local id = row.id; local frozen = has(row.flags,"i")
	local function item(act, label, extra)
		local it = {id="jj:"..act.."="..id, label=label}
		if extra then for k,v in extra do it[k]=v end end
		return it
	end
	local lock = if frozen then "Immutable — cannot rewrite" else false
	return {
		{header=id}, item("new","New change here"), item("edit","Edit this change",{disabled=lock}),
		item("describe","Describe…",{disabled=lock}), "-",
		item("squash","Squash into parent",{disabled=lock}), item("split","Split…",{disabled=lock}),
		item("move","Move…",{disabled=lock,detail="Then click the new parent; Alt-click inserts after it"}),
		item("rebase_trunk","Rebase on trunk",{disabled=lock}), item("duplicate","Duplicate"), item("revert","Revert (-B @)"),
		"-", item("push","Push (create bookmark)",{disabled=lock}), "-",
		item("abandon","Abandon",{danger=true,disabled=lock}),
		item("abandon_tree","Abandon with descendants",{danger=true,disabled=lock}),
	}
end

local function graph_row(rows, i, width, sel, moving)
	local row = rows[i]
	if not row.id or row.id=="" then
		local kids = {graph_box(rows,i,width)}
		if row.label then table.insert(kids, ui.text({ui.span(row.label,"dim em")})) end
		return ui.el("div",{class=if row.label then "arc-jj-row" else "arc-jj-row arc-jj-thin",key="g"..i},kids)
	end
	local flags = row.flags or ""
	local desc
	if row.desc~="" then desc=ui.text({ui.span(row.desc,if has(flags,"@") then "strong" else nil)})
	else desc=ui.text({ui.span(if has(flags,"e") then "(empty)" else "(no description)","muted em")}) end
	desc.p.truncate="end"; desc.p.grow=1; desc.p.min={w="14ch"}
	local kids = {graph_box(rows,i,width), desc}
	for w in (row.workspaces or ""):gmatch("%S+") do table.insert(kids, ui.badge(w.."@","accent")) end
	for b in (row.bookmarks or ""):gmatch("%S+") do table.insert(kids, ui.badge(b,"success")) end
	for t in (row.tags or ""):gmatch("%S+") do table.insert(kids, ui.badge(t,"info")) end
	if has(flags,"c") then table.insert(kids, ui.badge("conflict","error")) end
	local meta = ui.text({ui.span(row.id,"mono"),ui.span("  "..(if row.author~="" then row.author.." · " else "")..(row.ago or ""),"dim")})
	meta.p.truncate="end"; meta.p.shrink=6
	table.insert(kids, meta)
	return ui.el("div",{
		class=if has(flags,"i") then "arc-jj-row arc-jj-frozen" else "arc-jj-row",
		key=row.id..":"..tostring(i), title=row.commit, role="arc.jj.row",
		actions={click="jj:sel="..row.id,dblclick="jj:edit="..row.id,menu=change_menu(row)},
		mark=if moving==row.id then "drop" elseif sel==row.id then "pick" else nil,
	},kids)
end

-- ══════════════════════════════════════════════════════════════════════════════
-- sections/jj/diff (inline)
-- ══════════════════════════════════════════════════════════════════════════════

local D = {}
local MAX_DIFF_D = JJ.MAX_DIFF
local cur_diff = nil  -- { rev, path, folder, pane, text?, diff_err? }

function D.find_canvas(cx)
	for _, info in cx.canvas:list() do
		if info.owner==tern.plugin.id and info.title=="jj diff" then return info.pane end
	end
	return nil
end

local function build_diff_view(rev, path, text, diff_err)
	local mode = tern.kv.get("jj-diff-mode")
	if mode~="unified" and mode~="split" then mode=nil end
	local function choice(label, value)
		return ui.button(label,{on=mode==value,size="sm",actions={click="jj:mode="..(value or "")}})
	end
	local end_row = ui.node("row",{key="end",gap="xs"},{choice("Auto",nil),choice("Unified","unified"),choice("Split","split")})
	local body={}; local meta={ui.span("in "..rev,"mono")}; local has_diff=false
	if diff_err then
		table.insert(body, ui.text({ui.span(diff_err,"error")}))
	elseif not text then
		table.insert(body, ui.node("spinner",{style="dots"}))
	else
		local raw=text:sub(1,MAX_DIFF_D); local cut=#text>MAX_DIFF_D
		local hunk_start=raw:find("\n@@",1,true)
		local hunks=if hunk_start then raw:sub(hunk_start+1) else ""
		local header=raw:sub(1,hunk_start and hunk_start or #raw)
		local notes={}
		for line in header:gmatch("[^\n]+") do
			if not line:match("^diff %-%-git ") and not line:match("^index ")
				and not line:match("^%-%-%- ") and not line:match("^%+%+%+ ") then
				table.insert(notes,line)
			end
		end
		local adds,dels=0,0
		for line in hunks:gmatch("[^\n]+") do
			local s=line:sub(1,1)
			if s=="+" then adds=adds+1 elseif s=="-" then dels=dels+1 end
		end
		has_diff = hunks~=""
		if not has_diff then
			local nt=#notes>0 and table.concat(notes," · ") or "No text changes."
			table.insert(body, ui.text({ui.span(nt,"muted")}))
		else
			local d=ui.diff(hunks,path); d.p.mode=mode; table.insert(body,d)
		end
		if has_diff then
			table.insert(meta,1,ui.span("+"..adds.." ","ins num"))
			table.insert(meta,2,ui.span("−"..dels.."  ","del num"))
		end
		if has_diff and #notes>0 then table.insert(meta,ui.span("  "..table.concat(notes," · "),"muted")) end
		if cut then table.insert(body,ui.text({ui.span("Diff cut at "..MAX_DIFF_D.." bytes.","warning")})) end
	end
	local card = ui.card({ui.span(path,"path")},{end_row,table.unpack(body)},{
		key="file",icon="file",meta=meta,["end"]="main.file.end",inset=has_diff})
	return ui.col({card})
end

function D.show(cx, ctx, path)
	local m=ctx.machine; local folder=ctx.folder
	local rev=tern.kv.get("jj-open-"..folder)
	if not rev or not folder or not m then return end
	local spinner=build_diff_view(rev,path,nil,nil)
	local pane=D.find_canvas(cx)
	if pane then
		cur_diff={rev=rev,path=path,folder=folder,pane=pane}
		pcall(function() cx.canvas:set(pane,{title="jj diff",about=path.." · "..rev,view=spinner}) end)
	else
		local new_pane,err=cx.canvas:open({title="jj diff",about=path.." · "..rev,view=spinner,
			how="beside",target=ctx.content,focus=false})
		if not new_pane then pcall(function() cx:toast("error","Cannot open diff canvas",err or "") end); return end
		pane=new_pane; cur_diff={rev=rev,path=path,folder=folder,pane=pane}
	end
	E.run(m, JJ.argv({"diff","-r",rev,"--git","--",JJ.fileset(path)}), {cwd=folder,timeout_ms=30000}, function(r,cx2)
		if not cur_diff or cur_diff.rev~=rev or cur_diff.path~=path then return end
		if not cx2 then return end
		local text=r.ok and r.stdout or nil
		local diff_err=(not r.ok) and (r.stderr:gsub("%s+$","")) or nil
		cur_diff.text=text; cur_diff.diff_err=diff_err
		local view=build_diff_view(rev,path,text,diff_err)
		pcall(function() cx2.canvas:set(cur_diff.pane,{view=view}) end)
	end)
end

function D.refresh_mode(cx, folder)
	if not cur_diff or cur_diff.folder~=folder then return end
	local view=build_diff_view(cur_diff.rev,cur_diff.path,cur_diff.text,cur_diff.diff_err)
	pcall(function() cx.canvas:set(cur_diff.pane,{view=view}) end)
end

-- ══════════════════════════════════════════════════════════════════════════════
-- sections/jj/model (inline)
-- ══════════════════════════════════════════════════════════════════════════════

local MAX_ROWS = 150

local function jj_model(cx, ctx)
	local m=ctx and ctx.machine; local folder=ctx and ctx.folder
	if not m or not folder then
		return {repo_name="jj",machine_label="",machine_kind="local",folder="",rows={},
			total_rows=0,open=nil,files=nil,files_loading=false,files_err=nil,
			moving=nil,err="No folder",offline=false,loading=false,busy=nil}
	end
	local repo_name=folder:match("([^/]+)/?$") or folder
	local op_args={machine=m,folder=folder}
	local op_id,op_m=C.get("jj.op",op_args)
	local log_args={machine=m,folder=folder,op_id=op_id or "none"}
	local log_data,log_m=C.get("jj.log",log_args)
	local open=tern.kv.get("jj-open-"..folder)
	local files_data,files_m
	if open then files_data,files_m=C.get("jj.files",{machine=m,folder=folder,rev=open}) end
	local rows={}; local total=0
	if log_data then
		total=#log_data.rows; local n=math.min(total,MAX_ROWS)
		for i=1,n do rows[i]=log_data.rows[i] end
	end
	local err=log_m.err; if not err and not log_data then err=op_m.err end
	return {
		repo_name=repo_name, machine_label=m.alias or m.label or m.id, machine_kind=m.kind,
		folder=folder, rows=rows, total_rows=total, open=open, files=files_data,
		files_loading=open~=nil and files_m~=nil and (files_m.loading==true or (files_m.stale==true and files_data==nil)),
		files_err=(files_data==nil and files_m~=nil) and files_m.err or nil,
		moving=tern.kv.get("jj-moving-"..folder), err=err,
		offline=log_m.offline==true or op_m.offline==true,
		loading=log_m.loading==true or op_m.loading==true,
		busy=tern.kv.get("jj-busy-"..folder),
	}
end

-- ══════════════════════════════════════════════════════════════════════════════
-- sections/jj/view (inline)
-- ══════════════════════════════════════════════════════════════════════════════

local MAX_COLS_V = 32
local STATUS_TONE = {A="success",M="warning",D="error",R="info",C="info"}

local function btn(label, act)
	return ui.button(label,{size="sm",variant="quiet",actions={click="jj:"..act}})
end

local function jj_render(data)
	if not data then return {ui.text({ui.span("Loading…","muted")})} end
	local nodes={}
	local title=ui.text({ui.span(data.repo_name or "jj","strong"),ui.span("  "..(data.machine_label or ""),"dim")})
	title.p.grow=1; title.p.truncate="end"
	local bar={title}
	if data.offline then table.insert(bar,ui.badge("offline","warning")) end
	if data.busy then
		table.insert(bar,ui.node("spinner",{style="dots",label={ui.span(data.busy,"muted")}}))
	else
		table.insert(bar,btn("↻","refresh")); table.insert(bar,btn("Fetch","fetch")); table.insert(bar,btn("Undo","undo"))
	end
	table.insert(nodes,ui.row(bar))
	if data.moving then
		local mv=ui.text({ui.span("Moving ","muted"),ui.span(data.moving,"mono accent"),ui.span(" · click new parent  Alt-click inserts after","muted")})
		mv.p.grow=1; mv.p.truncate="end"
		table.insert(nodes,ui.row({mv,btn("Cancel","cancel")}))
	end
	if data.err and #data.rows==0 then
		table.insert(nodes,ui.text({ui.span(data.err,"error")})); return nodes
	end
	local width=1
	for _, row in data.rows do width=math.max(width,math.min(#row.cells,MAX_COLS_V)) end
	local graph_kids={}
	for i, row in data.rows do
		table.insert(graph_kids, graph_row(data.rows,i,width,data.open,data.moving))
		if row.id and row.id==data.open then
			local file_kids={}
			if data.files_loading and not data.files then
				table.insert(file_kids,ui.node("spinner",{style="dots"}))
			elseif data.files_err then
				table.insert(file_kids,ui.text({ui.span(data.files_err,"error")}))
			elseif data.files then
				if #data.files.files==0 then
					table.insert(file_kids,ui.text({ui.span("No changes.","muted")}))
				else
					for _, f in data.files.files do
						local tone=STATUS_TONE[f.status] or "muted"
						local ft=ui.text({ui.span(f.status,"mono strong "..tone),"  ",ui.span(f.shown,"path")})
						ft.p.key="fi:"..f.path; ft.p.truncate="end"; ft.p.actions={click="jj:file="..f.path}
						table.insert(file_kids,ft)
					end
				end
			end
			if #file_kids>0 then
				table.insert(graph_kids,ui.el("div",{class="arc-jj-files",key="files-"..row.id..":"..tostring(i)},file_kids))
			end
		end
	end
	if data.total_rows>#data.rows then
		table.insert(graph_kids,ui.el("div",{class="arc-jj-row arc-jj-thin",key="more"},{
			ui.text({ui.span("… "..(data.total_rows-#data.rows).." more","dim")})}))
	end
	table.insert(nodes,ui.el("div",{class="arc-jj-graph",role="arc.jj"},graph_kids))
	return nodes
end

-- ══════════════════════════════════════════════════════════════════════════════
-- sections/jj/actions (inline)
-- ══════════════════════════════════════════════════════════════════════════════

local MUTATIONS = {
	new=function(id) return "new",{"new",id} end,
	edit=function(id) return "edit",{"edit",id} end,
	squash=function(id) return "squash",{"squash","-r",id,"--use-destination-message"} end,
	rebase_trunk=function(id) return "rebase",{"rebase","-s",id,"-o","trunk()"} end,
	duplicate=function(id) return "dup",{"duplicate",id} end,
	revert=function(id) return "revert",{"revert","-r",id,"-B","@"} end,
	push=function(id) return "push",{"git","push","-c",id} end,
	abandon=function(id) return "abandon",{"abandon",id} end,
	abandon_tree=function(id) return "abandon",{"abandon",id.."::"} end,
	undo=function() return "undo",{"undo"} end,
	fetch=function() return "fetch",{"git","fetch"} end,
}

local function do_mutate(ctx, label, args, cx_t)
	local m=ctx.machine; local folder=ctx.folder
	tern.kv.set("jj-busy-"..folder,"jj "..label.."…")
	E.run(m, JJ.argv(args), {cwd=folder,timeout_ms=60000}, function(r,cx2)
		tern.kv.set("jj-busy-"..folder,nil)
		if not r.ok then
			local msg=r.stderr:match("Error: ([^\n]*)") or r.stderr:gsub("%s+$","")
			local cx_use=cx2 or cx_t
			if cx_use then pcall(function() cx_use:toast("error","jj "..label.." failed",msg) end) end
		end
		JJ.snapshot(m, folder, function() JJ.invalidate(m, folder) end)
	end)
end

local function jj_action(cx, act, value, ev, ctx)
	if not ctx or not ctx.machine or not ctx.folder then return false end
	local m=ctx.machine; local folder=ctx.folder
	if act=="refresh" then
		JJ.snapshot(m,folder,function() JJ.invalidate(m,folder) end); return true
	elseif act=="sel" then
		local moving=tern.kv.get("jj-moving-"..folder)
		if moving then
			tern.kv.set("jj-moving-"..folder,nil)
			if value~=moving then
				local alt=ev and ev.mods and table.find(ev.mods,"alt")
				do_mutate(ctx,if alt then "rebase" else "rebase",
					if alt then {"rebase","-r",moving,"-A",value} else {"rebase","-s",moving,"-o",value},cx)
			end
			return true
		end
		local cur=tern.kv.get("jj-open-"..folder)
		tern.kv.set("jj-open-"..folder,if cur==value then nil else value); return true
	elseif act=="edit" then do_mutate(ctx,"edit",{"edit",value},cx); return true
	elseif act=="file" then D.show(cx,ctx,value); return true
	elseif act=="mode" then
		tern.kv.set("jj-diff-mode",value~="" and value or nil); D.refresh_mode(cx,folder); return true
	elseif act=="move" then tern.kv.set("jj-moving-"..folder,value); return true
	elseif act=="cancel" then tern.kv.set("jj-moving-"..folder,nil); return true
	elseif act=="describe" then
		local log_data=C.get("jj.log",{machine=m,folder=folder,op_id="none"})
		local desc=""
		if log_data and log_data.rows then
			for _, r in log_data.rows do if r.id==value then desc=r.desc or ""; break end end
		end
		local id=value
		cx:prompt({value=desc,placeholder="Description"}):next(function(text,_,c2)
			if text==nil or not c2 then return end
			do_mutate(ctx,"describe",{"describe","-r",id,"-m",text},c2)
		end)
		return true
	elseif act=="split" then
		local host_spec=if m.kind=="local" then "local" else (m.alias or m.id)
		local ok,err=pcall(function() cx.hosts:terminal(host_spec,{cwd=folder,command="jj split -r "..value}) end)
		if not ok then pcall(function() cx:toast("error","Could not open terminal",tostring(err)) end) end
		return true
	elseif MUTATIONS[act] then
		local label,args=MUTATIONS[act](value); do_mutate(ctx,label,args,cx); return true
	end
	return false
end

-- ══════════════════════════════════════════════════════════════════════════════
-- Section contract (returned table consumed by window.luau)
-- ══════════════════════════════════════════════════════════════════════════════

return {
	id="jj", title="jj", icon="branch",
	model=jj_model,
	render=jj_render,
	action=jj_action,
	activate=function(cx,ctx)
		if not ctx or not ctx.machine or not ctx.folder then return end
		JJ.snapshot(ctx.machine,ctx.folder,function() JJ.invalidate(ctx.machine,ctx.folder) end)
	end,
}
