-- TESTS/startup_stale_deadline_spec.lua -- the deadline of an earlier stall measurement does not end the next one.

return function(H)
  local ok = H.ok
  local startup = require("runtime-analysis.startup")

  ok(startup.start({ duration_ms = 60, notify = false, log_file = "" }), "first run")
  -- restarted before the first run's deadline, this time without one
  ok(startup.start({ duration_ms = 0, notify = false, log_file = "" }), "second run")

  vim.wait(400, function()
    return not startup.is_running()
  end, 10)
  ok(startup.is_running(), "the watch is still measuring after the old deadline")

  -- and a run's own deadline still ends it
  ok(startup.start({ duration_ms = 40, notify = false, log_file = "" }), "third run")
  ok(
    vim.wait(2000, function()
      return not startup.is_running()
    end, 10),
    "its own deadline stops it"
  )
  startup.reset()
end
