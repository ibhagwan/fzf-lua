---@diagnostic disable: unused-local, unused-function, unused
local MiniTest = require("mini.test")
local helpers = require("fzf-lua.test.helpers")
local child = helpers.new_child_neovim()
local eq = helpers.expect.equality
local new_set = MiniTest.new_set
local exec_lua = child.lua

-- Helpers with child processes
-- fmt: off
--stylua: ignore start
---@format disable-next
local reload = function(config) child.unload(); child.setup(config) end
local set_cursor = function(...) return child.set_cursor(...) end
local get_cursor = function(...) return child.get_cursor(...) end
local set_lines = function(...) return child.set_lines(...) end
local get_lines = function(...) return child.get_lines(...) end
local type_keys = function(...) return child.type_keys(...) end
local sleep = function(ms) helpers.sleep(ms, child) end
--stylua: ignore end
-- fmt: on

local T = helpers.new_set_with_child(child)

T["files"] = new_set({ n_retry = not helpers.IS_LINUX() and 5 or nil })

T["files"]["close|abort"] = new_set({ parametrize = { { "<esc>" }, { "<c-c>" } } }, {
  function(key)
    -- sort produces different output on Windows, ignore the mismatch
    helpers.FzfLua.files(child, {
      __abort_key = key,
      __expect_lines = true,
      debug = 1,
      hidden = false,
      previewer = false,
      cwd_prompt = false,
      multiprocess = true,
      cmd = "rg --files --sort=path -g !tests/**",
    })
  end,
})

T["files"]["multiprocess"] = new_set({ parametrize = { { false }, { true } } }, {
  function(multiprocess)
    helpers.FzfLua.files(child, {
      __expect_lines = true,
      __postprocess_wait = true,
      debug = 1,
      hidden = false,
      previewer = false,
      cwd_prompt = false,
      multiprocess = multiprocess,
      -- Test file_ignore_patterns instead of rg filter
      file_ignore_patterns = { "^tests" },
      cmd = "rg --files --sort=path",
      -- cmd = "rg --files --sort=path -g !tests/**",
    })
  end,
})

T["files"]["previewer"] = new_set({ parametrize = { { false }, { true } } })

T["files"]["previewer"]["builtin"] = new_set({ parametrize = { { "ci" }, { "builtin" } } }, {
  function(icons, previewer)
    if icons then
      ---@diagnostic disable-next-line: param-type-mismatch
      local path = vim.fs.joinpath(vim.fn.stdpath("data"), "lazy", "mini.nvim")
      if not vim.uv.fs_stat(path) then
        path = vim.fs.joinpath("deps", "mini.nvim")
      end
      exec_lua("vim.opt.runtimepath:append(...)", { path })
      exec_lua([[require("mini.icons").setup({})]])
    end
    helpers.FzfLua.files(child, {
      __expect_lines = true,
      __screen_opts = helpers.IS_WIN()
          -- Ignore debug command due to ^! escape sequence on Win
          and { ignore_text = { 6, 28 }, normalize_paths = true }
        or nil,
      debug = 1,
      hidden = false,
      file_icons = icons,
      cwd_prompt = false,
      multiprocess = true,
      cmd = "rg --files --sort=path -g !tests/**",
      winopts = { preview = { scrollbar = false } },
      previewer = previewer == "builtin" and "builtin"
        or function() return require("fzf-lua.test.previewer").builtin end,
      __after_open = function()
        -- Verify previewer "last_entry" was set
        child.type_keys("<c-j>")
        child.wait_until(function()
          return exec_lua([[return FzfLua.utils.fzf_winobj()._previewer.last_entry]])
            == (icons and " LICENSE" or "LICENSE")
        end)
      end,
    })
  end,
})

T["files"]["diff preview sets its filetype before notifying FileType"] = function()
  local patch = exec_lua(
    [[
    _G._diff_preview_filetypes = {}
    vim.api.nvim_create_autocmd("FileType", {
      pattern = "diff",
      callback = function(args)
        table.insert(_G._diff_preview_filetypes, vim.bo[args.buf].filetype)
      end,
    })
    local path = vim.fn.tempname() .. ".patch"
    assert(vim.fn.writefile({}, path) == 0)
    return path
  ]]
  )
  helpers.FzfLua.fzf_exec(child, { patch }, {
    previewer = "builtin",
    __expect_lines = false,
    __after_open = function()
      child.wait_until(function() return child.lua_get([[#_G._diff_preview_filetypes]]) > 0 end)
      eq(child.lua_get([[_G._diff_preview_filetypes]]), { "diff" })
    end,
  })
end

T["files"]["icons"] = new_set({ parametrize = { { "devicons" }, { "mini" } } })

T["files"]["icons"]["defaults"] = new_set({ parametrize = { { "+attrs" }, { "-attrs" } } }, {
  function(icons, attrs)
    attrs = attrs == "+attrs" and true or false
    if attrs then helpers.SKIP_IF_WIN() end
    local plugin = icons == "mini" and "mini.nvim" or "nvim-web-devicons"
    ---@diagnostic disable-next-line: param-type-mismatch
    local path = vim.fs.joinpath(vim.fn.stdpath("data"), "lazy", plugin)
    if not vim.uv.fs_stat(path) then
      path = vim.fs.abspath(vim.fs.joinpath("deps", plugin))
    end
    exec_lua("vim.opt.runtimepath:append(...)", { path })
    exec_lua(([[require("%s").setup({})]]):format(icons == "mini" and "mini.icons" or plugin))
    helpers.FzfLua.files(child, {
      __expect_lines = not attrs or nil,
      fzf_opts = { ["--color"] = "gutter:reverse:bright-black" },
      hidden = false,
      previewer = false,
      cwd_prompt = false,
      file_icons = icons,
      -- Test file_ignore_patterns instead of rg filter
      file_ignore_patterns = { "^tests" },
      cmd = "rg --files --sort=path",
      -- cmd = "rg --files --sort=path -g !tests/**",
    })
  end,
})

T["files"]["executable"] = new_set({ parametrize = { { "fd" }, { "rg" }, { "find|dir" } } }, {
  function(exec)
    -- Ignore last "-- TERMINAL --" line and "[DEBUG]" line containing the cmd
    local screen_opts = { ignore_text = { 6, 28 }, normalize_paths = helpers.IS_WIN() }
    local opts, exclude
    if exec == "fd" then
      exclude = "{}"
      opts = {
        fd_opts = "--color=never --type f --type l --exclude .git --exclude tests | sort",
      }
    elseif exec == "rg" then
      exclude = [[{ "fd", "fdfind" }]]
      opts = { rg_opts = '--files -g "!.git" --sort=path -g !tests/**' }
    else
      -- `dir /s/b` emits absolute paths (`<cwd>\file`), the cwd here is
      -- `deps/fzf-lua` so the `findstr` filters can't reproduce the relative
      -- `find` listing of the Linux reference (attribute and symlink
      -- differences change the entry count as well)
      helpers.SKIP_IF_WIN("`dir` output cannot match the linux `find` reference")
      exclude = [[{ "fd", "fdfind", "rg" }]]
      opts = {
        find_opts = [[-type f ! -path '*/.git/*' ! -path '*/doc/tags' ! -path '*/deps/*' ! -path '*/tests/*'| sort]],
        dir_opts = [[/s/b/a:-d | findstr -v "\.git\\" | findstr -v "doc\\tags" | findstr -v "deps" | findstr -v "tests" | sort]],
        strip_cwd_prefix = true,
      }
    end
    -- sort produces different output on Windows, ignore the mismatch
    if exec ~= "rg" and helpers.IS_WIN() then
      for i = 18, 21 do
        table.insert(screen_opts.ignore_text, i)
      end
    end
    exec_lua(
      ([[
      _G._exec = vim.fn.executable
      vim.fn.executable = function(x)
        if vim.tbl_contains(%s, x) then return 0 end
        return _G._exec(x)
      end
    ]]):format(exclude)
    )
    helpers.FzfLua.files(
      child,
      vim.tbl_deep_extend("keep", opts, {
        __expect_lines = true,
        __screen_opts = screen_opts,
        debug = 1,
        previewer = false,
        cwd_prompt = false,
        multiprocess = true, -- force mp for "[DEBUG]" line
      })
    )
  end,
})

T["files"]["preview should work after chdir #1864"] = function()
  -- Ignore last "-- TERMINAL --" line and "[DEBUG]" line containing the cmd
  local screen_opts = { ignore_text = { 6, 28 }, normalize_paths = helpers.IS_WIN() }
  helpers.FzfLua.files(child, {
    __expect_lines = true,
    __screen_opts = screen_opts,
    cmd = "rg --files --sort=path -g !tests/**",
    hidden = false,
    cwd_prompt = false,
    previewer = "builtin",
    winopts = { preview = { hidden = false } },
    __after_open = function()
      exec_lua([[vim.cmd.cd("./tests")]])
      child.type_keys([[<c-n>]])
      sleep(100)
    end,
  })
end

T["files"]["preview resolves frozen cwd after :bcd (#2881)"] = new_set({
  parametrize = {
    { false },
    { true },
  },
},
  {
    function(multiprocess)
      helpers.SKIP_IF_NOT_NIGHTLY("Neovim 0.13 effective cwd with :bcd")
      local root = vim.fn.tempname()
      local sub = vim.fs.joinpath(root, "sub")
      local orig_cwd = exec_lua([[return vim.fn.getcwd(-1, -1)]])
      assert(vim.fn.mkdir(sub, "p") == 1)
      assert(vim.fn.writefile({ "root file" }, vim.fs.joinpath(root, "root.txt")) == 0)
      assert(vim.fn.writefile({ "sub file" }, vim.fs.joinpath(sub, "only_sub.txt")) == 0)
      assert(vim.fn.writefile({ "hidden file" }, vim.fs.joinpath(sub, ".hidden.txt")) == 0)
      local cwd = exec_lua(function(root_, sub_)
        vim.cmd.cd(vim.fn.fnameescape(root_))
        vim.cmd.bcd(vim.fn.fnameescape(sub_))
        return vim.uv.cwd()
      end, { root, sub })

      helpers.FzfLua.files(child, {
        __expect_lines = false,
        multiprocess = multiprocess,
        hidden = false,
        file_icons = false,
        git_icons = false,
        cwd_prompt = false,
        previewer = "builtin",
        rg_opts = "--files --sort=path",
        __after_open = function()
          local expected = vim.fs.joinpath(cwd, "only_sub.txt")
          child.wait_until(function()
            local loaded = exec_lua(
              [[
              local p = FzfLua.utils.fzf_winobj() and FzfLua.utils.fzf_winobj()._previewer
              return p and p.loaded_entry and p.loaded_entry.path or ""
            ]]
            )
            if #loaded == 0 then return false end
            return (vim.uv.fs_realpath(loaded) or loaded)
              == (vim.uv.fs_realpath(expected) or expected)
          end)
          local text = exec_lua(
            [[
            local p = FzfLua.utils.fzf_winobj()._previewer
            local buf = p and p.preview_bufnr
            if not buf or not vim.api.nvim_buf_is_valid(buf) then return "" end
            return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
          ]]
          )
          eq(text:find("sub file", 1, true) ~= nil, true)

          -- Toggle hidden files; the rebuilt picker must retain the frozen cwd
          -- and regenerate entries in that directory.
          child.type_keys("<M-h>")
          child.wait_until(function()
            return exec_lua(
              [[
              local w = FzfLua.utils.fzf_winobj()
              return w and w._o and w._o.hidden == true
            ]]
            )
          end)
          local after_cwd = exec_lua(
            [[
            local w = FzfLua.utils.fzf_winobj()
            return w and w._o and w._o._cwd or ""
          ]]
          )
          eq(vim.uv.fs_realpath(after_cwd) or after_cwd, vim.uv.fs_realpath(cwd) or cwd)
          child.wait_until(function()
            return tostring(child.get_screenshot()):find(".hidden.txt", 1, true) ~= nil
          end)
        end,
      })

      -- Ctrl-G (live_grep -> grep) must also preserve the frozen picker cwd.
      exec_lua(function(sub_)
        vim.cmd.bcd(vim.fn.fnameescape(sub_))
      end, { sub })
      helpers.FzfLua.live_grep(child, {
        __expect_lines = false,
        multiprocess = multiprocess,
        cwd_prompt = false,
        previewer = "builtin",
        search = "sub file",
        __after_open = function()
          local expected = vim.fs.joinpath(cwd, "only_sub.txt")
          local loaded_expected = function()
            local loaded = exec_lua(
              [[
              local p = FzfLua.utils.fzf_winobj() and FzfLua.utils.fzf_winobj()._previewer
              return p and p.loaded_entry and p.loaded_entry.path or ""
            ]]
            )
            if #loaded == 0 then return false end
            return (vim.uv.fs_realpath(loaded) or loaded)
              == (vim.uv.fs_realpath(expected) or expected)
          end
          child.wait_until(loaded_expected)
          child.type_keys("<C-g>")
          child.wait_until(function()
            return exec_lua(
              [[
              local w = FzfLua.utils.fzf_winobj()
              return w and w._o and not w._o.is_live
            ]]
            )
          end)
          local after_cwd = exec_lua(
            [[
            local w = FzfLua.utils.fzf_winobj()
            return w and w._o and w._o._cwd or ""
          ]]
          )
          eq(vim.uv.fs_realpath(after_cwd) or after_cwd, vim.uv.fs_realpath(cwd) or cwd)
          child.wait_until(loaded_expected)
        end,
      })

      exec_lua(function(cwd_)
        vim.cmd("bcd!")
        vim.cmd.cd(vim.fn.fnameescape(cwd_))
      end, { orig_cwd })
      vim.fn.delete(root, "rf")
    end,
  })

T["files"]["ignore_current_file without icons #2788"] = function()
  exec_lua([[vim.cmd.edit("LICENSE")]])
  helpers.FzfLua.files(child, {
    __expect_lines = true,
    __screen_opts = { ignore_text = { 6, 28 } },
    debug = 1,
    hidden = false,
    file_icons = false,
    git_icons = false,
    ignore_current_file = true,
    previewer = false,
    cwd_prompt = false,
    multiprocess = true,
    cmd = "rg --files --sort=path -g !tests/**",
    query = "LICENSE",
  })
end

T["files"]["nop on nothing match"] = function()
  reload({ "hide" })
  local ctx = exec_lua([[return FzfLua.utils.CTX()]])
  for _, key in ipairs({ "<cr>", "<c-t>" }) do
    exec_lua([[FzfLua.files { query = ("%s is nop on nothing match"):format(...) }]], { key })
    child.wait_until(function() return exec_lua([[return _G._fzf_load_called]]) == true end)
    child.type_keys(key)
    child.wait_until(function() return exec_lua([[return _G._fzf_lua_on_create]]) == vim.NIL end)
    eq(ctx, exec_lua([[return FzfLua.utils.CTX()]]))
  end
end

T["files"]["line_query"] = function()
  local opts = {
    __expect_lines = true,
    __abort_key = "<c-t>",
    cmd = "rg --files LICENSE",
    hidden = false,
    cwd_prompt = false,
    previewer = "builtin",
    line_query = true,
    query = "lic es :21",
    __after_open = function() if not helpers.IS_LINUX() then sleep(250) end end,
  }
  helpers.FzfLua.files(child, opts)
  -- child.wait_until(function() return exec_lua([[return _G._fzf_lua_on_create]]) == vim.NIL end)
  eq({ "LICENSE", 21 }, { vim.fs.basename(child.fn.bufname()), child.fn.line(".") })

  child.cmd([[bwipe]])
  eq({ "", 1 }, { vim.fs.basename(child.fn.bufname()), child.fn.line(".") })

  helpers.FzfLua.global(child, opts)
  eq({ "LICENSE", 21 }, { vim.fs.basename(child.fn.bufname()), child.fn.line(".") })
end

return T
