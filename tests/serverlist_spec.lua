---@diagnostic disable: unused-local, unused-function, unused, missing-fields, param-type-mismatch, assign-type-mismatch, need-check-nil, inject-field, call-non-callable
-- Serverlist unit + lifecycle tests. Everything runs in-process (no fzf
-- UI): pure helpers are asserted directly, server discovery/kill/connect
-- run against disposable `--listen` siblings spawned below.
local helpers = require("fzf-lua.test.helpers")
local eq = helpers.expect.equality

local fzf = require("fzf-lua")
local utils = fzf.utils
local actions = require("fzf-lua.actions")
local providers = require("fzf-lua.providers.nvim")

-- Use the real platform for spawning siblings: other specs temporarily
-- spoof `utils.__IS_WINDOWS`, and a leaked value must not select a unix
-- socket path on Windows (the listen address is platform-specific).
local IS_WINDOWS = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1

-- Flat, fail-fast bounds (no scaling multiplier): every wait below is
-- strictly bounded so a slow/broken environment fails loudly instead of
-- burning the CI job timeout with cascaded long polls. Spawning a stock
-- headless nvim takes ~1s locally; 30s is generous even for a cold box.
local function wait_until(fn, timeout)
  return vim.wait(timeout or 5000, fn, 50)
end

local sibling_seq = 0
---@param extra string[]? extra argv, e.g. `{ "--embed" }`
---@param name string? explicit listen address (must match discovery scan)
---@return integer jobid, string addr
local function spawn_sibling(extra, name)
  sibling_seq = sibling_seq + 1
  local addr = name
  if not addr then
    -- NOTE: names must match the discovery scan (`nvim*`) yet must NOT
    -- contain `fzf-lua` (own-infra filter) or `nvim-term-` (pty filter)
    if IS_WINDOWS then
      addr = ([[\\.\pipe\nvim-srv-test-%d-%d]]):format(vim.fn.getpid(), sibling_seq)
    else
      -- on unix only `nvim*` listeners under the run dir are discovered
      -- (`serverlist()` is not authoritative), so listen there
      local rundir = vim.fn.stdpath("run") --[[@as string]]
      vim.fn.mkdir(rundir, "p")
      addr = ("%s/nvim-srv-test-%d-%d.sock"):format(rundir, vim.fn.getpid(), sibling_seq)
    end
  end
  -- NOTE: `--embed` siblings also get `--listen` so the address is known
  -- and dialable; exclusion below is then proven by filtering (not absence)
  assert(
    vim.fn.executable(vim.v.progpath) == 1,
    "nvim binary not executable: " .. tostring(vim.v.progpath)
  )
  local cmd = { vim.v.progpath, "--headless", "--clean", "--noplugin", "--listen", addr }
  for _, a in ipairs(extra or {}) do
    table.insert(cmd, a)
  end
  local jobid = vim.fn.jobstart(cmd)
  assert(jobid > 0, "spawn sibling failed")
  if not wait_until(function()
    local ok, info = utils.rpcexec_timed(addr, "nvim_get_chan_info", 0)
    return ok and info and info.id ~= nil
  end, 30000) then
    -- don't leak the dud: reap it before failing loudly
    pcall(vim.fn.jobstop, jobid)
    if not IS_WINDOWS then pcall(vim.fn.delete, addr) end
    error("sibling never became responsive: " .. addr)
  end
  return jobid, addr
end

local function quit_sibling(jobid, addr)
  pcall(utils.rpcexec_timed, addr, "nvim_exec2", "qa!", {})
  pcall(vim.fn.jobstop, jobid)
  wait_until(function()
    local ok = utils.rpcexec_timed(addr, "nvim_get_chan_info", 0)
    return not ok
  end, 15000)
  if not IS_WINDOWS then pcall(vim.fn.delete, addr) end
end

-- run fn with a disposable sibling, guaranteeing cleanup (quit+reap)
-- even when fn raises: a leaked live sibling keeps handles that can
-- stall process exit (and the CI step with it) on a later failure
---@param extra string[]?
---@param name string?
---@param fn fun(jobid: integer, addr: string)
local function with_sibling(extra, name, fn)
  local jobid, addr = spawn_sibling(extra, name)
  local ok, err = pcall(fn, jobid, addr)
  quit_sibling(jobid, addr)
  if not ok then error(err) end
end

-- compare by backslash form: nightly reports pipes slash-normalized
-- (`//./pipe/...`, dials the same pipe) while stable uses `\\.\pipe\`
local function list_has_addr(list, want)
  for _, p in ipairs(list) do
    if p == want or p:gsub("/", "\\") == want then return true end
  end
  return false
end

---@param addr string
local function serverlist_entry(addr)
  return ("somecwd 1K 0.0%%%s%s"):format(utils.nbsp, utils.ansi_codes.grey(addr))
end

describe("serverlist format_entry", function()
  local format_entry = providers._format_serverlist_entry
  local now = 1700000000
  local orig_time

  before_each(function()
    orig_time = os.time
    os.time = function() return now end
  end)

  after_each(function()
    os.time = orig_time
  end)

  it("omits activity without v:useractive", function()
    local line = format_entry({
      cwd = "/tmp",
      rusage = { maxrss = 1 },
      cpu_pct = 0,
      socket = "/tmp/nvim.1.0",
    }, 4)
    eq(utils.strip_ansi_coloring(line):find("ago", 1, true), nil)
    eq(utils.strip_ansi_coloring(line):find("just now", 1, true), nil)
    eq(utils.serverlist_parse_entry(line), "/tmp/nvim.1.0")
  end)

  it("omits activity when v:useractive is zero", function()
    local line = format_entry({
      cwd = "/tmp",
      rusage = { maxrss = 1 },
      cpu_pct = 0,
      socket = "/tmp/nvim.1.0",
      useractive = 0,
    }, 4)
    eq(utils.strip_ansi_coloring(line):find("ago", 1, true), nil)
    eq(utils.strip_ansi_coloring(line):find("just now", 1, true), nil)
  end)

  it("formats v:useractive as a green relative time", function()
    local line = format_entry({
      cwd = "/tmp",
      rusage = { maxrss = 1 },
      cpu_pct = 0,
      socket = "/tmp/nvim.1.0",
      useractive = (now - 7200) * 1e9,
    }, 4)
    eq(line:find(utils.ansi_codes.green("2 hours ago"), 1, true) ~= nil, true)
    eq(utils.serverlist_parse_entry(line), "/tmp/nvim.1.0")
  end)
end)

describe("serverlist useractive", function()
  it("formats v:useractive when available", function()
    -- platform spoofing left behind by earlier specs must not leak here
    eq(utils.__IS_WINDOWS, IS_WINDOWS)
    with_sibling(nil, nil, function(_, addr)
      ---@diagnostic disable-next-line: undefined-field
      local has_useractive = vim.v.useractive ~= nil
      if has_useractive then
        -- any UI input advances v:useractive in the peer
        eq(utils.rpcexec_timed(addr, "nvim_input", "<Ignore>"), true)
        assert(wait_until(function()
            local ok, active = utils.rpcexec_timed(
              addr, "nvim_exec_lua", "return vim.v.useractive", {}
            )
            return ok and type(active) == "number" and active > 0
          end, 5000), "peer useractive did not advance")
      end

      -- wait until the same discovery the provider uses sees the peer;
      -- nightly reports Windows pipes slash-normalized (`//./pipe/...`)
      assert(wait_until(function()
          local found = false
          providers._discover_servers():each(function(p)
            if list_has_addr({ p }, addr) then found = true end
          end)
          return found
        end, 20000), "sibling missing from discovery")

      local core = require("fzf-lua.core")
      local orig_fzf_exec = core.fzf_exec
      local contents
      core.fzf_exec = function(f) contents = f end
      local ok, err = pcall(providers.serverlist, {})
      core.fzf_exec = orig_fzf_exec
      if not ok then error(err) end
      assert(type(contents) == "function", "serverlist did not call fzf_exec")

      local entries, done = {}, false
      contents(function(item)
        if item then
          entries[#entries + 1] = item
        else
          done = true
        end
      end)
      assert(wait_until(function() return done end, 30000), "serverlist content did not finish")

      local entry
      for _, line in ipairs(entries) do
        local parsed = utils.serverlist_parse_entry(line)
        if parsed and list_has_addr({ parsed }, addr) then
          entry = line
          break
        end
      end
      if not entry then error("sibling missing from serverlist entries") end
      if has_useractive then
        eq(entry:find(utils.ansi_codes.green("just now"), 1, true) ~= nil, true)
      else
        local plain = utils.strip_ansi_coloring(entry)
        eq(plain:find("just now", 1, true), nil)
        eq(plain:find("ago", 1, true), nil)
      end
    end)
  end)
end)

describe("serverlist parse_entry", function()
  local orig_is_windows = utils.__IS_WINDOWS
  it("parses plain entries", function()
    utils.__IS_WINDOWS = false
    eq(utils.serverlist_parse_entry(serverlist_entry("/tmp/nvim.1.0")), "/tmp/nvim.1.0")
    utils.__IS_WINDOWS = orig_is_windows
  end)
  it("returns nil without delimiter or input", function()
    eq(utils.serverlist_parse_entry(nil), nil)
    eq(utils.serverlist_parse_entry("no delimiter here"), nil)
  end)
  it("trims surrounding whitespace and CR", function()
    utils.__IS_WINDOWS = false
    eq(utils.serverlist_parse_entry(serverlist_entry("/tmp/x") .. " \r"), "/tmp/x")
    utils.__IS_WINDOWS = orig_is_windows
  end)
  it("windows: keeps healthy pipes, repairs eaten backslash", function()
    utils.__IS_WINDOWS = true
    eq(utils.serverlist_parse_entry(serverlist_entry([[\\.\pipe\nvim.1.0]])), [[\\.\pipe\nvim.1.0]])
    -- fzf/cmd round trip eats one leading backslash (`\\` -> `\`)
    eq(utils.serverlist_parse_entry(serverlist_entry([[\.\pipe\nvim.1.0]])), [[\\.\pipe\nvim.1.0]])
    utils.__IS_WINDOWS = orig_is_windows
  end)
  it("unix: leaves backslashes untouched", function()
    utils.__IS_WINDOWS = false
    eq(utils.serverlist_parse_entry(serverlist_entry([[\\.\pipe\nvim.1.0]])), [[\\.\pipe\nvim.1.0]])
    utils.__IS_WINDOWS = orig_is_windows
  end)
end)

describe("serverlist escape_invisible", function()
  it("byte-escapes control bytes, passes the rest", function()
    eq(utils.escape_invisible("a\rb"), "a<0D>b")
    eq(utils.escape_invisible([[\.\pipe\nvim.1.0]]), [[\.\pipe\nvim.1.0]])
    eq(utils.escape_invisible("x\27[0my"), "x<1B>[0my")
  end)
end)

describe("serverlist screenshot_to_plaintext", function()
  it("converts terminal dumps to plain rows, keeps SGR", function()
    local shot = vim.fn.tempname()
    local fd = assert(io.open(shot, "wb"))
    fd:write(
      "24,80\r\n\27[?25l\27[H\27[2J\27[0;36mcyan-row\27[0m   \r\27[Bplain   \r\27[B\27[1mbold\27[0m"
    )
    fd:close()
    eq(utils.screenshot_to_plaintext(shot), true)
    local lines = vim.fn.readfile(shot)
    -- rows keep dumper padding so they fill the preview width
    eq(lines, { "\27[0;36mcyan-row\27[0m   ", "plain   ", "\27[1mbold\27[0m" })
    vim.fn.delete(shot)
  end)
  it("rejects empty and missing files", function()
    local shot = vim.fn.tempname()
    vim.fn.writefile({}, shot)
    eq(utils.screenshot_to_plaintext(shot), false)
    vim.fn.delete(shot)
    eq(utils.screenshot_to_plaintext(shot .. ".nope"), false)
  end)
end)

describe("serverlist discovery", function()
  it("exposes the test seam", function()
    eq(type(providers._discover_servers), "function")
  end)
  it("lists a live sibling and drops it once dead", function()
    with_sibling(nil, nil, function(jobid, addr)
      local function found()
        local res = {}
        providers._discover_servers():each(function(p) res[#res + 1] = p end)
        return res
      end
      -- surface seam errors loudly: if this raises, the case fails with a
      -- traceback instead of looking like an empty result inside wait_until
      found()
      if not wait_until(function() return list_has_addr(found(), addr) end, 20000) then
        error(
          ("sibling missing from discovery: %s (nightly=%s, discovered=%s, serverlist=%s %s)"):format(
            addr, tostring(vim.fn.has("nvim-0.13") == 1), vim.inspect(found()),
            type(vim.fn.serverlist()), vim.inspect(vim.fn.serverlist())
          )
        )
      end
      quit_sibling(jobid, addr)
      assert(
        wait_until(function() return not list_has_addr(found(), addr) end, 20000),
        "dead sibling still discovered: " .. addr
      )
    end)
  end)
  it("lists idle --embed backends", function()
    -- an `--embed` backend with no UI is indistinguishable from a detached
    -- user session (same argv, empty UI list), so it stays listed everywhere
    with_sibling({ "--embed" }, nil, function(_, addr)
      local function found()
        local res = {}
        providers._discover_servers():each(function(p) res[#res + 1] = p end)
        return res
      end
      -- sanity: the embed backend is alive and dialable
      eq(utils.server_probe(addr), true)
      if not wait_until(function() return list_has_addr(found(), addr) end, 20000) then
        error(
          ("embed sibling missing from discovery: %s discovered=%s"):format(
            addr, vim.inspect(found())
          )
        )
      end
    end)
  end)
  it("unix: lists responsive nvim-term- sockets", function()
    if utils.__IS_WINDOWS then return end
    sibling_seq = sibling_seq + 1
    local rundir = vim.fn.stdpath("run") --[[@as string]]
    vim.fn.mkdir(rundir, "p")
    local addr = ("%s/nvim-term-test-%d-%d.sock"):format(rundir, vim.fn.getpid(), sibling_seq)
    with_sibling(nil, addr, function()
      local function found()
        local res = {}
        providers._discover_servers():each(function(p) res[#res + 1] = p end)
        return res
      end
      if not wait_until(function() return list_has_addr(found(), addr) end, 15000) then
        error(
          ("nvim-term sibling missing from unix discovery (regression): %s discovered=%s"):format(
            addr, vim.inspect(found())
          )
        )
      end
    end)
  end)
  it("ignores stale addresses", function()
    local stale = utils.__IS_WINDOWS and [[\\.\pipe\nvim-srv-test-stale]]
      or (vim.fn.tempname() .. "-nvim-srv-test-stale.sock")
    local res = {}
    providers._discover_servers({ stale }):each(function(p) res[#res + 1] = p end)
    eq(list_has_addr(res, stale), false)
  end)
  it("excludes own extra listeners (all slash forms)", function()
    -- `serverlist()` reports more than `v:servername` when the process owns
    -- extra `serverstart()` listeners; they are dialable, so only the
    -- own-address exclusion can keep them out of the picker
    local addr = vim.fn.serverstart() --[[@as string]]
    eq(utils.server_probe(addr), true)
    local function found(listed)
      local res = {}
      providers._discover_servers(listed):each(function(p) res[#res + 1] = p end)
      return res
    end
    eq(list_has_addr(found({ addr }), addr), false)
    eq(list_has_addr(found({ (addr:gsub("\\", "/")) }), addr), false)
    pcall(vim.fn.serverstop, addr)
  end)
end)

describe("serverlist preview", function()
  it("renders settled multi-row dumps", function()
    with_sibling(nil, nil, function(_, addr)
      assert(
        utils.rpcexec_timed(
          addr, "nvim_exec_lua",
          [=[
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { "AAA-first-row", "BBB-second-row" })
        return true
      ]=], {}
        )
      )
      local previewer = require("fzf-lua.previewer.fzf")
      local shot = vim.fn.tempname()
      local pv = previewer.nvim_server:new({}, { _screenshot = shot })
      local function latest_shot()
        local files = vim.fn.glob(shot .. "-*/*", false, true)
        local best, best_seq
        for _, file in ipairs(files) do
          local seq = tonumber(vim.fn.fnamemodify(file, ":h"):match("-(%d+)$") or "")
          if seq and (not best_seq or seq > best_seq) then
            best_seq, best = seq, file
          end
        end
        return best
      end
      -- the dump keeps streaming after act returns on slow machines (and on
      -- unix only the shell `sleep` covers that); a single act may also hit
      -- a transient gatekeeper miss, exactly like a live preview refresh
      -- would, so retry a few times before calling it a failure
      local function converted_rows()
        local screenshot = latest_shot()
        if not screenshot or not utils.screenshot_to_plaintext(screenshot) then return {} end
        local ok, lines = pcall(vim.fn.readfile, screenshot)
        return ok and lines or {}
      end
      local function rows_ok()
        local lines = converted_rows()
        -- rows keep dumper padding (prefix match, never exact)
        return lines[1] and lines[1]:match("^AAA%-first%-row")
          and lines[2] and lines[2]:match("^BBB%-second%-row")
      end
      local last_ret
      assert(wait_until(function()
          for _ = 1, 3 do
            if type(last_ret) == "table" and last_ret.cleanup then last_ret.cleanup() end
            last_ret = pv:cmdline(nil).fn({ serverlist_entry(addr) }, 24, 80)
            local cmd = type(last_ret) == "table" and last_ret.cmd or last_ret
            assert(type(cmd) == "string", "preview returned no command")
            if rows_ok() then return true end
            -- pumping wait (not sleep): deferred screenshot work runs while
            -- waiting, then the next act retries like a preview refresh would
            vim.wait(1000, function() return rows_ok() end, 50)
            if rows_ok() then return true end
          end
          return rows_ok()
        end, 30000), "preview rows wrong")
      -- request-owned cleanup removes the finished request's dump
      local last_shot = latest_shot() ---@cast last_shot string
      eq(type(last_ret) == "table" and type(last_ret.cleanup), "function")
      last_ret.cleanup()
      eq(vim.fn.filereadable(last_shot), 0)
      -- let the target drop the just-stopped --remote-ui channel before retrying
      vim.wait(100, function() return false end, 50)
      -- cancellation cleanup also stops a pending remote-ui request
      local cancelled = pv:cmdline(nil).fn({ serverlist_entry(addr) }, 24, 80)
      eq(type(cancelled) == "table" and type(cancelled.cleanup), "function")
      cancelled.cleanup()
      vim.wait(200, function() return false end, 50)
      eq(vim.fn.glob(shot .. "-*", false, true), {})
      -- failed requests clean up the freshly created dump directory too
      local failed = pv:cmdline(nil).fn({ serverlist_entry("/no/such/fzf-lua.sock") }, 24, 80)
      eq(type(failed), "string")
      eq(vim.fn.glob(shot .. "-*", false, true), {})
      for _, dir in ipairs(vim.fn.glob(shot .. "*", false, true)) do
        vim.fn.delete(dir, "rf")
      end
    end)
  end)

  it("cleans up request directory when screenshot creation raises", function()
    local previewer = require("fzf-lua.previewer.fzf")
    local shot = vim.fn.tempname()
    local pv = previewer.nvim_server({}, { _screenshot = shot })
    local orig_writefile = vim.fn.writefile
    local orig_rpcexec_timed = utils.rpcexec_timed
    vim.fn.writefile = function() error("writefile boom") end
    utils.rpcexec_timed = function()
      return true, {}
    end
    local ok, res = pcall(function()
      return pv:cmdline(nil).fn({ serverlist_entry("/tmp/fzf-lua-test.sock") }, 24, 80)
    end)
    vim.fn.writefile = orig_writefile
    utils.rpcexec_timed = orig_rpcexec_timed
    assert(ok, res)
    eq(type(res), "string")
    local plain = res:gsub("%^", "")
    eq(plain:find("make_screenshot failed with error:", 1, true) ~= nil, true)
    eq(plain:find("writefile boom", 1, true) ~= nil, true)
    eq(vim.fn.glob(shot .. "-*", false, true), {})
  end)
end)

describe("vterm preview cleanup", function()
  local Vterm = require("fzf-lua.previewer.builtin").vterm

  local function make_previewer(cmd, cleanup)
    local pv = Vterm({}, {}, {
      cmdline = function()
        return {
          type = "cmd",
          fn = function() return { cmd = cmd, cleanup = cleanup } end,
        }
      end,
    })
    ---@diagnostic disable-next-line: missing-fields, assign-type-mismatch
    pv.win = { layout = { preview = { height = 10, width = 80 } } }
    pv.preview_buf_post = function() end
    pv.set_preview_buf = function() end
    return pv
  end

  it("runs cmd cleanup on completion", function()
    local calls = 0
    local pv = make_previewer(
      { vim.v.progpath, "--headless", "-u", "NONE", "-c", "qa!" }, function() calls = calls + 1 end
    )
    local buf = vim.api.nvim_create_buf(false, true)
    local entry = pv:parse_entry("entry")
    eq(type(entry.cleanup), "function")
    pv._last_entry = "entry"
    pv:_populate_cmd_preview(buf, entry, "entry")
    assert(wait_until(function() return calls == 1 end, 5000), "cleanup was not called")
    pv:_stop_preview_job()
    eq(calls, 1)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("runs cmd cleanup when a parsed entry is discarded", function()
    local calls = 0
    local pv = make_previewer(
      { vim.v.progpath, "--headless", "-u", "NONE", "-c", "qa!" }, function() calls = calls + 1 end
    )
    local checks = 0
    pv.win = {
      ---@diagnostic disable-next-line: missing-fields, assign-type-mismatch
      layout = { preview = { height = 10, width = 80 } },
      validate_preview = function()
        checks = checks + 1
        return checks == 1
      end,
    }
    coroutine.wrap(function() pv:populate_preview_buf("entry") end)()
    eq(calls, 1)
  end)

  it("cleans up when the picker closes during screenshot creation", function()
    local calls = 0
    local pv
    pv = Vterm({}, {}, {
      cmdline = function()
        return {
          type = "cmd",
          fn = function()
            pv.win.validate_preview = function() return false end
            return {
              cmd = { vim.v.progpath, "--headless", "-u", "NONE", "-c", "qa!" },
              cleanup = function() calls = calls + 1 end,
            }
          end,
        }
      end,
    })
    ---@diagnostic disable-next-line: missing-fields, assign-type-mismatch
    pv.win = {
      layout = { preview = { height = 10, width = 80 } },
      validate_preview = function() return true end,
    }
    coroutine.wrap(function() pv:populate_preview_buf("entry") end)()
    eq(calls, 1)
  end)

  it("does not overwrite a newer preview started during parse_entry", function()
    local calls = 0
    local pv = make_previewer(
      { vim.v.progpath, "--headless", "-u", "NONE", "-c", "qa!" }, function() end
    )
    pv.win = {
      layout = { preview = { height = 10, width = 80 } },
      validate_preview = function() return true end,
    }
    function pv:parse_entry(_)
      self._last_entry = "newer"
      return { cleanup = function() calls = calls + 1 end }
    end
    local ret = coroutine.wrap(function() return pv:populate_preview_buf("older") end)()
    eq(ret, false)
    eq(pv._last_entry, "newer")
    eq(calls, 1)
  end)

  it("runs cmd cleanup when preview buffer is deleted before exit", function()
    local calls = 0
    local pv = make_previewer(
      { vim.v.progpath, "--headless", "-u", "NONE", "-c", "sleep 200m", "-c", "qa!" },
      function() calls = calls + 1 end
    )
    local buf = vim.api.nvim_create_buf(false, true)
    local entry = pv:parse_entry("entry")
    pv._last_entry = "entry"
    pv:_populate_cmd_preview(buf, entry, "entry")
    vim.api.nvim_buf_delete(buf, { force = true })
    assert(wait_until(function() return calls == 1 end, 5000), "cleanup was not called")
    pv:_stop_preview_job()
    eq(calls, 1)
  end)

  it("runs cmd cleanup on cancellation", function()
    local calls = 0
    local pv = make_previewer(
      { vim.v.progpath, "--headless", "-u", "NONE", "-c", "sleep 10", "-c", "qa!" },
      function() calls = calls + 1 end
    )
    local buf = vim.api.nvim_create_buf(false, true)
    local entry = pv:parse_entry("entry")
    pv._last_entry = "entry"
    pv:_populate_cmd_preview(buf, entry, "entry")
    pv:_stop_preview_job()
    eq(calls, 1)
    vim.wait(100, function() return false end, 50)
    eq(calls, 1)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe("serverlist actions", function()
  -- capture user-visible messages instead of echoing them (keeps CI logs
  -- clean); restored after each case
  local notes, orig_notify ---@type table?, function?
  local function capture_on()
    orig_notify = utils.notify
    notes = {}
    utils.notify = function(lvl, ...)
      local ok, msg = pcall(string.format, ...)
      notes[#notes + 1] = { lvl = lvl, msg = ok and msg or tostring(select(1, ...)) }
    end
  end
  local function capture_off()
    utils.notify = orig_notify
  end
  local function noted(pat)
    for _, n in ipairs(assert(notes)) do
      if n.msg:match(pat) then return n end
    end
  end
  -- run with notifications captured; always restore, so a failing case
  -- can't leak the stub into later specs sharing this process
  local function with_notes(fn)
    capture_on()
    local ok, err = pcall(fn)
    capture_off()
    if not ok then error(err) end
  end
  -- swap `utils.rpcexec_timed`/`utils.server_probe` for the duration of fn,
  -- always restoring: a failing case must not leak stubs into later specs
  ---@param rpcexec fun(addr: string, method: string, ...: any): boolean, any
  ---@param probe fun(addr: string): boolean, any
  local function with_stubs(rpcexec, probe, fn)
    local orig_rpcexec, orig_probe = utils.rpcexec_timed, utils.server_probe
    utils.rpcexec_timed, utils.server_probe = rpcexec, probe
    local ok, err = pcall(fn)
    utils.rpcexec_timed, utils.server_probe = orig_rpcexec, orig_probe
    if not ok then error(err) end
  end
  it("kill terminates a live sibling, tolerates stale entries", function()
    with_notes(function()
      with_sibling(nil, nil, function(_, addr)
        actions.serverlist_kill({ serverlist_entry(addr) })
        assert(
          wait_until(function() return not utils.server_probe(addr) end, 15000),
          "sibling survived kill: " .. addr
        )
        assert(noted("Killed 1 server"), "missing kill confirmation")
        -- stale entries must not raise (previously a silent assert)
        eq(pcall(actions.serverlist_kill, { serverlist_entry(addr) }), true)
        assert(noted("already exited"), "missing already-exited note")
      end)
      -- empty selection must warn loudly instead of silently no-op
      eq(pcall(actions.serverlist_kill, {}), true)
      assert(noted("no selection"), "missing no-selection warning")
      -- unparseable entries must reach the callback as noaddr (vim.iter
      -- :map() would drop nils and hide them)
      eq(pcall(actions.serverlist_kill, { "garbage-without-delimiter" }), true)
      assert(noted("no server address"), "missing noaddr warning")
    end)
  end)
  it("kill reports mixed outcomes on both sides", function()
    with_notes(function()
      with_sibling(nil, nil, function(_, addr)
        local stale = utils.__IS_WINDOWS and [[\\.\pipe\nvim-srv-test-stale]]
          or (vim.fn.tempname() .. "-nvim-srv-test-stale.sock")
        actions.serverlist_kill({ serverlist_entry(addr), serverlist_entry(stale) })
        assert(
          wait_until(function() return not utils.server_probe(addr) end, 15000),
          "sibling survived kill: " .. addr
        )
        assert(noted("Killed 1 server"), "missing kill confirmation in mixed run")
        assert(noted("already exited"), "missing already-exited note in mixed run")
      end)
    end)
  end)
  -- after a `qa!` timeout, only channel-gone evidence proves the exit: a
  -- probe that merely times out shows the peer is reachable but unresponsive
  it("kill treats an unresponsive probe as a failure, not an exit", function()
    with_notes(function()
      local addr = utils.__IS_WINDOWS and [[\\.\pipe\nvim-srv-test-hung]]
        or (vim.fn.tempname() .. "-nvim-srv-test-hung.sock")
      with_stubs(function()
        return false, "Timeout"
      end,
        function()
          return false, "Timeout"
        end, function()
          actions.serverlist_kill({ serverlist_entry(addr) })
          assert(noted("kill failed"), "probe timeout must remain a kill failure")
          assert(not noted("Killed"), "unconfirmed exit must not report killed")
          assert(not noted("already exited"), "timeout must not report as exited")
        end)
    end)
  end)
  it("kill counts a probe channel closed by the peer as an exit", function()
    with_notes(function()
      local addr = utils.__IS_WINDOWS and [[\\.\pipe\nvim-srv-test-died]]
        or (vim.fn.tempname() .. "-nvim-srv-test-died.sock")
      -- the peer accepted the probe and died while the request was in
      -- flight: the lost `qa!` response is confirmed as an exit
      with_stubs(function()
        return false, "Timeout"
      end,
        function()
          return false, "ch 7 was closed by the peer"
        end, function()
          actions.serverlist_kill({ serverlist_entry(addr) })
          assert(noted("Killed 1 server"), "probe-confirmed exit must count as killed")
          assert(not noted("kill failed"), "probe-confirmed exit must not fail")
        end)
    end)
  end)
  it("kill counts a probe with no listener as an exit", function()
    with_notes(function()
      local addr = utils.__IS_WINDOWS and [[\\.\pipe\nvim-srv-test-gone]]
        or (vim.fn.tempname() .. "-nvim-srv-test-gone.sock")
      -- `sockconnect` failing means nothing listens at the address anymore
      with_stubs(function()
        return false, "Timeout"
      end,
        function()
          return false, "Invalid channel"
        end, function()
          actions.serverlist_kill({ serverlist_entry(addr) })
          assert(noted("Killed 1 server"), "dead socket must count as killed")
          assert(not noted("kill failed"), "dead socket must not fail")
        end)
    end)
  end)
  it("connect guards unreachable and self targets", function()
    with_notes(function()
      local stale = utils.__IS_WINDOWS and [[\\.\pipe\nvim-srv-test-stale]]
        or (vim.fn.tempname() .. "-nvim-srv-test-stale.sock")
      -- must not throw (and must not detach our UI into the void)
      eq(pcall(actions.serverlist_connect, { serverlist_entry(stale) }), true)
      assert(noted("unreachable"), "missing unreachable warning")
      eq(pcall(actions.serverlist_connect, {}), true)
      -- self-connect is a no-op (never `:detach` ourselves)
      local self_entry = serverlist_entry(vim.v.servername)
      eq(pcall(actions.serverlist_connect, { self_entry }), true)
      assert(noted("Already attached"), "missing already-attached note")
    end)
  end)
end)
