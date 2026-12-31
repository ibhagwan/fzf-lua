---@diagnostic disable: unused-local
local helpers = require("fzf-lua.test.helpers")
local eq = helpers.expect.equality

local dap_state = {
  sessions = {},
  focused = nil,
  selected = nil,
  frame_focused = false,
}

package.loaded.dap = {
  sessions = function() return dap_state.sessions end,
  session = function() return dap_state.focused end,
  set_session = function(session) dap_state.selected = session end,
  focus_frame = function() dap_state.frame_focused = true end,
}

local provider = require("fzf-lua.providers.dap")
local core = require("fzf-lua.core")
local utils = require("fzf-lua.utils")

local orig_fzf_exec = core.fzf_exec
local orig_info = utils.info

local function run(opts)
  local captured
  local infos = {}
  core.fzf_exec = function(entries, normalized)
    captured = { entries = entries, opts = normalized }
    return "sentinel"
  end
  utils.info = function(msg) infos[#infos + 1] = msg end
  local ret = provider.sessions(opts or {})
  core.fzf_exec = orig_fzf_exec
  utils.info = orig_info
  return ret, captured, infos
end

describe("dap_sessions", function()
  before_each(function()
    dap_state.sessions = {}
    dap_state.focused = nil
    dap_state.selected = nil
    dap_state.frame_focused = false
  end)

  it("lists sessions as a sorted tree and switches the selected session", function()
    local child_a = { id = 11, config = { name = "child A" } }
    local child_b = { id = 12 }
    local root_1 = {
      id = 10,
      config = { name = "root" },
      children = {
        [12] = child_b,
        [11] = child_a,
      },
    }
    local root_2 = { id = 20, config = { name = "second" } }
    dap_state.sessions = { [20] = root_2, [10] = root_1 }
    dap_state.focused = child_a

    local ret, captured = run()
    eq(ret, "sentinel")
    eq(captured.entries, {
      "  10: root",
      "→   11: child A",
      "    12: [unnamed session]",
      "  20: second",
    })
    eq(captured.opts.fzf_opts["--no-multi"], true)

    captured.opts.actions.enter({ captured.entries[2] })
    eq(dap_state.selected, child_a)
    eq(dap_state.frame_focused, false)
  end)

  it("info messages when there are no active sessions", function()
    local ret, captured, infos = run()
    eq(ret, nil)
    eq(captured, nil)
    eq(infos, { "No active DAP session." })
  end)
end)
