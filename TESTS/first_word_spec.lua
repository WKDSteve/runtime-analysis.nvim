-- TESTS/first_word_spec.lua — a name with a blank typed without a backslash must not reach
-- the command as its first word only.
--
-- `:RA loaded snapshot <prefix> before change` used to save the snapshot "before" and so
-- overwrite an existing one of that name. Either the whole name arrives or the command is
-- refused; both are fine. `loaded.snapshot` is a double: nothing is written.

return function(H)
  local eq, ok = H.eq, H.ok

  require("runtime-analysis").setup({})

  local loaded = require("runtime-analysis.loaded")
  local real_snapshot, real_notify = loaded.snapshot, vim.notify
  local names = {}
  loaded.snapshot = function(_, name)
    names[#names + 1] = name
    return name
  end
  vim.notify = function() end

  ---Run an Ex line and return the snapshot names that reached the writer.
  ---A refusal may raise, so the line is run protected.
  ---@param line string
  ---@return string[] received
  ---@return boolean ran
  local function run(line)
    names = {}
    local ran = pcall(vim.cmd, line)
    return names, ran
  end

  local passed, err = pcall(function()
    -- Controls: the command reaches the writer with the name as typed.
    local got, ran = run("RA loaded snapshot rafw.prefix before")
    ok(ran, "first word: a one-word name runs")
    eq(#got, 1, "first word: a one-word name saves once")
    eq(got[1], "before", "first word: a one-word name arrives")

    got, ran = run([[RA loaded snapshot rafw.prefix before\ change]])
    ok(ran, "first word: an escaped blank runs")
    eq(#got, 1, "first word: an escaped blank saves once")
    eq(got[1], "before change", "first word: an escaped blank arrives as one name")

    -- The case: no backslash. Nothing saved, or the whole name saved.
    got = run("RA loaded snapshot rafw.prefix before change")
    ok(#got <= 1, "first word: at most one snapshot is saved")
    if got[1] ~= nil then
      eq(got[1], "before change", "first word: never the first word alone")
    end

    -- Surplus words on routes without a free-text argument: refused, nothing runs.
    local history = require("runtime-analysis.history")
    local startup = require("runtime-analysis.startup")
    local real_clear, real_start = history.clear, startup.start
    local calls = 0
    history.clear = function()
      calls = calls + 1
    end
    startup.start = function()
      calls = calls + 1
      return false
    end
    local checked, check_err = pcall(function()
      run("RA history clear")
      eq(calls, 1, "surplus: the control clears once")
      for _, line in ipairs({ "RA history clear all", "RA startup start now", "RA startup watch 5" }) do
        calls = 0
        run(line)
        eq(calls, 0, "surplus: nothing runs for " .. line)
      end
      calls = 0
      got = run("RA loaded snapshots rafw prefix")
      eq(#got, 0, "surplus: listing with two words saves nothing")
      eq(calls, 0, "surplus: listing with two words runs nothing")
    end)
    history.clear, startup.start = real_clear, real_start
    if not checked then
      error(check_err, 0)
    end
  end)

  loaded.snapshot, vim.notify = real_snapshot, real_notify
  if not passed then
    error(err, 0)
  end
end
