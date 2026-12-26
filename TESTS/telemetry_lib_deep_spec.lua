-- TESTS/telemetry_lib_deep_spec.lua — lib.nvim's modules beside its aggregate: nothing counted twice, inner calls
-- told apart, and telemetry's own work not counted.

return function(H)
  local eq, ok = H.eq, H.ok

  local telemetry = require("runtime-analysis.telemetry")
  local registry = require("runtime-analysis.telemetry.registry")

  local function tmpdir()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    return dir
  end

  -- a module that calls itself from "inside the library": its chunk name is under the prefix, the spec's is not
  local mod = assert(loadstring(
    [[
      local mod = {}
      function mod.leaf() end
      function mod.facade_one() end
      function mod.caller()
        mod.leaf()
      end
      return mod
    ]],
    "@/fx/lua/lib/mod.lua"
  ))()
  package.loaded["deepfix.mod"] = mod

  local aggregate =
    telemetry.new({ namespace = "deepfix-agg", dir = tmpdir(), flush_interval_ms = 0 })
  aggregate.wrap(mod, "mod", { only = { "facade_one" } })
  aggregate.start()

  local deep = telemetry.new({ namespace = "deepfix-deep", dir = tmpdir(), flush_interval_ms = 0 })
  deep.wrap_loaded("deepfix", {
    inner_source = "@/fx/lua/lib/",
    skip = function(container, field)
      return vim.tbl_contains(registry.info(container, field).namespaces, "deepfix-agg")
    end,
  })
  deep.start()

  mod.facade_one()
  mod.caller()

  local function entry(inst, key)
    for _, e in ipairs(inst.report().entries) do
      if e.key == key then
        return e
      end
    end
  end
  eq(entry(aggregate, "mod.facade_one").calls, 1, "the aggregate counts its function")
  eq(entry(deep, "mod.facade_one"), nil, "the deep namespace leaves it to the aggregate")
  local g = deep.gaps()
  eq(g.functions.elsewhere, 1, "and says it is measured elsewhere")
  eq(g.functions.unwrapped, 0, "which is not 'not measured'")

  deep.flush()
  local data = require("runtime-analysis.telemetry.store").load(
    "deepfix-deep",
    { dir = deep.data_path():match("^(.*)/telemetry/") }
  )
  eq(data.functions["mod.leaf"].calls, 1, "the inner call is counted")
  eq(data.functions["mod.leaf"].inner, 1, "and marked as inner")
  eq(data.functions["mod.caller"].inner, nil, "a call from outside is not")

  -- what telemetry calls for its own work is not counted
  registry.quietly(mod.caller)
  deep.flush()
  data = require("runtime-analysis.telemetry.store").load(
    "deepfix-deep",
    { dir = deep.data_path():match("^(.*)/telemetry/") }
  )
  eq(data.functions["mod.leaf"].calls, 1, "quiet calls are not counted")
  eq(registry.quiet_depth, 0, "and the depth is back")
  ok(
    not pcall(registry.quietly, error, "boom") and registry.quiet_depth == 0,
    "also after an error"
  )

  deep.stop()
  aggregate.stop()
  package.loaded["deepfix.mod"] = nil
end
