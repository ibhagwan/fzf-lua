---@diagnostic disable-next-line: deprecated
local uv = vim.uv or vim.loop
local utils = require "fzf-lua.utils"
local libuv = require "fzf-lua.libuv"
local string_sub = string.sub
local string_byte = string.byte

local M = {}

---Default separator between location fields (`file`, `line`, `col`, `text`).
---ASCII US (`0x1F`) + colon keeps the visible colon in fzf `--with-nth`
---while avoiding ambiguity with colons in file names. Set to `":"` through
---`setup({ entry_separator = ":" })` to restore the legacy format.
---@type string
M.DEFAULT_ENTRY_SEPARATOR = "\31:"
---@type string
M.entry_separator = M.DEFAULT_ENTRY_SEPARATOR

---@param opts? table
---@return string
function M.get_entry_separator(opts)
  local sep = opts and opts.entry_separator
  if type(sep) == "string" and #sep > 0 then return sep end
  return M.entry_separator
end

---@param bin string
---@return boolean
function M.is_rg_bin(bin)
  local b = bin:lower()
  return b == "rg" or b == "rg.exe"
end

---@param sep? string
---@return string
function M.entry_delimiter(sep)
  sep = sep or M.entry_separator
  if sep == ":" then return "[:]" end
  return (utils.rg_escape(sep):gsub("%]", "\\]"))
end

---Decode ripgrep separator backslash escapes (shell quotes are removed by the scanner).
---@param value string
---@return string
function M.decode_rg_separator(value)
  local out, i = {}, 1
  while i <= #value do
    local ch = value:sub(i, i)
    if ch == "\\" and i < #value then
      local nxt = value:sub(i + 1, i + 1)
      if nxt == "x" and value:sub(i + 2, i + 3):match("^%x%x$") then
        out[#out + 1] = string.char(assert(tonumber(value:sub(i + 2, i + 3), 16)))
        i = i + 4
      elseif nxt == "t" then
        out[#out + 1] = "\t"
        i = i + 2
      elseif nxt == "n" then
        out[#out + 1] = "\n"
        i = i + 2
      elseif nxt == "r" then
        out[#out + 1] = "\r"
        i = i + 2
      elseif nxt == "0" then
        out[#out + 1] = string.char(0)
        i = i + 2
      elseif nxt == "\\" then
        out[#out + 1] = "\\"
        i = i + 2
      else
        out[#out + 1] = ch
        i = i + 1
      end
    else
      out[#out + 1] = ch
      i = i + 1
    end
  end
  return table.concat(out)
end

---Return the raw value of the last `--field-match-separator` occurrence.
---@param cmd string
---@param flag? string option name, defaults to `--field-match-separator`
---@return string?
function M.last_rg_field_separator(cmd, flag)
  flag = flag or "--field-match-separator"
  local last, pos = nil, 1
  while true do
    local s, e = cmd:find(flag, pos, true)
    if not (s and e) then break end
    pos = e + 1
    local i = e + 1
    local skip = false
    local ch = cmd:sub(i, i)
    if ch == "=" then
      i = i + 1
    elseif ch == " " or ch == "\t" then
      while i <= #cmd and cmd:sub(i, i):match("%s") do
        i = i + 1
      end
    else
      skip = true
    end
    if not skip and i <= #cmd then
      local quote = cmd:sub(i, i)
      if quote == "'" or quote == '"' then
        local j = cmd:find(quote, i + 1, true)
        if j then
          last = cmd:sub(i + 1, j - 1)
          pos = j + 1
        else
          last = cmd:sub(i + 1)
          pos = #cmd + 1
        end
      else
        local j = cmd:find("%s", i)
        if j then
          last = cmd:sub(i, j - 1)
          pos = j + 1
        else
          last = cmd:sub(i)
          pos = #cmd + 1
        end
      end
    end
  end
  return last
end

-- ripgrep options that take a separate argument token
local rg_value_opts = {
  ["-e"] = true,
  ["--regexp"] = true,
  ["-f"] = true,
  ["--file"] = true,
  ["-g"] = true,
  ["--glob"] = true,
  ["--iglob"] = true,
  ["-t"] = true,
  ["--type"] = true,
  ["-T"] = true,
  ["--type-not"] = true,
  ["--type-add"] = true,
  ["--type-clear"] = true,
  ["-A"] = true,
  ["--after-context"] = true,
  ["-B"] = true,
  ["--before-context"] = true,
  ["-C"] = true,
  ["--context"] = true,
  ["-m"] = true,
  ["--max-count"] = true,
  ["-M"] = true,
  ["--max-columns"] = true,
  ["-d"] = true,
  ["--max-depth"] = true,
  ["-j"] = true,
  ["--threads"] = true,
  ["-E"] = true,
  ["--encoding"] = true,
  ["--engine"] = true,
  ["--path-separator"] = true,
  ["--sort"] = true,
  ["--sortr"] = true,
  ["--replace"] = true,
  ["-r"] = true,
  ["--label"] = true,
  ["--ignore-file"] = true,
  ["--max-filesize"] = true,
  ["--regex-size-limit"] = true,
  ["--dfa-size-limit"] = true,
  ["--pre"] = true,
  ["--pre-glob"] = true,
  ["--hostname-bin"] = true,
  ["--hyperlink-format"] = true,
  ["--colors"] = true,
  ["--color"] = true,
  ["--context-separator"] = true,
  ["--field-context-separator"] = true,
  ["--field-match-separator"] = true,
  ["--binary-files"] = true,
}

---@param tok string
---@return boolean
local function rg_takes_arg(tok)
  if rg_value_opts[tok] then return true end
  if tok:match("^%-%a[%a%d]*$") then
    for k = 2, #tok do
      if rg_value_opts["-" .. tok:sub(k, k)] then return k == #tok end
    end
  end
  return false
end

---@param tok string
---@return boolean
function M.rg_takes_arg(tok)
  return rg_takes_arg(tok)
end

---@param command string
---@param start integer index of the `$` in `$(...)`
---@return integer index after the closing `)`
local function skip_command_substitution(command, start)
  local n = #command
  local depth, j, q = 1, start + 2, nil
  while j <= n and depth > 0 do
    local cj = command:sub(j, j)
    if q then
      if q == '"' and cj == "$" and command:sub(j + 1, j + 1) == "(" then
        j = skip_command_substitution(command, j)
      elseif cj == "\\" and q == '"' then
        j = j + 2
      elseif cj == q then
        q = nil
        j = j + 1
      else
        j = j + 1
      end
    elseif cj == "'" and not utils.__IS_WINDOWS then
      q = "'"
      j = j + 1
    elseif cj == '"' then
      q = '"'
      j = j + 1
    elseif cj == "\\" and not utils.__IS_WINDOWS then
      j = j + 2
    elseif cj == "^" and utils.__IS_WINDOWS then
      j = j + 2
    elseif cj == "$" and not utils.__IS_WINDOWS and command:sub(j + 1, j + 1) == "(" then
      depth = depth + 1
      j = j + 2
    elseif cj == "(" then
      depth = depth + 1
      j = j + 1
    elseif cj == ")" then
      depth = depth - 1
      j = j + 1
    else
      j = j + 1
    end
  end
  return j
end

---@param command string
---@param start integer index of the opening backtick
---@return integer index after the closing backtick
local function skip_backtick_substitution(command, start)
  local n = #command
  local j = start + 1
  while j <= n do
    local cj = command:sub(j, j)
    if cj == "\\" then
      j = j + 2
    elseif cj == "`" then
      return j + 1
    else
      j = j + 1
    end
  end
  return j
end

M.skip_backtick_substitution = skip_backtick_substitution

---Parse a libuv caret-escaped quoted argument starting at `^"`.
---@param command string
---@param start integer
---@return integer end_pos
---@return string value
function M.windows_quoted(command, start)
  local n = #command
  local j = start + 2
  local out = {}
  while j <= n do
    local cj = command:sub(j, j)
    if cj == "^" and command:sub(j + 1, j + 1) == '"' then
      j = j + 2
      break
    elseif cj == '"' then
      j = j + 1
      break
    elseif cj == "\\" then
      local k = j
      while k <= n and command:sub(k, k) == "\\" do
        k = k + 1
      end
      local nback = k - j
      local caret_quote = command:sub(k, k + 1) == '^"'
      local quote = command:sub(k, k) == '"'
      if caret_quote or quote then
        out[#out + 1] = string.rep("\\", math.floor(nback / 2))
        local delim_len = caret_quote and 2 or 1
        if nback % 2 == 1 then
          out[#out + 1] = '"'
          j = k + delim_len
        else
          j = k + delim_len
          break
        end
      else
        out[#out + 1] = string.rep("\\", nback)
        j = k
      end
    elseif cj == "^" and j < n then
      out[#out + 1] = command:sub(j + 1, j + 1)
      j = j + 2
    elseif cj == '"' then
      out[#out + 1] = '"'
      j = j + 1
    else
      out[#out + 1] = cj
      j = j + 1
    end
  end
  return j, table.concat(out)
end

M.skip_command_substitution = skip_command_substitution

---@param command string
---@param i integer
---@return integer
local function skip_shell_token(command, i)
  local n = #command
  while i <= n do
    local ch = command:sub(i, i)
    if ch == "$" and not utils.__IS_WINDOWS and command:sub(i + 1, i + 1) == "(" then
      i = skip_command_substitution(command, i)
    elseif ch == "`" and not utils.__IS_WINDOWS then
      i = skip_backtick_substitution(command, i)
    elseif ch == "^" and utils.__IS_WINDOWS and command:sub(i + 1, i + 1) == '"' then
      i = M.windows_quoted(command, i)
    elseif ch == "^" and utils.__IS_WINDOWS then
      i = i + 2
    elseif ch == "'" and not utils.__IS_WINDOWS then
      local j = command:find("'", i + 1, true)
      i = j and j + 1 or n + 1
    elseif ch == '"' then
      local j = i + 1
      while j <= n do
        local cj = command:sub(j, j)
        if cj == "$" and not utils.__IS_WINDOWS and command:sub(j + 1, j + 1) == "(" then
          j = skip_command_substitution(command, j)
        elseif cj == "`" and not utils.__IS_WINDOWS then
          j = skip_backtick_substitution(command, j)
        elseif utils.__IS_WINDOWS and cj == "\\" then
          local k = j
          while k <= n and command:sub(k, k) == "\\" do
            k = k + 1
          end
          local nback = k - j
          if command:sub(k, k) == '"' then
            if nback % 2 == 1 then
              j = k + 1
            else
              j = k
              break
            end
          else
            j = k
          end
        elseif cj == "\\" and not utils.__IS_WINDOWS then
          j = j + 2
        elseif cj == '"' then
          break
        else
          j = j + 1
        end
      end
      i = j + 1
    elseif ch == "\\" and not utils.__IS_WINDOWS then
      i = i + 2
    elseif ch:match("%s") or ch == "<" or ch == ">" or ch == "&" or ch == "|"
      or (ch == ";" and not utils.__IS_WINDOWS) then
      return i
    else
      i = i + 1
    end
  end
  return i
end

M.skip_shell_token = skip_shell_token

---@param command string
---@param i integer
---@return boolean
local function is_windows_var_start(command, i)
  if not utils.__IS_WINDOWS or command:sub(i, i) ~= "%" then return false end
  local close = command:find("%", i + 1, true)
  if not close or close == i + 1 then return false end
  local name = command:sub(i + 1, close - 1)
  return not name:match("%s")
end

---Tokenize the first shell command segment for ripgrep option inspection.
---@param command string
---@return string[] tokens
---@return boolean[] dynamics
---@return integer[] ends
---@return boolean[] assignments
local function rg_command_tokens(command)
  ---@type string[]
  local tokens = {}
  ---@type boolean[]
  local dynamics = {}
  ---@type integer[]
  local ends = {}
  ---@type boolean[]
  local assignments = {}
  local tok_start, tok_val, tok_end ---@type integer?, string?, integer?
  local tok_dynamic = false
  local tok_assign_possible = false
  local tok_assign_name_len = 0
  local tok_is_assignment = false
  local function begin_token(pos)
    if not tok_start then
      tok_start, tok_val = pos, ""
      tok_assign_possible = true
      tok_assign_name_len = 0
      tok_is_assignment = false
    end
  end
  local function mark_nonplain()
    if not tok_is_assignment then tok_assign_possible = false end
  end
  local function consume_plain_char(ch)
    if tok_is_assignment or not tok_assign_possible then return end
    if ch == "=" and tok_assign_name_len > 0 then
      tok_is_assignment = true
      return
    end
    if tok_assign_name_len == 0 then
      if ch:match("^[A-Za-z_]$") then
        tok_assign_name_len = 1
      else
        tok_assign_possible = false
      end
    elseif ch:match("^[A-Za-z0-9_]$") then
      tok_assign_name_len = tok_assign_name_len + 1
    else
      tok_assign_possible = false
    end
  end
  local function reset_token()
    tok_start, tok_val, tok_end = nil, nil, nil
    tok_dynamic = false
    tok_assign_possible = false
    tok_assign_name_len = 0
    tok_is_assignment = false
  end
  local function end_token()
    if tok_val ~= nil then
      tokens[#tokens + 1] = tok_val
      dynamics[#dynamics + 1] = tok_dynamic
      ends[#ends + 1] = tok_end or tok_start or 0
      assignments[#assignments + 1] = tok_is_assignment
    end
    reset_token()
  end
  local i, n = 1, #command
  while i <= n do
    local ch = command:sub(i, i)
    if ch == "$" and not utils.__IS_WINDOWS and command:sub(i + 1, i + 1) == "(" then
      begin_token(i)
      mark_nonplain()
      tok_dynamic = true
      local j = skip_command_substitution(command, i)
      tok_val = tok_val .. command:sub(i, j - 1)
      i = j
      tok_end = j - 1
    elseif ch == "`" and not utils.__IS_WINDOWS then
      begin_token(i)
      mark_nonplain()
      tok_dynamic = true
      local j = skip_backtick_substitution(command, i)
      tok_val = tok_val .. command:sub(i, j - 1)
      i = j
      tok_end = j - 1
    elseif ch == "$" and not utils.__IS_WINDOWS then
      begin_token(i)
      mark_nonplain()
      if command:sub(i + 1, i + 1):match("[%w_{?$*#!@%-]") then tok_dynamic = true end
      tok_val = tok_val .. ch
      i = i + 1
      tok_end = i - 1
    elseif ch == "^" and utils.__IS_WINDOWS and command:sub(i + 1, i + 1) == '"' then
      begin_token(i)
      mark_nonplain()
      local j, val = M.windows_quoted(command, i)
      tok_val = tok_val .. val
      i = j
      tok_end = j - 1
    elseif ch == "'" and not utils.__IS_WINDOWS then
      begin_token(i)
      mark_nonplain()
      local j = command:find("'", i + 1, true)
      if j then
        tok_val = tok_val .. command:sub(i + 1, j - 1)
        i = j + 1
        tok_end = j
      else
        tok_val = tok_val .. command:sub(i + 1)
        i = n + 1
        tok_end = n
      end
    elseif ch == '"' then
      begin_token(i)
      mark_nonplain()
      local j, seg = i + 1, {}
      while j <= n do
        local cj = command:sub(j, j)
        if utils.__IS_WINDOWS and cj == "\\" then
          local k = j
          while k <= n and command:sub(k, k) == "\\" do
            k = k + 1
          end
          local nback = k - j
          if command:sub(k, k) == '"' then
            seg[#seg + 1] = string.rep("\\", math.floor(nback / 2))
            if nback % 2 == 1 then
              seg[#seg + 1] = '"'
              j = k + 1
            else
              j = k
              break
            end
          else
            seg[#seg + 1] = string.rep("\\", nback)
            j = k
          end
        elseif cj == "\\" and not utils.__IS_WINDOWS and command:sub(j + 1, j + 1) == "\n" then
          j = j + 2
        elseif cj == "\\" and j < n and command:sub(j + 1, j + 1):match('[\\"$`]') then
          seg[#seg + 1] = command:sub(j + 1, j + 1)
          j = j + 2
        elseif cj == "$" and not utils.__IS_WINDOWS and command:sub(j + 1, j + 1) == "(" then
          tok_dynamic = true
          local k = skip_command_substitution(command, j)
          seg[#seg + 1] = command:sub(j, k - 1)
          j = k
        elseif cj == "`" and not utils.__IS_WINDOWS then
          tok_dynamic = true
          local k = skip_backtick_substitution(command, j)
          seg[#seg + 1] = command:sub(j, k - 1)
          j = k
        elseif cj == "$" and not utils.__IS_WINDOWS then
          if command:sub(j + 1, j + 1):match("[%w_{?$*#!@%-]") then tok_dynamic = true end
          seg[#seg + 1] = cj
          j = j + 1
        elseif cj == "%" and is_windows_var_start(command, j) then
          tok_dynamic = true
          seg[#seg + 1] = cj
          j = j + 1
        elseif cj == '"' then
          break
        else
          seg[#seg + 1] = cj
          j = j + 1
        end
      end
      tok_val = tok_val .. table.concat(seg)
      i = j + 1
      tok_end = math.min(j, n)
    elseif ch == "%" and is_windows_var_start(command, i) then
      begin_token(i)
      mark_nonplain()
      tok_dynamic = true
      tok_val = tok_val .. ch
      i = i + 1
      tok_end = i - 1
    elseif ch == "\\" and not utils.__IS_WINDOWS and command:sub(i + 1, i + 1) == "\n" then
      i = i + 2
    elseif ch == "\\" and not utils.__IS_WINDOWS then
      begin_token(i)
      mark_nonplain()
      if i < n then tok_val = tok_val .. command:sub(i + 1, i + 1) end
      i = i + 2
      tok_end = math.min(i - 1, n)
    elseif ch == "^" and utils.__IS_WINDOWS then
      begin_token(i)
      mark_nonplain()
      if i < n then
        tok_val = tok_val .. command:sub(i + 1, i + 1)
        i = i + 2
      else
        tok_val = tok_val .. ch
        i = i + 1
      end
      tok_end = math.min(i - 1, n)
    elseif ch == ">" or ch == "<" or (ch == "&" and command:sub(i + 1, i + 1) == ">") then
      if tok_start then
        if tok_val and tok_val:match("^%d+$") then
          reset_token()
        else
          end_token()
        end
      end
      while i <= n and command:sub(i, i):match("[<>&|]") do
        i = i + 1
      end
      while i <= n and command:sub(i, i):match("[ \t]") do
        i = i + 1
      end
      if i <= n then
        local next_ch = command:sub(i, i)
        if next_ch ~= "\n" and not next_ch:match("[;|&]") then
          i = skip_shell_token(command, i)
        end
      end
    elseif ch == "\n" or (ch == ";" and not utils.__IS_WINDOWS) or ch == "|" or ch == "&" then
      end_token()
      break
    elseif ch == "#" and not tok_start and not utils.__IS_WINDOWS then
      break
    elseif ch == " " or ch == "\t" then
      end_token()
      i = i + 1
    else
      begin_token(i)
      consume_plain_char(ch)
      tok_val = tok_val .. ch
      i = i + 1
      tok_end = i - 1
    end
  end
  end_token()
  return tokens, dynamics, ends, assignments
end

---Return the index of the executable token, skipping leading environment assignments.
---@param assignments boolean[]
---@return integer?
local function executable_token_index(assignments)
  for i, is_assignment in ipairs(assignments) do
    if not is_assignment then return i end
  end
end

---@param command string
---@return string
function M.command_bin(command)
  local tokens, _, _, assignments = rg_command_tokens(command)
  local idx = executable_token_index(assignments)
  if not idx then return "" end
  return M.tail(assert(tokens[idx]))
end

---Return the end position of the executable shell token.
---@param command string
---@return integer?
function M.command_bin_end(command)
  local _, _, ends, assignments = rg_command_tokens(command)
  local idx = executable_token_index(assignments)
  if idx and ends[idx] then return ends[idx] end
end

---@param command string
---@return boolean
function M.is_rg_command(command)
  return M.is_rg_bin(M.command_bin(command))
end

---Extract genuine rg separator flags, skipping option values and after `--`.
---@param command string
---@return boolean has_match
---@return string? match_raw
---@return boolean has_context
---@return string? context_raw
---@return boolean match_dynamic
---@return boolean context_dynamic
function M.rg_separator_values(command)
  local tokens, dynamics = rg_command_tokens(command)
  local has_match, has_context, match_raw, context_raw = false, false, nil, nil
  local match_dynamic, context_dynamic = false, false
  local i = 1
  while i <= #tokens do
    local tok = tokens[i]
    if not tok or tok == "--" then break end
    if tok == "--field-match-separator" then
      has_match = true
      if tokens[i + 1] then
        match_raw = tokens[i + 1]
        match_dynamic = dynamics[i + 1] == true
        i = i + 1
      end
    elseif tok == "--field-context-separator" then
      has_context = true
      if tokens[i + 1] then
        context_raw = tokens[i + 1]
        context_dynamic = dynamics[i + 1] == true
        i = i + 1
      end
    elseif tok:match("^%-%-field%-match%-separator=") then
      has_match = true
      match_raw = tok:match("^%-%-field%-match%-separator=(.*)$")
      match_dynamic = dynamics[i] == true
    elseif tok:match("^%-%-field%-context%-separator=") then
      has_context = true
      context_raw = tok:match("^%-%-field%-context%-separator=(.*)$")
      context_dynamic = dynamics[i] == true
    elseif rg_takes_arg(tok) then
      i = i + 1
    end
    i = i + 1
  end
  return has_match, match_raw, has_context, context_raw, match_dynamic, context_dynamic
end

---@param str string
---@param sep string
---@return string[]
local function split_plain(str, sep)
  local parts = {}
  local start = 1
  while true do
    local i = str:find(sep, start, true)
    if not i then
      parts[#parts + 1] = str:sub(start)
      break
    end
    parts[#parts + 1] = str:sub(start, i - 1)
    start = i + #sep
  end
  return parts
end

M.dot_byte = string_byte(".")
M.colon_byte = string_byte(":")
M.fslash_byte = string_byte("/")
M.bslash_byte = string_byte([[\]])

---@param path string?
---@return string
M.separator = function(path)
  -- auto-detect separator from fully qualified paths, e.g. "C:\..." or "~/..."
  if utils.__IS_WINDOWS and path then
    local maybe_separators = { string_byte(path, 3), string_byte(path, 2) }
    for _, s in ipairs(maybe_separators) do
      if M.byte_is_separator(s) then
        return string.char(s)
      end
    end
  end
  return string.char(utils._if_win(M.bslash_byte, M.fslash_byte))
end

M.separator_byte = function(path)
  return string_byte(M.separator(path), 1)
end

---@param byte number
---@return boolean
M.byte_is_separator = function(byte)
  if utils.__IS_WINDOWS then
    -- path on windows can also be the result of `vim.fs.normalize`
    -- so we need to test for the presence of both slash types
    return byte == M.bslash_byte or byte == M.fslash_byte
  else
    return byte == M.fslash_byte
  end
end

M.is_separator = function(c)
  return M.byte_is_separator(string_byte(c, 1))
end

---@param path string
---@return boolean
M.ends_with_separator = function(path)
  return M.byte_is_separator(string_byte(path, #path))
end

---@param path string
---@return string
function M.add_trailing(path)
  if M.ends_with_separator(path) then
    return path
  end
  return path .. M.separator(path)
end

---@param path string
---@return string
function M.remove_trailing(path)
  while M.ends_with_separator(path) do
    path = path:sub(1, #path - 1)
  end
  return path
end

---@param path string
---@return boolean
M.is_absolute = function(path)
  return utils._if_win(string_byte(path, 2) == M.colon_byte, string_byte(path, 1) == M.fslash_byte)
end

---@param path string
---@return boolean
M.has_cwd_prefix = function(path)
  return #path > 1 and string_byte(path, 1) == M.dot_byte
    and M.byte_is_separator(string_byte(path, 2))
end

---@param path string
---@return string
M.strip_cwd_prefix = function(path)
  if M.has_cwd_prefix(path) then
    return #path > 2 and path:sub(3) or ""
  else
    return path
  end
end

---@param path string
---@return string
M.render_crlf = function(path)
  return (path:gsub("\n", "␊"):gsub("\r", "␍"))
end

---Get the basename|tail of the given path.
---@param path string
---@return string
function M.tail(path)
  local end_idx = M.ends_with_separator(path) and #path - 1 or #path
  for i = end_idx, 1, -1 do
    if M.byte_is_separator(string_byte(path, i)) then
      return path:sub(i + 1)
    end
  end
  return path
end

M.basename = M.tail

---Get the path to the parent directory of the given path.
-- Returns `nil` if the path has no parent.
---@param path string
---@param remove_trailing boolean?
---@return string?
function M.parent(path, remove_trailing)
  path = M.remove_trailing(path)
  for i = #path, 1, -1 do
    if M.byte_is_separator(string_byte(path, i)) then
      local parent = path:sub(1, i)
      if remove_trailing then
        parent = M.remove_trailing(parent)
      end
      return parent
    end
  end
end

---@param path string
---@return string
function M.normalize(path)
  local p = M.tilde_to_HOME(path)
  if utils.__IS_WINDOWS then
    p = (p:gsub([[\]], [[/]]))
  end
  return p
end

---@param p1 string
---@param p2 string
---@return boolean
function M.equals(p1, p2)
  p1 = M.normalize(M.remove_trailing(p1))
  p2 = M.normalize(M.remove_trailing(p2))
  if utils.__IS_WINDOWS then
    p1 = string.lower(p1)
    p2 = string.lower(p2)
  end
  return p1 == p2
end

---@param path string
---@param relative_to string
---@return boolean, string?
function M.is_relative_to(path, relative_to)
  -- make sure paths end with a separator
  local path_no_trailing = M.tilde_to_HOME(path)
  path = M.add_trailing(path_no_trailing)
  relative_to = M.add_trailing(M.tilde_to_HOME(relative_to))
  local pidx, ridx = 1, 1
  repeat
    local pbyte = string_byte(path, pidx)
    local rbyte = string_byte(relative_to, ridx)
    if M.byte_is_separator(pbyte) and M.byte_is_separator(rbyte) then
      -- both path and relative_to have a separator part
      -- which may differ in length if there are multiple
      -- separators, e.g. "/some/path" and "//some//path"
      repeat
        pidx = pidx + 1
      until not M.byte_is_separator(string_byte(path, pidx))
      repeat
        ridx = ridx + 1
      until not M.byte_is_separator(string_byte(relative_to, ridx))
    elseif utils.__IS_WINDOWS and pbyte and rbyte
        -- case insensitive matching on windows
        and string.char(pbyte):lower() == string.char(rbyte):lower()
        -- byte matching on Unix/BSD
        or pbyte == rbyte then
      -- character matches, move to next
      pidx = pidx + 1
      ridx = ridx + 1
    else
      -- characters don't match
      return false, nil
    end
  until ridx > #relative_to
  return true, pidx <= #path_no_trailing and path_no_trailing:sub(pidx) or "."
end

---Get a path relative to another path.
---@param path string
---@param relative_to string
---@return string
function M.relative_to(path, relative_to)
  local is_relative_to, relative_path = M.is_relative_to(path, relative_to)
  return is_relative_to and relative_path or path
end

---@param path string
---@param no_tail boolean?
---@return string?
function M.extension(path, no_tail)
  local file = no_tail and path or M.tail(path)
  for i = #file, 1, -1 do
    if string_byte(file, i) == M.dot_byte then
      return file:sub(i + 1)
    end
  end
end

---@param paths string[]
---@return string
function M.join(paths)
  -- Separator is always / (even on windows) unless we
  -- detect it from fully qualified paths, e.g. "C:\..."
  local separator = M.separator(paths[1])
  local ret = ""
  for i = 1, #paths do
    local p = paths[i]
    if p then
      if i < #paths and not M.ends_with_separator(p) then
        p = p .. separator
      end
      ret = ret .. p
    end
  end
  return ret
end

-- I'm not sure why this happens given that neovim is single threaded
-- but it seems that 'oldfiles' provider processing entries concurrently
-- crashes when trying to access `vim.env.HOME' from two different entries
-- at the same time due to being run in a coroutine (#447)
M.HOME = function()
  if not M.__HOME then
    -- use 'os.getenv' instead of 'vim.env' due to (#452):
    -- E5560: nvim_exec must not be called in a lua loop callback
    M.__HOME = utils._if_win(os.getenv("USERPROFILE"), os.getenv("HOME"))
  end
  return M.__HOME
end

---@param path string
---@return string
function M.tilde_to_HOME(path)
  return (path:gsub("^~", M.HOME()))
end

---@param path string
---@return string
function M.HOME_to_tilde(path)
  if utils.__IS_WINDOWS then
    local home = M.HOME()
    if path:sub(1, #home):lower() == home:lower() then
      path = "~" .. path:sub(#home + 1)
    end
  else
    path = path:gsub("^" .. utils.lua_regex_escape(M.HOME()), "~")
  end
  return path
end

---@param str string
---@param start_idx integer
---@return integer?
function M.find_next_separator(str, start_idx)
  local SEPARATOR_BYTES = utils._if_win({ M.fslash_byte, M.bslash_byte }, { M.fslash_byte })
  for i = start_idx or 1, #str do
    for _, byte in ipairs(SEPARATOR_BYTES) do
      if string_byte(str, i) == byte then
        return i
      end
    end
  end
end

---@param s string
---@param i? integer
---@return integer?
function M.utf8_char_len(s, i)
  -- Get byte count of unicode character (RFC 3629)
  local c = string_byte(s, i or 1)
  if not c then
    return
  elseif c > 0 and c <= 127 then
    return 1
  elseif c >= 194 and c <= 223 then
    return 2
  elseif c >= 224 and c <= 239 then
    return 3
  elseif c >= 240 and c <= 244 then
    return 4
  end
end

---@param s string
---@param from integer
---@param to? integer
---@return string
local function utf8_sub(s, from, to)
  local ret = ""
  -- NOTE: this function is called from shorten right after finding the next
  -- separaor that means `from` is a byte index and **NOT** a UTF8 char index
  -- Advance to first requested UTF8 character index
  -- local byte_i, utf8_i = 1, 1
  -- while byte_i <= #s and utf8_i < from do
  --   byte_i = byte_i + utf8_char_len(s, byte_i)
  --   utf8_i = utf8_i + 1
  -- end
  local byte_i, utf8_i = from, from
  -- Concat utf8 chars until "to" or end of string
  while byte_i <= #s and (not to or utf8_i <= to) do
    local c_len = M.utf8_char_len(s, byte_i) ---@cast c_len -?
    local c = string_sub(s, byte_i, byte_i + c_len - 1)
    ret = ret .. c
    byte_i = byte_i + c_len
    utf8_i = utf8_i + 1
  end
  return ret
end

function M.shorten(path, max_len, sep)
  -- caller can specify what separator to use
  sep = sep or M.separator(path)
  local parts = {}
  local start_idx = 1
  max_len = max_len and tonumber(max_len) > 0 and max_len or 1
  if utils.__IS_WINDOWS and M.is_absolute(path) then
    -- do not shorten "C:\" to "C", for glob to succeed
    -- we need the paths to start with a valid drive spec
    table.insert(parts, path:sub(1, 2))
    start_idx = 4
  end
  repeat
    local i = M.find_next_separator(path, start_idx)
    local end_idx = i and start_idx + math.min(i - start_idx, max_len) - 1 or nil
    local part = utf8_sub(path, start_idx, end_idx) ---@cast i -?
    if end_idx and part == "." and i - start_idx > 1 then
      part = utf8_sub(path, start_idx, end_idx + 1)
    end
    table.insert(parts, part)
    if i then start_idx = i + 1 end
  until not i
  return table.concat(parts, sep)
end

function M.lengthen(path)
  -- we use 'glob_escape' to escape \{} (#548)
  local separator = M.separator(path)
  local glob_expr = utils.glob_escape(path)
  local glob_expr_prefix = ""
  if M.is_absolute(path) then
    -- don't prefix with * the leading / on UNIX or C:\ on windows
    if utils.__IS_WINDOWS then
      glob_expr_prefix = glob_expr:sub(1, 3)
      glob_expr = glob_expr:sub(4)
    else
      glob_expr_prefix = glob_expr:sub(1, 1)
      glob_expr = glob_expr:sub(2)
    end
  end
  -- replace separator with wildcard + separator
  glob_expr = glob_expr_prefix .. glob_expr:gsub(separator, "%*" .. separator)
  return vim.fn.glob(glob_expr):match("[^\n]+")
      -- or string.format("<glob expand failed for '%s'>", path)
      or string.format("<glob expand failed for '%s'>", glob_expr)
end

---@param excmd string
---@param do_not_strip_slashes boolean?
---@return number?, string?
function M.parse_ctag_excmd(excmd, do_not_strip_slashes)
  -- remove anything after excmd ;" postfix
  excmd = excmd:gsub([[;".-$]], ";")
  -- test for "--excmd={number|combine}"
  local line = excmd:match("^(%d+);")
  -- adjust for line, position cursor after ;
  if line then excmd = excmd:sub(#line + 2) end
  -- extract ctag
  local tag = do_not_strip_slashes and excmd:match("/.*/") or excmd:match("/(.*)/")
  return tonumber(line), tag
end

---@param raw string
---@param opts table
---@return fzf-lua.path.Entry
function M.entry_to_ctag(raw, opts)
  assert(opts._ctag)
  local _, file, excmd = raw:match("([^\t]+)\t([^\t]+)\t(.*)")
  if not file or not excmd then return {} end
  file = file:match(".*" .. utils.nbsp .. "(.+)$") or file
  local cwd = opts.cwd or opts._cwd
  if cwd and not M.is_absolute(file) then file = M.join({ cwd, file }) end
  if opts.path_shorten then file = M.lengthen(file) end
  local line, tag = M.parse_ctag_excmd(excmd)
  local sep = M.get_entry_separator(opts)
  return {
    path = file,
    ctag = tag,
    line = line or 0,
    col = 0,
    stripped = file .. sep
      .. (line and (line .. sep) or "") .. " "
      .. (utils.regex_strip_anchors(tag) or ""),
    debug = opts.debug and raw:match("^%[DEBUG]") and raw or nil,
  } ---@as fzf-lua.path.Entry
end

-- path seps behavior https://github.com/neovim/neovim/pull/37729
-- luv use `\`, `nvim_buf_get_name` use `/` (on windows, by default)
local buf_get_name = utils.__IS_WINDOWS
  and function(buf) return (vim.api.nvim_buf_get_name(buf):gsub([[/]], [[\]])) end
  or vim.api.nvim_buf_get_name

---@param bname string
---@param name string
---@param tail string
---@return boolean
local function loaded_buffer_matches(bname, name, tail)
  if M.equals(bname, name) then return true end
  if tail and M.tail(bname) and M.equals(M.tail(bname), tail) then
    local bp, np = M.parent(bname), M.parent(name)
    if bp and np and M.equals(bp, np) then return true end
    local rbp = bp and uv.fs_realpath(bp)
    local rnp = np and uv.fs_realpath(np)
    if rbp and rnp and M.equals(rbp, rnp) then return true end
  end
  return false
end

---@param name string
---@param cwd? string
---@param cache? { names?: string[] }
---@return boolean
local function path_exists_cwd(name, cwd, cache)
  if not M.is_absolute(name) then
    name = M.join({ (cwd and #cwd > 0) and cwd or utils.cwd(), name })
  end
  if uv.fs_stat(name) then return true end
  local tail = M.tail(name)
  if cache and cache.names then
    for _, bname in ipairs(cache.names) do
      if loaded_buffer_matches(bname, name, tail) then return true end
    end
    return false
  end
  local names = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local bname = buf_get_name(buf)
      if bname and #bname > 0 then
        if loaded_buffer_matches(bname, name, tail) then return true end
        names[#names + 1] = bname
      end
    end
  end
  if cache then cache.names = names end
  return false
end

---@param u string
---@param cache? { names?: string[] }
---@return boolean
local function uri_exists(u, cache)
  if not u:match("^file://") then return false end
  local fname = u:sub(8)
  if fname:match("^localhost/") then fname = fname:sub(10) end
  if utils.__IS_WINDOWS and fname:match("^/%a:") then fname = fname:sub(2) end
  return path_exists_cwd(fname, nil, cache)
end

---@param entry string
---@param opts table
---@return fzf-lua.path.Entry
function M.entry_to_location(entry, opts)
  local sep = M.get_entry_separator(opts)
  local configured ---@type { uri: string, line: string, col: string }?
  if sep ~= ":" then
    local pat = utils.lua_regex_escape(sep)
    local u, l, c = entry:match("^(.-://.-)" .. pat .. "(%d+)" .. pat .. "(%d+)" .. pat)
    if u then
      configured = { uri = u, line = l or "", col = c or "" }
    end
  end
  local first, existing ---@type { uri: string, line: string, col: string }?
  local buffer_cache = {}
  local pos = 1
  while true do
    local s, _, line, col = entry:find(":(%d+):(%d+):", pos)
    if not s then break end
    local u = entry:sub(1, s - 1)
    if u:match("://") then
      local cand = { uri = u, line = line or "", col = col or "" }
      first = first or cand
      if uri_exists(u, buffer_cache) then existing = cand end
    end
    pos = s + 1
  end
  local chosen
  if configured then
    if uri_exists(configured.uri, buffer_cache) then
      chosen = configured
    elseif existing then
      chosen = existing
    else
      chosen = configured
    end
  else
    chosen = existing or first
  end
  local uri, line0, col0
  if chosen then
    uri, line0, col0 = chosen.uri, chosen.line, chosen.col
  end
  local line = utils.tointeger(line0) or 1
  local col = utils.tointeger(col0) or 1
  if opts.path_shorten and uri and uri:match("file://") then
    uri = "file://" .. M.lengthen(uri:sub(8))
  end
  return {
    stripped = entry,
    line = line,
    col = col,
    uri = uri,
    range = {
      start = {
        line = line - 1,
        character = col - 1,
      },
      ["end"] = {
        line = line - 1,
        character = col - 1,
      },
    },
  }
end

---Test for URI, note this include non-standard URIs, some LSPs like dotnet's
---roslyn prepend entries with "roslyn-source-generated://" (#2218)
---@param str string
---@return boolean
function M.is_uri(str)
  return str:match("^[%a%-]+://") ~= nil
end

---@param s string
---@param sep string
---@param cwd? string
---@return boolean
local function has_entry_separator(s, sep, cwd)
  local plain = utils.strip_ansi_coloring(s)
  local sep_pat = utils.lua_regex_escape(sep)
  local buffer_cache = {}
  local pos = 1
  while true do
    local idx = plain:find(sep, pos, true)
    if not idx then return false end
    local rest = plain:sub(idx + #sep)
    if rest:match("^%d+" .. sep_pat) or rest:match("^%d+$") then
      local prefix = plain:sub(1, idx - 1)
      if path_exists_cwd(prefix, cwd, buffer_cache) then return true end
      local legacy_pos = 1
      while true do
        local st = prefix:find(":%d+:", legacy_pos)
        if not st then break end
        if path_exists_cwd(prefix:sub(1, st - 1), cwd, buffer_cache) then return false end
        legacy_pos = st + 1
      end
      return true
    end
    pos = idx + 1
  end
end

---@param entry string
---@param opts fzf-lua.Config|{ }?
---@param force_uri boolean?
---@return fzf-lua.path.Entry
function M.entry_to_file(entry, opts, force_uri)
  -- NOTE: see note in meta.lua:global regarding alt options
  opts = opts and opts.__alt_opts or opts or {}
  assert(opts)
  if opts._fmt then
    if type(opts._fmt._from) == "function" then
      entry = opts._fmt._from(entry, opts)
    end
    if type(opts._fmt.from) == "function" then
      entry = opts._fmt.from(entry, opts)
    end
  end
  -- Remove ANSI coloring and prefixed icons
  entry = utils.strip_ansi_coloring(entry)
  if opts.render_crlf then
    entry = entry:gsub("␊", "\n"):gsub("␍", "\r")
  end
  -- ctag processing is done separately
  if opts._ctag then
    return M.entry_to_ctag(entry, opts)
  end
  local sep = M.get_entry_separator(opts)
  local sep_pat = utils.lua_regex_escape(sep)
  local stripped, idx = (function()
    -- Returns the first viable path:line?:col? + rest of line
    -- stripping until the last occurrence of utils.nbsp may err
    -- if the line contents contains utils.nbsp (#2259)
    local parts = utils.strsplit(entry, utils.nbsp)
    local idx0 = 1
    for i = 1, #parts - 1 do
      local s = parts[i] ---@cast s string
      -- accept the active separator and legacy colon entries
      if (sep ~= ":" and s:match(".-" .. sep_pat .. "%d+" .. sep_pat)) or s:match(".-:%d+:") then
        break
      end
      idx0 = idx0 + #s + #utils.nbsp
    end
    return entry:sub(idx0), idx0
  end)()
  -- Convert "~" to "$HOME"
  stripped = M.tilde_to_HOME(stripped)
  -- Prepend cwd unless entry is already a URI (e.g. nvim-jdtls "jdt://...")
  local isURI = M.is_uri(stripped)
  local cwd = opts.cwd or opts._cwd
  if cwd and #cwd > 0 and not isURI and not M.is_absolute(stripped) then
    stripped = M.join({ cwd, stripped })
  end
  -- Force LSP jumps using `vim.lsp.util.show_document` so that LSP entries are
  -- added to the tag stack (see `:help gettagstack`)
  if not isURI and force_uri then
    isURI = true
    stripped = "file://" .. stripped
  end
  -- Entry metadata (before `utils.nbsp`) can contain `[bufnr]` which should
  -- be used instead of the file path, used in buffers, tabs, lines|blines
  local bufnr0 = not opts._ctag and idx > 1 and entry:sub(1, idx):match("%[(%d+)%]") or nil
  local bufnr = utils.tointeger(bufnr0)
  if isURI and not bufnr then
    -- LSP entries can appear as URIs, for example when using nvim-jdtls
    -- references inside ".jar" files will have a prefix of "jdt://..."
    -- we also "hack" our LSP entries to appear as URIs by prefixing the
    -- entry with "file:// and then converting the entry to a URI that can
    -- be used with `vim.lsp.utils.show_document` which adds the jump to
    -- neovim's tagstack (see `:help gettagstack`)
    return M.entry_to_location(stripped, opts)
  end
  local use_sep = sep
  local has_sep = sep ~= ":" and has_entry_separator(stripped, sep, opts.cwd or opts._cwd)
  local use_legacy_split = not opts._filename_only
  if opts._filename_only then
    use_sep = "."
  elseif sep ~= ":" and not has_sep then
    if not stripped:match(":%d+") then
      -- plain filename containing colons, not a legacy path:line entry
      use_legacy_split = false
      use_sep = "."
    else
      use_sep = ":"
    end
  elseif not has_sep then
    use_sep = ":"
  end
  local s = use_legacy_split and split_plain(stripped, use_sep) or { stripped }
  if not s[1] then return {} end
  if use_legacy_split and use_sep == ":" and utils.__IS_WINDOWS and M.is_absolute(stripped) then
    -- adjust split for "C:\..."
    s[1] = s[1] .. ":" .. (s[2] or "")
    table.remove(s, 2)
  end
  local file, line, col
  if isURI then
    local loc = M.entry_to_location(stripped, opts)
    file, line, col = loc.uri, loc.line, loc.col
  else
    file, line, col = s[1], s[2], s[3]
  end
  -- if the filename contains ':' we will have the wrong filename.
  -- test for existence on the longest possible match on the file
  -- system so we can accept files that end with ':', for example:
  --   file.ext:1
  --   file.ext:1:2
  --   file.ext:1:2:3
  -- the only usecase where this would fail would be when grep'ing,
  -- if the contents of the file starts with '%d' without indents
  -- AND the match line:col+text would match an existing file.
  -- Probably not great for performance but this function only gets
  -- called within previews/actions so it's not that bad (#453)
  if use_legacy_split and use_sep == ":" and #s > 1 then
    local newfile = file
    for i = 2, #s do
      newfile = ("%s:%s"):format(tostring(newfile), s[i])
      if uv.fs_stat(newfile) then
        file = newfile
        line = s[i + 1]
        col = s[i + 2]
      end
    end
  end
  local bufname
  local terminal
  if bufnr then
    terminal = utils.is_term_buffer(bufnr)
    if terminal then
      if has_sep then
        local parts = split_plain(stripped, sep)
        file = parts[1] or file
        line = parts[2] or line
        col = parts[3] or 0
      elseif use_legacy_split and use_sep == ":" then
        file, line = stripped:match("([^:]+):(%d+)")
      end
    end
  elseif file and #file > 0 then -- get bufnr from give path
    local buf = vim.fn.bufnr(file)
    if buf ~= -1 and buf_get_name(buf) == (uv.fs_realpath(file) or file) then
      bufnr = buf
      bufname = file
    end
  end
  if opts.path_shorten and not M.is_uri(stripped) then
    file = M.lengthen(file)
  end
  ---@type fzf-lua.path.Entry
  return {
    stripped = stripped,
    bufnr    = bufnr,
    bufname  = bufname
      or (bufnr and vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_name(bufnr) or nil),
    terminal = terminal,
    path     = file,
    line     = utils.tointeger(
      type(opts.line_query) == "function" and (opts.line_query(FzfLua.get_info().query)) or line
    ) or 0,
    col      = utils.tointeger(col) or 0,
    debug    = opts.debug and entry:match("^%[DEBUG]") and entry or nil,
  }
end

---Extract the trailing text from a location entry in either separator format.
---@param entry string?
---@param opts? table
---@return string
function M.entry_to_text(entry, opts)
  opts = opts and opts.__alt_opts or opts or {}
  local sep = M.get_entry_separator(opts)
  entry = utils.strip_ansi_coloring(entry or "")
  if sep ~= ":" and has_entry_separator(entry, sep, opts.cwd or opts._cwd) then
    local parts = split_plain(entry, sep)
    if parts[2] and parts[2]:match("^%d+$") then
      if #parts >= 4 and parts[3] and parts[3]:match("^%s*%d+%s*$") then
        return table.concat(parts, sep, 4)
      elseif #parts >= 3 then
        return table.concat(parts, sep, 3)
      end
    end
    return ""
  end
  return entry:match(":%d+:%d?%d?%d?%d?:?(.*)$") or ""
end

---@overload fun(cmd: string, opts: table): string
---@overload fun(cmd: string[], opts: table): string[]
---@param cmd string|string[]
---@param opts table
---@return string|string[]
function M.git_cwd(cmd, opts)
  local git_args = {
    { "cwd", "-C", noexpand = not opts.cwd },
    { "git_dir", "--git-dir" },
    { "git_worktree", "--work-tree" },
    { "git_config", "-c", noexpand = true },
  }
  -- NOTE: we copy the opts due to a bug with Windows network drives starting with "\\"
  -- as `vim.fn.expand` would reduce the double slash to a single slash modifying the
  -- original `opts.cwd` ref (#1429)
  local o = {}
  for _, a in ipairs(git_args) do
    o[a[1]] = opts[a[1]]
  end
  o.cwd = opts.cwd or opts._cwd
  if type(cmd) == "string" then
    local args = ""
    for _, a in ipairs(git_args) do
      if o[a[1]] then
        o[a[1]] = a.noexpand and o[a[1]] or libuv.expand(o[a[1]])
        args = args .. ("%s %s "):format(a[2], libuv.shellescape(o[a[1]]))
      end
    end
    cmd = cmd:gsub("^git ", function() return "git " .. args end)
  elseif type(cmd) == "table" then
    local idx = 2
    cmd = utils.tbl_deep_clone(cmd)
    ---@cast cmd -?
    for _, a in ipairs(git_args) do
      if o[a[1]] then
        o[a[1]] = a.noexpand and o[a[1]] or libuv.expand(o[a[1]])
        ---@diagnostic disable-next-line: param-type-mismatch, redundant-parameter
        table.insert(cmd, idx, a[2])
        ---@diagnostic disable-next-line: param-type-mismatch, redundant-parameter
        table.insert(cmd, idx + 1, o[a[1]])
        idx = idx + 2
      end
    end
  end
  return cmd
end

function M.is_git_repo(opts, noerr)
  return not not M.git_root(opts, noerr)
end

function M.git_root(opts, noerr)
  local cmd = M.git_cwd({ "git", "rev-parse", "--show-toplevel" }, opts)
  local output, err = utils.io_systemlist(cmd)
  if err ~= 0 then
    if not noerr then utils.info(table.concat(output, "\n")) end
    return nil
  end
  -- On Windows, MSYS2's native git package outputs Unix-style paths
  -- (e.g. /home/user/repo) rather than Windows-style paths. Use cygpath
  -- to convert when available. Only run cygpath when the path is not
  -- already a Windows absolute path to avoid unnecessary overhead
  -- for users of git-for-windows (which already returns C:\... paths).
  -- Ref: https://github.com/ibhagwan/fzf-lua/issues/2745
  ---@diagnostic disable-next-line: param-type-mismatch
  if utils.__IS_WINDOWS and not M.is_absolute(output[1]) and vim.fn.executable("cygpath") == 1 then
    local cyg_out, rc = utils.io_systemlist({ "cygpath", "-w", output[1] })
    if rc == 0 and cyg_out[1] then
      return cyg_out[1]
    end
  end
  return output[1]
end

---@param opts? table
---@param noerr? boolean
---@return boolean
function M.is_jj_repo(opts, noerr)
  return not not M.jj_root(opts, noerr)
end

---@param opts? table
---@param noerr? boolean
---@return string?
function M.jj_root(opts, noerr)
  local cmd = (opts and opts.cwd) and { "jj", "-R", opts.cwd, "root", "--ignore-working-copy" }
    or { "jj", "root", "--ignore-working-copy" }
  local output, err = utils.io_systemlist(cmd)
  if err ~= 0 then
    if not noerr then utils.info(table.concat(output, "\n")) end
    return nil
  end
  return output[1]
end

---@param str string
---@return fzf-lua.keymap.Entry
function M.keymap_to_entry(str, opts)
  local valid_modes = {
    n = true,
    i = true,
    c = true,
    v = true,
    t = true,
  }
  local mode, keymap = string.match(str, "^(.-)│(.-)│")
  if not mode or not keymap then return {} end
  mode, keymap = vim.trim(mode), vim.trim(keymap)
  mode = valid_modes[mode] and mode or "" -- only valid modes
  local vmap = vim.fn.maparg(keymap, mode, false, true)
  if vmap.callback then
    local info = debug.getinfo(vmap.callback, "Sl")
    if info and info.source and info.linedefined and info.linedefined > 0 then
      local source = info.source:gsub("^@", "")
      -- https://github.com/neovim/neovim/blob/64d55b74d83d566975e269bed0810d9008119ddf/src/nvim/lua/executor.c#L671-L680
      if source:match("vim/") and package.preload[source:gsub("%.lua$", ""):gsub("/", ".")] then
        source = vim.env.VIMRUNTIME .. "/lua/" .. source .. ".lua"
      end
      local sep = M.get_entry_separator(opts)
      return {
        stripped = source .. sep .. tostring(info.linedefined),
        path = source,
        line = info.linedefined,
      }
    end
  end
  local cmd = ("verb %smap %s"):format(mode, keymap)
  local output = vim.split(vim.api.nvim_exec2(cmd, { output = true }).output, "\n")
  local file, lnum = (output[#output] or ""):match("Last set from (.-) line (%d+)")
  if file and lnum then
    local sep = M.get_entry_separator(opts)
    local source = vim.fs.normalize(file)
    return {
      stripped = source .. sep .. tostring(lnum),
      path = source,
      line = utils.tointeger(lnum) or 1,
    }
  end
  -- if entry then return M.entry_to_file(entry, opts) end
  return { mode = mode, key = keymap, vmap = vim.inspect(vmap) }
end

-- Minimal functionality so we can hijack during `vim.filetype.match`
-- As of neovim 0.10 we only need to implement mode ":t"
---@param fname string
---@param mods string
---@return string
M._fnamemodify = function(fname, mods)
  if mods == ":t" then
    return M.tail(fname)
  end
  if mods == ":r" then
    local tail = M.tail(fname)
    return tail and tail:sub(1, 1) ~= "." and (fname:gsub("%.[^.]*$", "")) or tail
  end
  return fname
end

M._env = setmetatable({}, {
  __index = function(_, index)
    return os.getenv(index)
  end,
})

M._nvim_buf_get_lines = function() return {} end
M._nvim_buf_line_count = function() return 0 end

function M.ft_match(args)
  if not args or not args.filename then
    error('At least "filename" needs to be specified')
  end

  -- NOTE: code for `vim.filetype.match` is in "runtime/lua/vim/filetype.lua"
  -- Hijack `vim.env` and `vim.fn.fnamemodify` in order to circumvent
  -- E5560: Vimscript function must not be called in a lua loop callback
  local _env = vim.env
  local _fnamemodify = vim.fn.fnamemodify
  local _nvim_buf_get_lines = vim.api.nvim_buf_get_lines
  local _nvim_buf_line_count = vim.api.nvim_buf_line_count
  vim.env = M._env
  vim.fn.fnamemodify = M._fnamemodify
  vim.api.nvim_buf_get_lines = M._nvim_buf_get_lines
  vim.api.nvim_buf_line_count = M._nvim_buf_line_count
  -- Normalize the path and replace "~" to prevent the internal
  -- `normalize_path` from having to call `vim.env` or `vim.pesc`
  local fname = M.normalize(M.tilde_to_HOME(args.filename))
  local ok, ft, on_detect = pcall(vim.filetype.match, { filename = fname, buf = 0 })
  vim.api.nvim_buf_get_lines = _nvim_buf_get_lines
  vim.api.nvim_buf_line_count = _nvim_buf_line_count
  vim.fn.fnamemodify = _fnamemodify
  vim.env = _env
  if ok then return ft, on_detect end
end

function M.ft_match_fast_event(args)
  local co = coroutine.running()
  ---@cast co thread
  if co and vim.in_fast_event() then
    local ft
    vim.schedule(function()
      -- ~~We're already scheduling, safe to use the original API~~
      -- NOTE: apparently we're wrong, the original can fail (#2001)
      ft = M.ft_match(args)
      coroutine.resume(co, ft)
    end)
    return coroutine.yield()
  else
    return M.ft_match(args)
  end
end

return M
