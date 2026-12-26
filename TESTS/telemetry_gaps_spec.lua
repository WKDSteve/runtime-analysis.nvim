-- TESTS/telemetry_gaps_spec.lua — "not measured" is said, and never read as "never called".

return function(H)
  local eq, ok = H.eq, H.ok

  local telemetry = require("runtime-analysis.telemetry")

  local function tmpdir()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    return dir
  end

  local names = { "gapfix", "gapfix.core", "gapfix.hidden", "gapfix.fn", "gapfix.late" }
  package.loaded["gapfix"] = { setup = function() end }
  package.loaded["gapfix.core"] = { run = function() end, _private = function() end }
  package.loaded["gapfix.hidden"] = { secret = function() end }
  package.loaded["gapfix.fn"] = function() end

  local dir = tmpdir()
  local t = telemetry.new({ namespace = "gapfix", dir = dir, flush_interval_ms = 0 })
  t.wrap_loaded("gapfix", {
    module_except = { "gapfix.hidden" },
    except = { "_private" },
  })
  t.start()
  package.loaded["gapfix.late"] = { later = function() end }

  local g = t.gaps()
  ok(g.scoped, "a wrap_loaded prefix gives something to count against")
  H.same(g.modules, { loaded = 5, wrapped = 2, unwrapped = 3 }, "modules loaded, measured, not")
  H.same(
    g.functions,
    { loaded = 5, wrapped = 2, unwrapped = 3, elsewhere = 0 },
    "functions loaded, measured, not"
  )
  local reasons = {}
  for _, e in ipairs(g.unwrapped_functions) do
    reasons[e.name] = e.reason
  end
  H.same(reasons, {
    ["gapfix.core._private"] = "filtered",
    ["gapfix.hidden.secret"] = "module-filtered",
    ["gapfix.late.later"] = "loaded-later",
  }, "every function left out says why")
  local not_table
  for _, e in ipairs(g.unwrapped_modules) do
    if e.name == "gapfix.fn" then
      not_table = e.reason
    end
  end
  eq(not_table, "not-a-table", "a module that is a function is named")
  ok(vim.tbl_contains(g.limits, "returned-objects"), "what no count shows is listed")

  -- the day a key is first measured is on disk, for a function nobody called too
  t.flush()
  local data = require("runtime-analysis.telemetry.store").load("gapfix", { dir = dir })
  local today = require("runtime-analysis.telemetry.store").today()
  eq(data.since["core.run"], today, "measured since today, called or not")
  eq(data.since["core._private"], nil, "not measured: no day")

  -- the export carries the same, beside what it had
  local out = tmpdir()
  telemetry.export_all(out, { dir = dir, only = { "gapfix" } })
  local function read(name)
    return vim.json.decode(table.concat(vim.fn.readfile(out .. "/" .. name), "\n"))
  end
  local doc = read("gapfix.json")
  eq(doc.schema, "runtime-telemetry-export/1", "the schema name stays")
  eq(doc.gaps.functions.unwrapped, 3, "gaps in the envelope")
  eq(read("manifest.json").namespaces[1].coverage.modules.loaded, 5, "coverage in the manifest")

  -- one by one: what is loaded is unknown, which is not zero
  local single =
    telemetry.new({ namespace = "gapfix-single", dir = tmpdir(), flush_interval_ms = 0 })
  single.wrap({ a = function() end }, "single")
  eq(single.gaps().scoped, false, "no prefix, no count")
  eq(single.gaps().functions, nil, "unknown is not 0")
  ok(
    require("runtime-analysis.telemetry.gaps")
      .lines("x", single.gaps(), true)[1]
      :find("unknown", 1, true),
    "and the line says so"
  )

  -- a store written before `since` existed: the oldest day record of the key answers, not today
  local store = require("runtime-analysis.telemetry.store")
  local old = store.empty()
  old.since = {}
  old.days["2026-01-02"] = { k = 3 }
  local delta = store.empty()
  delta.since = { k = "2026-02-01" }
  store.merge(old, delta, 4)
  eq(old.since.k, "2026-01-02", "since starts at the oldest record")

  t.stop()
  for _, name in ipairs(names) do
    package.loaded[name] = nil
  end
end
