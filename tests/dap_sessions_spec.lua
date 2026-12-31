---@diagnostic disable: unused-local
local helpers = require("fzf-lua.test.helpers")
local eq = helpers.expect.equality

local dap_state = {
  sessions = {},
  focused = nil,
  selected = nil,
  frame_focused = false,
  events = {},
}

package.loaded.dap = {
  sessions = function() return dap_state.sessions end,
  session = function() return dap_state.focused end,
  set_session = function(session)
    dap_state.selected = session
    dap_state.events[#dap_state.events + 1] = "set_session"
  end,
  focus_frame = function()
    dap_state.frame_focused = true
    dap_state.events[#dap_state.events + 1] = "focus_frame"
  end,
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

local function enter(captured, entry)
  local infos = {}
  utils.info = function(msg) infos[#infos + 1] = msg end
  local ok, err = pcall(captured.opts.actions.enter, { entry })
  utils.info = orig_info
  if not ok then error(err) end
  return infos
end

describe("dap_sessions", function()
  before_each(function()
    dap_state.sessions = {}
    dap_state.focused = nil
    dap_state.selected = nil
    dap_state.frame_focused = false
    dap_state.events = {}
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

    enter(captured, captured.entries[2])
    eq(dap_state.selected, child_a)
    eq(dap_state.frame_focused, false)
  end)

  it("focuses the current frame when the selected session has one", function()
    local session = {
      id = 10,
      config = { name = "root" },
      current_frame = { id = 1 },
    }
    dap_state.sessions = { [10] = session }

    local _, captured = run()
    enter(captured, captured.entries[1])
    eq(dap_state.selected, session)
    eq(dap_state.events, { "set_session", "focus_frame" })
  end)

  it("sanitizes newlines in session names", function()
    local session = { id = 10, config = { name = "first\r\nsecond" } }
    dap_state.sessions = { [10] = session }

    local _, captured = run()
    eq(captured.entries, { "  10: first second" })

    enter(captured, captured.entries[1])
    eq(dap_state.selected, session)
  end)

  it("strips ANSI codes from session names so selection matches", function()
    local session = { id = 10, config = { name = "\27[31mred\27[0m" } }
    dap_state.sessions = { [10] = session }

    local _, captured = run()
    eq(captured.entries, { "  10: red" })

    enter(captured, captured.entries[1])
    eq(dap_state.selected, session)
  end)

  it("does not switch to a session closed while the picker was open", function()
    local session = { id = 10, config = { name = "root" } }
    dap_state.sessions = { [10] = session }

    local _, captured = run()
    session.closed = true
    local infos = enter(captured, captured.entries[1])
    eq(dap_state.selected, nil)
    eq(infos, { "DAP session is no longer active." })
  end)

  it("info messages when there are no active sessions", function()
    local ret, captured, infos = run()
    eq(ret, nil)
    eq(captured, nil)
    eq(infos, { "No active DAP session." })
  end)
end)
