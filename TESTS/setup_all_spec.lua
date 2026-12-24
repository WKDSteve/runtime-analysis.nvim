-- Test code: when something here comes back nil -- a `pcall(require, ...)`,
-- a fixture read, a uv handle -- this file must crash and name it. The nil
-- guards LuaLS asks for below would hide the very failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/setup_all_spec.lua — runtime-analysis.telemetry.lazy's
-- candidates()/configured(), and runtime-analysis.telemetry.setup_all's
-- backup + reset + re-wrap + restart mechanism
-- (:RATelemetrySetupAll/:RATelemetrySetupAllFull's own engine).
--
-- Same stubbing approach lazy_spec.lua already uses: real lazy.nvim is not
-- on this test run's rtp, so `lazy.core.config`/`lazy.core.loader` are
-- faked directly via `package.loaded`.

return function(H)
  local eq, ok = H.eq, H.ok

  local lazy_adapter = require("runtime-analysis.telemetry.lazy")
  local telemetry = require("runtime-analysis.telemetry")
  local setup_all = require("runtime-analysis.telemetry.setup_all")
  local store = require("runtime-analysis.telemetry.store")

  local tmpdir = vim.fn.tempname() .. "-setup-all"
  vim.fn.mkdir(tmpdir, "p")
  -- Deliberately NOT pre-created -- proves the backup step creates it,
  -- the same "create the folder if it does not exist yet" requirement
  -- `:RATelemetrySetupAll`'s own prompt handling has to satisfy.
  local backup_dir = tmpdir .. "/backups"

  local seq = 0
  local function ns(name)
    seq = seq + 1
    return ("spec.setup_all.%s.%d"):format(name, seq)
  end

  -- `f` stands in for any wrapped function, and the calls below hand it
  -- one and three arguments to check argument fingerprinting -- so it takes
  -- what a stand-in has to take.
  package.loaded["fakesetupall_loaded"] = { f = function(...) end }
  package.loaded["fakesetupall_notloaded"] = nil

  local plugin_loaded = { "someorg/setupall-loaded.nvim" }
  local plugin_notloaded = { "someorg/setupall-notloaded.nvim" }
  local plugin_dormant = { "someorg/setupall-dormant.nvim" }

  package.loaded["lazy.core.config"] = {
    plugins = {
      loaded_p = plugin_loaded,
      notloaded_p = plugin_notloaded,
      dormant_p = plugin_dormant,
    },
  }
  package.loaded["lazy.core.loader"] = {
    get_main = function(plugin)
      if plugin == plugin_loaded then
        return "fakesetupall_loaded"
      elseif plugin == plugin_notloaded then
        return "fakesetupall_notloaded"
      elseif plugin == plugin_dormant then
        return "fakesetupall_dormant"
      end
      return nil
    end,
  }

  local ns_loaded = ns("loaded")
  local ns_notloaded = ns("notloaded")
  local ns_dormant = ns("dormant")
  package.loaded["fakesetupall_dormant"] = nil

  -- setup() itself catch-up-wraps ns_loaded immediately (fakesetupall_loaded
  -- is already in package.loaded) -- exactly the live-instance-already-
  -- exists case setup_all.run() has to reset+re-wrap rather than duplicate.
  lazy_adapter.setup({
    plugins = {
      ["someorg/setupall-loaded.nvim"] = {
        namespace = ns_loaded,
        deep = false,
        profile_args = false,
        timing = false,
        persist = true,
        dir = tmpdir,
      },
      ["someorg/setupall-notloaded.nvim"] = { namespace = ns_notloaded, persist = false },
      -- Configured, not loaded, with data in its own directory: what setup_all must reset too.
      ["someorg/setupall-dormant.nvim"] = { namespace = ns_dormant, persist = true, dir = tmpdir },
    },
    lib_nvim = false,
  })

  -- --------------------------------------------------------- candidates()
  do
    local candidates = lazy_adapter.candidates()
    local by_ns = {}
    for _, c in ipairs(candidates) do
      by_ns[c.namespace] = c
    end
    ok(by_ns[ns_loaded] ~= nil, "candidates(): a configured, currently-loaded plugin is included")
    eq(by_ns[ns_notloaded], nil, "candidates(): a configured but NOT-loaded plugin is excluded")
    if by_ns[ns_loaded] then
      eq(
        by_ns[ns_loaded].main,
        "fakesetupall_loaded",
        "candidates(): resolves the real main module"
      )
      eq(
        by_ns[ns_loaded].repo,
        "someorg/setupall-loaded.nvim",
        "candidates(): carries the repo key back"
      )
    end
  end

  eq(
    lazy_adapter.configured() ~= nil and lazy_adapter.configured().plugins ~= nil,
    true,
    "configured(): returns the opts the most recent setup() call received"
  )

  -- ERR-54: a copy, not the live spec sub-table -- a consumer mutating what
  -- it got back (sorting it, adding a key, ...) must not reach back into
  -- the caller's own plugin spec for the rest of the session.
  do
    local first = lazy_adapter.configured()
    first.plugins["mutated-in-place"] = { namespace = "should-not-leak" }
    local second = lazy_adapter.configured()
    eq(
      second.plugins["mutated-in-place"],
      nil,
      "configured(): mutating one call's result does not affect the next call's"
    )
  end

  -- --------------------------------------- setup_all.run(): had_data=false
  -- Nothing persisted for ns_loaded yet (the catch-up-scan instance has
  -- never flushed) -- a plain run must not prompt for or write a backup.
  do
    local results = setup_all.run({ backup_dir = backup_dir })
    local mine
    for _, r in ipairs(results) do
      if r.namespace == ns_loaded then
        mine = r
      end
    end
    ok(mine ~= nil, "run(): ns_loaded is in the results")
    if mine then
      eq(mine.had_data, false, "run(): no persisted data yet -- had_data is false")
      eq(mine.backed_up, nil, "run(): ...so nothing was backed up")
    end
    eq(vim.fn.isdirectory(backup_dir), 0, "run(): backup_dir is not created when nothing needed it")

    local inst = telemetry.get(ns_loaded)
    ok(inst ~= nil, "run(): the existing live instance is reused, not duplicated")
    ok(inst.is_running(), "run(): the instance is running after setup_all")
  end

  -- ------------------------------------- generate real data, then re-run
  do
    package.loaded["fakesetupall_loaded"].f(1, 2, 3)
    package.loaded["fakesetupall_loaded"].f("x")
    local inst = telemetry.get(ns_loaded)
    inst.flush()

    local before_reset = store.load(ns_loaded, { dir = tmpdir })
    eq(before_reset.functions.f.calls, 2, "sanity: two real calls landed on disk before this run")

    local results = setup_all.run({ backup_dir = backup_dir })
    local mine
    for _, r in ipairs(results) do
      if r.namespace == ns_loaded then
        mine = r
      end
    end
    ok(mine ~= nil, "run(): ns_loaded is in the results again")
    if mine then
      eq(mine.had_data, true, "run(): persisted data existed this time -- had_data is true")
      ok(
        type(mine.backed_up) == "string" and mine.backed_up:find(backup_dir, 1, true) == 1,
        "run(): backed_up names a real path inside backup_dir"
      )
    end

    eq(
      vim.fn.isdirectory(backup_dir),
      1,
      "run(): backup_dir was created (it did not exist before this run)"
    )

    if mine and mine.backed_up then
      local fd = assert(io.open(mine.backed_up, "r"))
      local body = fd:read("*a")
      fd:close()
      local decoded = vim.json.decode(body)
      eq(decoded.namespace, ns_loaded, "backup file: records the right namespace")
      eq(decoded.data.functions.f.calls, 2, "backup file: carries the real pre-reset call count")
    end

    local after_reset = store.load_readonly(ns_loaded, { dir = tmpdir })
    eq(after_reset, nil, "run(): reset actually cleared the persisted aggregate on disk")
  end

  -- ------------------------------- a configured target that is not loaded
  -- Nothing to wrap, but its old counts must not run into the new period: reset after the same backup.
  do
    local listed = {}
    for _, d in ipairs(lazy_adapter.dormant()) do
      listed[d.namespace] = d
    end
    ok(listed[ns_dormant] ~= nil, "dormant(): a configured, not-loaded plugin is listed")
    ok(listed[ns_notloaded] ~= nil, "dormant(): ...every one of them")
    eq(listed[ns_loaded], nil, "dormant(): a loaded plugin is not")
    eq(listed[ns_dormant].dir, tmpdir, "dormant(): carries the target's own cache directory")

    local data = store.empty()
    data.functions["old.f"] = { calls = 11 }
    store.save(ns_dormant, data, { dir = tmpdir })

    local results = setup_all.run({ backup_dir = backup_dir })
    local mine
    for _, r in ipairs(results) do
      if r.namespace == ns_dormant then
        mine = r
      end
    end
    ok(mine ~= nil, "run(): the not-loaded target with data is in the results")
    eq(mine.dormant, true, "run(): ...marked dormant")
    eq(mine.had_data, true, "run(): ...with had_data")
    ok(type(mine.backed_up) == "string", "run(): ...and backed up first")
    local fd = assert(io.open(mine.backed_up, "r"))
    local decoded = vim.json.decode(fd:read("*a"))
    fd:close()
    eq(
      decoded.data.functions["old.f"].calls,
      11,
      "backup of the dormant target: the real old count"
    )
    eq(
      store.load_readonly(ns_dormant, { dir = tmpdir }),
      nil,
      "run(): the dormant target's data is gone from disk"
    )
    eq(telemetry.get(ns_dormant), nil, "run(): nothing was started for it (it is not loaded)")

    local none
    for _, r in ipairs(setup_all.run({})) do
      if r.namespace == ns_notloaded then
        none = r
      end
    end
    eq(none, nil, "run(): a not-loaded target without data is not in the results")
  end

  -- --------------------------------------------------- full forces args on
  -- ns_loaded's own configured policy is profile_args = false (set above);
  -- a plain run must not fingerprint arguments, `full = true` must.
  do
    setup_all.run({ full = false })
    package.loaded["fakesetupall_loaded"].f("plain-mode-call")
    telemetry.get(ns_loaded).flush()
    local data = store.load(ns_loaded, { dir = tmpdir })
    eq(
      data.functions.f.args,
      nil,
      "run({full=false}): respects the plugin's own profile_args=false"
    )

    setup_all.run({ full = true })
    package.loaded["fakesetupall_loaded"].f("full-mode-call")
    telemetry.get(ns_loaded).flush()
    data = store.load(ns_loaded, { dir = tmpdir })
    ok(
      data.functions.f.args ~= nil,
      "run({full=true}): forces argument profiling on regardless of the plugin's own policy"
    )
  end

  -- ------------------------------------------------------------- teardown
  local inst = telemetry.get(ns_loaded)
  if inst then
    inst.stop()
    inst.unwrap()
    store.clear(ns_loaded, { dir = tmpdir })
  end
  package.loaded["fakesetupall_loaded"] = nil
  package.loaded["lazy.core.config"] = nil
  package.loaded["lazy.core.loader"] = nil
  os.execute(('rm -rf "%s"'):format(tmpdir))

  -- ------------------------------------------- a backup that cannot be written
  -- The reader asked for a backup: when it fails, the data it was to hold must stay.
  do
    package.loaded["fakesetupall_loaded"] = { f = function(...) end }
    telemetry.get(ns_loaded).reset()
    local seed = store.empty()
    seed.functions.f = { calls = 3 }
    store.save(ns_loaded, seed, { dir = tmpdir })
    local data = store.empty()
    data.functions["old.f"] = { calls = 7 }
    store.save(ns_dormant, data, { dir = tmpdir })
    local before = 3

    local real_write = setup_all.write_backup
    setup_all.write_backup = function()
      return nil
    end
    local results = setup_all.run({ backup_dir = backup_dir })

    local failed = {}
    for _, r in ipairs(results) do
      failed[r.namespace] = r.backup_failed
    end
    eq(failed[ns_loaded], true, "failed backup: the loaded target says so")
    eq(failed[ns_dormant], true, "failed backup: the dormant target says so")
    local loaded = store.load(ns_loaded, { dir = tmpdir })
    eq(loaded.functions.f and loaded.functions.f.calls, before, "failed backup: counts are kept")
    eq(
      store.load(ns_dormant, { dir = tmpdir }).functions["old.f"].calls,
      7,
      "failed backup: the dormant target's counts are kept"
    )

    -- The same through `:RATelemetryResetAll`.
    require("runtime-analysis.telemetry.command").setup()
    local real_input, real_kit = vim.ui.input, package.loaded["ui.kit"]
    package.loaded["ui.kit"] = {
      input = function(opts)
        opts.on_submit(backup_dir)
      end,
    }
    vim.ui.input = function(_, on_input)
      on_input(backup_dir)
    end
    local real_notify, said = vim.notify, {}
    vim.notify = function(msg)
      said[#said + 1] = msg
    end
    vim.cmd("RATelemetryResetAll")
    vim.wait(200)
    vim.notify = real_notify
    vim.ui.input, package.loaded["ui.kit"] = real_input, real_kit
    ok(table.concat(said, "\n"):find("NOT reset", 1, true), "failed backup: the reader is told")
    loaded = store.load(ns_loaded, { dir = tmpdir })
    eq(
      loaded.functions.f and loaded.functions.f.calls,
      before,
      "failed backup: reset keeps the counts too"
    )
    setup_all.write_backup = real_write
  end

  -- ------------------------------------------- calls that are not on disk yet
  -- What this session counted but has not flushed is data too: the prompt comes for it, and every
  -- instance's backup holds it, not only that of the first instance with data.
  do
    local a_ns, b_ns = ns("pending_a"), ns("pending_b")
    local target_a, target_b = { f = function() end }, { f = function() end }
    local inst_a = telemetry.new({ namespace = a_ns, persist = true, dir = tmpdir })
    local inst_b = telemetry.new({ namespace = b_ns, persist = true, dir = tmpdir })
    for one, target in pairs({ [inst_a] = target_a, [inst_b] = target_b }) do
      one.wrap(target)
      one.start()
      target.f()
    end

    local dir = tmpdir .. "/pending-backups"
    local asked, saved = 0, {}
    local real_input, real_kit = vim.ui.input, package.loaded["ui.kit"]
    package.loaded["ui.kit"] = {
      input = function(opts)
        asked = asked + 1
        opts.on_submit(dir)
      end,
    }
    local real_write, real_notify = setup_all.write_backup, vim.notify
    setup_all.write_backup = function(_, namespace, data)
      saved[namespace] = data.functions.f and data.functions.f.calls
      return "written"
    end
    vim.notify = function() end
    vim.cmd("RATelemetryResetAll")
    vim.wait(100)
    eq(asked, 1, "pending calls: the backup is offered")
    eq(saved[a_ns], 1, "pending calls: the first instance's are in the backup")
    eq(saved[b_ns], 1, "pending calls: and the second one's")

    -- A flush that fails leaves the calls in memory only: no reset then either.
    target_a.f()
    local real_flush = inst_a.flush
    inst_a.flush = function()
      return false
    end
    vim.cmd("RATelemetry reset " .. a_ns)
    vim.wait(100)
    inst_a.flush = real_flush
    eq(inst_a.report().total_calls, 1, "pending calls: a failed flush keeps them")

    setup_all.write_backup, vim.notify = real_write, real_notify
    vim.ui.input, package.loaded["ui.kit"] = real_input, real_kit
    for _, one in ipairs({ inst_a, inst_b }) do
      one.stop()
      one.unwrap()
    end
  end

  -- `:RATelemetry setup` for a target whose calls are all still in memory asks first as well.
  do
    local live = telemetry.get(ns_loaded)
    live.reset()
    live.start()
    package.loaded["fakesetupall_loaded"].f("pending")
    if live.report().total_calls == 0 then
      -- The earlier teardown unwrapped it: wrap the current table again.
      live.wrap(package.loaded["fakesetupall_loaded"])
      package.loaded["fakesetupall_loaded"].f("pending")
    end
    eq(live.report().total_calls, 1, "positive control: one call, in memory only")
    package.loaded["lazy.core.config"] = {
      plugins = { loaded_p = plugin_loaded },
    }
    package.loaded["lazy.core.loader"] = {
      get_main = function()
        return "fakesetupall_loaded"
      end,
    }
    local real_kit, real_notify = package.loaded["ui.kit"], vim.notify
    local asked = 0
    package.loaded["ui.kit"] = {
      input = function(opts)
        asked = asked + 1
        opts.on_cancel()
      end,
    }
    vim.notify = function() end
    vim.cmd("RATelemetry setup " .. ns_loaded)
    vim.wait(100)
    package.loaded["ui.kit"], vim.notify = real_kit, real_notify
    eq(asked, 1, "pending calls: setup asks before it resets them")
    eq(live.report().total_calls, 1, "pending calls: and cancelling keeps them")

    -- The same for the engine: calls that cannot be written cannot be backed up.
    local real_flush = live.flush
    live.flush = function()
      return false
    end
    local results = setup_all.run({ backup_dir = tmpdir .. "/never", namespace = ns_loaded })
    live.flush = real_flush
    eq(results[1] and results[1].backup_failed, true, "pending calls: a failed flush is reported")
    eq(live.report().total_calls, 1, "pending calls: and the target is not reset")
    package.loaded["lazy.core.config"], package.loaded["lazy.core.loader"] = nil, nil
    live.stop()
    live.unwrap()
    package.loaded["fakesetupall_loaded"] = nil
  end
end
