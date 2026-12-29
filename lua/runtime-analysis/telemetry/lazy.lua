---@module 'runtime-analysis.telemetry.lazy'
--- lazy.nvim-specific auto-instrumentation: the one mechanism only lazy.nvim
--- can provide (a per-plugin "just loaded" event) wrapped around `telemetry.
--- auto()`, so a caller never touches `lazy.core.*` itself. The one plugin-
--- manager adapter this module ships — packer.nvim has no per-plugin load
--- event of its own to hook, and vim-plug has no lazy-loading concept at
--- all, so there is nothing equivalent to adapt for either. If lazy.nvim is
--- not present, the `plugins` half of `setup()` is a no-op (`extra` is not —
--- see below).
---
---   require("runtime-analysis.telemetry.lazy").setup({
---     plugins = {
---       ["WKDSteve/markdown.nvim"] = { namespace = "markdown.nvim", deep = true },
---       -- ... one entry per plugin worth instrumenting, keyed by repo ...
---     },
---     lib_nvim = { profile_args = false },  -- false/nil to skip entirely
---     extra = {
---       -- the reader's OWN config, which no plugin manager can resolve
---       { namespace = "nvim-config", mains = { "config", "bindings", "lsp" } },
---     },
---   })
---
--- Which plugins get instrumented, and with what settings, is entirely the
--- caller's own policy — this module only walks the list it is handed and
--- wires the mechanism up. `lib_nvim` is separate from `plugins` because
--- instrumenting `require("lib")`'s own aggregate goes through lib.nvim's
--- own `lib.strategies.telemetry_wrap` (metatable-hidden keys, `wrap_loaded`
--- would reach every internal helper), not `telemetry.auto()`.
---
--- CATCH-UP, NOT JUST THE EVENT
--- `User LazyLoad` fires once per plugin the moment its OWN `config()`
--- finishes. A `lazy=false` dependency of the caller's own plugin (lib.nvim,
--- typically) fires that event DURING `lazy.setup()`, quite possibly
--- *before* the caller's own `config()` — the one place this `setup()` can
--- realistically be called from — ever runs. Registering only the autocmd
--- would silently miss it. So `setup()` does a one-time scan of everything
--- in `plugins` (and lib.nvim, via `lib_nvim`) already loaded RIGHT NOW,
--- then registers the autocmd for everything after — no "must run before
--- lazy.setup()" ordering requirement on the caller, unlike hand-rolling
--- this same mechanism directly (see lib.nvim's own `config/telemetry.lua`,
--- before this module existed, for what that ordering requirement cost).
---
--- ANOTHER LOOK, NOT JUST THE ONE AT THE EVENT
--- The event says the plugin's `config()` ended, not that its code is loaded.
--- lsp.nvim loads at startup with only its pack required: 6 functions were
--- wrapped while 126 modules followed, and the numbers looked like a plugin
--- nobody uses. So a `deep` plugin is looked at again after VimEnter and in an
--- idle moment once `package.loaded` has grown, at most every half minute. Only
--- what is new is wrapped; a namespace that was stopped on purpose stays stopped.
---
--- `extra`: TARGETS NO PLUGIN MANAGER CAN SEE
--- `plugins` above can only ever describe things lazy.nvim resolves. The
--- reader's own Neovim config is not one of them — it has no repo, no spec,
--- and usually several unrelated root prefixes rather than one `main` — yet
--- it is often the single most interesting Lua tree in the session, and the
--- one whose dead code nobody else will ever report on. `extra` is that
--- target stated outright by the caller (see `RA.Telemetry.ExtraTarget`).
---
--- Two things follow, both deliberate:
---   * It does not touch `lazy.core.*` at all, so it works under any plugin
---     manager, or none. The lazy.nvim guard below covers only `plugins`.
---   * It is wrapped at VimEnter by default, NOT during `setup()`. A config's
---     own modules are mostly not loaded yet while `runtime-analysis.setup()`
---     runs (that call sits inside `lazy.setup()`, before the config's later
---     phases require anything), and `wrap_loaded()` only ever sees what is
---     already in `package.loaded`. Wrapping at `setup()` time would silently
---     produce a nearly empty namespace — the failure this default exists to
---     prevent. `wrap_at = "setup"|"manual"` overrides it per target.

local notify = require("lib.nvim.notify").create("[runtime-analysis.telemetry]")
local autocmd = require("lib.nvim.bindings.autocmd")
local config_validate = require("runtime-analysis.config.validate")

-- The exact fields each of `RA.Telemetry.LazyOpts`, `LazyPluginOpts` and
-- `ExtraTarget` accepts -- see `validate_opts` below, called once at the top
-- of `M.setup()`.
local KNOWN_LAZY_OPTS = { "plugins", "lib_nvim", "extra", "export", "retention_days", "at_load" }
local KNOWN_EXPORT_OPTS = { "dir", "drop", "drop_name", "exclude" }
local KNOWN_PLUGIN_OPTS =
  { "namespace", "deep", "profile_args", "timing", "errors", "persist", "dir" }
local KNOWN_EXTRA_OPTS =
  { "namespace", "mains", "deep", "profile_args", "timing", "errors", "persist", "dir", "wrap_at" }
local KNOWN_LIB_NVIM_OPTS =
  { "profile_args", "timing", "persist", "dir", "deep", "inner", "factories" }

---Unknown-key validation for `opts` and everything nested inside it that has
---its own fixed field set -- `opts.plugins` and `opts.extra` are keyed/
---indexed collections of such tables, not fixed-schema themselves, so only
---their *entries* are checked, never the collection keys/indices.
---@internal
---@param opts RA.Telemetry.LazyOpts
local function validate_opts(opts)
  config_validate.check(opts, KNOWN_LAZY_OPTS, "runtime-analysis.telemetry.lazy.setup()", notify)

  if type(opts.export) == "table" then
    config_validate.check(
      opts.export,
      KNOWN_EXPORT_OPTS,
      "runtime-analysis.telemetry.lazy.setup() opts.export",
      notify
    )
  end

  if type(opts.lib_nvim) == "table" then
    config_validate.check(
      opts.lib_nvim,
      KNOWN_LIB_NVIM_OPTS,
      "runtime-analysis.telemetry.lazy.setup() opts.lib_nvim",
      notify
    )
  end

  if type(opts.plugins) == "table" then
    for repo, settings in pairs(opts.plugins) do
      config_validate.check(
        settings,
        KNOWN_PLUGIN_OPTS,
        ("runtime-analysis.telemetry.lazy.setup() opts.plugins[%q]"):format(tostring(repo)),
        notify
      )
    end
  end

  if type(opts.extra) == "table" then
    for i, target in ipairs(opts.extra) do
      config_validate.check(
        target,
        KNOWN_EXTRA_OPTS,
        ("runtime-analysis.telemetry.lazy.setup() opts.extra[%d]"):format(i),
        notify
      )
    end
  end
end

local M = {}

---An idle moment looks again at most this often. Counting `package.loaded` is cheap,
---walking it for every plugin is not, and CursorHold comes all the time.
local RESCAN_EVERY_MS = 30000

---The `deep` plugins wrapped so far, for another look: plugin name -> main and settings.
---@type table<string, { main: string, settings: RA.Telemetry.LazyPluginOpts }>
local followed = {}

---The `extra` targets wrapped so far with `deep` (their default), by namespace, for the same look.
---@type table<string, RA.Telemetry.ExtraTarget>
local followed_extra = {}

---The `opts` handed to the most recent `M.setup()` call -- kept around so
---`M.candidates()` (in turn, `:RATelemetrySetupAll`/`:RATelemetrySetupAllFull`,
---telemetry/setup_all.lua) can reuse the exact same plugin policy instead of
---a caller having to pass the list a second time. `nil` until `M.setup()`
---has actually run at least once this session.
---@type RA.Telemetry.LazyOpts?
local configured

---@internal
---What a followed target is wrapped with: the default module filter, plus what the target itself asks for.
---@param settings table
---@return RA.Telemetry.WrapLoadedOpts
local function deep_wrap_opts(settings)
  local telemetry = require("runtime-analysis.telemetry")
  return vim.tbl_extend(
    "force",
    { module_filter = telemetry.default_module_filter },
    settings.wrap_opts or {}
  )
end

---Namespaces whose instance the load hook may already have made.
---@type table<string, true>
local hooked = {}

---@internal
---Wrap the modules under `prefix` the moment they are loaded (`opts.at_load`). The instance is made with the first
---module; one that was stopped on purpose stays stopped.
---@param namespace string
---@param prefix string
---@param settings table
---@param dir string|nil
local function hook_target(namespace, prefix, settings, dir)
  hooked[namespace] = true
  require("runtime-analysis.telemetry.loadhook").watch(prefix, function(name, value)
    local telemetry = require("runtime-analysis.telemetry")
    local inst = telemetry.get(namespace)
    if inst and not inst.is_running() then
      return nil
    end
    if not inst then
      inst = telemetry.new({
        namespace = namespace,
        persist = settings.persist,
        dir = settings.dir,
        info = telemetry.code_info(dir),
      })
      if
        not inst.start({
          profile_args = settings.profile_args or nil,
          time = settings.timing or nil,
          errors = settings.errors ~= false or nil,
        })
      then
        return nil -- switched off for this namespace
      end
    end
    return inst.wrap_module(prefix, name, value, deep_wrap_opts(settings))
  end)
end

---@internal
---@param namespace string
---@param main string
---@param settings table
---@param dir string|nil  # the plugin's checkout, for the code state in `info`
---@return RA.Telemetry.Instance|nil
local function auto_wrap(namespace, main, settings, dir)
  local telemetry = require("runtime-analysis.telemetry")
  local made = hooked[namespace] and telemetry.get(namespace)
  if made then
    -- the load hook got there first: one instance, and what it has not seen yet
    if made.is_running() then
      made.wrap_loaded(main, deep_wrap_opts(settings))
      made.start({
        profile_args = settings.profile_args or nil,
        time = settings.timing or nil,
        errors = settings.errors ~= false or nil,
      })
    end
    return made
  end
  return telemetry.auto({
    info = telemetry.code_info(dir),
    namespace = namespace,
    main = main,
    deep = settings.deep,
    profile_args = settings.profile_args,
    timing = settings.timing,
    errors = settings.errors,
    persist = settings.persist,
    dir = settings.dir,
  })
end

---Every prefix of one `extra` target that is currently loaded. Empty when
---none is — the caller then knows there is nothing to wrap yet, rather than
---standing up an empty namespace for a config whose modules have not been
---required.
---@internal
---@param target RA.Telemetry.ExtraTarget
---@return string[]
local function loaded_mains(target)
  local telemetry = require("runtime-analysis.telemetry")
  local out = {}
  for _, main in ipairs(target.mains or {}) do
    if type(main) == "string" and main ~= "" and telemetry.module_loaded(main) then
      out[#out + 1] = main
    end
  end
  return out
end

---The directory a loaded module's file is in, from the source of one of its functions: an `extra`
---target has no plugin spec that names its checkout.
---@internal
---@param main string
---@return string|nil
local function module_dir(main)
  local mod = package.loaded[main] or package.loaded[main .. ".init"]
  if type(mod) ~= "table" then
    return nil
  end
  for _, value in pairs(mod) do
    if type(value) == "function" then
      local source = debug.getinfo(value, "S").source
      if type(source) == "string" and source:sub(1, 1) == "@" then
        return vim.fs.dirname(source:sub(2))
      end
    end
  end
  return nil
end

---The checkout directory of an `extra` target: the first directory `module_dir` finds for one of its loaded
---prefixes, then for the submodules of them (a prefix such as `config` is often a table with no function of its
---own, and then only its `config.*` modules say where the code is).
---@internal
---@param mains string[]  # the loaded prefixes of the target
---@return string|nil
local function target_dir(mains)
  for _, main in ipairs(mains) do
    local dir = module_dir(main)
    if dir then
      return dir
    end
  end
  local subs = {}
  for name in pairs(package.loaded) do
    for _, main in ipairs(mains) do
      if type(name) == "string" and name:sub(1, #main + 1) == main .. "." then
        subs[#subs + 1] = name
        break
      end
    end
  end
  table.sort(subs)
  for _, name in ipairs(subs) do
    local dir = module_dir(name)
    if dir then
      return dir
    end
  end
  return nil
end

---Wrap and start one `extra` target across every prefix of it that is loaded.
---
---Deliberately NOT `telemetry.auto()`, which the `plugins` path uses: that
---helper is built around exactly one `main` and creates its own instance per
---call, so calling it once per prefix would produce N instances sharing one
---namespace — N wrappers writing one cache file, the exact "merged, wrong
---numbers" collision `telemetry.new()` warns about. One instance, N
---`wrap_loaded()` calls, is the only correct shape here.
---@internal
---@param target RA.Telemetry.ExtraTarget
---@return boolean wrapped  # false when nothing of this target is loaded yet
local function wrap_extra(target)
  local mains = loaded_mains(target)
  if #mains == 0 then
    return false
  end

  local telemetry = require("runtime-analysis.telemetry")
  local inst = telemetry.get(target.namespace)
    or telemetry.new({
      namespace = target.namespace,
      persist = target.persist,
      dir = target.dir,
      info = telemetry.code_info(target_dir(mains)),
    })

  for _, main in ipairs(mains) do
    -- `deep` defaults to TRUE here, unlike `LazyPluginOpts.deep`: a plugin
    -- has a façade worth wrapping on its own, a config prefix does not --
    -- `require("bindings")` is not where a config's functions live.
    if target.deep ~= false then
      inst.wrap_loaded(main, deep_wrap_opts(target))
    else
      inst.wrap(package.loaded[main] or package.loaded[main .. ".init"])
    end
  end

  inst.start({
    profile_args = target.profile_args or nil,
    time = target.timing or nil,
    errors = target.errors ~= false or nil,
  })
  if target.deep ~= false then
    followed_extra[target.namespace] = target
  end
  return true
end

---Wrap what a `deep` plugin has loaded since the last look, and give it the settings of the
---plugin. Looks up the instance each time: `:RATelemetrySetupAll` replaces it. A namespace that
---is not running was stopped or disabled on purpose, and nothing here starts it again.
---
---Reaches modules the plugin requires after its `User LazyLoad`, with the limit every wrap has: a
---consumer that saved a function in a local before this ran holds the raw one.
---
---`extra` targets get the same look: a config requires most of its modules lazily too, and every
---prefix of one that is loaded by now is walked, including one that was not loaded at the first wrap.
function M.rescan()
  local telemetry = require("runtime-analysis.telemetry")

  ---@param settings table  # profile_args, timing, errors of the target
  ---@param mains string[]
  local function look(namespace, settings, mains)
    local inst = telemetry.get(namespace)
    if not (inst and inst.is_running()) then
      return
    end
    local before = #inst.wrapped_keys()
    for _, main in ipairs(mains) do
      inst.wrap_loaded(main, deep_wrap_opts(settings))
    end
    -- Only for something new: `start` attaches every target again and restarts the flush timer,
    -- so a look that finds nothing must not push the next flush back.
    if #inst.wrapped_keys() > before then
      inst.start({
        profile_args = settings.profile_args or nil,
        time = settings.timing or nil,
        errors = settings.errors ~= false or nil,
      })
    end
  end

  for _, plugin in pairs(followed) do
    look(plugin.settings.namespace, plugin.settings, { plugin.main })
  end
  for namespace, target in pairs(followed_extra) do
    look(namespace, target, loaded_mains(target))
  end
end

---@internal
---lib.nvim's own modules, beside the aggregate: what consumers `require` directly, the pattern modules among them.
---Its own namespace, and without what the aggregate already measures, so that no call is counted twice. Calls from
---one lib module into another are counted as calls; with `inner` they are also counted per function as `inner`.
---@param lib_opts table
---@param aggregate string Namespace of the aggregate instance.
---@param at_load boolean|nil
local function wrap_lib_modules(lib_opts, aggregate, at_load)
  local telemetry = require("runtime-analysis.telemetry")
  local registry = require("runtime-analysis.telemetry.registry")
  local control_ok, control = pcall(require, "lib.strategies.control")
  if not control_ok then
    return
  end
  local root = debug.getinfo(control.keys, "S").source:match("^(@.*[/\\]lua[/\\]lib[/\\])")
  local target = {
    namespace = "lib.nvim.modules",
    mains = { "lib" },
    persist = lib_opts.persist,
    dir = lib_opts.dir,
    timing = lib_opts.timing,
    profile_args = lib_opts.profile_args,
    wrap_opts = {
      module_filter = function(name)
        -- the loading strategies are the machinery of the aggregate itself
        return telemetry.default_module_filter(name) and not name:find("^lib%.strategies")
      end,
      skip = function(container, field)
        return vim.tbl_contains(registry.info(container, field).namespaces, aggregate)
      end,
      -- at load a module can be wrapped before the aggregate gets to the same function: the aggregate wins
      yields_to = aggregate,
      factories = lib_opts.factories,
      -- asking for the caller costs about 1 µs per call (counting alone: some 30 ns), so only on request
      inner_source = lib_opts.inner and root or nil,
    },
  }
  wrap_extra(target)
  if at_load then
    hook_target(target.namespace, "lib", target, nil)
  end
end

---@internal
---@param lib_opts table
---@param at_load boolean|nil
local function wrap_lib_nvim(lib_opts, at_load)
  local ok, telemetry_wrap = pcall(require, "lib.strategies.telemetry_wrap")
  if not ok then
    return
  end
  local aggregate = telemetry_wrap.setup({
    profile_args = lib_opts.profile_args,
    timing = lib_opts.timing,
    persist = lib_opts.persist,
    dir = lib_opts.dir,
  })
  if lib_opts.deep then
    wrap_lib_modules(lib_opts, aggregate and aggregate.namespace or "lib.nvim", at_load)
  end
end

---Schedule every `extra` target according to its own `wrap_at`.
---
---Runs BEFORE the lazy.nvim guard in `M.setup()` below, on purpose: an
---`extra` target resolves entirely through `package.loaded` and must keep
---working for a reader whose plugin manager is not lazy.nvim (or who has
---none at all) -- the guard is about `opts.plugins`, not about this.
---@internal
---@param extra RA.Telemetry.ExtraTarget[]
local function setup_extra(extra)
  local deferred = {}

  for _, target in ipairs(extra) do
    if type(target) == "table" and type(target.namespace) == "string" then
      local wrap_at = target.wrap_at or "VimEnter"
      if wrap_at == "setup" then
        wrap_extra(target)
      elseif wrap_at ~= "manual" then
        deferred[#deferred + 1] = target
      end
    end
  end

  if #deferred == 0 then
    return
  end

  local function wrap_deferred()
    for _, target in ipairs(deferred) do
      wrap_extra(target)
    end
  end

  -- `vim.schedule` after VimEnter, not VimEnter itself: a config's own
  -- VimEnter-registered phases (this one included) all fire in registration
  -- order, and anything a config defers with its own `vim.schedule` from
  -- there would otherwise still be unloaded when this runs. Scheduling puts
  -- this behind them on the same queue.
  --
  -- The already-entered case is real, not defensive: `:Lazy reload`, a
  -- re-sourced config, or any `setup()` call made after startup would
  -- otherwise wait for a VimEnter that has already happened and never wrap
  -- at all -- silently, which is the failure mode worth spending this branch
  -- to avoid.
  if vim.v.vim_did_enter == 1 then
    vim.schedule(wrap_deferred)
  else
    autocmd.create("VimEnter", function()
      vim.schedule(wrap_deferred)
    end, {
      once = true,
      group = autocmd.group("runtime_analysis_telemetry_extra", true),
      desc = "runtime-analysis.telemetry: wrap+start each configured `extra` target",
    })
  end
end

---Look again after VimEnter and in idle moments (`M.rescan`). Safe to call more than once: the
---group is cleared each time, so the autocmds exist once.
---@internal
local function watch()
  local group = autocmd.group("runtime_analysis_telemetry_rescan", true)

  -- Scheduled for the same reason as `extra`: behind what a config defers from its own VimEnter.
  if vim.v.vim_did_enter == 1 then
    vim.schedule(M.rescan)
  else
    autocmd.create("VimEnter", function()
      vim.schedule(M.rescan)
    end, {
      once = true,
      group = group,
      desc = "runtime-analysis.telemetry: wrap what the plugins loaded during startup",
    })
  end

  local looked_at, modules = nil, nil
  autocmd.create("CursorHold", function()
    local now = vim.uv.now()
    if looked_at and now - looked_at < RESCAN_EVERY_MS then
      return
    end
    looked_at = now
    local count = 0
    for _ in pairs(package.loaded) do
      count = count + 1
    end
    if count ~= modules then
      modules = count
      M.rescan()
    end
  end, {
    group = group,
    desc = "runtime-analysis.telemetry: wrap what the plugins required since the last look",
  })
end

---@param opts RA.Telemetry.LazyOpts
function M.setup(opts)
  validate_opts(opts)

  configured = opts

  -- Before anything below creates an instance: every one of them (plugins, extra, lib.nvim) takes it.
  if opts.retention_days ~= nil then
    local ok, err =
      pcall(require("runtime-analysis.telemetry").set_retention_days, opts.retention_days)
    if not ok then
      notify.warn(tostring(err))
    end
  end

  -- Where `:RATelemetry export-all` writes with no argument. Set first: it does not depend on lazy.nvim at all.
  if type(opts.export) == "table" and opts.export.dir ~= nil then
    local ok, err = pcall(require("runtime-analysis.telemetry").set_export_dir, opts.export.dir)
    if not ok then
      notify.warn(tostring(err))
    end
  end
  if type(opts.export) == "table" and opts.export.exclude ~= nil then
    local ok, err =
      pcall(require("runtime-analysis.telemetry").set_export_exclude, opts.export.exclude)
    if not ok then
      notify.warn(tostring(err))
    end
  end

  if type(opts.export) == "table" then
    local ok, err = pcall(
      require("runtime-analysis.telemetry.drop").setup,
      opts.export.drop,
      opts.export.drop_name
    )
    if not ok then
      notify.warn(tostring(err))
    end
  end

  followed_extra = {}
  if opts.at_load and type(opts.extra) == "table" then
    for _, target in ipairs(opts.extra) do
      if
        type(target) == "table"
        and type(target.namespace) == "string"
        and target.deep ~= false
      then
        for _, main in ipairs(target.mains or {}) do
          hook_target(target.namespace, main, target, nil)
        end
      end
    end
  end
  if type(opts.extra) == "table" and #opts.extra > 0 then
    setup_extra(opts.extra)
    -- `extra` works without lazy.nvim, so its look again must not wait for the guard below.
    watch()
  end

  local ok_config, lazy_config = pcall(require, "lazy.core.config")
  if not ok_config then
    return
  end
  local ok_loader, lazy_loader = pcall(require, "lazy.core.loader")
  if not ok_loader then
    return
  end

  ---@type table<string, boolean>
  local started = {}
  followed = {}

  if opts.lib_nvim then
    started["lib.nvim"] = true
    wrap_lib_nvim(opts.lib_nvim, opts.at_load)
  end

  -- After `lib_nvim` above, which does not depend on `plugins` at all -- a
  -- config setting only `lib_nvim` (or only `extra`) must keep working.
  if type(opts.plugins) ~= "table" or next(opts.plugins) == nil then
    return
  end

  ---@param plugin_name string
  local function try_wrap(plugin_name)
    if started[plugin_name] then
      return
    end
    local plugin = lazy_config.plugins[plugin_name]
    if not plugin then
      return
    end
    -- `plugin[1]` is the repo as declared in the spec -- anything without
    -- one (a bare `dir = ...` entry) cannot match a `plugins` key.
    local repo = type(plugin[1]) == "string" and plugin[1] or nil
    local settings = repo and opts.plugins[repo]
    if not settings then
      return
    end
    local main = lazy_loader.get_main(plugin)
    if not main then
      return
    end
    -- auto() itself returns nil when nothing of `main` is loaded yet, so a
    -- plugin the catch-up scan visits too early is simply left for the
    -- autocmd below to pick up once it actually loads.
    if auto_wrap(settings.namespace, main, settings, plugin.dir) then
      started[plugin_name] = true
      if settings.deep then
        followed[plugin_name] = { main = main, settings = settings }
      end
    end
  end

  -- Before the catch-up: what is loaded from here on is wrapped as it arrives.
  if opts.at_load then
    for _, plugin in pairs(lazy_config.plugins) do
      local repo = type(plugin[1]) == "string" and plugin[1] or nil
      local settings = repo and opts.plugins[repo]
      local main = settings and settings.deep and lazy_loader.get_main(plugin)
      if settings and main then
        hook_target(settings.namespace, main, settings, plugin.dir)
      end
    end
  end

  -- Catch-up: `lazy.core.config.plugins` is fully populated by the time any
  -- spec's own config() runs (spec resolution finishes before any plugin is
  -- loaded), regardless of load order -- so this sees every plugin, checks
  -- what is already loaded, and wraps it now rather than never.
  for plugin_name in pairs(lazy_config.plugins) do
    try_wrap(plugin_name)
  end

  autocmd.create("User", function(args)
    if type(args.data) == "string" then
      try_wrap(args.data)
    end
  end, {
    pattern = "LazyLoad",
    group = autocmd.group("runtime_analysis_telemetry_lazyload", true),
    desc = "runtime-analysis.telemetry: wrap+start an instance for each plugin as it loads",
  })

  watch()
end

---The `opts` the most recent `M.setup()` call received, unchanged --
---`nil` before `M.setup()` has run this session.
---
---A copy, not the live table (ERR-54): `configured` is the caller's own
---`opts.telemetry` sub-table from their plugin spec, not internal state,
---so a consumer that sorts or otherwise mutates the returned table in
---place must not be able to reach back into the caller's live spec.
---@return RA.Telemetry.LazyOpts?
function M.configured()
  return configured and vim.deepcopy(configured)
end

---Every configured target -- plugin (`M.setup()`'s own `opts.plugins`, keyed
---by repo, resolved through lazy.nvim) or `extra` (stated outright by the
---caller, resolved through `package.loaded` alone) -- that currently has at
---least one loaded root module, and is therefore actually wrappable right
---now. The list `:RATelemetrySetupAll`/`:RATelemetrySetupAllFull` and
---`:RATelemetry setup|full <ns>` (telemetry/setup_all.lua) act on.
---
---Deliberately independent of `try_wrap`'s own `started` bookkeeping above:
---that set exists so the catch-up scan and the `LazyLoad` autocmd never
---double-wrap the same plugin, which is irrelevant here -- a caller of this
---function always intends to act again (reset, re-wrap, restart), on
---purpose, regardless of whether the automatic mechanism already wrapped
---this plugin once this session.
---
---The `plugins` half is empty when lazy.nvim is not the plugin manager,
---`M.setup()` has not run yet, or `opts.plugins` was empty -- the same
---soft-dependency posture `M.setup()` itself has. The `extra` half does not
---involve lazy.nvim and survives all three.
---@return RA.Telemetry.SetupAllCandidate[]
function M.candidates()
  if not configured then
    return {}
  end

  local telemetry = require("runtime-analysis.telemetry")

  ---@type RA.Telemetry.SetupAllCandidate[]
  local extra_out = {}
  for _, target in ipairs(configured.extra or {}) do
    if type(target) == "table" and type(target.namespace) == "string" then
      local mains = loaded_mains(target)
      if #mains > 0 then
        -- `main` is set to the first loaded prefix purely so the field stays
        -- populated for any reader of the published type; `mains` is what
        -- `setup_all` actually walks. See the type's own note.
        extra_out[#extra_out + 1] = {
          repo = nil,
          namespace = target.namespace,
          main = mains[1],
          mains = mains,
          -- `deep` normalized to its real default HERE rather than left for
          -- `setup_all` to re-derive: that module reads `settings.deep` as a
          -- plain boolean (a plugin's own default is false -- wrap the
          -- façade), and an `extra` target's default is the opposite. A copy,
          -- never a mutation of the caller's own table.
          settings = vim.tbl_extend("force", target, { deep = target.deep ~= false }),
        }
      end
    end
  end

  if not configured.plugins or next(configured.plugins) == nil then
    table.sort(extra_out, function(a, b)
      return a.namespace < b.namespace
    end)
    return extra_out
  end

  local ok_config, lazy_config = pcall(require, "lazy.core.config")
  if not ok_config then
    return extra_out
  end
  local ok_loader, lazy_loader = pcall(require, "lazy.core.loader")
  if not ok_loader then
    return extra_out
  end

  ---@type RA.Telemetry.SetupAllCandidate[]
  local out = extra_out
  for _, plugin in pairs(lazy_config.plugins) do
    local repo = type(plugin[1]) == "string" and plugin[1] or nil
    local settings = repo and configured.plugins[repo]
    if settings then
      local main = lazy_loader.get_main(plugin)
      if main and telemetry.module_loaded(main) then
        out[#out + 1] = {
          repo = repo,
          namespace = settings.namespace,
          main = main,
          settings = settings,
        }
      end
    end
  end

  -- Stable order (by namespace) so a progress callback and a closing report
  -- read the same way run to run, rather than following `pairs()`'s own
  -- unspecified iteration order.
  table.sort(out, function(a, b)
    return a.namespace < b.namespace
  end)
  return out
end

---Every configured target (`opts.plugins` and `opts.extra`) that `M.candidates()` leaves out because it is not
---loaded right now, by namespace. `setup_all` resets their data too: a plugin that loads only later in the session
---would otherwise carry its old counts into a measurement period that is meant to start from zero.
---
---Needs no lazy.nvim: a plugin's namespace and cache directory are in its own settings.
---@return RA.Telemetry.DormantTarget[]
function M.dormant()
  if not configured then
    return {}
  end

  local loaded = {}
  for _, c in ipairs(M.candidates()) do
    loaded[c.namespace] = true
  end

  local out, seen = {}, {}
  ---@param namespace any
  ---@param dir any
  local function add(namespace, dir)
    if
      type(namespace) == "string"
      and namespace ~= ""
      and not loaded[namespace]
      and not seen[namespace]
    then
      seen[namespace] = true
      out[#out + 1] = { namespace = namespace, dir = type(dir) == "string" and dir or nil }
    end
  end

  for _, settings in pairs(configured.plugins or {}) do
    if type(settings) == "table" then
      add(settings.namespace, settings.dir)
    end
  end
  for _, target in ipairs(configured.extra or {}) do
    if type(target) == "table" then
      add(target.namespace, target.dir)
    end
  end

  table.sort(out, function(a, b)
    return a.namespace < b.namespace
  end)
  return out
end

return M
