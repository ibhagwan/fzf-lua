---@diagnostic disable: unused-local, unused-function, param-type-mismatch, need-check-nil
local MiniTest = require("mini.test")
local helpers = require("fzf-lua.test.helpers")
local child = helpers.new_child_neovim()
local eq = helpers.expect.equality
local new_set = MiniTest.new_set
local exec_lua = child.lua

local path = require("fzf-lua.path")
local utils = require("fzf-lua.utils")
local make_entry = require("fzf-lua.make_entry")
local config = require("fzf-lua.config")

local T = helpers.new_set_with_child(child)
local orig_sep = path.entry_separator

T["entry separator"] = new_set({
  hooks = {
    post_case = function() path.entry_separator = orig_sep end,
  },
})

T["entry separator"]["defaults resolve from entry_separator"] = function()
  local defaults = require("fzf-lua.defaults").defaults
  local resolve = function(v, o)
    return type(v) == "function" and v(o) or v
  end
  eq(path.entry_separator, "\31:")
  eq(resolve(defaults.quickfix.fzf_opts["--delimiter"], {}), path.entry_separator)
  eq(resolve(defaults.loclist.fzf_opts["--delimiter"], {}), path.entry_separator)
  eq(resolve(defaults.grep_curbuf.fzf_opts["--delimiter"], {}), path.entry_separator)
  eq(resolve(defaults.git.hunks.fzf_opts["--delimiter"], {}), path.entry_separator)
  eq(
    resolve(defaults.lsp.symbols.fzf_opts["--delimiter"], {}),
    utils.nbsp .. "|" .. path.entry_separator
  )
  eq(resolve(defaults.quickfix.fzf_opts["--delimiter"], { entry_separator = ":" }), "[:]")
  eq(
    resolve(defaults.lsp.symbols.fzf_opts["--delimiter"], { entry_separator = ":" }),
    utils.nbsp .. "|[:]"
  )
  eq(
    resolve(defaults.lsp.document_symbols.fzf_opts["--with-nth"], { entry_separator = ":" }),
    utils.__IS_WINDOWS and "3.." or "2.."
  )
  eq(resolve(defaults.lsp.document_symbols.fzf_opts["--with-nth"], {}), "2..")
end

T["entry separator"]["previewer delimiter merges custom delimiters"] = function()
  local Previewer = require("fzf-lua.previewer.fzf").base
  local function delim(opts)
    return Previewer.fzf_delimiter({ opts = opts })
  end
  eq(path.entry_separator, "\31:")
  eq(delim({ fzf_opts = {} }), path.entry_separator)
  eq(delim({ fzf_opts = { ["--delimiter"] = "[│]" } }), "[│]|" .. path.entry_separator)
  eq(
    delim({ fzf_opts = { ["--delimiter"] = "[│]|" .. path.entry_separator } }),
    "[│]|" .. path.entry_separator
  )
  eq(delim({ entry_separator = ":", fzf_opts = {} }), "[:]")
  eq(delim({ entry_separator = ":", fzf_opts = { ["--delimiter"] = "[│]" } }), "[│:]")
  eq(delim({ entry_separator = ":", fzf_opts = { ["--delimiter"] = "[│]|:" } }), "[│]|:")
  -- custom regex delimiter containing colon stays a regex
  eq(delim({ fzf_opts = { ["--delimiter"] = ":+" } }), ":+|" .. path.entry_separator)
  eq(delim({ entry_separator = ":", fzf_opts = { ["--delimiter"] = ":+" } }), ":+")
  eq(
    delim({ entry_separator = "|", fzf_opts = { ["--delimiter"] = "[│]|[,]" } }), "[│]|[,]|\\|"
  )
end

T["entry separator"]["lcol and file preserve colons in filenames"] = function()
  local sep = path.entry_separator
  local opts = { hls = { path_colnr = "blue", path_linenr = "green" } }
  local l = make_entry.lcol({
    filename = "a::::b.md",
    lnum = 2,
    col = 3,
    text = "hello",
  }, opts)
  eq(utils.strip_ansi_coloring(l), "a::::b.md" .. sep .. "2" .. sep .. "3" .. sep .. " hello")
  local parsed = path.entry_to_file(l, {})
  eq(parsed.path, "a::::b.md")
  eq(parsed.line, 2)
  eq(parsed.col, 3)
  eq(path.entry_to_text(parsed.stripped, {}), " hello")
  eq(make_entry.file("a::::b.md", {}), "a::::b.md")
  eq(
    make_entry.file("a::::b.md" .. sep .. "5" .. sep .. "7: hello", {}),
    "a::::b.md" .. sep .. "5" .. sep .. "7: hello"
  )
  local legacy = make_entry.lcol(
    { filename = "a::::b.md", lnum = 2, col = 3, text = "hello" },
    vim.tbl_extend("force", opts, { entry_separator = ":" })
  )
  eq(utils.strip_ansi_coloring(legacy), "a::::b.md:2:3: hello")
end

T["entry separator"]["entry formatters use the active separator"] = function()
  local defaults = require("fzf-lua.defaults").defaults
  local sep = path.entry_separator
  local entry = "[1]" .. utils.nbsp .. "a::::b.md" .. sep .. "1" .. sep .. "1\t\tword"
  local ts = defaults.treesitter._fmt.from(entry, {})
  eq(ts:find(sep .. " word", 1, true) ~= nil, true)
  local parsed = path.entry_to_file(ts, {})
  eq(parsed.path, "a::::b.md")
  eq(parsed.line, 1)
  eq(parsed.col, 1)
  local sc = defaults.spellcheck._fmt.from(entry, {})
  eq(sc:find(sep .. " word", 1, true) ~= nil, true)
  local doc = defaults.lsp.document_symbols._fmt._from(entry, {})
  eq(doc:find(sep .. " word", 1, true) ~= nil, true)
  local colon = defaults.treesitter._fmt.from(entry, { entry_separator = ":" })
  eq(colon:find(": word", 1, true) ~= nil, true)
end

T["entry separator"]["quickfix metadata uses entry separator"] = function()
  local sep = path.entry_separator
  local opts = { hls = { path_colnr = "blue", path_linenr = "green" } }
  local l = make_entry.lcol({ filename = "a::::b.md", lnum = 2, col = 3, text = "hello" }, opts)
  local entry = "[1]" .. sep .. utils.nbsp .. l
  local parsed = path.entry_to_file(entry, {})
  eq(parsed.path, "a::::b.md")
  eq(parsed.line, 2)
  eq(parsed.col, 3)
  eq(parsed.bufnr, 1)
  eq(path.entry_to_text(parsed.stripped, {}), " hello")
  -- spellcheck pads its column field; only the padded column is discarded
  local padded = "a::::b.md" .. sep .. "2" .. sep .. string.format("%-26s", 3) .. sep .. " word"
  eq(path.entry_to_text(padded, {}), " word")
  -- three-field line-only entries keep numeric text as text
  eq(path.entry_to_text("a::::b.md" .. sep .. "5" .. sep .. "42", {}), "42")
end

local function count_plain(s, needle)
  local n, pos = 0, 1
  while true do
    local i = s:find(needle, pos, true)
    if not i then break end
    n = n + 1
    pos = i + #needle
  end
  return n
end

T["entry separator"]["rg gets field separator flags only when needed"] = function()
  local base = {
    rg_opts = "--column --line-number --no-heading --color=never --smart-case -e",
    rg_glob = false,
    silent = true,
  }
  local cmd = assert(make_entry.get_grep_cmd(vim.deepcopy(base), "needle"))
  eq(select(2, cmd:gsub("%-%-field%-match%-separator", "")), 1)
  eq(select(2, cmd:gsub("%-%-field%-context%-separator", "")), 1)
  eq(count_plain(cmd, "\\x1f:"), 2)
  eq(cmd:match("^rg %-%-field%-match%-separator") ~= nil, true)

  local colon = vim.deepcopy(base)
  colon.entry_separator = ":"
  local cmd_colon = assert(make_entry.get_grep_cmd(colon, "needle"))
  eq(select(2, cmd_colon:gsub("%-%-field%-match%-separator", "")), 0)
  eq(select(2, cmd_colon:gsub("%-%-field%-context%-separator", "")), 0)
  eq(cmd_colon:match("^rg %-%-column") ~= nil, true)

  local custom = vim.deepcopy(base)
  custom.entry_separator = ":"
  custom.rg_opts = "--field-match-separator=: --field-context-separator=- " .. custom.rg_opts
  local cmd_custom = assert(make_entry.get_grep_cmd(custom, "needle"))
  eq(select(2, cmd_custom:gsub("%-%-field%-match%-separator", "")), 1)
  local _, _, _, custom_ctx_raw = path.rg_separator_values(cmd_custom)
  eq(custom_ctx_raw and path.decode_rg_separator(custom_ctx_raw), ":")
  -- explicit context separator is reconciled with picker separator
  local ctx_ord = {
    rg_opts = "-C 1 --column --line-number --no-heading --field-context-separator=: -e",
    rg_glob = false,
    silent = true,
    entry_separator = "\31:",
  }
  local cmd_ctx_ord = assert(make_entry.get_grep_cmd(ctx_ord, "needle"))
  local _, ctx_m_raw, _, ctx_c_raw = path.rg_separator_values(cmd_ctx_ord)
  eq(ctx_m_raw and path.decode_rg_separator(ctx_m_raw), "\31:")
  eq(ctx_c_raw and path.decode_rg_separator(ctx_c_raw), "\31:")
  local ctx_tr = vim.deepcopy(base)
  ctx_tr.entry_separator = "\31:"
  ctx_tr.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number --field-context-separator=: -e needle", ""
  end
  local cmd_ctx_tr = assert(make_entry.get_grep_cmd(ctx_tr, "needle"))
  local _, ctx_tm_raw, _, ctx_tc_raw = path.rg_separator_values(cmd_ctx_tr)
  eq(ctx_tm_raw and path.decode_rg_separator(ctx_tm_raw), "\31:")
  eq(ctx_tc_raw and path.decode_rg_separator(ctx_tc_raw), "\31:")

  -- literal backslash-t separator must reach rg escaped (not a tab escape)
  local backslash = vim.deepcopy(base)
  backslash.entry_separator = [[\t]]
  local cmd_backslash = assert(make_entry.get_grep_cmd(backslash, "needle"))
  eq(cmd_backslash:find("\\\\t", 1, true) ~= nil, true)

  -- rg.exe is recognized like rg for separator reconciliation
  local rg_exe = {
    cmd = "rg.exe --column --line-number --color=never --field-match-separator=: -e",
    rg_glob = false,
    silent = true,
    entry_separator = "::",
  }
  local cmd_rg_exe = assert(make_entry.get_grep_cmd(rg_exe, "needle"))
  local _, exe_m_raw, _, exe_c_raw = path.rg_separator_values(cmd_rg_exe)
  eq(exe_m_raw and path.decode_rg_separator(exe_m_raw), "::")
  eq(exe_c_raw and path.decode_rg_separator(exe_c_raw), "::")
  local rg_exe_add = {
    cmd = "rg.exe --column --line-number --color=never -e",
    rg_glob = false,
    silent = true,
    entry_separator = "::",
  }
  local cmd_rg_exe_add = assert(make_entry.get_grep_cmd(rg_exe_add, "needle"))
  local _, exe_add_m, _, exe_add_c = path.rg_separator_values(cmd_rg_exe_add)
  eq(exe_add_m and path.decode_rg_separator(exe_add_m), "::")
  eq(exe_add_c and path.decode_rg_separator(exe_add_c), "::")
  local quoted_rg = {
    cmd = [=["/usr/bin/rg" --column --line-number --color=never --field-match-separator=: -e]=],
    rg_glob = false,
    silent = true,
    entry_separator = "::",
  }
  local cmd_quoted_rg = assert(make_entry.get_grep_cmd(quoted_rg, "needle"))
  local _, qrg_m_raw, _, qrg_c_raw = path.rg_separator_values(cmd_quoted_rg)
  eq(qrg_m_raw and path.decode_rg_separator(qrg_m_raw), "::")
  eq(qrg_c_raw and path.decode_rg_separator(qrg_c_raw), "::")
  local quoted_rg_add = {
    cmd = [=["/usr/bin/rg" --column --line-number --color=never -e]=],
    rg_glob = false,
    silent = true,
    entry_separator = "::",
  }
  local cmd_quoted_rg_add = assert(make_entry.get_grep_cmd(quoted_rg_add, "needle"))
  local _, qrg_add_m, _, qrg_add_c = path.rg_separator_values(cmd_quoted_rg_add)
  eq(qrg_add_m and path.decode_rg_separator(qrg_add_m), "::")
  eq(qrg_add_c and path.decode_rg_separator(qrg_add_c), "::")
  eq(path.command_bin(cmd_quoted_rg), "rg")
  -- leading redirections are skipped by both detection and flag insertion
  local redir_cmd = "2>/dev/null rg --column --line-number -e"
  eq(path.command_bin(redir_cmd), "rg")
  eq(path.command_bin_end(redir_cmd), #"2>/dev/null rg")
  local redir = {
    cmd = redir_cmd,
    rg_glob = false,
    silent = true,
    entry_separator = "::",
  }
  local cmd_redir = assert(make_entry.get_grep_cmd(redir, "needle"))
  eq(cmd_redir:match("^2>/dev/null rg %-%-field%-match%-separator") ~= nil, true)
  local _, redir_m_raw, _, redir_c_raw = path.rg_separator_values(cmd_redir)
  eq(redir_m_raw and path.decode_rg_separator(redir_m_raw), "::")
  eq(redir_c_raw and path.decode_rg_separator(redir_c_raw), "::")
  local redir_quoted = [=[2>/dev/null "/usr/bin/rg" --column --line-number -e]=]
  eq(path.command_bin(redir_quoted), "rg")
  eq(path.command_bin_end(redir_quoted), #redir_quoted - #" --column --line-number -e")
  -- leading environment assignments are skipped by both executable helpers
  local assignment = "FOO=bar rg --column --line-number -e"
  eq(path.command_bin(assignment), "rg")
  eq(path.command_bin_end(assignment), #"FOO=bar rg")
  eq(path.command_bin([[A=1 B="two words" rg --column]]), "rg")
  eq(path.command_bin_end([[A=1 B="two words" rg --column]]), #[[A=1 B="two words" rg]])
  local quoted_assignment = [["NAME=value" rg --line-number -e]]
  eq(path.command_bin(quoted_assignment), "NAME=value")
  eq(path.command_bin_end(quoted_assignment), #'"NAME=value"')
  local escaped_assignment = [=[FOO\=bar rg --line-number -e]=]
  local orig_assignment_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  eq(path.command_bin(escaped_assignment), "FOO=bar")
  eq(path.command_bin_end(escaped_assignment), #[[FOO\=bar]])
  utils.__IS_WINDOWS = orig_assignment_win
  local assigned = {
    cmd = assignment,
    rg_glob = false,
    silent = true,
    entry_separator = "::",
  }
  local cmd_assigned = assert(make_entry.get_grep_cmd(assigned, "needle"))
  eq(cmd_assigned:match("^FOO=bar rg %-%-field%-match%-separator") ~= nil, true)
  local _, assigned_m_raw, _, assigned_c_raw = path.rg_separator_values(cmd_assigned)
  eq(assigned_m_raw and path.decode_rg_separator(assigned_m_raw), "::")
  eq(assigned_c_raw and path.decode_rg_separator(assigned_c_raw), "::")
  local assigned_sep = config.normalize_opts({
    cmd = "FOO=bar rg --column --line-number --field-match-separator=Y -e",
    rg_glob = false,
    silent = true,
  }, "grep")
  eq(assigned_sep.entry_separator, "Y")
  -- NUL separator is decoded but rejected as an adoptable separator
  eq(path.decode_rg_separator("\\0"), "\0")
  local nul_opts = {
    rg_opts = [[--column --line-number --color=never --field-match-separator='\0' -e]],
    rg_glob = false,
    silent = true,
    entry_separator = "::",
  }
  local orig_nul_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_nul = assert(make_entry.get_grep_cmd(nul_opts, "needle"))
  utils.__IS_WINDOWS = orig_nul_win
  local _, nul_m_raw, _, nul_c_raw = path.rg_separator_values(cmd_nul)
  eq(nul_m_raw and path.decode_rg_separator(nul_m_raw), "::")
  eq(nul_c_raw and path.decode_rg_separator(nul_c_raw), "::")
  -- a query literal must not be mistaken for an existing rg option
  local query = vim.deepcopy(base)
  query.no_esc = true
  local cmd_query = assert(make_entry.get_grep_cmd(query, "--field-match-separator"))
  eq(cmd_query:match("^rg %-%-field%-match%-separator") ~= nil, true)
  eq(cmd_query:match("%-%-field%-context%-separator") ~= nil, true)
  -- query text that looks like a separator flag is not a genuine option
  local qtext_last = vim.deepcopy(base)
  qtext_last.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e --field-match-separator", ""
  end
  local cmd_qtext_last = assert(make_entry.get_grep_cmd(qtext_last, "needle"))
  eq(count_plain(cmd_qtext_last, "\\x1f:"), 2)
  eq(count_plain(cmd_qtext_last, "--field-match-separator"), 2)
  local qtext_value = vim.deepcopy(base)
  qtext_value.entry_separator = "\31:"
  qtext_value.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e --field-match-separator ./src", ""
  end
  local cmd_qtext_value = assert(make_entry.get_grep_cmd(qtext_value, "needle"))
  eq(qtext_value.entry_separator, "\31:")
  eq(count_plain(cmd_qtext_value, "\\x1f:"), 2)
  -- Windows backslashes are literal characters in cmd.exe tokens
  local win_bs = vim.deepcopy(base)
  win_bs.fn_transform_cmd = function(_, _, _)
    return [=[rg --column --line-number --field-match-separator=\x1f: -e foo]=], ""
  end
  local orig_bs_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = true
  local cmd_win_bs = assert(make_entry.get_grep_cmd(win_bs, "needle"))
  utils.__IS_WINDOWS = orig_bs_win
  eq(path.get_entry_separator(win_bs), "\31:")
  eq(cmd_win_bs:match("%-%-field%-match%-separator") ~= nil, true)
  local win_dq_bs = vim.deepcopy(base)
  win_dq_bs.fn_transform_cmd = function(_, _, _)
    return [=[rg --column --line-number --field-match-separator="\\t" -e foo]=], ""
  end
  local orig_dq_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = true
  local cmd_win_dq_bs = assert(make_entry.get_grep_cmd(win_dq_bs, "needle"))
  utils.__IS_WINDOWS = orig_dq_win
  eq(path.get_entry_separator(win_dq_bs), [[\t]])
  eq(cmd_win_dq_bs:match("%-%-field%-match%-separator") ~= nil, true)
  local win_semi = vim.deepcopy(base)
  win_semi.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e foo;bar --field-match-separator=::", ""
  end
  local orig_semi_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = true
  local cmd_win_semi = assert(make_entry.get_grep_cmd(win_semi, "needle"))
  utils.__IS_WINDOWS = orig_semi_win
  eq(win_semi.entry_separator, "::")
  eq(cmd_win_semi:find("foo;bar", 1, true) ~= nil, true)
  local win_pct = {
    cmd = [=[rg --column --line-number --field-match-separator="%FZF_SEP%" ]=]
      .. [=[--field-context-separator="%CTX%" -e]=],
    rg_glob = false,
    silent = true,
    entry_separator = "::",
  }
  local orig_pct_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = true
  local cmd_win_pct = assert(make_entry.get_grep_cmd(win_pct, "needle"))
  utils.__IS_WINDOWS = orig_pct_win
  eq(path.get_entry_separator(win_pct), "::")
  local _, pct_m_raw, _, pct_c_raw = path.rg_separator_values(cmd_win_pct)
  eq(pct_m_raw and path.decode_rg_separator(pct_m_raw), "::")
  eq(pct_c_raw and path.decode_rg_separator(pct_c_raw), "::")
  local orig_esc_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = true
  local has_esc_m, esc_mraw = path.rg_separator_values(
    [=[rg --column --line-number --field-match-separator=^"::^" -e foo]=]
  )
  utils.__IS_WINDOWS = orig_esc_win
  eq(has_esc_m, true)
  eq(esc_mraw and path.decode_rg_separator(esc_mraw), "::")
  utils.__IS_WINDOWS = true
  local has_pipe_m, pipe_raw = path.rg_separator_values(
    [=[rg --column --line-number --field-match-separator=^"^|^" -e foo]=]
  )
  utils.__IS_WINDOWS = orig_esc_win
  eq(has_pipe_m, true)
  eq(pipe_raw and path.decode_rg_separator(pipe_raw), "|")
  utils.__IS_WINDOWS = true
  local has_bs_m, bs_raw = path.rg_separator_values(
    [=[rg --column --line-number --field-match-separator=^"\\^" -e foo]=]
  )
  utils.__IS_WINDOWS = orig_esc_win
  eq(has_bs_m, true)
  eq(bs_raw and path.decode_rg_separator(bs_raw), "\\")
  local _, quote_val = path.windows_quoted([=[^"\^"^"]=], 1)
  eq(quote_val, '"')
  -- flag-like text inside an rg option value is not a separator option
  local glob_text = vim.deepcopy(base)
  glob_text.rg_glob = false
  glob_text.rg_opts = [=[--glob='*--field-match-separator*' ]=] .. base.rg_opts
  local cmd_glob_text = assert(make_entry.get_grep_cmd(glob_text, "needle"))
  eq(count_plain(cmd_glob_text, "\\x1f:"), 2)
  local qcmdsub = vim.deepcopy(base)
  local subcmd = "rg --with-filename --column --line-number -e "
    .. "$(printf needle | tr a-z A-Z) --field-match-separator=:"
  qcmdsub.fn_transform_cmd = function(_, _, _)
    return subcmd, ""
  end
  local orig_qcmdsub_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_qcmdsub = assert(make_entry.get_grep_cmd(qcmdsub, "needle"))
  utils.__IS_WINDOWS = orig_qcmdsub_win
  eq(cmd_qcmdsub, subcmd)
  eq(path.get_entry_separator(qcmdsub), ":")
  local dyn_sep = vim.deepcopy(base)
  dyn_sep.entry_separator = "\31:"
  dyn_sep.fn_transform_cmd = function(_, _, _)
    return [=[rg --column --line-number --field-match-separator="$FZF_SEP" ]=]
        .. [=[--field-context-separator="$CTX" -e foo]=], ""
  end
  local lit_sep = vim.deepcopy(base)
  lit_sep.fn_transform_cmd = function(_, _, _)
    return [=[rg --column --line-number --field-match-separator='$FZF_SEP' -e foo]=], ""
  end
  local orig_dyn_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_dyn_sep = assert(make_entry.get_grep_cmd(dyn_sep, "needle"))
  local cmd_lit_sep = assert(make_entry.get_grep_cmd(lit_sep, "needle"))
  utils.__IS_WINDOWS = orig_dyn_win
  eq(path.get_entry_separator(dyn_sep), "\31:")
  local _, dyn_m_raw, _, dyn_c_raw = path.rg_separator_values(cmd_dyn_sep)
  eq(dyn_m_raw and path.decode_rg_separator(dyn_m_raw), "\31:")
  eq(dyn_c_raw and path.decode_rg_separator(dyn_c_raw), "\31:")
  eq(path.get_entry_separator(lit_sep), "$FZF_SEP")
  eq(cmd_lit_sep:find("$FZF_SEP", 1, true) ~= nil, true)
  local qbacktick = vim.deepcopy(base)
  local bt_cmd = [=[rg --column --line-number -e `printf needle | head -1` --field-match-separator=:]=]
  qbacktick.fn_transform_cmd = function(_, _, _)
    return bt_cmd, ""
  end
  local orig_bt_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_qbacktick = assert(make_entry.get_grep_cmd(qbacktick, "needle"))
  utils.__IS_WINDOWS = orig_bt_win
  eq(cmd_qbacktick, bt_cmd)
  eq(path.get_entry_separator(qbacktick), ":")
  local qbt_escaped = vim.deepcopy(base)
  local bt_esc_cmd = [=[rg --column --line-number -e `printf \`foo | head -c1` --field-match-separator=:]=]
  qbt_escaped.fn_transform_cmd = function(_, _, _)
    return bt_esc_cmd, ""
  end
  local orig_bt_esc_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_qbt_esc = assert(make_entry.get_grep_cmd(qbt_escaped, "needle"))
  utils.__IS_WINDOWS = orig_bt_esc_win
  eq(cmd_qbt_esc, bt_esc_cmd)
  eq(path.get_entry_separator(qbt_escaped), ":")
  local qcont = vim.deepcopy(base)
  local cont_cmd = "rg --column --line-number --field-match-separator=: -e needle \\\n-- src"
  qcont.fn_transform_cmd = function(_, _, _)
    return cont_cmd, ""
  end
  local orig_cont_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_qcont = assert(make_entry.get_grep_cmd(qcont, "needle"))
  utils.__IS_WINDOWS = orig_cont_win
  eq(path.get_entry_separator(qcont), ":")
  eq(cmd_qcont, cont_cmd)
  -- nested command substitution inside double quotes is kept within the token
  local nested_sub = vim.deepcopy(base)
  local nested_cmd = [[rg --with-filename --column --line-number -e ]]
    .. [[$(echo "$(echo "a)")" --field-match-separator=Y)]]
  nested_sub.fn_transform_cmd = function(_, _, _)
    return nested_cmd, ""
  end
  local orig_nested_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_nested_sub = assert(make_entry.get_grep_cmd(nested_sub, "needle"))
  utils.__IS_WINDOWS = orig_nested_win
  eq(path.get_entry_separator(nested_sub), path.entry_separator)
  eq(
    cmd_nested_sub:find([=[$(echo "$(echo "a)")" --field-match-separator=Y)]=], 1, true) ~= nil,
    true
  )
  local nested_after = vim.deepcopy(base)
  local nested_after_cmd = [[rg --with-filename --column --line-number -e ]]
    .. [[foo $(echo "$(echo "a)")") --field-match-separator=Y]]
  nested_after.fn_transform_cmd = function(_, _, _)
    return nested_after_cmd, ""
  end
  utils.__IS_WINDOWS = false
  local cmd_nested_after = assert(make_entry.get_grep_cmd(nested_after, "needle"))
  utils.__IS_WINDOWS = orig_nested_win
  eq(path.get_entry_separator(nested_after), "Y")
  eq(
    cmd_nested_after:find([=[$(echo "$(echo "a)")") --field-match-separator=Y]=], 1, true) ~= nil,
    true
  )
end

T["entry separator"]["grep resolves effective separator before delimiters"] = function()
  local g_colon = config.normalize_opts({ cmd = "grep --line-number -e" }, "grep")
  eq(g_colon.entry_separator, ":")
  local gc_colon = config.normalize_opts({ cmd = "grep --line-number -e" }, "grep_curbuf")
  eq(gc_colon.entry_separator, ":")
  eq(gc_colon.fzf_opts["--delimiter"], "[:]")
  local g_rg = config.normalize_opts({ cmd = "rg --column --line-number -e" }, "grep")
  eq(g_rg.entry_separator, path.entry_separator)
  local g_rgexe = config.normalize_opts({ cmd = "rg.exe --column --line-number -e" }, "grep")
  eq(g_rgexe.entry_separator, path.entry_separator)
  local g_quoted_rg = config.normalize_opts({
    cmd = [=["/usr/bin/rg" --column --line-number -e]=],
  }, "grep")
  eq(g_quoted_rg.entry_separator, path.entry_separator)
  local g_raw = config.normalize_opts({ raw_cmd = "echo foo:1:x" }, "grep")
  eq(g_raw.entry_separator, ":")
  local g_override = config.normalize_opts({
    cmd = "rg --column --line-number -e",
    entry_separator = ":",
  }, "grep")
  eq(g_override.entry_separator, ":")
  local g_flag = config.normalize_opts({
    rg_opts = "--column --line-number --no-heading --field-match-separator=: -e",
    rg_glob = false,
  }, "grep")
  eq(g_flag.entry_separator, ":")
  local g_flag_curbuf = config.normalize_opts({
    rg_opts = "--column --line-number --no-heading --field-match-separator=: -e",
    rg_glob = false,
  }, "grep_curbuf")
  eq(g_flag_curbuf.entry_separator, ":")
  eq(g_flag_curbuf.fzf_opts["--delimiter"], "[:" .. "]")
  -- quoted values containing spaces and repeated flags (last wins)
  local orig_cfg_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local g_space = config.normalize_opts({
    rg_opts = [=[--field-match-separator 'a b' --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_space.entry_separator, "a b")
  local g_space_dq = config.normalize_opts({
    rg_opts = [=[--field-match-separator="a b" --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_space_dq.entry_separator, "a b")
  local g_backslash = config.normalize_opts({
    rg_opts = [=[--field-match-separator '\\t' --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_backslash.entry_separator, [[\t]])
  -- shell quotes are stripped once by the scanner, not again by the decoder
  local g_literal_quotes = config.normalize_opts({
    rg_opts = [=[--field-match-separator='"::"' --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_literal_quotes.entry_separator, '"::"')
  local g_repeat = config.normalize_opts({
    rg_opts = [=[--field-match-separator=: --field-match-separator='\x1f:' --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_repeat.entry_separator, path.entry_separator)
  local g_glob_flag = config.normalize_opts({
    rg_opts = [=[--field-match-separator=: --glob='*--field-match-separator=X*' --column --line-number --no-heading --color=never -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_glob_flag.entry_separator, ":")
  local g_dyn = config.normalize_opts({
    rg_opts = [=[--field-match-separator="$FZF_SEP" --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_dyn.entry_separator, path.entry_separator)
  local g_lit = config.normalize_opts({
    rg_opts = [=[--field-match-separator='$FZF_SEP' --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_lit.entry_separator, "$FZF_SEP")
  local g_nul = config.normalize_opts({
    rg_opts = [=[--field-match-separator='\0' --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  eq(g_nul.entry_separator, path.entry_separator)
  utils.__IS_WINDOWS = orig_cfg_win
  local orig_pct_cfg_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = true
  local g_win_pct = config.normalize_opts({
    rg_opts = [=[--field-match-separator="%FZF_SEP%" --column --line-number -e]=],
    rg_glob = false,
  }, "grep")
  utils.__IS_WINDOWS = orig_pct_cfg_win
  eq(g_win_pct.entry_separator, path.entry_separator)
  local override_flag = config.normalize_opts({
    rg_opts = "--column --line-number --no-heading --field-match-separator=: -e",
    rg_glob = false,
    entry_separator = "::",
  }, "grep")
  eq(override_flag.entry_separator, "::")
  local cmd_override_flag = assert(make_entry.get_grep_cmd(override_flag, "needle"))
  local has_m, mraw, has_c, craw = path.rg_separator_values(cmd_override_flag)
  eq(has_m, true)
  eq(mraw and path.decode_rg_separator(mraw), "::")
  eq(has_c, true)
  eq(craw and path.decode_rg_separator(craw), "::")
  local non_rg = {
    cmd = [[printf '%s\n' '--field-match-separator=X:12:3:hit']],
    rg_glob = false,
    entry_separator = ":",
  }
  local cmd_non_rg = assert(make_entry.get_grep_cmd(non_rg, ""))
  eq(select(2, cmd_non_rg:gsub("%-%-field%-match%-separator", "")), 1)
  local cluster = {
    entry_separator = "::",
    no_esc = true,
    rg_opts = "--column --line-number --field-match-separator=: -Fe",
    rg_glob = false,
  }
  local cmd_cluster = assert(make_entry.get_grep_cmd(cluster, "--"))
  local libuv = require("fzf-lua.libuv")
  eq(cmd_cluster:find("-Fe " .. libuv.shellescape("--"), 1, true) ~= nil, true)
  eq(cmd_cluster:match("%-Fe%s+%-%-field%-match%-separator") == nil, true)
  local _, cm_raw = path.rg_separator_values(cmd_cluster)
  eq(cm_raw and path.decode_rg_separator(cm_raw), "::")
  local disabled = config.normalize_opts({
    cmd = "rg --column --line-number",
    multiprocess = false,
    file_icons = false,
    git_icons = false,
    rg_glob = false,
    file_ignore_patterns = false,
    ignore_current_file = false,
    strip_cwd_prefix = false,
    render_crlf = false,
    path_shorten = false,
    formatter = false,
    multiline = false,
    fn_transform_cmd = function(_, _, _)
      return nil
    end,
  }, "grep")
  eq(type(disabled.fn_transform), "string")
  eq(disabled.fn_transform:match("make_entry") ~= nil, true)
  eq(type(disabled.fn_preprocess), "string")
  eq(disabled.multiprocess, false)
  eq(disabled.entry_separator, path.entry_separator)
  -- stale colon input flag is cleared when the live command is ripgrep again
  local stale = {
    rg_opts = "--column --line-number --no-heading --color=never -e",
    rg_glob = false,
    silent = true,
    entry_separator = "\31:",
    is_live = true,
    _live_input_sep = ":",
    fn_transform_cmd = function(_, _, _)
      return nil
    end,
  }
  local cmd_stale = assert(make_entry.get_grep_cmd(stale, "needle"))
  eq(cmd_stale:match("^rg ") ~= nil, true)
  eq(stale._live_input_sep, nil)
  eq(stale.entry_separator, "\31:")
  local grep_prov = require("fzf-lua.providers.grep")
  local core = require("fzf-lua.core")
  local orig_fzf_live = core.fzf_live
  local captured
  core.fzf_live = function(contents, o)
    captured = { contents = contents, opts = o }
  end
  local ok_native, err_native = pcall(grep_prov.live_grep_native, {
    fn_transform_cmd = function(_, _, _)
      return nil
    end,
  })
  core.fzf_live = orig_fzf_live
  assert(ok_native, err_native)
  eq(captured ~= nil, true)
  eq(rawget(captured.opts, "fn_transform"), nil)
  eq(rawget(captured.opts, "fn_preprocess"), nil)

  -- transformed rg commands get the separator flags; non-rg fall back to colon
  local base = {
    rg_opts = "--column --line-number --no-heading --color=never -e",
    rg_glob = false,
    silent = true,
  }
  local t_rg = vim.deepcopy(base)
  t_rg.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e foo", ""
  end
  local cmd_t_rg = assert(make_entry.get_grep_cmd(t_rg, "needle"))
  eq(cmd_t_rg:match("^rg %-%-field%-match%-separator") ~= nil, true)
  -- an explicit match separator in the transformed command wins over defaults
  local t_rg_colon = vim.deepcopy(base)
  t_rg_colon.fzf_opts = { ["--delimiter"] = path.entry_delimiter(path.entry_separator) }
  t_rg_colon.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number --field-match-separator=: -e foo", ""
  end
  local cmd_t_rg_colon = assert(make_entry.get_grep_cmd(t_rg_colon, "needle"))
  eq(t_rg_colon.entry_separator, ":")
  eq(t_rg_colon.fzf_opts["--delimiter"], "[:]")
  eq(cmd_t_rg_colon, "rg --column --line-number --field-match-separator=: -e foo")
  t_rg_colon.file_ignore_patterns = { "%.lua$" }
  eq(make_entry.file("foo.lua:1:1:needle", t_rg_colon), nil)
  local t_rg_custom = vim.deepcopy(base)
  t_rg_custom.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number --field-match-separator=:: -e foo", ""
  end
  local cmd_t_rg_custom = assert(make_entry.get_grep_cmd(t_rg_custom, "needle"))
  eq(t_rg_custom.entry_separator, "::")
  eq(cmd_t_rg_custom:match("%-%-field%-context%-separator") ~= nil, true)
  local t_grep = vim.deepcopy(base)
  t_grep.fn_transform_cmd = function(_, _, _)
    return "grep -n -e foo", ""
  end
  local cmd_t_grep = assert(make_entry.get_grep_cmd(t_grep, "needle"))
  eq(cmd_t_grep, "grep -n -e foo")
  eq(t_grep.entry_separator, ":")
end

T["entry separator"]["live transformed commands keep the fixed picker separator"] = function()
  local base = {
    rg_opts = "--column --line-number --no-heading --color=never -e",
    rg_glob = false,
    silent = true,
  }
  local function live_cmd(opts, query)
    local orig = _G._fzf_lua_is_headless
    _G._fzf_lua_is_headless = true
    local ok, cmd = pcall(make_entry.get_grep_cmd, opts, query)
    _G._fzf_lua_is_headless = orig
    if not ok then error(cmd) end
    return cmd
  end
  local function last_flag(cmd, flag)
    local raw = path.last_rg_field_separator(cmd, flag)
    if not raw then return nil end
    if utils.__IS_WINDOWS then
      -- libuv.shellescape wraps cmd.exe args in caret-escaped quotes
      raw = raw:gsub("%^", "")
        :gsub('^"', "")
        :gsub('"$', "")
    end
    return path.decode_rg_separator(raw)
  end
  local opts = vim.deepcopy(base)
  opts.entry_separator = "\31|"
  opts.is_live = true
  opts.fzf_opts = { ["--delimiter"] = path.entry_delimiter(opts.entry_separator) }
  opts.fn_transform_cmd = function(query, _, _)
    local sep = query == "foo" and ":" or "::"
    return ("rg --column --line-number --field-match-separator=%q -e %s"):format(
        sep, vim.fn.shellescape(query)
      ), query
  end
  local cmd = live_cmd(opts, "foo")
  eq(last_flag(cmd, "--field-match-separator"), opts.entry_separator)
  eq(last_flag(cmd, "--field-context-separator"), opts.entry_separator)
  eq(opts.entry_separator, "\31|")
  -- legacy colon separator also overrides a differing query-dependent flag
  local colon = vim.deepcopy(base)
  colon.entry_separator = ":"
  colon.is_live = true
  colon.fn_transform_cmd = opts.fn_transform_cmd
  local cmd_colon = live_cmd(colon, "bar")
  eq(last_flag(cmd_colon, "--field-match-separator"), ":")
  local empty_colon = vim.deepcopy(base)
  empty_colon.entry_separator = ":"
  empty_colon.is_live = true
  empty_colon.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number --field-match-separator= --field-context-separator= -e needle",
      ""
  end
  local cmd_empty_colon = live_cmd(empty_colon, "needle")
  local empty_m, empty_mraw, empty_c, empty_craw = path.rg_separator_values(cmd_empty_colon)
  eq(empty_m, true)
  eq(empty_mraw and path.decode_rg_separator(empty_mraw), ":")
  eq(empty_c, true)
  eq(empty_craw and path.decode_rg_separator(empty_craw), ":")
  -- non-headless live queries also keep the launch-time picker separator
  local non_headless = vim.deepcopy(opts)
  local cmd_nh = make_entry.get_grep_cmd(non_headless, "foo")
  eq(last_flag(cmd_nh, "--field-match-separator"), non_headless.entry_separator)
  eq(non_headless.entry_separator, "\31|")
  eq(non_headless.fzf_opts["--delimiter"], path.entry_delimiter("\31|"))
  local nh_grep = vim.deepcopy(base)
  nh_grep.entry_separator = "\31:"
  nh_grep.is_live = true
  nh_grep.fzf_opts = { ["--delimiter"] = path.entry_delimiter(nh_grep.entry_separator) }
  nh_grep.fn_transform_cmd = function(_, _, _)
    return "grep -Hn -e needle foo.lua", ""
  end
  local cmd_nh_grep = assert(make_entry.get_grep_cmd(nh_grep, "needle"))
  eq(cmd_nh_grep:match("^grep ") ~= nil, true)
  eq(nh_grep.entry_separator, "\31:")
  eq(nh_grep.fzf_opts["--delimiter"], path.entry_delimiter("\31:"))
  eq(nh_grep._live_input_sep, ":")
  -- live override ignores query text that resembles separator flags
  local live_qtext = vim.deepcopy(colon)
  live_qtext.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number --field-match-separator='|' -e "
        .. "--field-match-separator=:",
      ""
  end
  local orig_live_qtext_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_live_qtext = live_cmd(live_qtext, "foo")
  utils.__IS_WINDOWS = orig_live_qtext_win
  eq(count_plain(cmd_live_qtext, "--field-match-separator"), 3)
  eq(last_flag(cmd_live_qtext, "--field-match-separator"), ":")
  -- colon mode overrides differing match and context flags even when the
  -- query argument contains flag-like text
  local colon_qtext = vim.deepcopy(base)
  colon_qtext.entry_separator = ":"
  colon_qtext.is_live = true
  colon_qtext.fn_transform_cmd = function(_, _, _)
    return [[rg --column --line-number --field-match-separator='|' ]]
        .. [[--field-context-separator=- -e '--field-match-separator=: needle']], ""
  end
  local orig_colon_qtext_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_colon_qtext = live_cmd(colon_qtext, "foo")
  utils.__IS_WINDOWS = orig_colon_qtext_win
  eq(last_flag(cmd_colon_qtext, "--field-match-separator"), ":")
  eq(last_flag(cmd_colon_qtext, "--field-context-separator"), ":")
  -- separator flags are inserted before an option terminator
  local terminated = vim.deepcopy(colon)
  terminated.fn_transform_cmd = function(_, _, _)
    return "rg --column --field-match-separator=:: -e foo -- src", ""
  end
  local cmd_terminated = live_cmd(terminated, "foo")
  eq(cmd_terminated:match("^rg .*%-%-field%-match%-separator [^ ]+ %-%- src$") ~= nil, true)
  -- an option-looking argument does not re-arm the option-argument state
  local re_arm = vim.deepcopy(base)
  re_arm.entry_separator = "::"
  re_arm.is_live = true
  re_arm.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e --regexp -- src", ""
  end
  local cmd_re_arm = live_cmd(re_arm, "needle")
  local re_arm_dd = assert(cmd_re_arm:find(" -- src", 1, true))
  eq(cmd_re_arm:find("--field-match-separator", 1, true) < re_arm_dd, true)
  eq(last_flag(cmd_re_arm:sub(1, re_arm_dd - 1), "--field-match-separator"), "::")
  local cmdsub = vim.deepcopy(base)
  cmdsub.entry_separator = "::"
  cmdsub.is_live = true
  cmdsub.fn_transform_cmd = function(_, _, _)
    return "rg --with-filename --column --line-number -e $(printf needle | tr a-z A-Z) -- src", ""
  end
  local orig_cmdsub_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_cmdsub = live_cmd(cmdsub, "needle")
  utils.__IS_WINDOWS = orig_cmdsub_win
  local cmdsub_dd = assert(cmd_cmdsub:find(" -- src", 1, true))
  eq(cmd_cmdsub:find("$(printf needle | tr a-z A-Z)", 1, true) ~= nil, true)
  eq(cmd_cmdsub:find("--field-match-separator", 1, true) < cmdsub_dd, true)
  eq(last_flag(cmd_cmdsub:sub(1, cmdsub_dd - 1), "--field-match-separator"), "::")
  local dq_sub = vim.deepcopy(base)
  dq_sub.entry_separator = "::"
  dq_sub.is_live = true
  dq_sub.fn_transform_cmd = function(_, _, _)
    return [=[rg --column -e "$(printf "%s" "a | b")" -- src]=], ""
  end
  local orig_dq_sub_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_dq_sub = live_cmd(dq_sub, "needle")
  utils.__IS_WINDOWS = orig_dq_sub_win
  local dq_sub_dd = assert(cmd_dq_sub:find(" -- src", 1, true))
  eq(cmd_dq_sub:find([=["$(printf "%s" "a | b")"]=], 1, true) ~= nil, true)
  eq(cmd_dq_sub:find("--field-match-separator", 1, true) < dq_sub_dd, true)
  eq(last_flag(cmd_dq_sub:sub(1, dq_sub_dd - 1), "--field-match-separator"), "::")
  local dq_redir = vim.deepcopy(base)
  dq_redir.entry_separator = "::"
  dq_redir.is_live = true
  dq_redir.fn_transform_cmd = function(_, _, _)
    return [=[rg --column --line-number -e needle 2>"$(printf "%s" "a|b")" -- src]=], ""
  end
  local orig_dq_redir_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_dq_redir = live_cmd(dq_redir, "needle")
  utils.__IS_WINDOWS = orig_dq_redir_win
  local dq_redir_dd = assert(cmd_dq_redir:find(" -- src", 1, true))
  eq(cmd_dq_redir:find([=[2>"$(printf "%s" "a|b")"]=], 1, true) ~= nil, true)
  eq(cmd_dq_redir:find("--field-match-separator", 1, true) < dq_redir_dd, true)
  eq(last_flag(cmd_dq_redir:sub(1, dq_redir_dd - 1), "--field-match-separator"), "::")
  local continuation = vim.deepcopy(base)
  continuation.entry_separator = "::"
  continuation.is_live = true
  continuation.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e needle \\\n-- src", ""
  end
  local cmd_continuation = live_cmd(continuation, "needle")
  local cont_dd = assert(cmd_continuation:find("-- src", 1, true))
  eq(cmd_continuation:find("--field-match-separator", 1, true) < cont_dd, true)
  eq(last_flag(cmd_continuation:sub(1, cont_dd - 1), "--field-match-separator"), "::")
  local continuation_dq = vim.deepcopy(base)
  continuation_dq.entry_separator = "::"
  continuation_dq.is_live = true
  continuation_dq.fn_transform_cmd = function(_, _, _)
    return [=[rg --column --line-number -e "foo \]=] .. "\n" .. [=[--bar" -- src]=], ""
  end
  local orig_cont_dq_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_cont_dq = live_cmd(continuation_dq, "needle")
  utils.__IS_WINDOWS = orig_cont_dq_win
  local cont_dq_dd = assert(cmd_cont_dq:find(" -- src", 1, true))
  eq(cmd_cont_dq:find("--field-match-separator", 1, true) < cont_dq_dd, true)
  eq(last_flag(cmd_cont_dq:sub(1, cont_dq_dd - 1), "--field-match-separator"), "::")
  local redir_sub = vim.deepcopy(base)
  redir_sub.entry_separator = "::"
  redir_sub.is_live = true
  redir_sub.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number 2>$(printf /tmp/a | tr a b) -- src", ""
  end
  local orig_redir_sub_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_redir_sub = live_cmd(redir_sub, "needle")
  utils.__IS_WINDOWS = orig_redir_sub_win
  local redir_sub_dd = assert(cmd_redir_sub:find(" -- src", 1, true))
  eq(cmd_redir_sub:find("2>$(printf /tmp/a | tr a b)", 1, true) ~= nil, true)
  eq(cmd_redir_sub:find("--field-match-separator", 1, true) < redir_sub_dd, true)
  eq(last_flag(cmd_redir_sub:sub(1, redir_sub_dd - 1), "--field-match-separator"), "::")
  local bt_live = vim.deepcopy(base)
  bt_live.entry_separator = "::"
  bt_live.is_live = true
  bt_live.fn_transform_cmd = function(_, _, _)
    return [=[rg --column -e `printf foo | head -1`]=], ""
  end
  local orig_bt_live_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_bt_live = live_cmd(bt_live, "needle")
  utils.__IS_WINDOWS = orig_bt_live_win
  eq(cmd_bt_live:find([=[`printf foo | head -1`]=], 1, true) ~= nil, true)
  eq(last_flag(cmd_bt_live, "--field-match-separator"), "::")
  -- quoted values containing `--` do not look like an option terminator
  local quoted = vim.deepcopy(base)
  quoted.entry_separator = "::"
  quoted.is_live = true
  quoted.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number --field-match-separator='a -- b' -e foo", ""
  end
  local orig_quoted_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_quoted = live_cmd(quoted, "foo")
  utils.__IS_WINDOWS = orig_quoted_win
  eq(cmd_quoted:find("--field-match-separator='a -- b'", 1, true) ~= nil, true)
  eq(last_flag(cmd_quoted, "--field-match-separator"), "::")
  eq(last_flag(cmd_quoted, "--field-context-separator"), "::")
  -- the first unquoted `--` ends option parsing; later `--` are operands
  local double_dash = vim.deepcopy(quoted)
  double_dash.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e needle -- --", ""
  end
  local cmd_double_dash = live_cmd(double_dash, "needle")
  eq(cmd_double_dash:find(" -- --", 1, true) ~= nil, true)
  eq(
    cmd_double_dash:find("--field-match-separator", 1, true) < cmd_double_dash:find(
        " -- --", 1, true
      ), true
  )
  -- flags stay in the rg command, before a pipeline
  local piped = vim.deepcopy(quoted)
  piped.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e needle | sort", ""
  end
  local cmd_piped = live_cmd(piped, "needle")
  local pipe_pos = assert(cmd_piped:find("| sort", 1, true))
  eq(cmd_piped:find("--field-match-separator", 1, true) < pipe_pos, true)
  eq(cmd_piped:find("--field-context-separator", 1, true) < pipe_pos, true)
  eq(last_flag(cmd_piped:sub(1, pipe_pos - 1), "--field-match-separator"), "::")
  -- `--` consumed as an option argument is not an option terminator
  local literal_arg = vim.deepcopy(quoted)
  literal_arg.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e '--'", ""
  end
  local orig_literal_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_literal_arg = live_cmd(literal_arg, "--")
  utils.__IS_WINDOWS = orig_literal_win
  eq(cmd_literal_arg:find("-e '--'", 1, true) ~= nil, true)
  eq(last_flag(cmd_literal_arg, "--field-match-separator"), "::")
  -- redirections do not end the ripgrep argument list
  local redirected = vim.deepcopy(quoted)
  redirected.fn_transform_cmd = function(_, _, _)
    return "rg 2>/dev/null --with-filename --column --line-number "
        .. "--field-match-separator=: -e needle", ""
  end
  local cmd_redirected = live_cmd(redirected, "needle")
  eq(cmd_redirected:match("^rg 2>/dev/null ") ~= nil, true)
  eq(last_flag(cmd_redirected, "--field-match-separator"), "::")
  eq(last_flag(cmd_redirected, "--field-context-separator"), "::")
  eq(
    assert(cmd_redirected:find("--field-context-separator", 1, true))
      > assert(cmd_redirected:find("-e needle", 1, true)), true
  )
  -- unquoted shell comments: insert before `#`, preserving literal `#` in args
  local commented = vim.deepcopy(quoted)
  commented.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e 'foo # bar' 2>/dev/null # note", ""
  end
  local orig_comment_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = false
  local cmd_commented = live_cmd(commented, "foo")
  utils.__IS_WINDOWS = orig_comment_win
  local comment_pos = assert(cmd_commented:find(" # note", 1, true))
  eq(cmd_commented:find("'foo # bar'", 1, true) ~= nil, true)
  eq(cmd_commented:match(" # note$") ~= nil, true)
  eq(last_flag(cmd_commented:sub(1, comment_pos - 1), "--field-match-separator"), "::")
  eq(last_flag(cmd_commented:sub(1, comment_pos - 1), "--field-context-separator"), "::")
  -- `#` is literal on Windows (cmd.exe), not a POSIX comment
  local win_hash = vim.deepcopy(quoted)
  win_hash.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e #foo", ""
  end
  local orig_win = utils.__IS_WINDOWS
  utils.__IS_WINDOWS = true
  local cmd_win_hash = live_cmd(win_hash, "#foo")
  utils.__IS_WINDOWS = orig_win
  eq(cmd_win_hash:find("-e #foo", 1, true) ~= nil, true)
  eq(last_flag(cmd_win_hash, "--field-match-separator"), "::")
  -- single quotes are literal and `^` escapes cmd.exe metacharacters
  local win_squote = vim.deepcopy(quoted)
  win_squote.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e 'foo -- src", ""
  end
  local win_caret = vim.deepcopy(quoted)
  win_caret.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e a^|b", ""
  end
  utils.__IS_WINDOWS = true
  local cmd_win_squote = live_cmd(win_squote, "foo")
  local cmd_win_caret = live_cmd(win_caret, "#foo")
  utils.__IS_WINDOWS = orig_win
  eq(cmd_win_squote:find("-e 'foo", 1, true) ~= nil, true)
  eq(cmd_win_squote:find(" -- src", 1, true) ~= nil, true)
  eq(
    assert(cmd_win_squote:find("--field-match-separator", 1, true))
      < assert(cmd_win_squote:find(" -- src", 1, true)), true
  )
  eq(cmd_win_caret:find("-e a^|b", 1, true) ~= nil, true)
  eq(
    assert(cmd_win_caret:find("--field-match-separator", 1, true))
      > assert(cmd_win_caret:find("-e a^|b", 1, true)), true
  )
  local win_semi_live = vim.deepcopy(quoted)
  win_semi_live.fn_transform_cmd = function(_, _, _)
    return "rg --column --line-number -e foo;bar", ""
  end
  utils.__IS_WINDOWS = true
  local cmd_win_semi_live = live_cmd(win_semi_live, "needle")
  utils.__IS_WINDOWS = orig_win
  eq(cmd_win_semi_live:find("-e foo;bar", 1, true) ~= nil, true)
  eq(
    assert(cmd_win_semi_live:find("--field-match-separator", 1, true))
      > assert(cmd_win_semi_live:find("-e foo;bar", 1, true)), true
  )
  local win_dollar = vim.deepcopy(quoted)
  win_dollar.fn_transform_cmd = function(_, _, _)
    return [=[rg --column --line-number -e needle 2>"$(log" -- src]=], ""
  end
  utils.__IS_WINDOWS = true
  local cmd_win_dollar = live_cmd(win_dollar, "needle")
  utils.__IS_WINDOWS = orig_win
  local win_dollar_dd = assert(cmd_win_dollar:find(" -- src", 1, true))
  eq(cmd_win_dollar:find([=[2>"$(log"]=], 1, true) ~= nil, true)
  eq(cmd_win_dollar:find("--field-match-separator", 1, true) < win_dollar_dd, true)
  eq(last_flag(cmd_win_dollar:sub(1, win_dollar_dd - 1), "--field-match-separator"), "::")
  local win_bs_run = vim.deepcopy(quoted)
  win_bs_run.fn_transform_cmd = function(_, _, _)
    return [=[rg --column --line-number -F -e "C:\dir\\" -- src]=], ""
  end
  utils.__IS_WINDOWS = true
  local cmd_win_bs_run = live_cmd(win_bs_run, "needle")
  utils.__IS_WINDOWS = orig_win
  local win_bs_dd = assert(cmd_win_bs_run:find(" -- src", 1, true))
  eq(cmd_win_bs_run:find([=["C:\dir\\"]=], 1, true) ~= nil, true)
  eq(cmd_win_bs_run:find("--field-match-separator", 1, true) < win_bs_dd, true)
  eq(last_flag(cmd_win_bs_run:sub(1, win_bs_dd - 1), "--field-match-separator"), "::")
end

T["entry separator"]["non-rg live output normalizes to launch separator"] = function()
  local opts = {
    rg_opts = "--column --line-number --no-heading --color=never -e",
    rg_glob = false,
    silent = true,
    entry_separator = "\31:",
    is_live = true,
    file_ignore_patterns = { "%.lua$" },
  }
  opts.fn_transform_cmd = function(query, _, _)
    if query == "launch" then return "rg --column --line-number -e launch", query end
    return "grep -Hn -e needle foo.lua", query
  end
  local orig = _G._fzf_lua_is_headless
  _G._fzf_lua_is_headless = true
  local ok, cmd = pcall(make_entry.lgrep, { "needle" }, opts)
  _G._fzf_lua_is_headless = orig
  assert(ok, cmd)
  eq(cmd:match("^grep ") ~= nil, true)
  eq(opts._live_input_sep, ":")
  eq(make_entry.file("foo.lua:1:needle", opts), nil)
  eq(make_entry.file("\27[35mfoo.lua\27[0m:\27[32m1\27[0m:needle", opts), nil)
  local kept_opts = vim.tbl_extend("force", opts, {})
  kept_opts.file_ignore_patterns = nil
  eq(
    make_entry.file("foo.txt:1:2:needle", kept_opts),
    "foo.txt" .. path.entry_separator .. "1" .. path.entry_separator .. "2" .. path.entry_separator
      .. "needle"
  )
  eq(
    make_entry.file("foo.lua:1:note:20:30:tail", kept_opts),
    "foo.lua" .. path.entry_separator .. "1" .. path.entry_separator .. "note:20:30:tail"
  )
  local sep_text = "foo\31:bar"
  local sep_digits = "foo\31:12x"
  local sep_dir = vim.fn.tempname()
  vim.fn.mkdir(sep_dir, "p")
  local sfd = assert(io.open(sep_dir .. "/a.lua", "w"))
  sfd:write("x")
  sfd:close()
  local sep_opts = vim.tbl_extend("force", kept_opts, { cwd = sep_dir })
  eq(
    make_entry.file("a.lua:12:" .. sep_text, sep_opts),
    "a.lua" .. path.entry_separator .. "12" .. path.entry_separator .. sep_text
  )
  eq(
    make_entry.file("a.lua:12:" .. sep_digits, sep_opts),
    "a.lua" .. path.entry_separator .. "12" .. path.entry_separator .. sep_digits
  )
  vim.fn.delete(sep_dir, "rf")
  local formatted = "src/a.lua" .. path.entry_separator .. "12" .. path.entry_separator .. "foo"
  eq(make_entry.file(formatted, kept_opts), formatted)
  local formatted_colon = "a:12:b.md" .. path.entry_separator
    .. "1" .. path.entry_separator
    .. "hello"
  eq(make_entry.file(formatted_colon, kept_opts), formatted_colon)
  if not utils.__IS_WINDOWS then
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    local fd = assert(io.open(dir .. "/a:12:b.md", "w"))
    fd:write("x")
    fd:close()
    local cwd_opts = vim.tbl_extend("force", kept_opts, { cwd = dir })
    local expected = "a:12:b.md" .. path.entry_separator .. "1" .. path.entry_separator .. "needle"
    eq(make_entry.file(dir .. "/a:12:b.md:1:needle", cwd_opts), expected)
    eq(make_entry.file("a:12:b.md:1:needle", cwd_opts), expected)
    local fd2 = assert(io.open(dir .. "/a:12:b.lua", "w"))
    fd2:write("x")
    fd2:close()
    local sep_match = "foo\31:1\31:bar"
    eq(
      make_entry.file("a:12:b.lua:34:" .. sep_match, cwd_opts),
      "a:12:b.lua" .. path.entry_separator .. "34" .. path.entry_separator .. sep_match
    )
    local filter_opts = vim.tbl_extend("force", cwd_opts, {
      file_ignore_patterns = { "%.lua$" },
    })
    eq(make_entry.file("a:12:b.lua:34:" .. sep_match, filter_opts), nil)
    vim.fn.delete(dir, "rf")
  end
end

T["entry separator"]["live grep worker query filters non-rg output"] = function()
  helpers.FzfLua.live_grep(child, {
    __expect_lines = false,
    headers = false,
    file_icons = false,
    git_icons = false,
    previewer = false,
    search = "needle",
    file_ignore_patterns = { "%.lua$" },
    fn_transform_cmd = function(query, _, _)
      if query == "<query>" or query == "" then return nil, query end
      local cmd_sep = vim.fn.has("win32") == 1 and " & " or "; "
      return "echo foo.lua:1:needle" .. cmd_sep .. "echo keep.md:2:needle", query
    end,
    __after_open = function()
      child.wait_until(function()
        local screen = tostring(child.get_screenshot())
        return screen:find("keep.md", 1, true) ~= nil
      end, 15000, 100)
      local screen = tostring(child.get_screenshot())
      eq(screen:find("foo.lua", 1, true), nil)
    end,
  })
end

T["entry separator"]["separator text in match does not become location fields"] = function()
  local sep = path.entry_separator
  local legacy = "/tmp/a.lua:12:3: body" .. sep .. "tail"
  local parsed = path.entry_to_file(legacy, {})
  eq(parsed.path, "/tmp/a.lua")
  eq(parsed.line, 12)
  eq(parsed.col, 3)
  eq(path.entry_to_text(legacy, {}), " body" .. sep .. "tail")
  local configured = "/tmp/a.lua" .. sep .. "7" .. sep .. " body"
  local cp = path.entry_to_file(configured, {})
  eq(cp.path, "/tmp/a.lua")
  eq(cp.line, 7)
  eq(cp.col, 0)
  eq(path.entry_to_text(configured, {}), " body")
  local uri_entry = "file:///tmp/a.lua" .. sep
    .. "12" .. sep
    .. "3" .. sep
    .. " body" .. sep
    .. "34" .. sep
    .. "56" .. sep
    .. " tail"
  local uloc = path.entry_to_location(uri_entry, {})
  eq(uloc.uri, "file:///tmp/a.lua")
  eq(uloc.line, 12)
  eq(uloc.col, 3)
  local uri_legacy = "file:///tmp/a.lua:12:3: body:34:56: tail"
  local uloc_legacy = path.entry_to_location(uri_legacy, {})
  eq(uloc_legacy.uri, "file:///tmp/a.lua")
  eq(uloc_legacy.line, 12)
  eq(uloc_legacy.col, 3)
  if not utils.__IS_WINDOWS then
    local dir = vim.fn.tempname()
    local prev_cwd = vim.fn.getcwd()
    local uri_buf, buf ---@type integer?
    local ok, err = pcall(function()
      vim.fn.mkdir(dir, "p")
      local function write_fixture(fname)
        local fh = assert(io.open(fname, "w"))
        fh:write("x")
        fh:close()
      end
      write_fixture(dir .. "/a:12:3:b.lua")
      local legacy_colon_uri = "file://" .. dir .. "/a:12:3:b.lua:5:6: text"
      local uc = path.entry_to_location(legacy_colon_uri, {})
      eq(uc.uri, "file://" .. dir .. "/a:12:3:b.lua")
      eq(uc.line, 5)
      eq(uc.col, 6)
      uri_buf = vim.api.nvim_create_buf(true, true)
      vim.api.nvim_buf_set_name(uri_buf, dir .. "/a:12:3:buf.lua")
      local loaded_uri = "file://" .. dir .. "/a:12:3:buf.lua:5:6: text"
      local ul = path.entry_to_location(loaded_uri, {})
      eq(ul.uri, "file://" .. dir .. "/a:12:3:buf.lua")
      eq(ul.line, 5)
      eq(ul.col, 6)
      vim.api.nvim_buf_delete(uri_buf, { force = true })
      uri_buf = nil
      write_fixture(dir .. "/a.lua")
      local legacy_text_row = "a.lua:3:5:foo" .. sep .. "12" .. sep .. "bar"
      local lr = path.entry_to_file(legacy_text_row, { cwd = dir })
      eq(lr.path, path.join({ dir, "a.lua" }))
      eq(lr.line, 3)
      eq(lr.col, 5)
      eq(path.entry_to_text(legacy_text_row, { cwd = dir }), "foo" .. sep .. "12" .. sep .. "bar")
      write_fixture(dir .. "/a")
      vim.fn.mkdir(dir .. "/src", "p")
      write_fixture(dir .. "/src/a.lua")
      local exact_legacy = "src/a.lua:12:foo" .. sep .. "34" .. sep .. "bar"
      local exact_opts = { cwd = dir, file_ignore_patterns = { "%.lua$" }, _live_input_sep = ":" }
      eq(make_entry.file(exact_legacy, exact_opts), nil)
      buf = vim.api.nvim_create_buf(true, true)
      vim.api.nvim_buf_set_name(buf, dir .. "/a:12:b.md")
      local loaded_row = "a:12:b.md" .. sep .. "12" .. sep .. "3" .. sep .. " text"
      local br = path.entry_to_file(loaded_row, { cwd = dir })
      eq(br.path, path.join({ dir, "a:12:b.md" }))
      eq(br.line, 12)
      eq(br.col, 3)
      eq(path.entry_to_text(loaded_row, { cwd = dir }), " text")
      local uri_mixed = "file://" .. dir
        .. "/a.lua:12:3: body" .. sep
        .. "34" .. sep
        .. "56" .. sep
        .. " tail"
      local um = path.entry_to_location(uri_mixed, {})
      eq(um.uri, "file://" .. dir .. "/a.lua")
      eq(um.line, 12)
      eq(um.col, 3)
      local uf = path.entry_to_file(uri_mixed, {})
      eq(uf.uri, "file://" .. dir .. "/a.lua")
      eq(uf.line, 12)
      eq(uf.col, 3)
      local buf_uri = "file://" .. dir
        .. "/a:12:b.md" .. sep
        .. "12" .. sep
        .. "3" .. sep
        .. " text"
      local ub = path.entry_to_location(buf_uri, {})
      eq(ub.uri, "file://" .. dir .. "/a:12:b.md")
      eq(ub.line, 12)
      eq(ub.col, 3)
      -- Windows file URIs have a leading slash before the drive letter; the
      -- filesystem stub only accepts the normalized, drive-absolute candidate.
      local function check_drive_uri(is_windows, accepted)
        local orig_win = utils.__IS_WINDOWS
        local orig_stat = vim.uv.fs_stat
        utils.__IS_WINDOWS = is_windows
        vim.uv.fs_stat = function(name)
          if name == accepted then return { type = "file" } end
          return nil
        end
        local ok_uri, loc = pcall(
          path.entry_to_location, "file:///C:/proj/a:12:3:b.lua:5:6: text", {}
        )
        vim.uv.fs_stat = orig_stat
        utils.__IS_WINDOWS = orig_win
        if not ok_uri then error(loc) end
        return loc
      end
      local winloc = check_drive_uri(true, "C:/proj/a:12:3:b.lua")
      eq(winloc.uri, "file:///C:/proj/a:12:3:b.lua")
      eq(winloc.line, 5)
      eq(winloc.col, 6)
      -- POSIX keeps /C:/... as an ordinary absolute path
      local posixloc = check_drive_uri(false, "/C:/proj/a:12:3:b.lua")
      eq(posixloc.uri, "file:///C:/proj/a:12:3:b.lua")
      eq(posixloc.line, 5)
      eq(posixloc.col, 6)
      vim.cmd("cd " .. vim.fn.fnameescape(dir))
      local br_nocwd = path.entry_to_file(loaded_row, {})
      eq(br_nocwd.path, "a:12:b.md")
      eq(br_nocwd.line, 12)
      eq(br_nocwd.col, 3)
      eq(path.entry_to_text(loaded_row, {}), " text")
    end)
    if vim.fn.getcwd() ~= prev_cwd then
      pcall(vim.cmd, "cd " .. vim.fn.fnameescape(prev_cwd))
    end
    for _, b in pairs({ uri_buf, buf }) do
      if vim.api.nvim_buf_is_valid(b) then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
    vim.fn.delete(dir, "rf")
    if not ok then error(err) end
  end
end

T["entry separator"]["filename-only entries preserve colon-numeric names"] = function()
  local defaults = require("fzf-lua.defaults").defaults
  eq(defaults.git.status._filename_only, true)
  eq(defaults.oldfiles._filename_only, true)
  local opts = { _filename_only = true }
  local deleted = path.entry_to_file("notes:2024.md", opts)
  eq(deleted.path, "notes:2024.md")
  eq(deleted.line, 0)
  eq(deleted.col, 0)
  local old = path.entry_to_file("a:12:b.md", opts)
  eq(old.path, "a:12:b.md")
  eq(old.line, 0)
  -- legacy external file:line entries still parse without the filename-only flag
  local ext = path.entry_to_file("/nonexistent/fzf-lua-test.txt:12", {})
  eq(ext.path, "/nonexistent/fzf-lua-test.txt")
  eq(ext.line, 12)
end

T["entry separator"]["filename_first formatter roundtrips both formats"] = function()
  local ff = require("fzf-lua.defaults")
    .defaults
    .formatters
    .path
    .filename_first
  local sep = path.entry_separator
  local s = "foo.lua\tsrc" .. sep .. "12" .. sep .. "3" .. sep .. " text"
  eq(ff.from(s, {}), path.join({ "src", "foo.lua" }) .. sep .. "12" .. sep .. "3" .. sep .. " text")
  local legacy = "foo.lua\tsrc:12:3: text"
  local expected = path.join({ "src", "foo.lua" }) .. ":12:3: text"
  eq(ff.from(legacy, { entry_separator = ":" }), expected)
  local colon_name = "foo:bar.lua\tsrc" .. sep .. "12" .. sep .. "3" .. sep .. " text"
  eq(
    ff.from(colon_name, {}),
    path.join({ "src", "foo:bar.lua" }) .. sep .. "12" .. sep .. "3" .. sep .. " text"
  )
  -- tabs in grep text (after the location fields) are not formatting tabs
  local text_tab = "foo.lua" .. sep .. "12" .. sep .. "3" .. sep .. " \ttext"
  eq(ff.from(text_tab, {}), text_tab)
  -- parents containing colon-number sequences remain intact
  local parent_colon = "foo.lua\tsrc:1"
  eq(ff.from(parent_colon, {}), path.join({ "src:1", "foo.lua" }))
  -- plain colon filenames round-trip through the tab-delimited fallback
  eq(ff.from("foo:bar.txt\tdir", {}), path.join({ "dir", "foo:bar.txt" }))
end

T["entry separator"]["multiline entries match separator at every boundary"] = function()
  for _, sep in ipairs({ path.entry_separator, ":" }) do
    local opts = { entry_separator = sep, multiline = 1 }
    local line = "foo.lua" .. sep .. "12" .. sep .. "3" .. sep .. " text"
    local out = make_entry.file(line, opts)
    eq(out:find("\n", 1, true) ~= nil, true)
    eq(out:find("\n     text", 1, true) ~= nil, true)
    local line_only = "foo.lua" .. sep .. "12" .. sep .. " text"
    local out2 = make_entry.file(line_only, opts)
    eq(out2:find("\n", 1, true) ~= nil, true)
    local ansi = "foo.lua" .. sep .. "\27[32m12\27[0m" .. sep .. "\27[34m3\27[0m" .. sep .. " text"
    local out3 = make_entry.file(ansi, opts)
    eq(out3:find("\n", 1, true) ~= nil, true)
  end
end

T["entry separator"]["swiper parses rendered and raw separators"] = function()
  local Swiper = require("fzf-lua.previewer.swiper").base
  local sep = path.entry_separator
  local sw = { opts = {}, picker = "grep_curbuf" }
  local lnum, col = Swiper.parse_lnum_col(sw, "12" .. sep .. "3" .. sep .. "text")
  eq({ lnum, col }, { 12, 3 })
  lnum, col = Swiper.parse_lnum_col(sw, "12:3:text")
  eq({ lnum, col }, { 12, 3 })
  lnum, col = Swiper.parse_lnum_col(sw, "12" .. sep .. "text")
  eq(lnum, 12)
  sw.picker = "treesitter"
  lnum, col = Swiper.parse_lnum_col(sw, "foo 12" .. sep .. "3\tbar")
  eq({ lnum, col }, { 12, 3 })
  lnum, col = Swiper.parse_lnum_col(sw, "foo 12:3\tbar")
  eq({ lnum, col }, { 12, 3 })
  -- custom visible separator width adjusts highlight offsets
  sw.picker = "grep_curbuf"
  local _, _, _, off_colon = Swiper.parse_lnum_col(
    { opts = { entry_separator = ":" }, picker = "grep_curbuf" }, "12:3:text"
  )
  local _, _, _, off_double = Swiper.parse_lnum_col(
    { opts = { entry_separator = "::" }, picker = "grep_curbuf" }, "12::3::text"
  )
  eq(off_double - off_colon, 2)
  local _, _, _, off_line_colon = Swiper.parse_lnum_col(
    { opts = { entry_separator = ":" }, picker = "grep_curbuf" }, "12:text"
  )
  local _, _, _, off_line_double = Swiper.parse_lnum_col(
    { opts = { entry_separator = "::" }, picker = "grep_curbuf" }, "12::text"
  )
  eq(off_line_double - off_line_colon, 1)
  -- treesitter/symbol prefix already includes the separator width
  local _, _, _, off_ts_colon = Swiper.parse_lnum_col(
    { opts = { entry_separator = ":" }, picker = "treesitter" }, "foo 12:3\tbar"
  )
  local _, _, _, off_ts_double = Swiper.parse_lnum_col(
    { opts = { entry_separator = "::" }, picker = "treesitter" }, "foo 12::3\tbar"
  )
  eq(off_ts_double, off_ts_colon)
  -- rendered rows drop C0 control bytes; parse the stripped separator variant
  local sw_ctrl = { opts = { entry_separator = "\31|" }, picker = "grep_curbuf" }
  lnum, col = Swiper.parse_lnum_col(sw_ctrl, "12|3|text")
  eq({ lnum, col }, { 12, 3 })
  lnum, col = Swiper.parse_lnum_col(sw_ctrl, "12|text")
  eq(lnum, 12)
  -- rendered multi-cell separators are tried before the legacy colon fallback
  local sw_double_colon = { opts = { entry_separator = "\31::" }, picker = "grep_curbuf" }
  lnum, col = Swiper.parse_lnum_col(sw_double_colon, "12::3::text")
  eq({ lnum, col }, { 12, 3 })
  local _, _, _, off_dc = Swiper.parse_lnum_col(sw_double_colon, "12::3::text")
  local _, _, _, off_plain_dc = Swiper.parse_lnum_col(
    { opts = { entry_separator = "::" }, picker = "grep_curbuf" }, "12::3::text"
  )
  eq(off_dc, off_plain_dc)
  local sw_double_pipe = { opts = { entry_separator = "\31||" }, picker = "grep_curbuf" }
  local l2, c2, _, off_dp = Swiper.parse_lnum_col(sw_double_pipe, "12||3||text")
  eq({ l2, c2 }, { 12, 3 })
  local _, _, _, off_plain_dp = Swiper.parse_lnum_col(
    { opts = { entry_separator = "||" }, picker = "grep_curbuf" }, "12||3||text"
  )
  eq(off_dp, off_plain_dp)
end

T["entry separator"]["empty separator falls back to default"] = function()
  eq(path.get_entry_separator({ entry_separator = "" }), path.DEFAULT_ENTRY_SEPARATOR)
  local sep = exec_lua(function()
    require("fzf-lua").setup({ entry_separator = "" }, true)
    return require("fzf-lua.path").entry_separator
  end)
  eq(sep, path.DEFAULT_ENTRY_SEPARATOR)
end

T["entry separator"]["setup entry_separator = ':' restores legacy format"] = function()
  local sep = exec_lua(function()
    require("fzf-lua").setup({ entry_separator = ":" }, true)
    return require("fzf-lua.path").entry_separator
  end)
  eq(sep, ":")
  local delim = exec_lua(function()
    return require("fzf-lua.config")
      .normalize_opts({}, "quickfix")
      .fzf_opts
      ["--delimiter"]
  end)
  eq(delim, "[:]")
  local parsed = exec_lua(function()
    return require("fzf-lua.path").entry_to_file("/tmp/test.txt:5:6: hi", {
      entry_separator = ":",
    })
  end)
  eq(parsed.path, "/tmp/test.txt")
  eq(parsed.line, 5)
  eq(parsed.col, 6)
end

T["visual"] = new_set()

T["visual"]["spellcheck colon filename"] = function()
  exec_lua(function()
    vim.cmd("enew")
    vim.api.nvim_buf_set_name(0, "a::::b.md")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "helloo world" })
    vim.bo.spelllang = "en"
    vim.wo.spell = true
  end)
  helpers.FzfLua.spellcheck(child, {
    __expect_lines = true,
    __screen_opts = {
      ignore_text = { 28 },
      normalize_paths = helpers.IS_WIN(),
    },
    previewer = false,
    __after_open = function()
      child.wait_until(function()
        local screen = tostring(child.get_screenshot())
        return screen:find("▌ 1:1", 1, true) ~= nil and screen:find(":::b.md:1:1", 1, true) == nil
      end)
    end,
  })
end

T["visual"]["grep colon filename"] = function()
  helpers.SKIP_IF_WIN("colon is not a valid filename character on Windows")
  local orig = child.lua_get("vim.fn.getcwd()")
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local fd = assert(io.open(dir .. "/a::::b.md", "w"))
  fd:write("helloo world\n")
  fd:close()
  child.cmd("cd " .. vim.fn.fnameescape(dir))
  local ok, err = pcall(function()
    helpers.FzfLua.grep(child, {
      __expect_lines = true,
      __screen_opts = { ignore_text = { 28 } },
      search = "helloo",
      headers = false,
      file_icons = false,
      git_icons = false,
      previewer = "builtin",
      __after_open = function()
        child.wait_until(function()
          return child.lua_get(
            [[(function()
            local last = FzfLua.utils.fzf_winobj()._previewer.last_entry
            if type(last) ~= "string" then return false end
            local e = require("fzf-lua.path").entry_to_file(last, {})
            return (e.path or ""):match("a::::b%.md$") ~= nil and e.line == 1 and e.col == 1
          end)()]]
          )
        end)
        child.wait_until(function()
          local screen = tostring(child.get_screenshot())
          return screen:find("a::::b.md:1:1", 1, true) ~= nil
            and screen:find("1 helloo world", 1, true) ~= nil
        end)
      end,
    })
  end)
  child.cmd("cd " .. vim.fn.fnameescape(orig))
  vim.fn.delete(dir, "rf")
  if not ok then error(err) end
end

T["visual"]["quickfix colon filename"] = function()
  -- use a colon name that is not interpreted as a Windows drive spec (a:...)
  exec_lua(function()
    vim.cmd("enew")
    vim.api.nvim_buf_set_name(0, "foo:bar.txt")
    local buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "first", "hello world" })
    vim.fn.setqflist({}, " ", {
      title = "colon test",
      items = { { bufnr = buf, lnum = 2, col = 3, text = "hello world" } },
    })
  end)
  helpers.FzfLua.quickfix(child, {
    __expect_lines = true,
    __screen_opts = {
      ignore_text = { 28 },
      normalize_paths = helpers.IS_WIN(),
    },
    previewer = false,
    __after_open = function()
      child.wait_until(function()
        local screen = tostring(child.get_screenshot())
        return screen:find("foo:bar.txt:2:3", 1, true) ~= nil
          and screen:find("hello world", 1, true) ~= nil
      end)
    end,
  })
end

return T
