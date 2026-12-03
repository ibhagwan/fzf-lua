---@diagnostic disable: unused-local, unused-function, unused
local MiniTest = require("mini.test")
local helpers = require("fzf-lua.test.helpers")
local child = helpers.new_child_neovim()
local eq = helpers.expect.equality
local new_set = MiniTest.new_set

-- fmt: off
---@format disable-next
local reload = function(config) child.unload(); child.setup(config) end
local sleep = function(ms) helpers.sleep(ms, child) end
local exec_lua = child.lua
--stylua: ignore end
-- fmt: on

local T = helpers.new_set_with_child(child)

T["actions"] = new_set({ n_retry = not helpers.IS_LINUX() and 5 or nil })

T["actions"]["ui don't freeze on error"] = function()
  helpers.SKIP_IF_NOT_NIGHTLY()
  helpers.SKIP_IF_WIN()
  -- reload({ "hide" })
  local screen_opts = { start_line = 1, end_line = 10, ignore_text = { 28 } }
  -- fix flaky hit enter prompt on windows
  -- TODO: but enable ui2 have other werid flaky
  -- exec_lua([[
  --   local extui = vim.F.npcall(require, 'vim._core.ui2') or vim.F.npcall(require, 'vim._extui')
  --   if extui then extui.enable({}) end
  -- ]])
  exec_lua(
    [[FzfLua.fzf_exec({ "aaa", "bbb" }, {
      actions = { enter = { fn = error, exec_silent = true } },
    })]]
  )
  child.wait_until(function() return child.lua_get([[_G._fzf_load_called]]) == true end)
  child.type_keys("<cr>")
  child.type_keys("ui should not freeze on action error")
  vim.uv.sleep(100 * (not helpers.IS_LINUX() and 5 or 1))
  child.expect_screen_lines(screen_opts)

  exec_lua(
    [[FzfLua.fzf_exec(function(cb) cb(1) cb(2) error("err") end, {
      fzf_opts = { ['--no-info'] = true, ['--info'] = false },
    })]]
  )
  child.wait_until(function() return child.lua_get([[_G._fzf_load_called]]) == true end)
  child.type_keys("ui should not freeze on content error")
  vim.uv.sleep(100 * (not helpers.IS_LINUX() and 5 or 1))
  child.expect_screen_lines(screen_opts)
  child.v.errmsg = ""
end

T["actions"]["reload"] = new_set({
  parametrize = { { "fzf_live" }, { "fzf_exec" } },
},
  {
    function(api)
      local screen_opts = { ignore_text = { 28 } }
      helpers.FzfLua[api](child, api == "fzf_exec"
        and function(cb)
          local fzf_reload = _G._fzf_reload ---@type any
          ---@diagnostic disable-next-line: undefined-field
          if _G._fzf_lua_server then ---@diagnostic disable-next-line: undefined-field
            local chan_id = vim.fn.sockconnect("pipe", _G._fzf_lua_server, { rpc = true })
            fzf_reload = vim.rpcrequest(
              chan_id, "nvim_exec_lua", [[return _G.__fzf_lua_server]], {}
            )
            vim.fn.chanclose(chan_id)
          end
          cb(fzf_reload and "reloaded" or "unreloaded")
          cb(nil)
        end
        or function()
          local fzf_reload = _G._fzf_reload ---@type any
          ---@diagnostic disable-next-line: undefined-field
          if _G._fzf_lua_server then ---@diagnostic disable-next-line: undefined-field
            local chan_id = vim.fn.sockconnect("pipe", _G._fzf_lua_server, { rpc = true })
            fzf_reload = vim.rpcrequest(
              chan_id, "nvim_exec_lua", [[return _G.__fzf_lua_server]], {}
            )
            vim.fn.chanclose(chan_id)
          end
          return { fzf_reload and "reloaded" or "unreloaded" }
        end, {
        __no_abort = true,
        __expect_lines = true,
        __screen_opts = screen_opts,
        __after_open = function()
          if helpers.IS_WIN() then vim.uv.sleep(250) end
          child.type_keys("<c-a>")
          if helpers.IS_WIN() then vim.uv.sleep(250) end
          child.wait_until(function() return child.lua_get([[_G._fzf_reload]]) == true end)
        end,
        actions = {
          ["ctrl-a"] = { fn = function() _G._fzf_reload = true end, reload = true },
        },
      })
    end,
  })

T["actions"]["vimcmd"] = new_set({
  parametrize = {
    { "drop" },
    { "file_edit" },
    { "file_split" },
    { "file_vsplit" },
    { "file_tabedit" },
    { "file_open_in_background" },
  },
},
  {
    function(action)
      -- store mini.test float so we can return to it when
      -- testing in main instance
      local win = vim.api.nvim_get_current_win()
      local ctx = function()
        return {
          buf = child.api.nvim_get_current_buf(),
          win = child.api.nvim_get_current_win(),
          tab = child.api.nvim_get_current_tabpage(),
          name = vim.fs.basename(child.api.nvim_buf_get_name(0)),
        }
      end
      local actions = {
        ["ctrl-a"] = function(...)
          _G._fzf_info = FzfLua.get_info()
          if action == "drop" then return require("fzf-lua.actions").vimcmd_entry("drop", ...) end
          return require("fzf-lua.actions")[action](...)
        end,
      }

      helpers.FzfLua.files(child, {
        __abort_key = "<c-a>",
        __expect_lines = false,
        __after_open = function()
          if helpers.IS_WIN() then vim.uv.sleep(250) end
        end,
        query = "LICENSE$",
        actions = actions,
      })
      local _ctx = ctx()
      if action ~= "file_open_in_background" then
        eq({ "LICENSE", 1 }, { _ctx.name, child.fn.line(".") })
      end
      eq("files", exec_lua([[return _G._fzf_info.cmd]]))

      -- work with line number
      vim.cmd.tabnew()
      -- ignore tabline
      local screen_opts = {
        -- windows / -> \
      -- windows tabline is cmd.exe
        ignore_text = helpers.IS_WIN() and { 1, 3, 4, 24, 28 } or { 24, 28 },
        normalize_paths = helpers.IS_WIN(),
      }
      child.o.tabline = "%{%nvim_list_tabpages()->len()%} %{%expand('%:t')%}"
      helpers.FzfLua.live_grep(child, {
        __screen_opts = screen_opts,
        __abort_key = "<c-a>",
        __expect_lines = true,
        __after_open = function()
          child.wait_until(function() return child.lua_get([[_G._fzf_load_called]]) == true end)
          -- Wait for previewer to load the LICENSE file entry and title to render
          child.wait_until(function()
            local entry = child.lua_get([[FzfLua.utils.fzf_winobj()._previewer.last_entry]])
            return entry ~= vim.NIL and entry:match("LICENSE") ~= nil
          end)
          vim.uv.sleep(100) -- Allow async title update to render
          if helpers.IS_WIN() then vim.uv.sleep(250) end
        end,
        no_esc = true,
        search = [[Copyright \(c\) -- LICENSE]],
        actions = actions,
      })
      if action == "drop" then eq(_ctx, ctx()) end
      if action ~= "file_open_in_background" then
        eq({ "LICENSE", 3 }, { _ctx.name, child.fn.line(".") })
      end
      eq("live_grep", exec_lua([[return _G._fzf_info.cmd]]))
      -- close tab and return to mini.test float
      vim.api.nvim_buf_delete(0, { force = true })
      vim.api.nvim_set_current_win(win)
    end,
  })

T["actions"]["buflisted #2561"] = function()
  child.cmd("edit LICENSE")
  child.bo.buflisted = false
  child.cmd("enew")
  helpers.FzfLua.files(child, {
    __abort_key = "<cr>",
    __expect_lines = false,
    __after_open = function()
      if helpers.IS_WIN() then vim.uv.sleep(250) end
    end,
    query = "LICENSE$",
  })
  eq(true, child.bo.buflisted)
end

T["actions"]["toggle_cwd_only flips cwd_only and re-calls the picker"] = function()
  exec_lua(
    [[
    local actions = require("fzf-lua.actions")
    _G._toggled = nil
    local opts = {
      cwd_only = false,
      __call_opts = {},
      __call_fn = function(o) _G._toggled = o end,
    }
    actions.toggle_cwd_only(nil, opts)
    assert(_G._toggled ~= nil, "toggle_cwd_only did not call __call_fn")
    assert(_G._toggled.cwd_only == true, "cwd_only was not toggled on")
    assert(_G._toggled.resume == true, "toggle should resume the picker")
    _G._toggled = nil
    local opts2 = {
      cwd_only = true,
      __call_opts = {},
      __call_fn = function(o) _G._toggled = o end,
    }
    actions.toggle_cwd_only(nil, opts2)
    assert(_G._toggled ~= nil, "toggle_cwd_only did not call __call_fn")
    assert(_G._toggled.cwd_only == false, "cwd_only was not toggled off")
  ]]
  )
end

T["actions"]["toggle_cwd_only has a header label reflecting the state"] = function()
  local labels = exec_lua(
    [[
    local actions = require("fzf-lua.actions")
    local def = require("fzf-lua.core").ACTION_DEFINITIONS[actions.toggle_cwd_only]
    assert(type(def) == "table" and type(def[1]) == "function", "missing ACTION_DEFINITIONS label")
    return def[1]({ cwd_only = true }) .. "|" .. def[1]({ cwd_only = false, cwd = "/tmp/x" })
  ]]
  )
  eq("Show all files|Filter " .. FzfLua.utils.ansi_codes.blue("/tmp/x"), labels)
end

T["actions"]["toggle_cwd_only follows cwd_only with cwd_header across toggles"] = function()
  exec_lua(
    [[
    local actions = require("fzf-lua.actions")
    local config = require("fzf-lua.config")
    _G._toggled = nil
    local opts = {
      cwd_only = false,
      __call_opts = {},
      __call_fn = function(o) _G._toggled = o end,
    }
    -- first toggle on: cwd_header should become true
    actions.toggle_cwd_only(nil, opts)
    assert(_G._toggled.cwd_only == true, "cwd_only not toggled on")
    assert(_G._toggled.cwd_header == true, "cwd_header should follow cwd_only on")
    -- the real picker re-calls the provider with the action's opts, which go
    -- through normalize_opts (resume path) before the next toggle sees them;
    -- toggle_opt's table has no nested __call_opts, normalize_opts recreates it
    local o1 = config.normalize_opts(_G._toggled, "oldfiles")
    assert(o1.cwd_only == true and o1.cwd_header == true, "state lost across normalize")
    assert(o1.__call_opts.cwd_header == true, "cwd_header lost in __call_opts across normalize")
    assert(o1.__call_opts.__cwd_header_explicit == false, "explicit flag lost across normalize")
    -- second toggle off through the same boundary: cwd_header false again
    o1.__call_fn = function(o) _G._toggled2 = o end
    actions.toggle_cwd_only(nil, o1)
    assert(_G._toggled2.cwd_only == false, "cwd_only not toggled off")
    assert(_G._toggled2.cwd_header == false, "cwd_header should follow cwd_only off")
  ]]
  )
end

T["actions"]["toggle_cwd_only never overrides an explicit cwd_header"] = function()
  exec_lua(
    [[
    local actions = require("fzf-lua.actions")
    local config = require("fzf-lua.config")
    _G._toggled = nil
    -- `:FzfLua oldfiles cwd_header=false` -> cwd_header=false in __call_opts
    local opts = {
      cwd_only = false,
      __call_opts = { cwd_header = false },
      __call_fn = function(o) _G._toggled = o end,
    }
    actions.toggle_cwd_only(nil, opts)
    assert(_G._toggled.cwd_only == true, "cwd_only not toggled on")
    assert(_G._toggled.cwd_header == false, "explicit cwd_header=false was overridden")
    -- go through the normalize boundary the real picker uses on re-call
    local o1 = config.normalize_opts(_G._toggled, "oldfiles")
    assert(o1.cwd_header == false, "explicit cwd_header=false lost after normalize")
    assert(o1.__call_opts.cwd_header == false, "explicit cwd_header lost in __call_opts")
    assert(o1.__call_opts.__cwd_header_explicit == true, "explicit flag not retained")
    -- toggle back off through the boundary: still not overridden
    o1.__call_fn = function(o) _G._toggled2 = o end
    actions.toggle_cwd_only(nil, o1)
    assert(_G._toggled2.cwd_only == false, "cwd_only not toggled off")
    assert(_G._toggled2.cwd_header == false, "explicit cwd_header=false overridden on 2nd toggle")
    -- explicit cwd_header=true wins as well
    _G._toggled3 = nil
    local opts3 = {
      cwd_only = true,
      __call_opts = { cwd_header = true },
      __call_fn = function(o) _G._toggled3 = o end,
    }
    actions.toggle_cwd_only(nil, opts3)
    assert(_G._toggled3.cwd_header == true, "explicit cwd_header=true was overridden")
  ]]
  )
end

T["actions"]["cwd header is hidden with cwd_only + cwd_header=false"] = function()
  local res = exec_lua(
    [[
    local config = require("fzf-lua.config")
    local core = require("fzf-lua.core")
    local function header(o)
      local opts = config.normalize_opts(o, "oldfiles")
      core.set_header(opts)
      return opts.fzf_opts["--header"] or ""
    end
    return header({ cwd_only = true, cwd_header = false }) .. "\n@@\n" .. header({ cwd_only = true, cwd_header = true })
  ]]
  )
  local off, on = res:match("^(.-)\n@@\n(.*)$")
  eq(nil, off:match("cwd: "))
  assert(on:match("cwd: "), "cwd header missing with cwd_header=true: " .. on)
end

T["actions"]["oldfiles binds ctrl-g to toggle_cwd_only by default"] = function()
  local bound = exec_lua(
    [[
    require("fzf-lua").setup({ "default" })
    local actions = require("fzf-lua.actions")
    -- declared binding in the defaults: array-style, [1] is the action fn,
    -- reuse = true keeps the picker window open across the toggle
    local defaults = require("fzf-lua.defaults").defaults
    local a = defaults.oldfiles.actions and defaults.oldfiles.actions["ctrl-g"]
    if type(a) ~= "table" then return "no-table" end
    if a[1] ~= actions.toggle_cwd_only then return "bad-[1]" end
    if a.reuse ~= true then return "bad-reuse" end
    -- normalized picker opts resolve it to { fn = ..., reuse = true }
    local config = require("fzf-lua.config")
    local opts = config.normalize_opts({}, "oldfiles")
    local n = opts.actions and opts.actions["ctrl-g"]
    if type(n) == "table" and n.fn == actions.toggle_cwd_only and n.reuse == true then return "ok" end
    return "bad-normalized"
  ]]
  )
  eq("ok", bound)
end

return T
