-- TESTS/startup_profile_late_spec.lua -- `:RA startup profile` takes seconds. Its float takes the focus only from who
-- is still where it was asked for; else it opens all the same, without the focus.

return function(H)
  local api = vim.api
  local float = require("runtime-analysis.ui.float")
  local profile = require("runtime-analysis.startup.profile")
  require("runtime-analysis").setup({})
  local real = {
    show = float.show,
    run = profile.run,
    lines = profile.lines,
    notify = vim.notify,
    get_mode = api.nvim_get_mode,
  }

  local answer, shown
  local said = {}
  vim.cmd("silent! only!")
  local asked, asked_buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  vim.cmd("new")
  local other = api.nvim_get_current_win()

  ---Ask in one window, let the runs end after `interlude`.
  local function profile_with(interlude)
    api.nvim_set_current_win(asked)
    shown, answer, said = nil, nil, {}
    vim.cmd("RA startup profile 1")
    interlude()
    assert(answer, "no run was started")({ runs = 1, entries = {} })
    return assert(shown, "nothing was shown")
  end
  local function told()
    return table.concat(said, "\n"):find("without the focus", 1, true) ~= nil
  end

  local passed, err = pcall(function()
    profile.lines = function()
      return { "head" }
    end
    profile.run = function(_, cb)
      answer = cb
    end
    float.show = function(_, _, opts)
      shown = opts
    end
    vim.notify = function(msg)
      said[#said + 1] = msg
    end

    H.eq(profile_with(function() end).enter, true, "who waited gets the focus")
    H.eq(told(), false, "and no word about it")

    local opts = profile_with(function()
      api.nvim_set_current_win(other)
    end)
    H.eq(opts.enter, false, "who went to another window keeps the focus")
    H.eq(told(), true, "and is told how to get to the float")

    opts = profile_with(function()
      api.nvim_win_set_buf(asked, api.nvim_create_buf(false, true))
    end)
    H.eq(opts.enter, false, "so does who opened another buffer")
    api.nvim_win_set_buf(asked, asked_buf)

    opts = profile_with(function()
      api.nvim_get_mode = function()
        return { mode = "i", blocking = false }
      end
    end)
    api.nvim_get_mode = real.get_mode
    H.eq(opts.enter, false, "and who is typing")

    -- the float hands it on to the kit
    float.show = real.show
    local kit, keys = package.loaded["ui.kit"], package.loaded["ui.kit.viewer_keys"]
    local got
    package.loaded["ui.kit"] = {
      viewer = function(o)
        got = o
      end,
    }
    package.loaded["ui.kit.viewer_keys"] = {}
    float.show({ "a" }, "Report", { enter = false })
    package.loaded["ui.kit"], package.loaded["ui.kit.viewer_keys"] = kit, keys
    H.eq(got.enter, false, "the viewer is opened without the focus")
  end)

  api.nvim_get_mode = real.get_mode
  float.show, profile.run, profile.lines, vim.notify = real.show, real.run, real.lines, real.notify
  api.nvim_set_current_win(asked)
  vim.cmd("silent! only!")
  assert(passed, err)
end
