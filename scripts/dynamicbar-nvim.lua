-- Local Dynamic Bar bridge. No buffer contents or register values are exported.
if vim.g.dynamicbar_bridge_loaded then return end
local uv=vim.uv or vim.loop
local pid=uv.os_getpid()
local function ps(id,field) return vim.trim(vim.fn.system({'/bin/ps','-p',tostring(id),'-o',field..'='})) end
local anchor=pid
local tty=ps(pid,'tty')
-- Neovim's built-in TUI may be a separate parent process of its RPC server.
local parent=tonumber(ps(pid,'ppid'))
if parent and vim.fn.fnamemodify(ps(parent,'comm'),':t')=='nvim' then
 local pt=ps(parent,'tty'); if pt:match('^ttys%d+$') then anchor=parent; tty=pt end
end
if not tty:match('^ttys%d+$') then return end
local dir=vim.fn.expand('~/.config/btt/cache/nvim')
vim.fn.mkdir(dir,'p',448); uv.fs_chmod(dir,448)
local base=dir..'/'..tty..'-'..pid
local socket=base..'.sock'
-- macOS Unix socket path limit: fail closed if too long.
if #socket>=100 then return end
local ok,address=pcall(vim.fn.serverstart,socket); if not ok or address~=socket then return end
vim.g.dynamicbar_bridge_loaded = true
local timer=uv.new_timer()
local symbols={}; local symbolbuf=-1; local symboltick=-1
local function tree_symbols(b)
 local out={}; local ok,parser=pcall(vim.treesitter.get_parser,b)
 if not ok or not parser then return out end
 local good,trees=pcall(parser.parse,parser); if not good or not trees or not trees[1] then return out end
 local seen=0
 local types={function_definition=true,function_declaration=true,function_item=true,method_definition=true,method_declaration=true,class_definition=true,class_declaration=true,struct_item=true,enum_item=true,interface_declaration=true,impl_item=true}
 local function walk(n)
  if seen>=12000 or #out>=200 then return end; seen=seen+1
  if types[n:type()] then
   local names=n:field('name'); local name=names[1]
   if not name then local decl=n:field('declarator')[1]; while decl and not name do if decl:type():find('identifier') then name=decl else decl=decl:field('declarator')[1] end end end
   if name then local l,c=n:range(); local value=vim.treesitter.get_node_text(name,b); if type(value)=='string' and #value<200 then out[#out+1]={name=value,line=l+1,col=c} end end
  end
  for child in n:iter_children() do if seen>=12000 or #out>=200 then break end; if child:named() then walk(child) end end
 end
 pcall(walk,trees[1]:root()); return out
end
local function cursor_color(b,pos)
 local line=vim.api.nvim_buf_get_lines(b,pos[1]-1,pos[1],false)[1] or ''; local col=pos[2]+1
 local function match_at(pattern)
  local from=1
  while from<=#line do local a,z,x,y,w=line:find(pattern,from); if not a then break end; if a<=col and col<=z then return x,y,w end; from=z+1 end
 end
 local hex=match_at('(#%x%x%x%x%x%x)%f[^%x]'); if hex then return hex end
 local r,g,bl=match_at('rgb%(%s*(%d+)%s*,%s*(%d+)%s*,%s*(%d+)%s*%)')
 if r then r,g,bl=tonumber(r),tonumber(g),tonumber(bl); if r<=255 and g<=255 and bl<=255 then return string.format('#%02X%02X%02X',r,g,bl) end end
 return ''
end
local function plugin(name) local ok,m=pcall(require,name); if ok then return m end end
local function snapshot()
 local b=vim.api.nvim_get_current_buf(); local w=vim.api.nvim_get_current_win(); local pos=vim.api.nvim_win_get_cursor(w)
 local ds={}; local counts={0,0,0,0}
 for _,d in ipairs(vim.diagnostic.get(b)) do
  local s=d.severity or 4; counts[s]=(counts[s] or 0)+1
  if #ds<250 then ds[#ds+1]={line=d.lnum+1,col=d.col,message=vim.fn.strcharpart((d.message or ''):gsub('%s+',' '),0,240),severity=s,source=d.source or ''} end
 end
 local buffers={}; for _,i in ipairs(vim.api.nvim_list_bufs()) do if vim.bo[i].buflisted and vim.api.nvim_buf_is_valid(i) and #buffers<150 then buffers[#buffers+1]={id=i,name=vim.fn.fnamemodify(vim.api.nvim_buf_get_name(i),':t'),modified=vim.bo[i].modified,active=i==b} end end
 local lsps={}; for _,c in ipairs(vim.lsp.get_clients({bufnr=b})) do lsps[#lsps+1]={name=c.name} end
 local marks={}; for _,m in ipairs(vim.fn.getmarklist(b)) do if m.mark:match("^'[a-z]$") then marks[#marks+1]={name=m.mark,line=m.pos[2],col=math.max(0,m.pos[3]-1)} end end
 local regs={}; for _,r in ipairs(vim.split('abcdefghijklmnopqrstuvwxyz0123456789','')) do if vim.fn.getregtype(r)~='' then regs[#regs+1]={name=r} end end
 local wins={}; for _,i in ipairs(vim.api.nvim_tabpage_list_wins(0)) do wins[#wins+1]={id=i,name=vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(i)),':t')} end
 local search={}; if vim.v.hlsearch==1 then local success,x=pcall(vim.fn.searchcount,{maxcount=1000,timeout=30}); if success then search=x end end
 local undo=vim.fn.undotree(); local undos={{id=0}}; local function collect(entries) for _,e in ipairs(entries or {}) do if #undos>=200 then return end; undos[#undos+1]={id=e.seq}; collect(e.alt) end end; collect(undo.entries); table.sort(undos,function(a,b) return a.id<b.id end)
 local color=cursor_color(b,pos)
 local g=vim.b[b].gitsigns_status_dict or {}
 local data={pid=pid,anchor=anchor,tty=tty,socket=socket,exe=vim.v.progpath,buf=b,file=vim.fn.fnamemodify(vim.api.nvim_buf_get_name(b),':t'),ft=vim.bo[b].filetype,mode=vim.api.nvim_get_mode().mode,modified=vim.bo[b].modified,line=pos[1],col=pos[2]+1,total=vim.api.nvim_buf_line_count(b),diagnostics=ds,counts=counts,buffers=buffers,lsps=lsps,marks=marks,registers=regs,windows=wins,search=search,undos=undos,undo=undo.seq_cur,color=color,git={head=g.head or '',added=g.added or 0,changed=g.changed or 0,removed=g.removed or 0},symbols=symbolbuf==b and symboltick==vim.api.nvim_buf_get_changedtick(b) and symbols or {},dap=vim.fn.isdirectory(vim.fn.stdpath('data')..'/lazy/nvim-dap')==1}
 local encoded=vim.json.encode(data); local f=io.open(base..'.tmp','w'); if f then f:write(encoded); f:close(); uv.fs_chmod(base..'.tmp',384); uv.fs_rename(base..'.tmp',base..'.json') end
end
local last_error=''
local function publish()
 timer:stop(); timer:start(100,0,vim.schedule_wrap(function()
  local success,err=pcall(snapshot)
  if not success then last_error=tostring(err) else last_error='' end
 end))
end
vim.api.nvim_create_user_command('DynamicBarStatus',function()
 print('Dynamic Bar bridge: '..base..'.json'..(last_error~='' and (' | error: '..last_error) or (uv.fs_stat(base..'.json') and ' (ready)' or ' (waiting for snapshot)')))
end,{})
local group=vim.api.nvim_create_augroup('DynamicBarBridge',{clear=true})
vim.api.nvim_create_autocmd({'BufEnter','BufAdd','BufDelete','BufModifiedSet','ModeChanged','CursorMoved','CursorMovedI','DiagnosticChanged','TextChanged','TextChangedI','WinEnter','WinClosed','LspAttach','LspDetach','CmdlineLeave','FocusGained'},{group=group,callback=publish})
vim.api.nvim_create_autocmd('User',{group=group,pattern='GitSignsUpdate',callback=publish})
vim.api.nvim_create_autocmd('VimLeavePre',{group=group,callback=function() timer:stop(); timer:close(); uv.fs_unlink(base..'.json'); uv.fs_unlink(base..'.tmp'); pcall(vim.fn.serverstop,socket) end})
function _G.DynamicBarAction(raw)
 local ok,req=pcall(vim.json.decode,raw); if not ok or type(req)~='table' then return 'Invalid request' end
 local op,a=req.op,req.arg; local b=vim.api.nvim_get_current_buf()
 if req.buf~=b then return 'Buffer changed' end
 if vim.api.nvim_get_mode().mode:sub(1,1)=='c' then return 'Exit command-line mode first' end
 local function perform()
  if op=='jump' then local l=math.max(1,math.min(vim.api.nvim_buf_line_count(b),tonumber(a.line) or 1)); local c=math.max(0,math.min(#(vim.api.nvim_buf_get_lines(b,l-1,l,false)[1] or ''),tonumber(a.col) or 0)); vim.api.nvim_win_set_cursor(0,{l,c}); if a.fix then vim.lsp.buf.code_action() end
  elseif op=='buffer' then if vim.api.nvim_buf_is_valid(a) and vim.bo[a].buflisted then vim.api.nvim_set_current_buf(a) end
  elseif op=='close' then if vim.api.nvim_buf_is_valid(a) and vim.bo[a].buflisted and not vim.bo[a].modified then vim.api.nvim_buf_delete(a,{force=false}) else error('Save buffer first') end
  elseif op=='save' then vim.cmd.write()
  elseif op=='codeaction' then vim.lsp.buf.code_action()
  elseif op=='format' then local c=plugin('conform'); if c then c.format({async=true,lsp_format='fallback'}) else vim.lsp.buf.format({async=true}) end
  elseif op=='symbols' then
   symbols=tree_symbols(b); symbolbuf=b; symboltick=vim.api.nvim_buf_get_changedtick(b)
   local tick=symboltick
   local available=false; for _,client in ipairs(vim.lsp.get_clients({bufnr=b})) do if client:supports_method('textDocument/documentSymbol',b) then available=true end end
   if not available then return end
   vim.lsp.buf_request_all(b,'textDocument/documentSymbol',{textDocument={uri=vim.uri_from_bufnr(b)}},function(results)
    if not vim.api.nvim_buf_is_valid(b) or symbolbuf~=b or symboltick~=tick or vim.api.nvim_buf_get_changedtick(b)~=tick then return end
    local fallback=symbols; symbols={}
    local function add(items) for _,s in ipairs(items or {}) do local r=s.selectionRange or s.range or (s.location and s.location.range); if r and #symbols<200 then symbols[#symbols+1]={name=s.name,line=r.start.line+1,col=0}; add(s.children) end end end
    for _,r in pairs(results) do add(r.result) end; if #symbols==0 then symbols=fallback end; publish()
   end)
  elseif op=='git' then local g=plugin('gitsigns'); if not g then error('Gitsigns unavailable') end; local f=({next='next_hunk',prev='prev_hunk',preview='preview_hunk',stage='stage_hunk',blame='blame_line'})[a]; if f then g[f]() end
  elseif op=='window' then if vim.api.nvim_win_is_valid(a) and vim.api.nvim_win_get_tabpage(a)==vim.api.nvim_get_current_tabpage() then vim.api.nvim_set_current_win(a) end
  elseif op=='split' then if a=='horizontal' then vim.cmd.split() elseif a=='vertical' then vim.cmd.vsplit() elseif a=='close' then vim.api.nvim_win_close(vim.api.nvim_get_current_win(),false) end
  elseif op=='search' then local p=vim.fn.getreg('/'); if p~='' then vim.fn.search(p,a=='prev' and 'b' or '') end
  elseif op=='register' then if type(a)=='string' and a:match('^[a-z0-9]$') then if vim.api.nvim_get_mode().mode~='n' then error('Normal mode required') end; vim.cmd.normal({args={'"'..a..'p'},bang=true}) end
  elseif op=='undo' then if type(a)=='number' and a>=0 and a==math.floor(a) then vim.cmd('undo '..a) end
  elseif op=='files' then local s=plugin('snacks'); if s then s.picker.files() else error('Snacks unavailable') end
  elseif op=='run' then local path=vim.api.nvim_buf_get_name(b); local ft=vim.bo[b].filetype; if path=='' or vim.bo[b].modified then error('Save file first') end; local exe=({python='python3',sh='sh',javascript='node',lua='lua',scilab='scilab-cli'})[ft]; local args=exe and {exe,path} or nil; local cwd=vim.fn.getcwd(); if ft=='scilab' then args={exe,'-nb','-f',path} elseif ft=='rust' then local manifest=vim.fs.find('Cargo.toml',{path=vim.fs.dirname(path),upward=true})[1]; if manifest then exe='cargo'; args={'cargo','run'}; cwd=vim.fs.dirname(manifest) end end; if not args then error('Unsupported file type') end; if vim.fn.executable(exe)~=1 then error('Interpreter or tool not installed') end; vim.cmd('botright new'); if vim.fn.jobstart(args,{term=true,cwd=cwd})<=0 then error('Could not launch program') end
  elseif op=='debug' then local d=plugin('dap'); if not d then error('DAP unavailable') end; local f=( {['continue']='continue',over='step_over',into='step_into',out='step_out',breakpoint='toggle_breakpoint'})[a]; if f then d[f]() end
  else error('Unsupported action') end
 end
 local success,err=pcall(perform); publish(); return success and 'OK' or tostring(err):sub(1,180)
end
publish()
