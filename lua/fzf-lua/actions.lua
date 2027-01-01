---@diagnostic disable: need-check-nil
---@diagnostic disable-next-line: deprecated
local uv = vim.uv or vim.loop
local utils = require "fzf-lua.utils"
local path = require "fzf-lua.path"
local libuv = require "fzf-lua.libuv"

---@class fzf-lua.actions
---@field expect fun(actions: table, opts: fzf-lua.config.Resolved): string[]?, string[]?
---@field [string] fun(items: string[], opts: fzf-lua.config.Resolved): any
local M = {}

---Capture the expanded `field_index` before the action is dispatched.
---`field_index` was previously only expanded for `exec_silent` actions, so
---regular actions (e.g. `reuse` in the CLI profile) only received the selected
---entries and never the extra fields such as `$FZF_POS`.
---@param key string
---@param field_index string
---@param opts table
---@return string
local action_fields_recorder = function(key, field_index, opts)
  return require("fzf-lua.shell").stringify_data2(function(items)
    opts.__action_fields = opts.__action_fields or {}
    -- An all-empty capture means the field expression produced no values
    -- (e.g. no selection), treat it as absent so `actions.act` falls back
    -- to the entries table instead of passing empty fields to the action.
    local is_empty = true
    for _, item in ipairs(items or {}) do
      if item ~= "" then
        is_empty = false
        break
      end
    end
    if is_empty then
      opts.__action_fields[key] = nil
    else
      opts.__action_fields[key] = items
    end
  end, opts, field_index)
end

-- return fzf '--expect=' string from actions keyval tbl
-- on fzf >= 0.53 add the `prefix` key to the bind flags
-- https://github.com/junegunn/fzf/issues/3829#issuecomment-2143235993
---@param actions table
---@param opts table
---@return string[]?, string[]?
M.expect = function(actions, opts)
  if not actions then return nil end
  local expect = {}
  local binds = {}
  for k, v in pairs(actions) do
    -- actions that starts with _underscore are internal ashouldn't be set as fzf binds
    -- the user can then use a custom bind and map it to the _underscore action using:
    --   keymap = { fzf = { ["backward-eof"] = "print(_myaction)+accept" } },
    --   actions = { ["_myaction"] = function(sel, opts) ... end,
    (function()
      -- Lua 5.1 goto compatiblity hack (function wrap)
      -- Ignore `false` actions and execute-silent/reload actions
      if not v or type(v) == "table" and v._ignore or k:match("^_") then return end
      k = k == "default" and "enter" or k
      v = type(v) == "table" and v or { fn = v }
      if utils.has(opts, "fzf", { 0, 53 }) then
        -- `print(...)` action was only added with fzf 0.53
        -- NOTE: we can no longer combine `--expect` and `--bind` as this will
        -- print an extra empty line regardless of the pressaed keybind (#1241)
        --
        -- Capture `field_index` for regular actions (e.g. `reuse`) before
        -- dispatching, mimicking the `exec_silent` conversion which receives
        -- the expanded fields as its selection. Selection-changing prefixes
        -- (e.g. `select-all`) must run first so the recorder sees the same
        -- selection fzf accepts. `execute-silent` blocks until the recorder
        -- exits, so the fields are available when `actions.act` runs after
        -- fzf exits.
        local prefix = v.prefix and v.prefix:gsub("accept$", ""):gsub("%+$", "") or ""
        local prefix_bind = prefix ~= "" and (prefix .. "+") or ""
        local recorder = v.field_index and not v.exec_silent
          and ("execute-silent(%s)+"):format(action_fields_recorder(k, v.field_index, opts))
          or ""
        table.insert(binds, string.format("%s:print(%s)+%s%saccept", k, k, prefix_bind, recorder))
      elseif utils.has(opts, "sk") then
        -- skim deprecated `--expect`, instead `accept(<key>)` should be used
        -- skim does not yet support case sensitive alt-shift binds, they are ignored
        -- if k:match("^alt%-%u") then return end
        if type(v.prefix) == "string" and not v.prefix:match("%+$") then
          v.prefix = v.prefix .. "+"
        end
        table.insert(binds, string.format("%s:%saccept(%s)", k, v.prefix or "", k))
      elseif k ~= "enter" then
        -- Skim does not support case sensitive alt-shift binds
        -- which are supported with fzf since version 0.25
        if not utils.has(opts, "sk") or not k:match("^alt%-%u") then
          table.insert(expect, k)
        end
      end
    end)()
  end
  return #expect > 0 and expect or nil, #binds > 0 and binds or nil
end

---@param selected string[]
---@param opts fzf-lua.config.Resolved
---@return string?, string[]?
M.normalize_selected = function(selected, opts)
  -- The below separates the keybind from the item(s)
  -- and makes sure 'selected' contains only item(s) or {}
  -- so it can always be enumerated safely
  if not selected then return end
  ---@diagnostic disable-next-line: unnecessary-assert
  local actions = assert(opts.actions)
  -- Backward compat, "default" action trumps "enter"
  if actions.default then actions.enter = actions.default end
  if utils.has(opts, "fzf", { 0, 53 }) or utils.has(opts, "sk") then
    -- Using the new `print` action keybind is expected at `selected[1]`
    -- NOTE: if `--select-1|-q` was used we'll be missing the keybind
    -- since `-1` triggers "accept" assume "enter" (#1589)
    -- NOTE2: pressing a bind when no results are present also meets
    -- the condtion `#selected ==1` so make sure `selected[1]` is not
    -- an action (e.g. pressing `esc` when no results, #1594)
    if selected and #selected == 1 and not actions[selected[1]] then
      table.insert(selected, 1, "enter")
    end
    local entries = vim.deepcopy(selected)
    local keybind = table.remove(entries, 1)
    return keybind, entries
  else
    -- 1. If there are no additional actions but the default,
    --    the selected table will contain the selected item(s)
    -- 2. If at least one non-default action was defined, our 'expect'
    --    function above sent fzf the '--expect` flag, from `man fzf`:
    --      When this option is set, fzf will print the name of the key pressed as the
    --      first line of its output (or as the second line if --print-query is also used).
    if utils.tbl_count(actions) > 1 or not actions.enter then
      -- After removal of query (due to `--print-query`), keybind should be in item #1
      -- when `--expect` is present, default (enter) keybind prints an empty string
      local entries = vim.deepcopy(selected)
      local keybind = table.remove(entries, 1)
      if #keybind == 0 then keybind = "enter" end
      return keybind, entries
    else
      -- Only default (enter) action exists, no `--expect` was specified
      -- therefore enter was pressed and no empty line in `selected[1]`
      return "enter", selected
    end
  end
end

M.act = function(selected, opts)
  if not selected then return end
  local actions = opts.actions
  local keybind, entries = M.normalize_selected(selected, opts)
  -- fzf >= 0.53 and `--exit-0`
  if not keybind or not entries then return end
  local action = actions[keybind]
  -- Backward compat, was action defined as "default"
  if not action and keybind == "enter" then
    action = actions.default
  end
  if type(action) == "table" then
    -- Two types of action as table:
    --   (1) map containing action properties (reload, noclose, etc)
    --   (2) array of actions to be executed serially
    if action.fn then
      -- Actions with `field_index` receive the expanded fields captured by
      -- `execute-silent` before fzf accepted, falling back to the entries when
      -- no capture happened (e.g. custom binds or fzf < 0.53).
      local fields
      if action.field_index and opts.__action_fields then
        fields = opts.__action_fields[keybind]
        opts.__action_fields[keybind] = nil
      end
      action.fn(fields or entries, opts)
    else
      for _, f in ipairs(action) do
        f(entries, opts)
      end
    end
  elseif type(action) == "function" then
    action(entries, opts)
  elseif type(action) == "string" then ---@cast action string
    vim.cmd(action)
  else
    utils.warn(("unsupported action: '%s', type:%s"):format(keybind, type(action)))
  end
end

-- Dummy abort action for `esc|ctrl-c|ctrl-q`
M.dummy_abort = function(_, o)
  -- try to resume mode if `complete` is set
  if o.complete and o.__CTX.mode == "i" then
    vim.cmd [[noautocmd lua vim.api.nvim_feedkeys('i', 'n', true)]]
  end
end

M.resume = function(_, _)
  require("fzf-lua").resume()
end

---requested buffer already loaded in the current window (split?)
---@param buf? integer
---@param fullpath string
---@return boolean
local is_curbuf = function(buf, fullpath)
  local curbuf = vim.api.nvim_win_get_buf(0)
  return buf == curbuf or path.equals(fullpath, vim.api.nvim_buf_get_name(curbuf))
end

---@param bufnr integer
---@return boolean? success
local set_buf = function(bufnr)
  -- wipe unnamed empty buffers (e.g. "new") on switch
  local bufhidden
  if vim.bo.buftype == "" and vim.bo.filetype == ""
    and vim.api.nvim_buf_line_count(0) == 1 and vim.api.nvim_buf_get_lines(0, 0, -1, false)[1] == ""
    and vim.api.nvim_buf_get_name(0) == "" and not vim.bo.modified then
    bufhidden = vim.bo.bufhidden
    vim.bo.bufhidden = "wipe"
  end
  -- https://github.com/ibhagwan/fzf-lua/issues/2681#issuecomment-4275010045
  vim.cmd.stopinsert()
  -- NOTE: nvim_set_current_buf will load the buffer if needed
  -- calling bufload will mess up `BufReadPost` autocmds
  -- vim.fn.bufload(bufnr)
  local ok, _ = pcall(vim.api.nvim_set_current_buf, bufnr)
  -- When `:set nohidden && set confirm`, neovim will invoke the save dialog
  -- and confirm with the user when trying to switch from a dirty buffer, if
  -- user cancelles the save dialog pcall will fail with:
  -- Vim:E37: No write since last change (add ! to override)
  if not ok then
    if bufhidden then vim.bo.bufhidden = bufhidden end
    return
  end
  vim.bo[bufnr].buflisted = true
  return true
end

---@return boolean
local can_replace_buf = function(buf)
  return vim.o.hidden or vim.o.confirm
    or vim.o.autowriteall or not utils.buffer_is_dirty(buf, true, true)
end

---@param vimcmd string?
---@param selected string[]
---@param opts fzf-lua.config.Resolved
---@param bufedit boolean?
---@return string?
M.vimcmd_entry = function(vimcmd, selected, opts, bufedit)
  vim.api.nvim_set_current_win(vim.bo.bt == "quickfix" and vim.fn.win_getid(vim.fn.winnr("#")) or 0)
  for i, sel in ipairs(selected) do
    (function()
      -- Lua 5.1 goto compatiblity hack (function wrap)
      local entry = path.entry_to_file(sel, opts, opts._uri)
      local fullpath = entry.bufname or entry.uri and entry.uri:match("^[%a%-]+://(.*)")
        or entry.path
      -- Something is not right, goto next entry
      if not fullpath then return end
      if not path.is_absolute(fullpath) then
        -- cwd priority is first user supplied, then original call cwd
        -- technically we should never get to the `uv.cwd()` fallback
        fullpath = path.join({ opts.cwd or opts._cwd or utils.cwd(), fullpath })
      end
      -- Always open files relative to the current win/tab cwd (#1854)
      -- We normalize the path or Windows will fail with directories starting
      -- with special characters, for example "C:\app\(web)" will be translated
      -- by neovim to "c:\app(web)" (#1082)
      local relpath = path.normalize(path.relative_to(fullpath, utils.cwd()))
      -- "<none>" could be set by `autocmds`
      if relpath == "<none>" then return end
      -- Can't be called from term window (for example, "reload" actions) due to
      -- nvim_exec2(): Vim(normal):Can't re-enter normal mode from terminal mode
      -- NOTE: we do not use `opts.__CTX.bufnr` as caller might be the fzf term
      if not utils.is_term_buffer(0) then
        vim.cmd("normal! m`")
      end
      if bufedit then
        local layoutcmd = not vimcmd and utils.wo.winfixbuf and "split" or vimcmd
        if layoutcmd ~= vimcmd then
          utils.warn("'winfixbuf' is set for current window, will open in a split.")
        end
        if layoutcmd then
          vim.cmd(layoutcmd)
        elseif not is_curbuf(entry.bufnr, fullpath) and not can_replace_buf() then
          return utils.warn("Unable to add buffer %s", fullpath)
        end
        -- NOTE: URI entries only execute new buffers (new|vnew|tabnew)
        -- and later use `utils.jump_to_location` to load the buffer
        if not entry.uri and not is_curbuf(entry.bufnr, fullpath) then
          -- error loading buffer or save dialog cancelled
          local buf = entry.bufnr or vim.fn.bufadd(relpath) or 0
          if buf == 0 or not set_buf(buf) then
            return utils.warn("Unable to add buffer %s", fullpath)
          end
        end
      else
        vim.cmd(("%s %s"):format(vimcmd, relpath))
      end
      -- Reload actions from fzf's (buf/arg del, etc) window end here
      if vim.bo.ft == "fzf" then return end
      -- Java LSP entries, 'jdt://...' or LSP locations
      if entry.uri and entry.range then
        -- pcall for two failed cases
        -- (1) nvim_exec2(): Vim(normal):Can't re-enter normal mode from terminal mode
        -- (2) save dialog cancellation
        pcall(
          utils.jump_to_location, { uri = entry.uri, range = entry.range }, "utf-16", opts.reuse_win
        )
      elseif (not entry.line or entry.line == 0) and entry.ctag then
        local re = utils.ctag_to_magic(entry.ctag)
        if utils.vim_regex(re, opts) then
          vim.api.nvim_win_set_cursor(0, { 1, 0 })
          vim.fn.search(re, "W")
        end
      elseif not opts.no_action_set_cursor and (entry.line > 0 or entry.col > 0) then
        -- Make sure we have valid line/column
        -- e.g. qf lists from files (no line/col), dap_breakpoints
        pcall(vim.api.nvim_win_set_cursor, 0, {
          (math.max(1, entry.line --[[@as integer]]) --[[@as integer]]),
          (math.max(1, entry.col --[[@as integer]]) - 1 --[[@as integer]]),
        })
      end
      -- Only "zz" after the last entry is loaded into the origin buffer
      if i == #selected and not opts.no_action_zz and not utils.is_term_buffer(0) then
        vim.cmd("norm! zvzz")
      end
    end)()
  end
end

-- file actions
M.file_edit = function(selected, opts)
  M.vimcmd_entry(nil, selected, opts, true)
end

M.file_split = function(selected, opts)
  M.vimcmd_entry("split", selected, opts, true)
end

M.file_vsplit = function(selected, opts)
  M.vimcmd_entry("vsplit", selected, opts, true)
end

M.file_tabedit = function(selected, opts)
  -- local vimcmd = "tab split | <auto>"
  M.vimcmd_entry("tabnew | setlocal bufhidden=wipe", selected, opts, true)
end

M.file_open_in_background = function(selected, opts)
  M.vimcmd_entry("badd", selected, opts)
end

local sel_to_qf = function(selected, opts, is_loclist)
  local qf_list = {}
  for i = 1, #selected do
    local file = path.entry_to_file(selected[i], opts)
    local text = path.entry_to_text(assert(file.stripped), opts)
    qf_list[#qf_list + 1] = {
      bufnr = file.bufnr,
      filename = file.bufname or file.path or file.uri,
      lnum = file.line or 0,
      valid = 1,
      col = file.col,
      text = text,
    }
  end
  table.sort(qf_list, function(a, b)
    if a.filename ~= b.filename then return a.filename < b.filename end
    if a.lnum ~= b.lnum then return a.lnum < b.lnum end
    return a.col < b.col
  end)

  local cmd = utils.get_info().cmd
  local title = string.format(
    "[FzfLua] %s%s", cmd and cmd .. ": " or "", utils.resume_get("query", opts) or ""
  )
  if is_loclist then
    vim.fn.setloclist(0, {}, " ", { nr = "$", items = qf_list, title = title })
  else
    vim.fn.setqflist({}, " ", { nr = "$", items = qf_list, title = title })
  end
  local opener = opts[is_loclist and "lopen" or "copen"]
  if type(opener) == "function" then
    opener(selected, opts)
  elseif opener ~= false then
    vim.cmd(opener or (is_loclist and "botright lopen" or "botright copen"))
  end
end

M.list_del = function(selected, opts)
  ---@diagnostic disable-next-line: unnecessary-assert
  local winid = assert(opts.__CTX.winid)
  local list = opts.is_loclist and vim.fn.getloclist(winid) or vim.fn.getqflist()
  local bufs = vim.tbl_map(function(s) return tonumber(s:match("%[(%d+)%]")) end, selected)
  local buf_del = utils.list_to_map(bufs)
  local newlist = vim.tbl_filter(function(l) return not buf_del[l.bufnr] end, list)
  if opts.is_loclist then
    vim.fn.setloclist(winid, newlist, "r")
  else
    vim.fn.setqflist(newlist, "r")
  end
end

M.file_sel_to_qf = function(selected, opts)
  sel_to_qf(selected, opts)
end

M.file_sel_to_ll = function(selected, opts)
  sel_to_qf(selected, opts, true)
end

M.file_edit_or_qf = function(selected, opts)
  if #selected > 1 then
    return M.file_sel_to_qf(selected, opts)
  else
    return M.file_edit(selected, opts)
  end
end

M.file_switch = function(selected, opts)
  if not selected[1] then return false end
  -- If called from `:FzfLua tabs` switch to requested tab/win
  local tabh0, winid0 = selected[1]:match("(%d+)\t(%d+)%)")
  local tabh = utils.tointeger(tabh0)
  local winid = utils.tointeger(winid0)
  if tabh and winid then
    vim.api.nvim_set_current_tabpage(tabh)
    vim.api.nvim_set_current_win(winid)
    return true
  end
  local entry = path.entry_to_file(selected[1], opts)
  if not entry.bufnr then
    -- Search for the current entry's filepath in buffer list
    local fullpath = assert(entry.path)
    if not path.is_absolute(fullpath) then
      fullpath = path.join({ opts.cwd or utils.cwd(), fullpath })
    end
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      local bname = vim.api.nvim_buf_get_name(b)
      if bname == fullpath then
        entry.bufnr = b
        break
      end
    end
  end
  -- Entry isn't an existing buffer, abort
  if not entry.bufnr then return false end
  if not utils.is_term_buffer(0) then vim.cmd("normal! m`") end
  winid = utils.winid_from_tabh(0, entry.bufnr)
  if not winid then return false end
  vim.api.nvim_set_current_win(winid)
  if entry.line > 0 or entry.col > 0 then
    pcall(vim.api.nvim_win_set_cursor, 0, {
      (math.max(1, entry.line --[[@as integer]]) --[[@as integer]]),
      (math.max(1, entry.col --[[@as integer]]) - 1 --[[@as integer]]),
    })
  end
  if not utils.is_term_buffer(0) and not opts.no_action_zz then vim.cmd("norm! zvzz") end
  return true
end

M.file_switch_or_edit = function(selected, opts)
  if not M.file_switch({ selected[1] }, opts) then
    M.file_edit({ selected[1] }, opts)
  end
end

M.buf_edit = M.file_edit
M.buf_split = M.file_split
M.buf_vsplit = M.file_vsplit
M.buf_tabedit = M.file_tabedit
M.buf_sel_to_qf = M.file_sel_to_qf
M.buf_sel_to_ll = M.file_sel_to_ll
M.buf_edit_or_qf = M.file_edit_or_qf
M.buf_switch = M.file_switch
M.buf_switch_or_edit = M.file_switch_or_edit

M.buf_del = function(selected, opts)
  for _, sel in ipairs(selected) do
    local entry = path.entry_to_file(sel, opts)
    if entry.bufnr then
      if not utils.buffer_is_dirty(entry.bufnr, true, false)
        or vim.api.nvim_buf_call(entry.bufnr, function()
          return utils.save_dialog(entry.bufnr)
        end) then
        vim.api.nvim_buf_delete(entry.bufnr, { force = true })
      end
    end
  end
end

local function arg_exec(cmd, selected, opts)
  for _, sel in ipairs(selected) do
    (function()
      local entry = path.entry_to_file(sel, opts)
      local relpath = entry.bufname or entry.path
      assert(relpath, "entry doesn't contain filepath")
      if not relpath then return end
      if path.is_absolute(relpath) then
        relpath = path.relative_to(relpath, utils.cwd())
      end
      vim.cmd(cmd .. " " .. string.gsub(relpath, " ", [[\ ]]))
    end)()
  end
end

M.arg_add = function(selected, opts)
  arg_exec("argadd", selected, opts)
  ---@diagnostic disable-next-line: param-type-mismatch
  pcall(vim.cmd, "argdedupe")
end

M.arg_del = function(selected, opts)
  arg_exec("argdel", selected, opts)
end

M.colorscheme = function(selected, opts)
  if not selected[1] then return end
  local dbkey, idx = selected[1]:match("^(.-):(%d+):")
  if dbkey then
    opts._apply_awesome_theme(dbkey, idx, opts)
  else
    local colorscheme = selected[1]:match("^[^:]+")
    pcall(function() vim.cmd("colorscheme " .. colorscheme) end)
  end
end

---@param selected string[]
---@param opts fzf-lua.config.AwesomeColorschemes|{ }
M.cs_delete = function(selected, opts)
  for _, s in ipairs(selected) do
    local dbkey = s:match("^(.-):%d+:")
    opts._adm:delete(dbkey)
  end
end

---@param selected string[]
---@param opts fzf-lua.config.AwesomeColorschemes|{ }
M.cs_update = function(selected, opts)
  local dedup = {}
  for _, s in ipairs(selected) do
    local dbkey = s:match("^(.-):%d+:")
    if dbkey then dedup[dbkey] = true end
  end
  for k, _ in pairs(dedup) do
    opts._adm:update(k)
  end
end

M.toggle_bg = function(_, _)
  vim.o.background = vim.o.background == "dark" and "light" or "dark"
  utils.setup_highlights()
  utils.info([[background set to '%s']], vim.o.background)
end

M.hi = function(selected)
  if not selected[1] then return end
  local hl = selected[1]:match("^[^%s]+")
  vim.cmd("hi " .. hl)
  vim.cmd("echo")
end

M.run_builtin = function(selected)
  if not selected[1] then return end
  local method = selected[1]
  local func = utils.nil_wrap(require "fzf-lua"[method])
  if not _G.fzf_lua_stopinsert_hack then return func() end
  _G.fzf_lua_stopinsert_hack(func)
end

M.ex_run = function(selected)
  if not selected[1] then return end
  local cmd = selected[1]
  vim.cmd("stopinsert")
  vim.fn.feedkeys(string.format(":%s", cmd), "nt")
end

M.ex_run_cr = function(selected)
  if not selected[1] then return end
  local cmd = selected[1]
  local keys = string.format("<Cmd>%s<CR>", cmd:gsub("<", "<lt>"))
  keys = vim.api.nvim_replace_termcodes(keys, true, true, true)
  vim.api.nvim_feedkeys(keys, "nt", false)
  vim.fn.histadd("cmd", cmd)
end

M.exec_menu = function(selected)
  if not selected[1] then return end
  local menu = selected[1]
  local k_cmd = vim.api.nvim_replace_termcodes("<Cmd>", true, false, true)
  local cmd = vim.fn.json_encode("emenu " .. vim.fn.escape(menu, "\\ |"))
  local keys = string.format("%sexecute %s\r", k_cmd, cmd)
  vim.api.nvim_feedkeys(keys, "nt", false)
end

M.search = function(selected, opts)
  if not selected[1] then return end
  local query = selected[1]
  vim.cmd("stopinsert")
  vim.fn.feedkeys(string.format("%s%s", opts.reverse_search and "?" or "/", query), "n")
  return query
end

M.search_cr = function(selected, opts)
  M.search(selected, opts)
  utils.feed_keys_termcodes("<CR>")
end

---@param kind ":"|"/"
---@param pos integer zero-based picker position
---@param reverse_list? boolean
---@return integer?
local hist_index = function(kind, pos, reverse_list)
  local histnr = vim.fn.histnr(kind)
  local from = reverse_list and 1 or histnr
  local to = reverse_list and histnr or 1
  local step = reverse_list and 1 or -1
  local n = 0
  for i = from, to, step do
    if vim.fn.histget(kind, i) ~= "" then
      if n == pos then return i end
      n = n + 1
    end
  end
end

---@param kind ":"|"/"
---@param selected string[]
---@param opts fzf-lua.config.CommandHistory|{ }
local hist_del = function(kind, selected, opts)
  if not vim.iter then return end
  -- Resolve every picker position before deleting anything: deleting an entry
  -- turns it into a hole and shifts the positions of the entries after it.
  local indices = vim.tbl_map(function(e)
    return assert(hist_index(kind, assert(utils.tointeger(e)), opts.reverse_list))
  end, selected)
  for _, idx in ipairs(indices) do
    local entry = vim.fn.histget(kind, idx) -- get before deleted
    local res = vim.fn.histdel(kind, idx)
    local info = res == 1 and "deleted" or "fail to delete"
    local notify = res == 1 and utils.info or utils.warn
    notify("%s: %s", info, entry)
  end
  vim.cmd("wshada!")
end

---@param selected string[]
---@param opts fzf-lua.config.CommandHistory|{ }
M.ex_del = function(selected, opts)
  hist_del(":", selected, opts)
end

---@param selected string[]
---@param opts fzf-lua.config.SearchHistory|{ }
M.search_del = function(selected, opts)
  hist_del("/", selected, opts)
end

---Clear the register selected in the registers picker.
---@param selected string[]
M.reg_clear = function(selected)
  if not selected[1] then return end

  local reg_name = string.match(selected[1], "^%[([^]][^]]?)%].*")
  if not reg_name then return end

  if reg_name == '"' then
    -- setreg('"') always writes to register 0, resolve the register the
    -- unnamed register currently points to so we clear the displayed value.
    local reg_info = vim.fn.getreginfo('"')
    local points_to = reg_info.points_to
    if not points_to or points_to == "" then return end
    reg_name = points_to
  end

  if reg_name == "%" or reg_name == ":" or reg_name == "." then
    utils.info("Register `%s` is read-only.\n", reg_name)
    return
  end

  local ok, err = pcall(vim.fn.setreg, string.lower(reg_name), "")
  if not ok then
    utils.warn("Failed to clear register `%s`: %s", reg_name, err)
  end
end

M.goto_mark = function(selected)
  if not selected[1] then return end
  local mark = selected[1]
  mark = assert(mark:match("[^ ]+"))
  vim.cmd("stopinsert")
  vim.cmd("normal! `" .. mark)
  -- vim.fn.feedkeys(string.format("'%s", mark))
end

M.goto_mark_tabedit = function(selected)
  vim.cmd("tab split")
  M.goto_mark(selected)
end

M.goto_mark_split = function(selected)
  vim.cmd("split")
  M.goto_mark(selected)
end

M.goto_mark_vsplit = function(selected)
  vim.cmd("vsplit")
  M.goto_mark(selected)
end

M.mark_del = function(selected)
  local win = utils.CTX().winid
  local buf = utils.CTX().bufnr
  vim.api.nvim_win_call(win, function()
    vim.tbl_map(function(s)
      local mark = assert(s:match("[^ ]+"))
      local ok, res = pcall(vim.api.nvim_buf_del_mark, buf, mark)
      if ok and res then return end
      return vim.cmd.delm(mark)
    end, selected)
  end)
end

M.goto_jump = function(selected, opts)
  if not selected[1] then return end
  if opts.jump_using_norm then
    local jump, _, _, _ = selected[1]:match("(%d+)%s+(%d+)%s+(%d+)%s+(.*)")
    if tonumber(jump) then
      vim.cmd(("normal! %d"):format(jump))
    end
  else
    local _, lnum, col, filepath = selected[1]:match("(%d+)%s+(%d+)%s+(%d+)%s+(.*)")
    local ok, res = pcall(libuv.expand, filepath)
    if not ok then
      filepath = ""
    else
      filepath = res --[[@as string]]
    end
    ---@diagnostic disable-next-line: param-type-mismatch, missing-parameter
    if not filepath or not uv.fs_stat(filepath) then
      -- no accessible file
      -- jump is in current
      filepath = vim.api.nvim_buf_get_name(0)
    end
    local sep = path.get_entry_separator(opts)
    local entry = filepath .. sep
      .. tostring(tonumber(lnum)) .. sep
      .. tostring(tonumber(col) + 1) .. sep
    M.file_edit({ entry }, opts)
  end
end

M.keymap_apply = function(selected)
  if not selected[1] then return end
  -- extract lhs in the keymap. The lhs can't contain a whitespace.
  local key = (assert(selected[1]:match("[│]%s+([^%s]*)%s+[│]"), selected[1]))
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(key, true, false, true), "t", true)
end

for _, fname in ipairs({ "edit", "split", "vsplit", "tabedit" }) do
  ---@param selected string[]
  ---@param opts fzf-lua.config.Resolved
  M["keymap_" .. fname] = function(selected, opts)
    if not selected[1] then return end
    ---@diagnostic disable-next-line: redundant-parameter
    local entry = path.keymap_to_entry(selected[1], opts)
    if entry.path then
      M["file_" .. fname]({ entry.stripped }, opts)
    end
  end
end

local nvim_opt_edit = function(selected, opts, scope)
  local nvim_set_option = function(opt, val, info)
    local set_opts = {}
    if scope == "local" then
      if info.scope == "global" then
        utils.warn("Cannot set global option " .. opt .. " in local scope")
        return
      elseif info.scope == "win" then
        set_opts.win = opts.__CTX.winid
      elseif info.scope == "buf" then
        set_opts.buf = opts.__CTX.bufnr
      end
    elseif scope == "global" then
      if (info.scope == "win" or info.scope == "buf") and info.global_local ~= true then
        utils.warn("Cannot set local option " .. opt .. " in global scope")
        return
      end
    end

    local ok, err = pcall(vim.api.nvim_set_option_value, opt, val, set_opts)
    if not ok and err then utils.warn(err) end
  end

  local show_option_value_input = function(option, old, info)
    local updated = utils.input(
      (scope == "local" and ":setlocal " or ":set ") .. option .. "=", old
    )
    if not updated or updated == old then return end

    if info.type == "number" then
      nvim_set_option(option, tonumber(updated), info)
    else
      nvim_set_option(option, updated, info)
    end
  end

  local parts = vim.split(selected[1], opts.separator) ---@cast parts [string, string]
  local option = vim.trim(parts[1])
  local old = vim.trim(parts[2])
  local info = vim.api.nvim_get_option_info2(option, {})

  vim.api.nvim_win_call(opts.__CTX.winid, function()
    if info.type == "boolean" then
      local str2bool = { ["true"] = true, ["false"] = false }
      nvim_set_option(option, not str2bool[old], info)
    elseif info.type == "number" then
      show_option_value_input(option, tonumber(old), info)
    else
      show_option_value_input(option, old, info)
    end
  end)
end

M.nvim_opt_edit_local = function(selected, opts)
  return nvim_opt_edit(selected, opts, "local")
end

M.nvim_opt_edit_global = function(selected, opts)
  return nvim_opt_edit(selected, opts, "global")
end

M.spell_apply = function(selected, opts)
  if not selected[1] then return false end
  local word = selected[1]
  vim.cmd("normal! \"_ciw" .. word)
  if opts.__CTX.mode == "i" then
    vim.api.nvim_feedkeys("a", "n", true)
  end
end

M.spell_suggest = function(selected, opts)
  if not selected[1] then return false end
  M.file_edit(selected, opts)
  FzfLua.spell_suggest({ no_resume = true })
end

M.set_filetype = function(selected)
  if not selected[1] then return end
  vim.bo.filetype = selected[1]:match("[^" .. utils.nbsp .. "]+$")
end

M.packadd = function(selected)
  for i = 1, #selected do
    vim.cmd("packadd " .. selected[i])
  end
end

local function helptags(s, opts)
  return vim.tbl_map(function(x)
    local entry = path.entry_to_file(x, opts)
    if entry and entry.path and package.loaded.lazy then
      -- make sure the plugin is loaded. This won't do anything if already loaded
      ---@diagnostic disable-next-line: unresolved-require
      local lazyConfig = require("lazy.core.config")
      local _, plugin = path.normalize(entry.path):match("(/([^/]+)/doc/)")
      if plugin and lazyConfig.plugins[plugin] then
        ---@diagnostic disable-next-line: unresolved-require
        require("lazy").load({ plugins = { plugin } })
      end
    end
    return x:match("[^%s]+")
  end, s)
end

M.help = function(selected, opts)
  if not selected[1] then return end
  vim.cmd("help " .. helptags(selected, opts)[1])
end

M.help_curwin = function(selected, opts)
  if not selected[1] then return end
  local helpcmd
  local is_shown = false
  local current_win_number = 1
  local last_win_number = vim.fn.winnr("$")
  while current_win_number <= last_win_number do
    local buffer = vim.api.nvim_win_get_buf(vim.fn.win_getid(current_win_number))
    local type = vim.api.nvim_get_option_value("buftype", { buf = buffer })
    if type == "help" then
      is_shown = true
      break
    end
    current_win_number = current_win_number + 1
  end
  if is_shown then
    helpcmd = "help "
  else
    helpcmd = "enew | setlocal bufhidden=wipe | setlocal buftype=help | keepjumps help "
  end
  vim.cmd(helpcmd .. helptags(selected, opts)[1])
end

M.help_vert = function(selected, opts)
  if not selected[1] then return end
  vim.cmd("vert help " .. helptags(selected, opts)[1])
end

M.help_tab = function(selected, opts)
  if not selected[1] then return end
  -- vim.cmd("tab help " .. helptags(selected, opts)[1])
  utils.with({ go = { splitkeep = "cursor" } }, function()
    vim.cmd("tabnew | setlocal bufhidden=wipe | help " .. helptags(selected, opts)[1] .. " | only")
  end)
end

local function mantags(s)
  return vim.tbl_map(require("fzf-lua.providers.manpages").manpage_vim_arg, s)
end

M.man = function(selected)
  if not selected[1] then return end
  -- nil for malformed lines, e.g. the empty-cache warning (#1208)
  local arg = mantags(selected)[1]
  if not arg then return end
  vim.cmd("Man " .. arg)
end

M.man_vert = function(selected)
  if not selected[1] then return end
  local arg = mantags(selected)[1]
  if not arg then return end
  vim.cmd("vert Man " .. arg)
end

M.man_tab = function(selected)
  if not selected[1] then return end
  local arg = mantags(selected)[1]
  if not arg then return end
  utils.with({ go = { splitkeep = "cursor" } }, function()
    vim.cmd("tabnew | setlocal bufhidden=wipe | Man " .. arg .. " | only")
  end)
end

M.git_switch = function(selected, opts)
  if not selected[1] then return end
  local cmd = path.git_cwd({ "git", "checkout" }, opts)
  local git_ver = utils.git_version()
  -- git switch was added with git version 2.23
  if git_ver and git_ver >= 2.23 then
    cmd = path.git_cwd({ "git", "switch" }, opts)
  end
  -- remove anything past space
  local marker, branch = selected[1]:match("%s-([%+%*]?)%s+([^ ]+)")
  if not branch then return utils.error("unable to parse branch: '%s'", selected[1]) end
  -- do nothing for active branch
  if marker == "*" then
    utils.warn("already on branch '%s'", branch)
    return
  end
  if branch:find("^remotes/") then
    if opts.remotes == "detach" then
      table.insert(cmd, "--detach")
    else
      branch = branch:match("remotes/.-/(.-)$")
    end
  end
  table.insert(cmd, branch)
  local output, rc = utils.io_systemlist(cmd)
  assert(output[1])
  if marker == "+" then
    assert(rc ~= 0) -- should err with worktree path
    local worktree_path = output[1]:match([[([^']+)'$]])
    utils.warn("'%s' is a worktree, changing directory to '%s'", branch, worktree_path)
    return M.git_worktree_cd({ worktree_path }, opts)
  end
  if rc ~= 0 then
    utils.error(table.concat(output, "\n"))
  else
    utils.info(table.concat(output, "\n"))
    vim.cmd("checktime")
  end
end

---@param selected string[]
---@param opts fzf-lua.config.GitBranches|{ }
M.git_branch_add = function(selected, opts)
  -- "reload" actions (fzf version >= 0.36) use field_index = "{q}"
  -- so the prompt input will be found in `selected[1]`
  -- previous fzf versions (or skim) restart the process instead
  -- so the prompt input will be found in `opts.last_query`
  ---@diagnostic disable-next-line: undefined-field
  local branch = selected[1] or opts.last_query
  if type(branch) ~= "string" or #branch == 0 then
    utils.warn("Branch name cannot be empty, use prompt for input.")
  else
    assert(opts.cmd_add)
    local cmd_add_branch = path.git_cwd(opts.cmd_add, opts)
    table.insert(cmd_add_branch, branch)
    local output, rc = utils.io_systemlist(cmd_add_branch)
    if rc ~= 0 then
      utils.error(table.concat(output, "\n"))
    else
      utils.info("Created branch '%s'.", branch)
    end
  end
end

M.git_branch_del = function(selected, opts)
  if not selected[1] then return end
  ---@diagnostic disable-next-line: param-type-mismatch, assign-type-mismatch
  local cmd_del_branch = path.git_cwd(opts.cmd_del, opts) ---@type string[]
  local cmd_cur_branch = path.git_cwd({ "git", "rev-parse", "--abbrev-ref", "HEAD" }, opts)
  local branch = selected[1]:match("^[%*+]*[%s]*[(]?([^%s)]+)")
  local cur_branch = utils.io_systemlist(cmd_cur_branch)[1]
  if branch == cur_branch then
    utils.warn("Cannot delete active branch '%s'", branch)
    return
  end
  if utils.confirm("Delete branch " .. branch .. "?", "&Yes\n&No") == 1 then
    table.insert(cmd_del_branch, branch)
    local output, rc = utils.io_systemlist(cmd_del_branch)
    if rc ~= 0 then
      utils.error(table.concat(output, "\n"))
    else
      utils.info(table.concat(output, "\n"))
    end
  end
end

M.git_worktree_cd = function(selected, opts)
  if not selected[1] then return end
  local cwd = assert(selected[1]:match("^[^%s]+"))
  if not path.is_absolute(cwd) then
    cwd = path.join({ utils.cwd(), cwd })
  end
  if cwd == utils.cwd() then
    utils.warn(("cwd already set to '%s'"):format(cwd))
    return
  end
  if uv.fs_stat(cwd) then
    local cmd = (opts.scope == "local" or opts.scope == "win") and "lcd" or opts.scope == "tab"
      and "tcd"
      or "cd"
    vim.cmd(cmd .. " " .. cwd)
    utils.info(("cwd set to '%s'"):format(cwd))
  else
    utils.warn(("Unable to set cwd to '%s', directory is not accessible"):format(cwd))
  end
end

M.git_worktree_add = function(selected, opts)
  local branch = selected[1] or opts.last_query
  if not branch then return end
  branch = branch:match("[^%*%+%s]+")
  if type(branch) ~= "string" or #branch == 0 then
    utils.warn("Branch name cannot be empty, use prompt for input.")
  else
    local worktree_path = path.join({ "..", branch })

    ---@type string[]
    local cmd_branch_check = path.git_cwd(
      { "git", "show-ref", "--verify", "--quiet", "refs/heads/" .. branch }, opts
    )
    local _, check_rc = utils.io_systemlist(cmd_branch_check)

    ---@type string[]
    local cmd_add = check_rc == 0
      and path.git_cwd({ "git", "worktree", "add", worktree_path, branch }, opts)
      or path.git_cwd({ "git", "worktree", "add", worktree_path, "-b", branch }, opts)

    local output, rc = utils.io_systemlist(cmd_add)
    if rc ~= 0 then
      utils.error("git worktree add failed, %s", output and output[#output] or "nil")
    else
      utils.info("Created worktree '%s' at '%s'.", branch, worktree_path)
    end
  end
end

M.git_worktree_del = function(selected, opts)
  if not selected[1] then return end
  local worktree_path = selected[1]:match("^[^%s]+")
  local current_cwd = utils.cwd()
  if not worktree_path or worktree_path == current_cwd
    or path.normalize(worktree_path) == path.normalize(current_cwd) then
    utils.warn("Cannot delete current worktree '%s'", worktree_path)
    return
  end
  if utils.confirm("Delete worktree " .. worktree_path .. "?", "&Yes\n&No") == 1 then
    local cmd_del = path.git_cwd({ "git", "worktree", "remove", worktree_path }, opts) ---@type string[]
    local output, rc = utils.io_systemlist(cmd_del)
    if rc ~= 0 then
      utils.error(table.concat(output, "\n"))
    else
      utils.info("Deleted worktree '%s'.", worktree_path)
    end
  end
end

local match_commit_hash = function(line, opts)
  if type(opts.fn_match_commit_hash) == "function" then
    return opts.fn_match_commit_hash(line, opts)
  else
    return line:match("[^ ]+")
  end
end

M.git_yank_commit = function(selected, opts)
  if not selected[1] then return end
  local commit_hash = match_commit_hash(selected[1], opts)
  local regs, cb = {}, vim.o.clipboard
  if cb:match("unnamed") then regs[#regs + 1] = [[*]] end
  if cb:match("unnamedplus") then regs[#regs + 1] = [[+]] end
  if #regs == 0 then regs[#regs + 1] = [["]] end
  -- copy to the yank register regardless
  for _, reg in ipairs(regs) do
    vim.fn.setreg(reg, commit_hash)
  end
  vim.fn.setreg([[0]], commit_hash)
  utils.info({
    "commit hash ",
    { commit_hash, "DiagnosticVirtualLinesWarn" },
    " copied to register ",
    { regs[1], "DiagnosticVirtualLinesHint" },
    ", use '",
    { "p", "DiagnosticVirtualLinesHint" },
    "' to paste.",
  })
end

M.git_checkout = function(selected, opts)
  local cmd_cur_commit = path.git_cwd({ "git", "rev-parse", "--short", "HEAD" }, opts)
  local commit_hash = match_commit_hash(selected[1], opts)
  local current_commit = utils.io_systemlist(cmd_cur_commit)[1]
  if commit_hash == current_commit then return end
  if utils.confirm("Checkout commit " .. commit_hash .. "?", "&Yes\n&No") == 1 then
    local cmd_checkout = path.git_cwd({ "git", "checkout" }, opts)
    table.insert(cmd_checkout, commit_hash)
    local output, rc = utils.io_systemlist(cmd_checkout)
    if rc ~= 0 then
      utils.error(table.concat(output, "\n"))
    else
      utils.info(table.concat(output, "\n"))
      vim.cmd("checktime")
    end
  end
end

local git_exec = function(selected, opts, cmd, silent)
  local success
  for _, e in ipairs(selected) do
    local file = path.relative_to(assert(path.entry_to_file(e, opts).path), opts.cwd)
    local _cmd = vim.deepcopy(cmd)
    table.insert(_cmd, file)
    local output, rc = utils.io_systemlist(_cmd)
    if rc ~= 0 and not silent then
      utils.error(table.concat(output, "\n") or string.format("exit code %d", rc))
    end
    success = rc == 0
  end
  return success
end

M.git_stage = function(selected, opts)
  for _, s in ipairs(selected) do
    -- calling stage on an already deleted file will err:
    -- "fatal: pathspec '<file>' did not match any files
    -- string.byte("D", 1) = 68
    if string.byte(s, 1) ~= 68 then
      local cmd = path.git_cwd({ "git", "add", "--" }, opts)
      git_exec({ s }, opts, cmd)
    end
  end
end

M.git_unstage = function(selected, opts)
  local cmd = path.git_cwd({ "git", "reset", "--" }, opts)
  git_exec(selected, opts, cmd)
end

M.git_stage_unstage = function(selected, opts)
  for _, s in ipairs(selected) do
    local cmd = path.git_cwd({ "git", "diff", "--cached", "--quiet", "--" }, opts)
    local is_unstaged = git_exec({ s }, opts, cmd, true)
    if is_unstaged then
      M.git_stage({ s }, opts)
    else
      M.git_unstage({ s }, opts)
    end
  end
end

M.git_reset = function(selected, opts)
  if utils.confirm("Reset " .. #selected .. " file(s)?", "&Yes\n&No") == 1 then
    for _, s in ipairs(selected) do
      s = utils.strip_ansi_coloring(s)
      local is_untracked = s:sub(5, 5) == "?"
      local cmd = is_untracked and path.git_cwd({ "git", "clean", "-f" }, opts)
        or path.git_cwd({ "git", "checkout", "HEAD", "--" }, opts)
      git_exec({ s }, opts, cmd)
      -- trigger autoread or warn the users buffer(s) was changed
      vim.cmd("checktime")
    end
  end
end

M.git_stash_drop = function(selected, opts)
  if utils.confirm("Drop " .. #selected .. " stash(es)?", "&Yes\n&No") == 1 then
    local cmd = path.git_cwd({ "git", "stash", "drop" }, opts)
    git_exec(selected, opts, cmd)
  end
end

M.git_stash_pop = function(selected, opts)
  if utils.confirm("Pop " .. #selected .. " stash(es)?", "&Yes\n&No") == 1 then
    local cmd = path.git_cwd({ "git", "stash", "pop" }, opts)
    git_exec(selected, opts, cmd)
    -- trigger autoread or warn the users buffer(s) was changed
    vim.cmd("checktime")
  end
end

M.git_stash_apply = function(selected, opts)
  if utils.confirm("Apply " .. #selected .. " stash(es)?", "&Yes\n&No") == 1 then
    local cmd = path.git_cwd({ "git", "stash", "apply" }, opts)
    git_exec(selected, opts, cmd)
    -- trigger autoread or warn the users buffer(s) was changed
    vim.cmd("checktime")
  end
end

M.git_buf_edit = function(selected, opts)
  if not selected[1] then return end
  local cmd = path.git_cwd({ "git", "show" }, opts)
  local git_root = assert(path.git_root(opts, true), "not in git directory")
  local win = vim.api.nvim_get_current_win()
  local buffer_filetype = vim.bo.filetype
  -- `fn_match_file` lets a provider (e.g. bcommits `follow`) resolve the path the
  -- buffer had at the selected commit; otherwise fall back to the current name.
  local file = type(opts.fn_match_file) == "function" and opts.fn_match_file(selected[1], opts)
    or path.relative_to(path.normalize(
        vim.fn.expand("%:p") --[[@as string]]
      ), git_root)
  local commit_hash = match_commit_hash(selected[1], opts)
  table.insert(cmd, commit_hash .. ":" .. file)
  local git_file_contents = utils.io_systemlist(cmd)
  local buf = vim.api.nvim_create_buf(true, true)
  local file_name = string.gsub(file, "$", "[" .. commit_hash .. "]")
  vim.api.nvim_buf_set_lines(buf, 0, 0, true, git_file_contents)
  vim.api.nvim_buf_set_name(buf, file_name)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = buffer_filetype
  vim.api.nvim_win_set_buf(win, buf)
end

M.git_buf_tabedit = function(selected, opts)
  vim.cmd("tab split")
  M.git_buf_edit(selected, opts)
end

M.git_buf_split = function(selected, opts)
  vim.cmd("split")
  M.git_buf_edit(selected, opts)
end

M.git_buf_vsplit = function(selected, opts)
  vim.cmd("vsplit")
  M.git_buf_edit(selected, opts)
end

M.git_goto_line = function(selected, _)
  if not selected[1] then return end
  local line = utils.tointeger(selected[1]:match("^.-(%d+)%)"))
  if line then vim.api.nvim_win_set_cursor(0, { line, 0 }) end
end

M.grep_lgrep = function(_, opts)
  opts.__ACT_TO({
    resume = true,
    -- different lookup key for grep|lgrep_curbuf
    __resume_key = opts.__resume_key,
    rg_glob = opts.rg_glob or opts.__call_opts.rg_glob,
    -- globs always require command processing with 'multiprocess'
    multiprocess = opts.multiprocess and (opts.rg_glob or opts.__call_opts.rg_glob) and 1,
    -- when used with tags pass the resolved ctags_file from tags-option as
    -- `tagfiles()` might not return the correct file called from the float (#700)
    ctags_file = opts.ctags_file,
  })
end

M.sym_lsym = function(_, opts)
  opts.__ACT_TO({ resume = true })
end

-- NOTE: not used, left for backward compat
-- some users may still be using this func
M.toggle_flag = function(_, opts)
  local o = vim.tbl_deep_extend("keep", {
    -- grep|live_grep sets `opts._cmd` to the original
    -- command without the search argument
    ---@diagnostic disable-next-line: param-type-mismatch
    cmd = utils.toggle_cmd_flag(assert(opts._cmd or opts.cmd), assert(opts.toggle_flag)),
    resume = true,
  }, opts.__call_opts or {}
  )
  opts.__call_fn(o)
end

---@param opts fzf-lua.config.Resolved
---@param opt_name string
M.toggle_opt = function(opts, opt_name)
  -- opts.__call_opts[opt_name] = not opts[opt_name]
  local o = vim.tbl_deep_extend("keep", { resume = true }, opts.__call_opts or {})
  o[opt_name] = not opts[opt_name]
  opts.__call_fn(o)
end

M.toggle_ignore = function(_, opts)
  M.toggle_opt(opts, "no_ignore")
end

M.toggle_hidden = function(_, opts)
  M.toggle_opt(opts, "hidden")
end

M.toggle_follow = function(_, opts)
  M.toggle_opt(opts, "follow")
end

-- Toggle oldfiles between all history entries and entries under the
-- current working directory only (`cwd_only`).
-- `toggle_opt` re-calls the picker with `opts.__call_opts` (the original
-- call opts), so the `cwd:` header state is written there: it follows
-- `cwd_only` unless the caller explicitly set `cwd_header`, e.g.
-- `:FzfLua oldfiles cwd_header=false` never shows the cwd header.
M.toggle_cwd_only = function(_, opts)
  local co = opts.__call_opts or {}
  opts.__call_opts = co
  -- cache on first toggle whether cwd_header was explicitly provided in the
  -- original call opts, later toggles must not mistake our own value for it
  if co.__cwd_header_explicit == nil then
    co.__cwd_header_explicit = co.cwd_header ~= nil
  end
  if not co.__cwd_header_explicit then
    co.cwd_header = not opts.cwd_only
  end
  M.toggle_opt(opts, "cwd_only")
end

M.tmux_buf_set_reg = function(selected, opts)
  if not selected[1] then return end
  local buf = selected[1]:match("^%[(.-)%]")
  local data, rc = utils.io_system({ "tmux", "show-buffer", "-b", buf })
  if rc == 0 and data and #data > 0 then
    opts.register = opts.register or [["]]
    local ok, err = pcall(vim.fn.setreg, opts.register, data)
    if ok then
      utils.info("%d characters copied into register %s", #data, opts.register)
    else
      utils.error("setreg(%s) failed: %s", opts.register, err)
    end
  end
end

M.paste_register = function(selected)
  if not selected[1] then return end
  local reg = selected[1]:match("%[(.-)%]")
  local data = vim.fn.getreg(reg) --[[@as string]]
  if #data > 0 then vim.api.nvim_paste(data, false, -1) end
end

M.set_qflist = function(selected, opts)
  if not selected[1] then return end
  local nr = selected[1]:match("[(%d+)]")
  vim.cmd(string.format("%d%s", tonumber(nr), opts._is_loclist and "lhistory" or "chistory"))
  vim.cmd(opts._is_loclist and "lopen" or "copen")
end

M.apply_profile = function(selected, opts)
  if not selected[1] then return end
  local entry = path.entry_to_file(selected[1])
  local fname = assert(entry.path)
  local profile = assert(entry.stripped)
    :sub(#fname + 2)
    :match("[^%s]+")
  local ok = utils.load_profile_fname(fname, profile, opts.silent)
  if ok then
    require("fzf-lua").setup({ profile })
  end
end

---@param selected string[]
---@param opts fzf-lua.config.Resolved
M.complete = function(selected, opts)
  if not selected[1] then
    if opts.__CTX.mode == "i" then
      vim.cmd [[noautocmd lua vim.api.nvim_feedkeys('i', 'n', true)]]
    end
    return
  end
  -- cusror col is 0-based
  local col = opts.__CTX.cursor[2] + 1
  local newline, newcol
  if type(opts.complete) == "function" then
    newline, newcol = opts.complete(selected, opts, opts.__CTX.line, col)
  else
    local line = opts.__CTX.line
    local after = #line > col and line:sub(col + 1) or ""
    newline = line:sub(1, col) .. selected[1] .. after
    newcol = col + #selected[1]
  end
  vim.api.nvim_set_current_line(newline or opts.__CTX.line)
  vim.api.nvim_win_set_cursor(0, { opts.__CTX.cursor[1], newcol or col })
  if opts.__CTX.mode == "i" then
    vim.cmd [[noautocmd lua vim.api.nvim_feedkeys('a', 'n', true)]]
  end
end

M.dap_bp_del = function(selected, opts)
  local bufnrs = {}
  local dap_bps = require("dap.breakpoints")
  for _, e in ipairs(selected) do
    local entry = path.entry_to_file(e, opts)
    if entry.bufnr > 0 and tonumber(entry.line) and entry.line > 0 then
      dap_bps.remove(entry.bufnr, tonumber(entry.line))
      table.insert(bufnrs, tonumber(entry.bufnr))
    end
  end
  -- removing the BP will update the UI, if we're in session
  -- we also need to broadcast the BP delete to the DAP server
  local session = require("dap").session()
  if session then
    local bps = dap_bps.get()
    for _, b in ipairs(bufnrs) do
      -- If all BPs were removed from a buffer we must clear the buffer
      -- by sending an empty table in the bufnr index
      bps[b] = bps[b] or {}
    end
    session:set_breakpoints(bps)
  end
end

---@param selected string[]
---@param opts fzf-lua.config.Zoxide|{ }
M.zoxide_cd = function(selected, opts)
  if not selected[1] then return end
  local cwd = selected[1]:match("[^\t]+$") or selected[1]
  if opts.cwd then
    cwd = path.join({ opts.cwd, cwd })
  end
  local git_root = opts.git_root and path.git_root({ cwd = cwd }, true) or nil
  cwd = git_root or cwd
  if cwd == utils.cwd() then
    utils.warn(("cwd already set to '%s'"):format(cwd))
    return
  end
  if uv.fs_stat(cwd) then
    local cmd = (opts.scope == "local" or opts.scope == "win") and "lcd" or opts.scope == "tab"
      and "tcd"
      or "cd"
    vim.cmd(cmd .. " " .. cwd)
    utils.io_system({ "zoxide", "add", "--", cwd })
    utils.info(("cwd set to %s'%s'"):format(git_root and "git root " or "", cwd))
  else
    utils.warn(("Unable to set cwd to '%s', directory is not accessible"):format(cwd))
  end
end

M.undo = function(selected, _opts)
  if not selected[1] then return end
  local seq = utils.strip_ansi_coloring(selected[1]):match("%d+")
  if not seq then return end
  vim.cmd("silent undo " .. tostring(seq))
  utils.info("Undo jump to %s.", seq == "0" and "origin" or "change #" .. tostring(seq))
end

-- Serverlist actions (`<cwd> <mem> <cpu><nbsp><address>` entries).
-- Action errors run over RPC where stderr is invisible, so every outcome
-- below is reported with `utils.info|warn` instead of `assert`, and all RPC
-- is timed so a hung server can't freeze the picker.
local parse_entry = utils.serverlist_parse_entry

-- A `qa!` sent over a timed RPC can time out when the target exits before
-- the response arrives (the channel dies mid-request); poll the liveness
-- probe briefly to distinguish that from a genuinely unserved request.
-- Only channel-gone evidence counts as exit: "Invalid channel" (nothing
-- listens at `addr`) or "closed by the peer" (the process died while the
-- probe was in flight). A probe timeout only proves the peer is reachable
-- but not answering, so it keeps polling (fast while the peer responds,
-- one RPC timeout per stuck probe) until the bounded window is exhausted.
---@param addr string
---@return boolean exited
local function server_exited(addr)
  for _ = 1, 5 do
    local alive, detail = utils.server_probe(addr)
    if not alive and type(detail) == "string"
      and (detail:match("Invalid channel") or detail:match("ch %d+ was closed by the peer")) then
      return true
    end
    vim.wait(100)
  end
  return false
end

M.serverlist_kill = function(sel)
  -- NOTE: do not `assert` here, action errors are executed over RPC and
  -- surface nowhere visible; report outcomes explicitly instead. Timed RPC
  -- so a hung server can't freeze the picker indefinitely.
  if not sel or #sel == 0 then
    -- Loud (not silent): distinguishes "key never delivered a selection"
    -- from "selection didn't parse" (reported below as noaddr).
    utils.warn("serverlist kill: no selection.")
    return
  end
  local killed, gone, noaddr, failures = 0, 0, 0, {} ---@type integer, integer, integer, string[]
  ---@diagnostic disable-next-line: redundant-parameter, call-non-callable
  vim.iter(sel):each(function(entry)
    -- parse inside `:each()`: `map()` drops nil results, which would hide
    -- unparseable selections from the `noaddr` count below
    local addr = parse_entry(entry)
    if not addr then
      noaddr = noaddr + 1
      return
    end
    local ok, err = utils.rpcexec_timed(addr, "nvim_exec2", "qa!", {})
    if ok or tostring(err):match("ch %d+ was closed by the peer") then
      -- target quit; the channel closing under us is the expected outcome
      killed = killed + 1
    elseif tostring(err):match("Invalid channel") then
      -- never reached: died between listing and kill (or bad address),
      -- do NOT report as killed
      gone = gone + 1
    elseif tostring(err) == "Timeout" and server_exited(addr) then
      -- `qa!` was delivered but the response was lost when the target exited
      -- mid-request; the probe confirmed it is gone, count as killed (still
      -- reachable -> falls through to the failure report below)
      killed = killed + 1
    else
      failures[#failures + 1] = ("%s: %s"):format(utils.escape_invisible(addr), tostring(err))
    end
  end)
  -- report every non-empty outcome independently so mixed results
  -- (e.g. one killed, one failed) show both
  if #failures > 0 then
    utils.warn("serverlist kill failed: %s", table.concat(failures, "; "))
  end
  if killed > 0 then
    utils.info("Killed %d server(s).", killed)
  end
  if gone > 0 then
    utils.info("Server already exited.")
  end
  if noaddr > 0 then
    utils.warn("serverlist kill: no server address in selection.")
  end
end

M.serverlist_spawn = function()
  -- fmt: off
  libuv.uv_spawn(vim.fn.exepath("nvim"),
    ---@diagnostic disable-next-line: missing-parameter, assign-type-mismatch
    { args = { "--headless" }, env = { NVIM = "" }, detached = true })
  -- fmt: on
end

M.serverlist_connect = function(sel)
  if not sel then return end
  local addr = parse_entry(sel[1])
  if not addr then return end
  local self_bs, self_fs = vim.v.servername or "", (vim.v.servername or ""):gsub("\\", "/")
  if addr == self_bs or (utils.__IS_WINDOWS and addr == self_fs) then
    -- connecting to self detaches the UI (same as `:detach`), never useful
    utils.info("Already attached to %s.", addr)
    return
  end
  -- Pre-flight: `:connect` abandons our current session, so never detach
  -- into the void when the target died (or the address is stale).
  local alive, detail = utils.server_probe(addr)
  if not alive then
    -- byte-escape invisible junk (\r, ANSI, ...) so a mangled address
    -- can't hide behind an identical-looking message (pipes are clean)
    utils.warn(
      "serverlist connect: %s is unreachable (%s).", utils.escape_invisible(addr), tostring(detail)
    )
    return
  end
  vim.cmd.connect(addr)
end

return M
