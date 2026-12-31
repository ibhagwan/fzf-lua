---@diagnostic disable: unused-local, unused-function, unused
local MiniTest = require("mini.test")
local helpers = require("fzf-lua.test.helpers")
local child = helpers.new_child_neovim()
local eq = helpers.expect.equality
local new_set = MiniTest.new_set
local exec_lua = child.lua

local repo ---@type string?
local orig_cwd ---@type string?

local T = helpers.new_set_with_child(child, {
  hooks = {
    pre_case = function()
      orig_cwd = child.fn.getcwd()
      repo = exec_lua(
        [[
        local dir = vim.fn.tempname()
        vim.fn.mkdir(dir, "p")
        vim.fn.system({ "git", "init", dir })
        vim.fn.system({ "git", "-C", dir, "config", "user.email", "test@fzf-lua" })
        vim.fn.system({ "git", "-C", dir, "config", "user.name", "fzf-lua test" })
        vim.fn.system({ "git", "-C", dir, "config", "commit.gpgsign", "false" })
        vim.fn.system({ "git", "-C", dir, "config", "gpg.format", "openpgp" })
        local file = dir .. "/tracked.txt"
        local fd = io.open(file, "w")
        fd:write("hello\n")
        fd:close()
        vim.fn.system({ "git", "-C", dir, "add", "tracked.txt" })
        vim.fn.system({ "git", "-C", dir, "commit", "--no-gpg-sign", "-m", "initial" })
        vim.fn.system({ "git", "-C", dir, "checkout", "-q", "-b", "x'`touch${IFS}BRANCH_PWNED`" })
        return dir
      ]]
      )
      child.cmd("cd " .. vim.fn.fnameescape(assert(repo)))
    end,
    post_case = function()
      if repo then
        child.cmd("cd " .. vim.fn.fnameescape(assert(orig_cwd)))
        eq(0, vim.fn.delete(repo, "rf"))
        repo = nil
        orig_cwd = nil
      end
    end,
  },
})

T["git_branches"] = new_set({ n_retry = not helpers.IS_LINUX() and 5 or nil })

T["git_branches"]["preview escapes shell metacharacters in branch names"] = new_set({
  parametrize = {
    { "sh", "git log --oneline -1 {1} && echo PREVIEW_RAN" },
    { "fish", "git log --oneline -1 {1} && echo PREVIEW_RAN" },
    { "sh", 'git log --oneline -1 "{1}" && echo PREVIEW_RAN' },
    { "fish", 'git log --oneline -1 "{1}" && echo PREVIEW_RAN' },
    { "sh", [[git log --oneline -1 '{1}' && echo PREVIEW_RAN]] },
    { "fish", [[git log --oneline -1 '{1}' && echo PREVIEW_RAN]] },
  },
},
  {
    function(shell, preview)
      helpers.SKIP_IF_WIN()
      if shell == "fish" then
        -- Preview commands still run under `sh -c`, so fish-like escaping
        -- must not weaken POSIX shell quoting.
        child.o.shell = "/usr/bin/fish"
      end
      local marker = assert(repo) .. "/BRANCH_PWNED"
      helpers.FzfLua.git_branches(child, {
        preview = preview,
        __no_abort = true,
        __expect_lines = false,
        __after_open = function()
          child.wait_until_screenshot_text_match("PREVIEW_RAN")
          eq(nil, vim.uv.fs_stat(marker))
        end,
      })
      child.type_keys("<c-c>")
      child.wait_until(function()
        return exec_lua([[return _G._fzf_lua_on_create]]) == vim.NIL
      end)
      eq(nil, vim.uv.fs_stat(marker))
    end,
  })

return T
