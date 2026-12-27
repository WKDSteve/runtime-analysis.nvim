-- TESTS/snapshot_unflushed_spec.lua -- a snapshot is not saved without the counts this session could not write.

return function(H)
  local eq, ok = H.eq, H.ok
  local telemetry = require("runtime-analysis.telemetry")
  local store = require("runtime-analysis.telemetry.store")

  local dir = vim.fn.tempname()
  local mod = {
    work = function() end,
  }
  local t = telemetry.new({ namespace = "snapspec", dir = dir, flush_interval_ms = 0 })
  t.wrap(mod)
  t.start()
  mod.work()
  ok(t.flush())
  mod.work()

  local had_locked = store.locked
  store.locked = function()
    return false -- somebody else holds the store
  end
  local done, name, err = pcall(telemetry.snapshot, "snapspec", "before")
  store.locked = had_locked
  ok(done, tostring(name))
  eq(name, nil, "nothing is called saved")
  ok(type(err) == "string" and err:find("could not be written", 1, true), tostring(err))
  eq(#telemetry.list_snapshots("snapspec"), 0, "no snapshot with a part of the counts")

  eq(telemetry.snapshot("snapspec", "after"), "after")
  eq(telemetry.load_snapshot("snapspec", "after").functions.work.calls, 2, "all of them")

  t.stop()
end
