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
  end)

  loaded.snapshot, vim.notify = real_snapshot, real_notify
  if not passed then
    error(err, 0)
  end
end
