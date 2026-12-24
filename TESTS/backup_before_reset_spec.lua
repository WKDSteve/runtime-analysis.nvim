-- Test code: a nil from a fixture must crash and name itself, so no nil guards.
---@diagnostic disable: need-check-nil
-- TESTS/backup_before_reset_spec.lua -- a reset that was asked to back up first deletes nothing when the backup did
-- not succeed (`setup_all.run()` and `:RATelemetry reset`), and names the reason.

return function(H)
  local eq, ok = H.eq, H.ok

  local lazy_adapter = require("runtime-analysis.telemetry.lazy")
  local telemetry = require("runtime-analysis.telemetry")
  local setup_all = require("runtime-analysis.telemetry.setup_all")
  local store = require("runtime-analysis.telemetry.store")

  local tmpdir = vim.fn.tempname() .. "-backup-first"
  vim.fn.mkdir(tmpdir, "p")
  -- A regular file where the backup directory should be: every write into it fails.
  local broken_dir = tmpdir .. "/not-a-directory"
  vim.fn.writefile({ "x" }, broken_dir)

  local ns_loaded = "spec.backup_first.loaded"
  local ns_dormant = "spec.backup_first.dormant"

  package.loaded["fakebackupfirst"] = { f = function() end }
  local plugin_loaded = { "someorg/backupfirst-loaded.nvim" }
  local plugin_dormant = { "someorg/backupfirst-dormant.nvim" }
  package.loaded["lazy.core.config"] =
    { plugins = { loaded_p = plugin_loaded, dormant_p = plugin_dormant } }
  package.loaded["lazy.core.loader"] = {
    get_main = function(plugin)
      return plugin == plugin_loaded and "fakebackupfirst" or "fakebackupfirst_dormant"
    end,
  }
  lazy_adapter.setup({
    plugins = {
      ["someorg/backupfirst-loaded.nvim"] = {
        namespace = ns_loaded,
        deep = false,
        persist = true,
        dir = tmpdir,
      },
      ["someorg/backupfirst-dormant.nvim"] = {
        namespace = ns_dormant,
        persist = true,
        dir = tmpdir,
      },
    },
    lib_nvim = false,
  })

  local function by_namespace(results)
    local out = {}
    for _, r in ipairs(results) do
      out[r.namespace] = r
    end
    return out
  end

  local function calls_on_disk(namespace, key)
    local data = store.load_readonly(namespace, { dir = tmpdir })
    return data and data.functions[key] and data.functions[key].calls
  end

  -- ------------------------------------------------- write_backup: the reason
  do
    local written, err = setup_all.write_backup(broken_dir, ns_loaded, store.empty())
    eq(written, nil, "write_backup: nothing written into a file")
    ok(type(err) == "string" and err ~= "", "write_backup: says why")
  end

  -- --------------------------------------- setup_all.run(): loaded and dormant
  do
    package.loaded["fakebackupfirst"].f()
    local old = store.empty()
    old.functions["old.f"] = { calls = 11 }
    store.save(ns_dormant, old, { dir = tmpdir })

    local results = by_namespace(setup_all.run({ backup_dir = broken_dir }))

    ok(type(results[ns_loaded].backup_error) == "string", "loaded: the failed backup is reported")
    eq(results[ns_loaded].backed_up, nil, "loaded: nothing backed up")
    eq(calls_on_disk(ns_loaded, "f"), 1, "loaded: the data survives a failed backup")
    ok(telemetry.get(ns_loaded).is_running(), "loaded: it is still wrapped and started")

    ok(type(results[ns_dormant].backup_error) == "string", "dormant: the failed backup is reported")
    eq(calls_on_disk(ns_dormant, "old.f"), 11, "dormant: the data survives a failed backup")
  end

  -- --------------------------------- setup_all.run(): counts not on disk yet
  do
    local inst = telemetry.get(ns_loaded)
    local flush = inst.flush
    inst.flush = function()
      return false
    end
    local results = by_namespace(setup_all.run({ backup_dir = tmpdir .. "/backups" }))
    inst.flush = flush

    eq(results[ns_loaded].backup_error, setup_all.FLUSH_FAILED, "a failed flush is a failed backup")
    eq(calls_on_disk(ns_loaded, "f"), 1, "...and nothing is reset")
  end

  -- ------------------------------------------------------- :RATelemetry reset
  do
    require("runtime-analysis.telemetry.command").setup()
    local mod_a, mod_b = { a = function() end }, { b = function() end }
    local ns_a, ns_b = "spec.backup_first.a", "spec.backup_first.b"
    local ta = telemetry.new({ namespace = ns_a, persist = true, dir = tmpdir })
    local tb = telemetry.new({ namespace = ns_b, persist = true, dir = tmpdir })
    ta.wrap(mod_a)
    tb.wrap(mod_b)
    ta.start()
    tb.start()
    mod_a.a()
    mod_b.b()

    local input, kit = vim.ui.input, package.loaded["ui.kit"]
    local preload = package.preload["ui.kit"]
    package.loaded["ui.kit"] = nil
    package.preload["ui.kit"] = function()
      error("no ui.kit in this spec")
    end
    local answer = tmpdir .. "/reset-backups"
    vim.ui.input = function(_, on_confirm)
      on_confirm(answer)
    end
    local warnings = {}
    local notify = vim.notify
    vim.notify = function(msg)
      warnings[#warnings + 1] = tostring(msg)
    end

    local write_backup = setup_all.write_backup
    setup_all.write_backup = function()
      return nil, "disk is full"
    end
    vim.cmd("RATelemetry reset " .. ns_a)
    setup_all.write_backup = write_backup
    vim.wait(200, function()
      return #warnings > 0
    end)

    eq(calls_on_disk(ns_a, "a"), 1, "reset: the data survives a failed backup")
    local said = table.concat(warnings, "\n")
    ok(said:find("disk is full", 1, true) ~= nil, "reset: the reason is reported")
    ok(said:find(ns_a, 1, true) ~= nil, "reset: ...with the namespace")

    -- Every instance is flushed before its own backup, not only those up to the first one with data.
    mod_a.a()
    mod_b.b()
    local backed_up = {}
    setup_all.write_backup = function(_, namespace, data)
      backed_up[namespace] = data.functions
      return "backup"
    end
    vim.cmd("RATelemetry reset")
    setup_all.write_backup = write_backup
    eq(
      backed_up[ns_b].b.calls,
      2,
      "reset all: the backup holds the unflushed calls of every instance"
    )

    vim.ui.input, vim.notify = input, notify
    package.loaded["ui.kit"], package.preload["ui.kit"] = kit, preload
    ta.stop()
    ta.unwrap()
    tb.stop()
    tb.unwrap()
  end

  -- ------------------------------------------------------------------ teardown
  local inst = telemetry.get(ns_loaded)
  inst.stop()
  inst.unwrap()
  package.loaded["fakebackupfirst"] = nil
  package.loaded["lazy.core.config"] = nil
  package.loaded["lazy.core.loader"] = nil
  vim.fn.delete(tmpdir, "rf")
end
