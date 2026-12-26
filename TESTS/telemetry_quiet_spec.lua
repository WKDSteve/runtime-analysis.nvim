-- TESTS/telemetry_quiet_spec.lua — flush and export run "quietly" (not counted). That holds only while they never
-- yield: a suspended coroutine would leave counting switched off.

return function(H)
  local eq = H.eq

  local telemetry = require("runtime-analysis.telemetry")
  local registry = require("runtime-analysis.telemetry.registry")

  local store_dir, export_dir = vim.fn.tempname(), vim.fn.tempname()
  vim.fn.mkdir(export_dir, "p")
  local t = telemetry.new({ namespace = "quietfix", dir = store_dir, flush_interval_ms = 0 })
  local mod = { f = function() end }
  t.wrap(mod, "m")
  t.start()

  local function finishes(fn)
    local co = coroutine.create(fn)
    local good, err = coroutine.resume(co)
    eq(good, true, tostring(err))
    eq(coroutine.status(co), "dead", "it did not yield")
    eq(registry.quiet_depth, 0, "and counting is on again")
  end

  mod.f()
  finishes(function()
    t.flush()
  end)
  mod.f()
  finishes(function()
    telemetry.export_all(export_dir, { dir = store_dir })
  end)

  t.stop()
end
