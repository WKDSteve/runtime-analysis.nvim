-- TESTS/telemetry_deep_order_spec.lua — with `at_load` a lib module can be wrapped by lib.nvim.modules BEFORE the
-- aggregate gets to the same function. It must still be counted once: the modules namespace gives way.

return function(H)
  local eq = H.eq

  local telemetry = require("runtime-analysis.telemetry")

  local function calls(t, key)
    for _, e in ipairs(t.report().entries) do
      if e.key == key then
        return e.calls
      end
    end
    return 0
  end

  local agg =
    telemetry.new({ namespace = "lib.nvim", dir = vim.fn.tempname(), flush_interval_ms = 0 })
  local mods = telemetry.new({
    namespace = "lib.nvim.modules",
    dir = vim.fn.tempname(),
    flush_interval_ms = 0,
  })
  agg.start()
  mods.start()

  local sub = { f = function() end }
  local flat = { g = function() end }
  mods.wrap(sub, "sub", { yields_to = "lib.nvim" })
  mods.wrap(flat, "flat", { yields_to = "lib.nvim" })

  -- the aggregate comes second: the sub-table itself, and a facade field holding the module's function
  local facade = { g = flat.g }
  agg.wrap(sub, "sub")
  agg.wrap(facade)

  sub.f()
  eq(calls(agg, "sub.f") + calls(mods, "sub.f"), 1, "one call through a sub-table is counted once")
  eq(calls(agg, "sub.f"), 1, "by the aggregate")

  facade.g()
  eq(calls(agg, "g"), 1, "the facade counts")
  eq(calls(mods, "flat.g"), 0, "and the module wrapper inside it does not count along")
  flat.g()
  eq(calls(mods, "flat.g"), 1, "a call by the module path is the modules' own")

  -- the usual order stays: the modules namespace is refused where the aggregate already is
  mods.stop()
  mods.start()
  sub.f()
  eq(calls(agg, "sub.f") + calls(mods, "sub.f"), 2, "still once per call after a restart")

  agg.stop()
  mods.stop()
  agg.unwrap()
  mods.unwrap()
end
