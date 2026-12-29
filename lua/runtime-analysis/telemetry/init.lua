---@module 'runtime-analysis.telemetry'
--- Opt-in call counting and usage statistics for any Lua/Neovim plugin that
--- points an instance at its own modules.
---
--- Answers "how often was `lib.strings.trim` called in the last 7 days, and
--- with what?" without leaving a permanent cost behind when the answer is not
--- wanted. Counts survive restarts (`lib.nvim.cache.disk`, namespaced), so the
--- data is readable a week later, which is the point.
---
---   local telemetry = require("runtime-analysis.telemetry")
---   local t = telemetry.new({ namespace = "lib.nvim" })
---
---   t.wrap(require("my.module"), "module")   -- or t.wrap_loaded("my.plugin")
---   t.start()               -- counting only: the leave-it-on-for-a-week mode
---   -- ... days later ...
---   vim.print(t.report({ since = "7d", top = 20 }))
---
---   telemetry.disable("lib.nvim")   -- persists across restarts, stops it now;
---   telemetry.enable("lib.nvim")    -- the caller of t.start() above never changes
---
---   -- from a DIFFERENT Neovim process, no instance of its own:
---   local data = telemetry.load("lib.nvim")   -- nil if nothing was ever persisted
---
---   :RATelemetry open lib.nvim   -- render + open externally (mdview if loadable, else the kit float)
---
--- OFF COSTS NOTHING, LITERALLY
--- Instrumentation is *installed*, not compiled in: until `start()` runs, the
--- shipped functions are the original functions — the same objects, not a
--- nearly-free branch — and `stop()` puts them back. That is why there is no
--- `if enabled then count() end` in ~250 files, and why `debug.sethook` (which
--- fires on every Lua call in the process) was not an option. The same pattern
--- `lib.nvim.system.proc_trace` already uses for `vim.fn.system`.
---
--- LIMITS (read before trusting a number)
--- - Only calls that go THROUGH the wrapped table are seen. A consumer that
---   did `local trim = lib.strings.trim` before `start()` holds the raw
---   function and is invisible. Start as early as possible.
--- - Counts are per-process, but flushes merge with what is already on disk,
---   so two Neovim instances sharing a namespace add up instead of clobbering.
--- - Wrapping changes identity: after `start()`, a reference saved earlier is
---   no longer `==` the table's current value. `stop()` restores exactly.
--- - Recursive functions count every entry by default. Pass
---   `{ outermost_only = true }` to count only the outermost one (costs a
---   `pcall` per call).
--- - Day bucketing reads the clock once per flush, not per call, so calls in
---   the last flush interval before midnight land in the previous day.
--- - A wrapped key resolves to a real Lua module path (`Data.modules`, see
---   `resolved_modules()`) only for `wrap_loaded()` targets and any `wrap()`
---   call given an explicit `opts.module_id` — a plain `wrap(tbl, "servers")`
---   prefix is a caller-chosen label, not necessarily a real module path, and
---   is deliberately left unresolved rather than guessed. A consumer joining
---   telemetry against a static key set (docmap.nvim's dead-function
---   check, for one) must treat an unresolved key as "unmatched", never as
---   "no calls" — those are different claims.
--- - `Options.info` (branch/version/whatever the caller wants bundled with
---   the report) is never inspected or guessed at here —
---   `lib.nvim.git.info(dir)` is a ready-made source, but the caller supplies
---   the directory. Last-write-wins wholesale on flush, not merged
---   field-by-field, and set only at `new()` — there is no `t.set_info(...)`.
---
--- NOT IMPLEMENTED (deliberately last, strictly more surprising than the rest)
--- `wrap_tree(prefix)` — hooking `require` to catch lazily-loaded submodules.
--- Strictly more powerful and strictly more ways to surprise; use explicit
--- `wrap()` calls per module.

require("runtime-analysis.telemetry.@types")

local uv = vim.uv or vim.loop

local autocmd = require("lib.nvim.bindings.autocmd")
local notify = require("lib.nvim.notify").create("[runtime-analysis.telemetry]")
local registry = require("runtime-analysis.telemetry.registry")
local reminder = require("runtime-analysis.telemetry.reminder")
local report_file = require("runtime-analysis.telemetry.report_file")
local report_mod = require("runtime-analysis.telemetry.report")
local paths = require("runtime-analysis.telemetry.paths")
local store = require("runtime-analysis.telemetry.store")
local bucket_of = store.bucket_of
local telemetry_config = require("runtime-analysis.telemetry.config")
local toggle = require("runtime-analysis.telemetry.toggle")
local config_validate = require("runtime-analysis.config.validate")

local M = {}

---Module-level defaults — currently just `report_style`, read by
---`:RATelemetry open`. See `config.lua` for why this is the one setting
---that lives outside `telemetry.new(opts)`.
---@type fun(opts?: { report_style?: RA.Telemetry.ReportStyle })
M.setup = telemetry_config.setup

---@type RA.Telemetry.Instance[]
local instances = {}

-- ---------------------------------------------------------------------------
-- Reminder batching
--
-- `_check_reminder` runs per instance, and `VimEnter` fires every instance's
-- own autocmd back to back, synchronously -- a session with a dozen plugins
-- all crossing their 7-day threshold in the same week would otherwise show a
-- dozen separate `vim.notify` popups in the same breath. Each hit is queued
-- here instead of notified immediately; the FIRST one in an otherwise-empty
-- queue schedules the one flush that actually calls `notify.info`, and by
-- the time that scheduled callback runs (`vim.schedule` never runs inside
-- the same synchronous burst that queued it), every reminder that fired
-- alongside it has already joined the same queue. One notification, however
-- many namespaces crossed their threshold at once; a reminder that fires in
-- genuine isolation (a periodic flush hours apart from any other) still gets
-- its own message, unbatched, because nothing else was ever queued with it.
-- ---------------------------------------------------------------------------

---@type string[]
local pending_reminders = {}
local reminder_flush_scheduled = false

---@internal
local function flush_reminders()
  local messages = pending_reminders
  pending_reminders = {}
  reminder_flush_scheduled = false
  if #messages == 0 then
    return
  end
  if #messages == 1 then
    notify.info(messages[1])
    return
  end
  local combined = { ("%d namespaces have reminders due:"):format(#messages), "" }
  vim.list_extend(combined, messages)
  combined[#combined + 1] = ""
  combined[#combined + 1] = "Overview of every namespace: :RATelemetry status"
  notify.info(table.concat(combined, "\n"))
end

local DEFAULTS = {
  -- Days of per-day timing kept on disk. `M.set_retention_days` changes it for every instance created
  -- afterwards that does not pass its own; totals are kept regardless.
  retention_days = 30,
  flush_interval_ms = 60000,
  max_arg_values = 32,
  persist = true,
}

-- The exact fields `RA.Telemetry.Options` accepts — see the
-- `config_validate.check` call at the top of `M.new` below.
local KNOWN_NEW_OPTS = {
  "namespace",
  "dir",
  "retention_days",
  "flush_interval_ms",
  "remind_after",
  "persist",
  "max_arg_values",
  "report_file",
  "info",
  "snapshot_retention",
}

-- `cache.disk`'s own hardcoded default is `stdpath("cache")/lib.nvim/cache` —
-- wrong root (and a temp folder on Windows). Every real caller (an
-- instance's own `opts.dir`, or `M.load()` reading a namespace with no live
-- instance) gets `paths.dir()` threaded through explicitly instead of
-- falling through to it; see `telemetry/paths.lua` for why it is
-- `stdpath("state")`.

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

---@internal
---@param prefix string|nil
---@param name string
---@return string
local function join_key(prefix, name)
  if prefix == nil or prefix == "" then
    return name
  end
  return prefix .. "." .. name
end

---@internal
---Coerce a numeric option field (`retention_days`, `flush_interval_ms`,
---`max_arg_values`, `snapshot_retention`), falling back to `default` when
---the value isn't one at all -- a typo like `flush_interval_ms = "60000"`.
---Zero/negative pass through unchanged: `retention_days` (`store.prune`),
---`flush_interval_ms` (`start_timer`, 0 = disabled) and `snapshot_retention`
---(`store.evict_old_snapshots`) all treat those as meaningful, not invalid.
---Without this, the first `<`/`<=` comparison downstream throws "attempt to
---compare number with string" -- inside the very next profiled call for
---`max_arg_values`, and inside the flush timer / snapshot eviction for the
---others -- instead of the field quietly falling back to its default. Same
---idiom this module used before its move from lib.nvim (see that repo's own
---`telemetry/init.lua` `numeric_field`, same fix, same bug). (ERR-22)
---
---`default` (and so the return) may be `nil` for a field whose "not
---overridden" state is itself meaningful -- `snapshot_retention`, where
---`nil` means "no per-instance override; keep reading `M.SNAPSHOT_RETENTION`
---live at `M.snapshot()` time" (see that field's own call site).
---@param value any
---@param default number?
---@param field string
---@return number?
local function numeric_field(value, default, field)
  if value == nil then
    return default
  end
  local n = tonumber(value)
  if not n then
    notify.warn(
      ("invalid %s %s — falling back to %s"):format(field, vim.inspect(value), tostring(default))
    )
    return default
  end
  return n
end

---Decide whether a field is in scope. `only`/`except` are exact names by
---design — `filter` is the one escape hatch, rather than two overlapping ones
---(exact names plus patterns) that each need their own edge cases explained.
---@internal
---@param name string
---@param fn function
---@param opts RA.Telemetry.WrapOpts
---@return boolean
local function in_scope(name, fn, opts)
  if opts.only then
    local hit = false
    for _, n in ipairs(opts.only) do
      if n == name then
        hit = true
        break
      end
    end
    if not hit then
      return false
    end
  end

  if opts.except then
    for _, n in ipairs(opts.except) do
      if n == name then
        return false
      end
    end
  end

  if opts.filter and not opts.filter(name, fn) then
    return false
  end

  return true
end

---`true` (everything) / a name list / a predicate / nil / false.
---
---The predicate form exists because `wrap_loaded()` produces long, structured
---keys (`bindings.actions.next_heading`), and "profile everything under
---`core.`" is then a one-liner instead of a list that goes stale the moment a
---module gains a function.
---
---`false` and `nil` are the same "off" here -- a caller being explicit about
---not wanting a mode (`inst.start({ profile_args = false })`, mirroring how
---`true` asks for it) must not behave any differently than one who simply
---omitted the field.
---@internal
---@param spec string[]|true|false|fun(key: string): boolean|nil
---@param key string
---@return boolean
local function selected(spec, key)
  if spec == nil or spec == false then
    return false
  end
  if spec == true then
    return true
  end
  if type(spec) == "function" then
    local ok, hit = pcall(spec, key)
    return ok and hit == true
  end
  for _, n in ipairs(spec) do
    if n == key then
      return true
    end
  end
  return false
end

---Scope a *module* (not a function) for `wrap_loaded`. Deliberately the same
---vocabulary as the per-function `only`/`except`/`filter`, one level up, so
---there is one thing to learn rather than two.
---@internal
---@param name string
---@param opts RA.Telemetry.WrapLoadedOpts
---@return boolean
local function module_in_scope(name, opts)
  if opts.module_only then
    local hit = false
    for _, n in ipairs(opts.module_only) do
      if n == name then
        hit = true
        break
      end
    end
    if not hit then
      return false
    end
  end

  if opts.module_except then
    for _, n in ipairs(opts.module_except) do
      if n == name then
        return false
      end
    end
  end

  if opts.module_filter and not opts.module_filter(name) then
    return false
  end

  return true
end

---Accumulate one fingerprint into a bounded-cardinality bucket, creating it
---if `bucket` is `nil`. Shared by argument profiling (`s.args`) and error
---fingerprinting (`s.error_fp`, literally "reuses the
---existing argument-fingerprint machinery, pointed at errors instead of
---arguments," not a parallel reimplementation of it) — both are the
---identical shape (`RA.Telemetry.ArgStats`) and the identical bound, so one
---function owns the logic rather than two copies drifting apart.
---@internal
---@param bucket RA.Telemetry.ArgStats?
---@param fp string
---@param max_values integer
---@return RA.Telemetry.ArgStats
local function accumulate(bucket, fp, max_values)
  if not bucket then
    bucket = { values = {}, other = 0, distinct = 0, n = 0 }
  end
  local cur = bucket.values[fp]
  if cur then
    bucket.values[fp] = cur + 1
  else
    bucket.distinct = bucket.distinct + 1
    if bucket.n < max_values then
      bucket.values[fp] = 1
      bucket.n = bucket.n + 1
    else
      -- Bounded cardinality: a function raising 10 000 distinct error
      -- messages costs `max_values + 1` entries, not 10 000 — the same
      -- discipline `s.args` already applies, for the identical reason.
      bucket.other = bucket.other + 1
    end
  end
  return bucket
end

---A flush holds the lock of the store for a few milliseconds; a held one is waited for this long. A session that
---ends waits a little longer and then puts its counts beside the file (`store.park`).
local FLUSH_WAIT_MS = 50
local FINAL_WAIT_MS = 100

---The end of the session: every instance of the same store that has something is written under one lock. The first
---`VimLeavePre` of any of them does it all; the others find nothing left.
---@param me RA.Telemetry.Instance
local function flush_at_exit(me)
  if not me._unsaved() then
    return
  end
  local all = { me }
  for _, inst in ipairs(instances) do
    if inst ~= me and inst._cache_opts.dir == me._cache_opts.dir and inst._unsaved() then
      all[#all + 1] = inst
    end
  end
  local function flush_all(how)
    for _, inst in ipairs(all) do
      pcall(inst.flush, how)
    end
  end
  if not store.locked(me._cache_opts, FINAL_WAIT_MS, function()
    flush_all(true)
  end) then
    -- waited once for the whole batch; waiting again for each of them would add up
    flush_all("park")
  end
end

---@internal
---@return RA.Telemetry.Data
local function empty_delta()
  return {
    version = store.VERSION,
    sessions = 0,
    functions = {},
    days = {},
    reminded = {},
    modules = {},
    classes = {},
  }
end

-- ---------------------------------------------------------------------------
-- Instance
-- ---------------------------------------------------------------------------

---Create a telemetry instance for one namespace.
---
---Instance-based rather than a singleton for the same reason as `logger.new()`:
---this has to be usable by any plugin against its own surface, with its own
---persisted counts, without coordinating with any other instance.
---@param opts RA.Telemetry.Options
---@return RA.Telemetry.Instance
function M.new(opts)
  config_validate.check(opts, KNOWN_NEW_OPTS, "runtime-analysis.telemetry.new()", notify)

  opts = opts or {}
  local namespace = type(opts.namespace) == "string" and opts.namespace or "unnamed"

  -- Two plugins picking the same namespace silently share a cache file and
  -- produce merged, wrong numbers -- warn about that. A *stopped* prior
  -- instance for the same namespace is a different case (PERF-42): it is
  -- invalid as an answer to "which instance owns this namespace" now that
  -- this call is registering its replacement (the usual way one arises is
  -- a stop()+new() restart cycle, e.g. usage.lua's M.start()/M.stop(),
  -- which always creates a fresh instance rather than resuming the old
  -- object) -- evicted here rather than left to shadow the new instance in
  -- `M.get`/`M.instances` forever.
  for i = #instances, 1, -1 do
    local other = instances[i]
    if other.namespace == namespace then
      if other.is_running() then
        notify.warn(
          ("namespace %q already has a live instance; both will write the same cache file"):format(
            namespace
          )
        )
      else
        table.remove(instances, i)
      end
    end
  end

  local cfg = vim.tbl_extend("force", DEFAULTS, {
    retention_days = numeric_field(opts.retention_days, DEFAULTS.retention_days, "retention_days"),
    flush_interval_ms = numeric_field(
      opts.flush_interval_ms,
      DEFAULTS.flush_interval_ms,
      "flush_interval_ms"
    ),
    max_arg_values = numeric_field(opts.max_arg_values, DEFAULTS.max_arg_values, "max_arg_values"),
    persist = opts.persist,
    dir = opts.dir,
    report_file = opts.report_file or false,
    info = type(opts.info) == "table" and opts.info or {},
  })
  local cache_opts = { dir = cfg.dir or paths.dir() }
  local remind_after = opts.remind_after
  if remind_after == nil then
    remind_after = reminder.DEFAULTS
  elseif remind_after ~= false then
    -- ERR-22: sanitized once, here, rather than inside `reminder.check`
    -- itself -- that runs on every flush (as often as `flush_interval_ms`)
    -- plus every `VimEnter`, and `numeric_field`'s own `notify.warn` on
    -- that cadence would be exactly the nag this module's own reminder
    -- feature is designed never to be (see reminder.lua's module
    -- doc-comment). `reminder.check` still guards the type on its own,
    -- silently, as a second line of defense for any other caller.
    remind_after = {
      days = numeric_field(remind_after.days, reminder.DEFAULTS.days, "remind_after.days"),
      calls = numeric_field(remind_after.calls, reminder.DEFAULTS.calls, "remind_after.calls"),
    }
  end

  -- `nil` here, not `M.SNAPSHOT_RETENTION` — that default is read at
  -- `M.snapshot()` call time instead (see its own header), so a global
  -- reassignment of `M.SNAPSHOT_RETENTION` after this instance already
  -- exists still applies to it, the same way it always did before this
  -- per-instance override existed.
  local inst = {
    namespace = namespace,
    _cache_opts = cache_opts,
    -- ERR-22: same `numeric_field` guard as `cfg`'s own numeric fields
    -- above — a wrong-type `opts.snapshot_retention` must not reach
    -- `store.evict_old_snapshots`'s `keep <= 0` comparison as anything but
    -- a number or `nil`. `default = nil` keeps this field's own "no
    -- override" meaning (see the comment just above) — only the TYPE is
    -- guarded, not the "unset" case.
    _snapshot_retention = numeric_field(opts.snapshot_retention, nil, "snapshot_retention"),
  }

  --- Targets registered via wrap()/wrap_fn(), whether or not currently attached.
  ---@type table[]
  local targets = {}
  --- The prefixes `wrap_loaded()` was asked for, with its options: what "loaded but not measured" is counted against.
  ---@type table<string, RA.Telemetry.WrapLoadedOpts>
  local scopes = {}
  --- Dispatchers handed out for modules that are a function (`wrap_module`).
  ---@type table<function, true>
  local dispatchers = setmetatable({}, { __mode = "k" })
  --- Factory fields replaced by `wrap_factories`, to put back on unwrap.
  ---@type { module: table, name: string, before: function, proxy: function }[]
  local factories = {}
  local counting_layers = setmetatable({}, { __mode = "k" }) ---@type table<function, true>
  ---@type table<string, RA.Telemetry.ClassMeta>
  local class_meta = {}
  local running = false
  local attached = false
  local timer = nil

  --- Everything on disk as of the last flush.
  local base = store.empty()
  if cfg.persist then
    local load_err
    base, load_err = store.load(namespace, cache_opts)
    -- A file that only could not be read just now is left alone by the flush, which reads it again.
    if load_err and not load_err:find("^read failed") then
      -- ERR-11: `store.load` already backed the original bytes up to
      -- `<path>.corrupt`, so nothing is destroyed by reading it -- but the
      -- very first flush from this instance overwrites the live file with
      -- `base` (here, a fresh empty aggregate) merged with whatever this
      -- session collects, so every count from before the corruption is
      -- about to disappear from it. Said once, not raised, matching this
      -- constructor's own "never blocks setup()" posture everywhere else.
      notify.warn(
        ("telemetry data for %q could not be read and is being rebuilt; the original file was kept as a backup (%s)"):format(
          namespace,
          load_err
        )
      )
    end
  end
  --- Everything collected since. `report()` is `base + pending`, always.
  local pending = empty_delta()
  pending.sessions = 1
  pending.started_at = os.time()
  -- Written at construction, not the hot path -- `Options.info` does not
  -- change during a process's life, so there is nothing to re-derive per
  -- call. Present in `pending` (not written straight into `base`) so it
  -- flows through the same merge-on-flush path everything else here does,
  -- and only actually lands on disk once persisted.
  pending.info = cfg.info

  --- Read once per flush, not per call — see LIMITS.
  local today = store.today()

  -- -------------------------------------------------------------------------
  -- Hot path
  -- -------------------------------------------------------------------------

  ---@param key string
  ---@param fp? string
  ---@param dur? number
  ---@param errored? boolean
  ---@param err_fp? string set only when `errored`
  ---and the subscribing instance opted into `errors`; fingerprinted the
  ---same way an argument is, via the identical bounded-cardinality bucket.
  ---@param caller_key? string `"short_src:line"` of
  ---the immediate caller, set only when the subscribing instance opted into
  ---`call_tree`. Accumulated through the identical bounded-cardinality
  ---bucket `args`/`error_fp` already use — a caller site is a fingerprint
  ---like any other, just derived from `debug.getinfo` instead of the call's
  ---own arguments.
  ---@param inner? boolean The caller is part of the measured library (`WrapOpts.inner_source`).
  function inst._record(key, fp, dur, errored, err_fp, caller_key, inner)
    local fns = pending.functions
    local s = fns[key]
    if not s then
      s = { calls = 0 }
      fns[key] = s
    end
    s.calls = s.calls + 1
    if inner then
      s.inner = (s.inner or 0) + 1
    end

    local day = pending.days[today]
    if not day then
      day = {}
      pending.days[today] = day
    end
    day[key] = (day[key] or 0) + 1

    if errored then
      s.errors = (s.errors or 0) + 1
      if err_fp then
        s.error_fp = accumulate(s.error_fp, err_fp, cfg.max_arg_values)
      end
    end

    if dur then
      local b = bucket_of(dur)
      local t = s.timing
      if not t then
        t = {
          n = 1,
          total_ms = dur,
          min_ms = dur,
          max_ms = dur,
          buckets = { 0, 0, 0, 0, 0 },
          bucket_ms = { 0, 0, 0, 0, 0 },
        }
        s.timing = t
      else
        t.n = t.n + 1
        t.total_ms = t.total_ms + dur
        if dur < t.min_ms then
          t.min_ms = dur
        end
        if dur > t.max_ms then
          t.max_ms = dur
        end
      end
      t.buckets[b] = t.buckets[b] + 1
      t.bucket_ms[b] = t.bucket_ms[b] + dur

      -- The same day key the call count above uses, so a day's timing and
      -- its call count describe the same calls. `{ n, total_ms, max_ms }`
      -- as an array: one row per function and day is the bulk of the file.
      local days = t.days
      if not days then
        days = {}
        t.days = days
      end
      local d = days[today]
      if not d then
        days[today] = { 1, dur, dur }
      else
        d[1] = d[1] + 1
        d[2] = d[2] + dur
        if dur > d[3] then
          d[3] = dur
        end
      end
    end

    if fp then
      s.args = accumulate(s.args, fp, cfg.max_arg_values)
    end

    if caller_key then
      s.callers = accumulate(s.callers, caller_key, cfg.max_arg_values)
    end
  end

  -- -------------------------------------------------------------------------
  -- Attach / detach
  -- -------------------------------------------------------------------------

  local function attach_all()
    for _, tgt in ipairs(targets) do
      registry.attach(tgt.container, tgt.field, tgt.key, inst, tgt.wants)
    end
    attached = true
  end

  ---Note the day each key is first measured (the store keeps the earliest).
  local function note_since()
    pending.since = pending.since or {}
    for _, tgt in ipairs(targets) do
      pending.since[tgt.key] = pending.since[tgt.key] or today
    end
  end

  local function detach_all()
    for _, tgt in ipairs(targets) do
      registry.detach(tgt.container, tgt.field, inst)
    end
    attached = false
  end

  ---@param container table
  ---@param field string
  ---@param key string
  ---@param target_opts RA.Telemetry.WrapOpts
  local function add_target(container, field, key, target_opts)
    for _, tgt in ipairs(targets) do
      if tgt.container == container and tgt.field == field then
        return
      end
    end
    targets[#targets + 1] = {
      container = container,
      field = field,
      key = key,
      module_id = target_opts.module_id,
      wants = {
        args = target_opts.profile_args or false,
        time = target_opts.time or false,
        errors = target_opts.errors or false,
        outermost_only = target_opts.outermost_only or false,
        callers = target_opts.call_tree or false,
        inner = target_opts.inner_source,
        yields_to = target_opts.yields_to,
        sample = (target_opts.sample and target_opts.sample > 1) and target_opts.sample or nil,
      },
    }
    if target_opts.module_id then
      -- Recorded regardless of running/persist state, same as `key` itself —
      -- a consumer resolving keys later (telemetry.load(), no live instance)
      -- needs this even from a namespace that only ever wrapped, never
      -- started.
      pending.modules[key] = target_opts.module_id
    end
    if running then
      local tgt = targets[#targets]
      pending.since = pending.since or {}
      pending.since[key] = pending.since[key] or today
      registry.attach(tgt.container, tgt.field, tgt.key, inst, tgt.wants)
    end
  end

  -- -------------------------------------------------------------------------
  -- Public: scoping
  -- -------------------------------------------------------------------------

  ---Register every in-scope function field of `container`.
  ---@param container table
  ---@param prefix? string
  ---@param wrap_opts? RA.Telemetry.WrapOpts
  ---@return integer registered
  function inst.wrap(container, prefix, wrap_opts)
    if type(container) ~= "table" then
      return 0
    end
    wrap_opts = wrap_opts or {}

    local n = 0
    for name, value in pairs(container) do
      if type(name) == "string" and type(value) == "function" then
        if
          in_scope(name, value, wrap_opts)
          and not (wrap_opts.skip and wrap_opts.skip(container, name))
        then
          add_target(container, name, join_key(prefix, name), wrap_opts)
          n = n + 1
        end
      end
    end
    return n
  end

  ---Register a single function that is not reachable as a named table field —
  ---a closure returned by a factory, a callback held in a local.
  ---
  ---Returns a stable dispatcher the caller must store and use in place of the
  ---original. That indirection is what lets `start()`/`stop()` toggle the
  ---instrumentation without the caller's saved reference going stale.
  ---@param fn function
  ---@param key string
  ---@param wrap_opts? RA.Telemetry.WrapOpts
  ---@return function dispatcher
  function inst.wrap_fn(fn, key, wrap_opts)
    if type(fn) ~= "function" then
      return fn
    end
    local box = { fn = fn }
    add_target(box, "fn", key, wrap_opts or {})
    return function(...)
      return box.fn(...)
    end
  end

  ---Per-key read/write counting for one table, requested directly (not part
  ---of the original roadmap — added after a user asked for it and the
  ---transparent-proxy shape it was first sketched as turned out to have a
  ---severe, easy-to-hit footgun; see the module README's own section on
  ---this for the full story of why it looks like this instead).
  ---
  ---**Explicit accessor functions, not a transparent proxy.** A `__index`/
  ---`__newindex` metatable proxy would only fire for keys the proxy itself
  ---never stores — which means it can never accumulate its own raw keys
  ---without breaking counting, which means `pairs()`/`ipairs()`/`#`/every
  ---`vim.tbl_*` helper sees the proxy as permanently empty. Silently
  ---returning "no keys" for a real config table the moment it is wrapped is
  ---a worse failure than this function simply not existing. So `t` itself
  ---is never replaced or touched — the caller gets back two functions and
  ---uses `get(field)`/`set(field, value)` at call sites that want counting,
  ---in place of `t[field]`/`t[field] = value`, an explicit, visible change
  ---at each site rather than a silent global one.
  ---
  ---Each distinct field wraps a trivial no-op through `inst.wrap_fn` exactly
  ---once, the identical "wrap once per distinct key, call many times"
  ---discipline `runtime-analysis.usage`'s own command counting already
  ---uses, for the identical reason: calling `wrap_fn` on every access
  ---instead would leak one registry site per access rather than counting
  ---through a single stable one.
  ---
  ---Values themselves are never inspected, stored, or reported — only how
  ---often each field was read/written — the same "count, do not capture"
  ---posture argument fingerprinting already takes, and for the same reason:
  ---a config table is exactly the kind of place a real token ends up.
  ---@param t table
  ---@param key string label prefix for reported keys, e.g. `"config"` -> keys like `config[token] read`
  ---@param track_opts? { reads?: boolean, writes?: boolean } both default true
  ---@return fun(field: any): any get
  ---@return fun(field: any, value: any) set
  function inst.track_table(t, key, track_opts)
    track_opts = track_opts or {}
    local track_reads = track_opts.reads ~= false
    local track_writes = track_opts.writes ~= false
    local get_wrappers = {}
    local set_wrappers = {}

    local function get(field)
      if track_reads then
        local w = get_wrappers[field]
        if not w then
          w = inst.wrap_fn(function() end, ("%s[%s] read"):format(key, tostring(field)))
          get_wrappers[field] = w
        end
        w()
      end
      return t[field]
    end

    local function set(field, value)
      if track_writes then
        local w = set_wrappers[field]
        if not w then
          w = inst.wrap_fn(function() end, ("%s[%s] write"):format(key, tostring(field)))
          set_wrappers[field] = w
        end
        w()
      end
      t[field] = value
    end

    return get, set
  end

  ---Put a second layer on the factory functions `wrap_opts.factories` names for this module, so that what they
  ---return is measured per class (`telemetry/classes.lua`). `originals` are the functions as they were before
  ---`wrap()`: the source that names the class.
  ---@param module table
  ---@param module_id string
  ---@param key_prefix string|nil
  ---@param wrap_opts RA.Telemetry.WrapLoadedOpts
  ---@param originals table<string, function>
  local function wrap_factories(module, module_id, key_prefix, wrap_opts, originals)
    local names = wrap_opts.factories and wrap_opts.factories[module_id] ---@type string[]?
    if not names then
      return
    end
    local host = {
      counted = counting_layers,
      method = function(proto, name, key)
        add_target(proto, name, key, wrap_opts)
      end,
      count = function(key)
        if running and registry.quiet_depth == 0 then
          inst._record(key)
        end
      end,
      made = function(key)
        if running then
          local s = pending.functions[key] or { calls = 0 }
          pending.functions[key] = s
          s.instances = (s.instances or 0) + 1
        end
      end,
      meta = function(key, class, role, module_name)
        class_meta[key] = { class = class, role = role, module = module_name }
        pending.classes = pending.classes or {}
        pending.classes[key] = class_meta[key]
      end,
    }
    for _, name in ipairs(names) do
      local before = rawget(module, name)
      -- once per field: after `start()` the field can be a wrapper AROUND the proxy, which looks like a new function
      local done = false
      for _, f in ipairs(factories) do
        done = done or (f.module == module and f.name == name)
      end
      if type(before) == "function" and not done and originals[name] then
        local handle = require("runtime-analysis.telemetry.classes").handler(host, {
          key = join_key(key_prefix, name),
          name = name,
          module_id = module_id,
          module_key = key_prefix or module_id,
          fn = originals[name],
        })
        local function pass(...)
          if select("#", ...) == 0 then
            return -- a factory that returns nothing keeps returning nothing
          end
          if running then
            local ok, value = pcall(handle, (...))
            if ok then
              return value, select(2, ...)
            end
          end
          return ...
        end
        local function proxy(...)
          return pass(before(...))
        end
        rawset(module, name, proxy)
        factories[#factories + 1] = { module = module, name = name, before = before, proxy = proxy }
      end
    end
  end

  ---@param module table
  ---@param module_id string
  ---@param wrap_opts RA.Telemetry.WrapLoadedOpts
  ---@return table<string, function>
  local function factory_originals(module, module_id, wrap_opts)
    local out = {}
    local names = wrap_opts.factories and wrap_opts.factories[module_id] ---@type string[]?
    for _, name in ipairs(names or {}) do
      local fn = rawget(module, name)
      if type(fn) == "function" then
        out[name] = registry.original_of(fn)
      end
    end
    return out
  end

  ---Register every already-loaded module under `prefix` — `prefix` itself and
  ---anything beginning `prefix.`.
  ---
  ---WHY "LOADED" AND NOT "EVERY MODULE ON DISK"
  ---A plugin's public surface is usually a thin façade over many submodules:
  ---`require("markdown")` exposes 11 one-line delegators, while the 35
  ---`markdown.*` modules behind it hold 125 functions — and the ones a keymap
  ---actually calls live only in the latter. Wrapping the façade measures the
  ---façade. But *discovering* those submodules by scanning `lua/` would mean
  ---`require`-ing every file to see what is in it, which forces eager loading
  ---of modules the plugin deliberately deferred and runs their top-level code
  ---for the side effect of counting it. Reading `package.loaded` instead costs
  ---nothing, triggers nothing, and cannot break a lazy-loading plugin.
  ---
  ---The correct trade-off: coverage is "what is loaded at this moment". Call it
  ---after the plugin has initialized (its `config()`, a `User LazyLoad`
  ---handler); a submodule first required an hour later is not included. Call
  ---it again to pick those up — re-registering an already-registered target is
  ---a no-op.
  ---
  ---Keys are the module path minus `prefix.`, plus the function name:
  ---`markdown.bindings.actions.next_heading` -> `bindings.actions.next_heading`.
  ---The namespace already says which plugin this is, so repeating it in every
  ---key would only cost report width.
  ---@param prefix string
  ---@param wrap_opts? RA.Telemetry.WrapLoadedOpts
  ---@return integer registered
  ---@return integer modules
  function inst.wrap_loaded(prefix, wrap_opts)
    if type(prefix) ~= "string" or prefix == "" then
      return 0, 0
    end
    wrap_opts = wrap_opts or {}
    scopes[prefix] = wrap_opts

    local dot = prefix .. "."
    local names = {}
    for name, value in pairs(package.loaded) do
      if type(name) == "string" and type(value) == "table" then
        if name == prefix or name:sub(1, #dot) == dot then
          if module_in_scope(name, wrap_opts) then
            names[#names + 1] = name
          end
        end
      end
    end

    -- Sorted so the wrap order — and therefore the target list — is stable
    -- across runs. `pairs(package.loaded)` is not.
    table.sort(names)

    local n, mods = 0, 0
    for _, name in ipairs(names) do
      -- Not `(name == prefix) and nil or name:sub(...)`: `b = nil` is falsy,
      -- so that ternary idiom falls through to the `or` branch even when
      -- `name == prefix` is true. Harmless today only because `join_key`
      -- treats `nil` and `""` identically -- an explicit `if` says what is
      -- actually meant instead of relying on that downstream coincidence.
      local key_prefix
      if name ~= prefix then
        key_prefix = name:sub(#dot + 1)
      end
      -- `name` here IS the real `package.loaded` module path -- unlike a
      -- plain `wrap()` prefix (a caller-chosen label), this one is exact by
      -- construction, so every key wrap_loaded() produces is resolvable.
      -- Copied per module rather than mutating the caller's `wrap_opts`.
      local scoped_opts = vim.tbl_extend("force", wrap_opts, { module_id = name })
      local originals = factory_originals(package.loaded[name], name, wrap_opts)
      local added = inst.wrap(package.loaded[name], key_prefix, scoped_opts)
      wrap_factories(package.loaded[name], name, key_prefix, scoped_opts, originals)
      if added > 0 then
        mods = mods + 1
        n = n + added
      end
    end

    return n, mods
  end

  ---Register ONE module under `prefix`, as `wrap_loaded()` would: what the load hook calls the moment a module is
  ---there. A module that is a function cannot be wrapped in place: the returned dispatcher is to be used instead.
  ---@param prefix string
  ---@param name string The module's `require` name.
  ---@param value table|function
  ---@param wrap_opts? RA.Telemetry.WrapLoadedOpts
  ---@return function|nil replacement
  function inst.wrap_module(prefix, name, value, wrap_opts)
    wrap_opts = wrap_opts or {}
    scopes[prefix] = wrap_opts
    if not module_in_scope(name, wrap_opts) then
      return nil
    end
    local key_prefix
    if name ~= prefix then
      key_prefix = name:sub(#prefix + 2)
    end
    local scoped_opts = vim.tbl_extend("force", wrap_opts, { module_id = name })
    if type(value) == "function" then
      local dispatcher = inst.wrap_fn(value, key_prefix or name, scoped_opts)
      dispatchers[dispatcher] = true
      return dispatcher
    end
    local originals = factory_originals(value, name, wrap_opts)
    inst.wrap(value, key_prefix, scoped_opts)
    wrap_factories(value, name, key_prefix, scoped_opts, originals)
    return nil
  end

  ---Detach everything and forget the registered targets.
  function inst.unwrap()
    for _, f in ipairs(factories) do
      if rawget(f.module, f.name) == f.proxy then
        rawset(f.module, f.name, f.before)
      end
    end
    detach_all()
    -- after a `stop()` the wrapper under a proxy has no site any more: put the function itself back, not the husk
    for _, f in ipairs(factories) do
      if rawget(f.module, f.name) == f.before and not registry.is_wrapped(f.module, f.name) then
        rawset(f.module, f.name, registry.original_of(f.before))
      end
    end
    factories = {}
    targets = {}
    scopes = {}
  end

  ---What this instance measures of what is loaded, and what it does not (see `telemetry/gaps.lua`). "Not measured"
  ---and "never called" are different statements: only the second is about the code.
  ---@return RA.Telemetry.Gaps
  function inst.gaps()
    return require("runtime-analysis.telemetry.gaps").of(targets, scopes, {
      module_in_scope = module_in_scope,
      in_scope = in_scope,
      measured = dispatchers,
    })
  end

  ---@return string[]
  function inst.wrapped_keys()
    local out = {}
    for _, tgt in ipairs(targets) do
      out[#out + 1] = tgt.key
    end
    table.sort(out)
    return out
  end

  -- -------------------------------------------------------------------------
  -- Public: lifecycle
  -- -------------------------------------------------------------------------

  local function stop_timer()
    if timer then
      pcall(function()
        timer:stop()
        timer:close()
      end)
      timer = nil
    end
  end

  local function start_timer()
    stop_timer()
    if not cfg.persist or not cfg.flush_interval_ms or cfg.flush_interval_ms <= 0 then
      return
    end
    timer = uv.new_timer()
    if not timer then
      return
    end
    timer:start(cfg.flush_interval_ms, cfg.flush_interval_ms, function()
      -- Timer callbacks run in a fast event context; the flush does file IO
      -- and `os.date`, neither of which belongs there.
      vim.schedule(function()
        inst.flush()
      end)
    end)
  end

  ---Install the wrappers. Idempotent.
  ---
  ---`opts.profile_args` / `opts.time` / `opts.errors` take either a list of
  ---keys or `true`. Argument profiling is deliberately not a global default:
  ---counting is one integer add, fingerprinting is work on every call.
  ---
  ---A no-op while this namespace is persistently disabled
  ---(`telemetry.disable(namespace)` / `:RATelemetry disable <ns>`) — the
  ---caller that wires `t.start()` up at startup does not need to know or
  ---care; the toggle takes effect without touching that call site.
  ---@param start_opts? RA.Telemetry.StartOpts
  ---@return boolean started
  function inst.start(start_opts)
    -- Same `cache_opts` this instance already uses for its own counts — so a
    -- custom `dir` (tests; a plugin with its own cache location) is checked
    -- consistently by both. The one edge this does not cover: pre-emptively
    -- disabling a namespace, by name, before an instance with a non-default
    -- `dir` has ever been created — nothing yet knows what dir it will use.
    -- `telemetry.disable(namespace)` before that point falls back to the
    -- default (real) cache; see toggle.lua's module doc-comment.
    if toggle.is_disabled(namespace, cache_opts) then
      return false
    end
    start_opts = start_opts or {}

    for _, tgt in ipairs(targets) do
      tgt.wants.args = tgt.wants.args or selected(start_opts.profile_args, tgt.key)
      tgt.wants.time = tgt.wants.time or selected(start_opts.time, tgt.key)
      tgt.wants.errors = tgt.wants.errors or selected(start_opts.errors, tgt.key)
      tgt.wants.callers = tgt.wants.callers or selected(start_opts.call_tree, tgt.key)
    end

    -- Unconditional: `attach` is idempotent per (container, field, instance)
    -- and re-attaching is how updated `wants` reach an already-installed site.
    attach_all()
    note_since()

    running = true
    start_timer()
    return true
  end

  ---Restore the originals. Keeps everything collected so far. Idempotent — a
  ---second `stop()`, or one on an instance that never started, is a no-op
  ---rather than an error, because hot-reloaded configs call setup paths twice.
  ---@return boolean stopped
  function inst.stop()
    if not running and not attached then
      return false
    end
    detach_all()
    running = false
    stop_timer()
    inst.flush()
    return true
  end

  ---@return boolean
  function inst.is_running()
    return running
  end

  ---The file this instance's counters are written to.
  ---
  ---Exists so a command can *say* where the data went. "Is it saved?" is the
  ---question this whole subsystem gets asked most, and answering it with a
  ---path is cheaper than answering it with a paragraph about flush
  ---intervals. Meaningful even with `persist = false`, where it is the file
  ---that would be written if persistence were on — the caller knows which
  ---mode it configured.
  ---@return string
  function inst.data_path()
    return store.data_path(namespace, cache_opts)
  end

  -- -------------------------------------------------------------------------
  -- Public: data
  -- -------------------------------------------------------------------------

  ---Merge everything collected since the last flush into what is on disk.
  ---
  ---Re-reads first, so two Neovim instances sharing a namespace add up rather
  ---than overwrite each other.
  ---@type fun(final?: boolean|"park"): boolean
  local flush_now

  ---@return boolean  # something was counted since the last flush
  function inst._unsaved()
    return not vim.deep_equal(pending, empty_delta())
  end

  ---@param final? boolean|"park"  # the session ends: there is no later flush; "park": do not wait for the lock
  ---@return boolean ok
  function inst.flush(final)
    return registry.quietly(flush_now, final)
  end

  function flush_now(final)
    today = store.today()

    if not cfg.persist then
      store.merge(base, pending, cfg.max_arg_values)
      pending = empty_delta()
      inst._check_reminder(base)
      inst._write_report_file()
      return true
    end

    -- Read, add and write under the lock: without it, two sessions flushing at once each dropped the other's counts.
    -- At the end of the session there is no later flush, so what cannot be added now is put beside the file.
    local ok = false
    local held = store.locked(
      cache_opts,
      final == "park" and 0 or final and FINAL_WAIT_MS or FLUSH_WAIT_MS,
      function()
        local disk_data, load_err = store.load(namespace, cache_opts)
        if load_err and load_err:find("^read failed") then
          -- the file is there and was not read: writing now would replace all it holds with this session
          return
        end
        if load_err then
          -- ERR-11: same reasoning as the constructor's own `base` load above
          -- -- the corrupt file is already backed up, but this flush is about
          -- to overwrite it with just `pending` (this session's counts since
          -- the last flush) merged into an empty aggregate, silently resetting
          -- every earlier count with nothing said about it otherwise.
          notify.warn(
            ("telemetry data for %q could not be read; this flush starts from an empty aggregate, and the original file was kept as a backup (%s)"):format(
              namespace,
              load_err
            )
          )
        end
        local parked = store.parked(namespace, cache_opts)
        for _, waiting in ipairs(parked) do
          store.merge(disk_data, waiting.delta, cfg.max_arg_values)
        end
        store.merge(disk_data, pending, cfg.max_arg_values)
        store.prune(disk_data, cfg.retention_days)

        inst._check_reminder(disk_data)

        ok = store.save(namespace, disk_data, cache_opts)
        if ok then
          base = disk_data
          pending = empty_delta()
          for _, waiting in ipairs(parked) do
            vim.uv.fs_unlink(waiting.path)
          end
        end
      end
    )
    if final and not (held and ok) and next(pending.functions) then
      if store.park(namespace, pending, cache_opts) then
        pending = empty_delta()
      end
    end
    inst._write_report_file()
    return ok
  end

  ---Opt-in (`opts.report_file = true`): keep this namespace's Markdown report
  ---on disk, rewritten at every flush. What makes `renderers/mdview.lua`'s
  ---browser tab self-updating — the relay watches this same path.
  ---Best-effort and silent: a write failure here must not surface as a flush
  ---failure, since the counters themselves already flushed successfully by
  ---the time this runs.
  function inst._write_report_file()
    if not cfg.report_file then
      return
    end
    report_file.write(report_file.namespace_path(namespace, cache_opts), inst.markdown())
  end

  ---@param data RA.Telemetry.Data
  function inst._check_reminder(data)
    local msg = reminder.check(namespace, data, remind_after)
    if not msg then
      return
    end
    -- Queued, not notified directly -- see the module-level "Reminder
    -- batching" block above for why, and `flush_reminders` for what
    -- actually calls `notify.info`.
    pending_reminders[#pending_reminders + 1] = msg
    if not reminder_flush_scheduled then
      reminder_flush_scheduled = true
      vim.schedule(flush_reminders)
    end
  end

  ---@return RA.Telemetry.Data
  local function merged()
    local snapshot = vim.deepcopy(base)
    return store.merge(snapshot, pending, cfg.max_arg_values)
  end

  ---@param report_opts? RA.Telemetry.ReportOpts
  ---@return RA.Telemetry.Report
  function inst.report(report_opts)
    local modes =
      { counting = true, args = false, timing = false, errors = false, call_tree = false }
    for _, tgt in ipairs(targets) do
      modes.args = modes.args or tgt.wants.args
      modes.timing = modes.timing or tgt.wants.time
      modes.errors = modes.errors or tgt.wants.errors
      modes.call_tree = modes.call_tree or tgt.wants.callers
    end

    return report_mod.build(namespace, merged(), {
      running = running,
      disabled = toggle.is_disabled(namespace, cache_opts),
      wrapped = #targets,
      modes = modes,
    }, report_opts)
  end

  ---@param report_opts? RA.Telemetry.ReportOpts
  ---@return string[]
  function inst.lines(report_opts)
    return report_mod.lines(inst.report(report_opts))
  end

  ---@param report_opts? RA.Telemetry.ReportOpts
  ---@return string[]
  function inst.markdown(report_opts)
    return report_mod.markdown(inst.report(report_opts))
  end

  ---"This week vs last week" — day buckets are
  ---already stored, so this reads `merged()` the same way `inst.report`
  ---does; nothing about collection changes for this to exist.
  ---@param compare_opts? { days?: integer }
  ---@return RA.Telemetry.Comparison
  function inst.compare(compare_opts)
    return report_mod.compare(merged(), {
      days = compare_opts and compare_opts.days,
      retention_days = cfg.retention_days,
    })
  end

  ---@param compare_opts? { days?: integer }
  ---@return string[]
  function inst.compare_lines(compare_opts)
    return report_mod.compare_lines(inst.compare(compare_opts))
  end

  ---@param compare_opts? { days?: integer }
  ---@return string[]
  function inst.compare_markdown(compare_opts)
    return report_mod.compare_markdown(inst.compare(compare_opts))
  end

  ---The inverse question: which registered functions were never called? An
  ---exported, documented, never-used function is a maintenance cost, and this
  ---is the set difference between the wrap list and the observed keys.
  ---@return { called: string[], uncalled: string[] }
  function inst.coverage()
    local data = merged()
    local called, uncalled = {}, {}
    for _, tgt in ipairs(targets) do
      local stats = data.functions[tgt.key]
      if stats and (stats.calls or 0) > 0 then
        called[#called + 1] = tgt.key
      else
        uncalled[#uncalled + 1] = tgt.key
      end
    end
    table.sort(called)
    table.sort(uncalled)
    return { called = called, uncalled = uncalled }
  end

  ---Every wrapped key that resolves to a real Lua module path, alongside
  ---that path — the join a consumer (e.g. docmap.nvim matching a
  ---telemetry key back to its static IR) can make.
  ---
  ---Only `wrap_loaded()` targets resolve, plus any `wrap()` call given an
  ---explicit `opts.module_id`: their key is derived from (or asserted
  ---against) a real `package.loaded` path, not a caller-chosen label.
  ---`t.wrap(require("lsp.servers"), "servers")` does NOT resolve on its
  ---own — "servers" is not necessarily "lsp.servers" — and is deliberately
  ---absent here rather than guessed. A key with no entry is "unmatched", not
  ---"zero calls"; those are different claims and must stay distinguishable.
  ---@return table<string, string>  key -> real Lua module path
  function inst.resolved_modules()
    local out = {}
    for _, tgt in ipairs(targets) do
      if tgt.module_id then
        out[tgt.key] = tgt.module_id
      end
    end
    return out
  end

  ---Drop everything collected, in memory and on disk. Wrapping is untouched.
  function inst.reset()
    base = store.empty()
    pending = empty_delta()
    pending.started_at = os.time()
    pending.sessions = 1
    -- The module-id map is structural (which key resolves to which real
    -- path), not a count -- clearing the disk copy would otherwise erase it
    -- until something calls wrap()/wrap_loaded() again, even though the
    -- currently wrapped targets (untouched by reset()) already know it.
    for _, tgt in ipairs(targets) do
      if tgt.module_id then
        pending.modules[tgt.key] = tgt.module_id
      end
    end
    if running then
      note_since()
    end
    -- Same reasoning as the module-id map: `Options.info` is a property of
    -- this instance, not of the counts `reset()` clears.
    pending.info = cfg.info
    -- class and role are structural too
    pending.classes = vim.deepcopy(class_meta)
    if cfg.persist then
      store.clear(namespace, cache_opts)
    end
  end

  -- -------------------------------------------------------------------------
  -- Editor lifecycle
  -- -------------------------------------------------------------------------

  -- Raw augroup rather than autocmd.group(): that caches by name and would
  -- stop re-clearing for a second instance with the same namespace (a
  -- hot-reloaded plugin), leaving the previous instance's callbacks alongside
  -- the new ones instead of replacing them.
  local group =
    vim.api.nvim_create_augroup("ra_telemetry_" .. store.sanitize(namespace), { clear = true })

  autocmd.create("VimLeavePre", function()
    -- Flush is settled; restoring the wrappers is not worth doing at shutdown,
    -- so `stop()` is deliberately not called here — the process is ending and
    -- an unrestored wrapper cannot outlive it.
    pcall(flush_at_exit, inst)
  end, { group = group, desc = "runtime-analysis.telemetry: persist counters on exit" })

  autocmd.create("VimEnter", function()
    -- The one place the reminder is checked outside a flush: a session that
    -- never collects enough to trigger a periodic flush should still tell you
    -- about the week of data already on disk.
    pcall(inst._check_reminder, base)
  end, { group = group, desc = "runtime-analysis.telemetry: lifecycle reminder" })

  instances[#instances + 1] = inst

  ---@type RA.Telemetry.Instance
  return inst
end

-- ---------------------------------------------------------------------------
-- Module-level
-- ---------------------------------------------------------------------------

---Is any of `main` itself or `main.*` present in `package.loaded` yet?
---Checked before `M.auto()` creates an instance, so a plugin that has not
---loaded anything wrappable yet does not leave an empty namespace behind.
---@internal
---@param main string
---@return boolean
local function module_tree_loaded(main)
  if type(package.loaded[main]) == "table" then
    return true
  end
  local dot = main .. "."
  for name, value in pairs(package.loaded) do
    if type(name) == "string" and type(value) == "table" and name:sub(1, #dot) == dot then
      return true
    end
  end
  return false
end

---`@types` modules are pure LuaCATS annotation scaffolding -- anything
---callable in them is a stub, so counting it is noise in every report this
---helper produces. Not `wrap_loaded()`'s own default (that stays
---unopinionated); `M.auto()` is specifically the "instrument a whole plugin
---generically" convenience, where this default earns its keep.
---@internal
---@param name string
---@return boolean
local function default_module_filter(name)
  if name:find("@types", 1, true) then
    return false
  end
  -- The telemetry engine's own internals must never be wrapped. registry.lua's
  -- wrapper fingerprints a call's arguments by calling `fingerprint.of` --
  -- wrap `fingerprint.of` itself (e.g. because a caller's `deep = true`
  -- instrumentation list includes "runtime-analysis.nvim" without excluding
  -- it, the way lib.nvim already has to be) and that call recurses into its
  -- own wrapper without bound: unconditional stack overflow on the very first
  -- argument-profiled call. `registry`, `fingerprint`, and anything else under
  -- this prefix are load-bearing for instrumentation itself, so they are
  -- structurally never a valid wrap target, regardless of which plugin's
  -- `main` a caller is walking.
  if name == "runtime-analysis.telemetry" or name:find("^runtime%-analysis%.telemetry%.") then
    return false
  end
  return true
end

---The `retention_days` of every instance created from now on that does not pass its own: how many days of
---per-day timing stay on disk. A measurement period longer than the default 30 days needs a larger one,
---or its first days are gone before the export. nil restores 30.
---@param days integer|nil
function M.set_retention_days(days)
  if days == nil then
    DEFAULTS.retention_days = 30
    return
  end
  if type(days) ~= "number" or days < 1 or days ~= math.floor(days) then
    error(
      ("telemetry.set_retention_days: a whole number of days >= 1, got %s"):format(tostring(days)),
      2
    )
  end
  DEFAULTS.retention_days = days
end

---The default `retention_days` (`M.set_retention_days`).
---@return integer
function M.retention_days()
  return DEFAULTS.retention_days
end

---The code state of the repository `dir` is in, for `Options.info`: `{ branch, commit }`, read from the
---files in `.git` (no `git` process, cheap enough for every plugin at startup). nil when `dir` is in no
---repository, the files cannot answer it the way git would, or lib.nvim is too old to read them.
---A later analysis uses it to tell which code the numbers were measured on.
---@param dir string|nil
---@return table<string, string>|nil  # `commit`, and `branch` when HEAD is on one
function M.code_info(dir)
  if type(dir) ~= "string" or dir == "" then
    return nil
  end
  local ok, files = pcall(require, "lib.nvim.git.files")
  if not ok or type(files) ~= "table" or type(files.head) ~= "function" then
    return nil
  end
  local ok_head, head = pcall(files.head, dir)
  if not ok_head or type(head) ~= "table" or type(head.sha) ~= "string" then
    return nil
  end
  return { branch = head.branch, commit = head.sha }
end

---Convenience wrapper around `new()` + `wrap()`/`wrap_loaded()` + `start()`
---for the shape every "auto-instrument on load" caller needs, regardless of
---which plugin manager drives it: given a namespace and a plugin's root Lua
---module, wrap it (its whole loaded subtree if `deep`, else just its façade)
---and start counting. What stays out on purpose: hooking a load event
---(`User LazyLoad` or equivalent) and resolving `main` from a plugin spec are
---plugin-manager-specific, and deciding *which* plugins get *which* settings
---is the caller's own policy -- neither belongs in a generic library.
---@param opts RA.Telemetry.AutoOpts
---@return RA.Telemetry.Instance|nil instance  # nil when nothing of `main` is loaded yet
function M.auto(opts)
  local main = opts.main
  if type(main) ~= "string" or main == "" or not module_tree_loaded(main) then
    return nil
  end

  local t =
    M.new({ namespace = opts.namespace, persist = opts.persist, dir = opts.dir, info = opts.info })
  if opts.deep then
    t.wrap_loaded(main, { module_filter = opts.module_filter or default_module_filter })
  else
    -- `lua/<main>/init.lua` is reachable as both "<main>" and "<main>.init",
    -- and which key lands in package.loaded depends on how the plugin's own
    -- config required it -- gating on the bare name alone would silently
    -- skip a plugin that happened to load via the ".init" form.
    t.wrap(package.loaded[main] or package.loaded[main .. ".init"])
  end
  t.start({
    profile_args = opts.profile_args or nil,
    time = opts.timing or nil,
    -- on unless asked off: the Errors column stays empty otherwise (a raise costs one pcall)
    errors = opts.errors ~= false or nil,
  })
  return t
end

---Every live instance, so one command can report across all of them without
---each plugin having to register itself somewhere.
---@return RA.Telemetry.Instance[]
function M.instances()
  return vim.list_slice(instances, 1, #instances)
end

---@param namespace string
---@return RA.Telemetry.Instance|nil
function M.get(namespace)
  for _, inst in ipairs(instances) do
    if inst.namespace == namespace then
      return inst
    end
  end
  return nil
end

---Read a namespace's telemetry data straight off disk, without creating a
---live instance for it.
---
---For a consumer that only wants to know what happened in *some other*
---Neovim session — docmap.nvim's dead-function join is the motivating
---case: a fresh `:DocMap check` run has no telemetry instance for the tree
---it is analyzing, and standing one up just to read counts would start
---collecting for a namespace nothing intends to keep running.
---
---Returns `nil` when nothing was ever persisted for `namespace`, deliberately
---distinct from a well-formed empty table — a caller has to be able to tell
---"telemetry was never enabled here" from "enabled, and zero calls were
---recorded". Collapsing those two would render an unanalyzed tree as a
---graveyard instead of "no data" (see the module doc-comment's LIMITS).
---@param namespace string
---@param opts? Lib.Cache.Opts
---@return RA.Telemetry.Data|nil
function M.load(namespace, opts)
  if type(namespace) ~= "string" or namespace == "" then
    return nil
  end
  return store.load_readonly(namespace, opts or { dir = paths.dir() })
end

---How many named snapshots a namespace keeps before `M.snapshot` starts
---evicting the oldest — confirmed with the user (2026-08-10) rather than
---left unbounded, the same growth concern `retention_days`
---already exists for on the live aggregate's own day buckets.
M.SNAPSHOT_RETENTION = 20

---Capture the current aggregate for `namespace` under a name, without
---resetting the live counters.
---
---**Always explicit.** Nothing in this module ever calls this on its own —
---no auto-snapshot on `disable()`, on a flush, on an interval. The only
---call site is `:RATelemetry snapshot [name]`, confirmed the same day as
---`M.SNAPSHOT_RETENTION` itself: an unexpected snapshot is a worse failure
---mode than a missed one, since it silently starts evicting a namespace's
---older, possibly still-wanted snapshots.
---
---If a live instance exists, flushed first — the snapshot has to reflect
---calls already collected but not yet on disk, or "snapshot now" would
---sometimes mean "snapshot as of the last periodic flush" depending on
---timing. If none exists, whatever is already on disk (the aggregate from
---the last flush, by any process sharing this namespace) is captured as is.
---Best-effort local hostname, for `M.snapshot()`'s default device tag.
---Never raises: an exotic sandboxed environment with no hostname API is a
---missing tag, not a broken snapshot.
---@internal
---@return string|nil
local function local_hostname()
  local ok, name = pcall(uv.os_gethostname)
  return (ok and type(name) == "string" and name ~= "") and name or nil
end

---@param namespace string
---@param name? string Default: a timestamp (`tostring(os.date("%Y-%m-%dT%H-%M-%S"))`),
---filesystem- and sort-friendly — `M.list_snapshots` relies on neither for
---ordering (it reads `mtime`), but a caller listing raw filenames still
---benefits from one that sorts the way it reads.
---@param opts? { device?: string|false } `device` tags the snapshot's own
---`info.device` (rendered wherever `Data.info` already renders — no new
---rendering code needed) — the point being telling apart two snapshots of
---the same namespace taken on different machines, the case that motivated
---this: read data, change something on machine A, read again on machine B,
---compare. Defaults to `vim.uv.os_gethostname()`; pass an explicit string to
---override, or `false` to record no device at all.
---@return string|nil saved_name `nil` when nothing could be captured at all
---(no live instance and nothing was ever persisted for `namespace`).
---@return string|nil err why, when there was something to capture and it was not saved
function M.snapshot(namespace, name, opts)
  if type(namespace) ~= "string" or namespace == "" then
    return nil
  end
  opts = opts or {}

  local inst = M.get(namespace)
  local cache_opts = (inst and inst._cache_opts) or { dir = paths.dir() }
  -- Per-instance `opts.snapshot_retention` (`telemetry.new({snapshot_retention=N,
  -- ...})`) wins when the namespace has a live instance with one set;
  -- `M.SNAPSHOT_RETENTION` is the fallback both for a namespace with no
  -- live instance and for one whose instance never set an override.
  local keep = (inst and inst._snapshot_retention) or M.SNAPSHOT_RETENTION

  -- the snapshot is read from disk: without this session's counts there it would be taken for complete
  if inst and not inst.flush() then
    return nil, "the counts of this session could not be written; no snapshot was saved"
  end

  local data = store.load_readonly(namespace, cache_opts)
  if not data then
    return nil
  end

  local device = opts.device
  if device == nil then
    device = local_hostname()
  end
  if device then
    -- A copy, not a mutation of `data` in place: `data` is whatever
    -- `store.load_readonly` handed back, and the live instance (if any)
    -- must never see a `device` key appear in its own `info`.
    data = vim.tbl_extend("force", {}, data, {
      info = vim.tbl_extend("force", {}, data.info or {}, { device = device }),
    })
  end

  local snapshot_name = store.sanitize_snapshot_name(name or tostring(os.date("%Y-%m-%dT%H-%M-%S")))
  local ok = store.save_snapshot(namespace, snapshot_name, data, cache_opts)
  if not ok then
    return nil, "the snapshot file could not be written"
  end

  store.evict_old_snapshots(namespace, keep, cache_opts)
  return snapshot_name
end

---Every snapshot saved for `namespace`, newest first — for a picker UI
---(`:RATelemetry snapshot list`, or docmap.nvim's own Telemetry
---panel once this ships) to build a list from.
---@param namespace string
---@param opts? Lib.Cache.Opts
---@return RA.Telemetry.SnapshotInfo[]
function M.list_snapshots(namespace, opts)
  if type(namespace) ~= "string" or namespace == "" then
    return {}
  end
  local inst = M.get(namespace)
  return store.list_snapshots(
    namespace,
    opts or (inst and inst._cache_opts) or { dir = paths.dir() }
  )
end

---Read one named snapshot back — `nil` when `name` was never saved for
---`namespace` (or was and has since been evicted by `M.SNAPSHOT_RETENTION`).
---@param namespace string
---@param name string
---@param opts? Lib.Cache.Opts
---@return RA.Telemetry.Data|nil
function M.load_snapshot(namespace, name, opts)
  if type(namespace) ~= "string" or namespace == "" or type(name) ~= "string" or name == "" then
    return nil
  end
  local inst = M.get(namespace)
  return store.load_snapshot(
    namespace,
    name,
    opts or (inst and inst._cache_opts) or { dir = paths.dir() }
  )
end

---Diff two named snapshots' function call counts against each other — the
---"read data, change something, read again, compare" workflow `M.compare`
---cannot answer (that one reads one dataset's own rolling day buckets, not
---two independent captures, possibly from different machines via
---`M.snapshot`'s own `device` tag).
---@param namespace string
---@param name_a string  The earlier snapshot's name.
---@param name_b string  The later snapshot's name.
---@param opts? Lib.Cache.Opts
---@return RA.Telemetry.SnapshotComparison|nil `nil` when either snapshot is missing.
function M.compare_snapshots(namespace, name_a, name_b, opts)
  local data_a = M.load_snapshot(namespace, name_a, opts)
  local data_b = M.load_snapshot(namespace, name_b, opts)
  if not data_a or not data_b then
    return nil
  end
  return report_mod.compare_snapshots(namespace, name_a, name_b, data_a, data_b)
end

---@param opts? RA.Telemetry.ReportOpts
---@return RA.Telemetry.Report[]
function M.report_all(opts)
  local out = {}
  for _, inst in ipairs(instances) do
    out[#out + 1] = inst.report(opts)
  end
  return out
end

---One combined Markdown document across every live instance — what
---`:RATelemetry open` (no namespace) renders. See `inst.markdown()` for the
---per-instance form.
---@param opts? RA.Telemetry.ReportOpts
---@return string[]
function M.markdown_all(opts)
  return report_mod.markdown_all(M.report_all(opts))
end

---@internal
---Build a report for a namespace purely from what is on disk — no live
---instance exists (or the caller does not want to ask one). Shared by
---`M.export_all` and `M.status_reports`, which both face the identical
---problem for a namespace with no live instance: neither remembers what a
---since-gone instance was started with, so `modes` is inferred from which
---fields the stored calls actually populated (an `args` bucket on any entry
---means argument profiling was on, etc.) rather than guessed at, and
---`wrapped` is read back from `Data.modules` (every function
---`wrap_loaded()` ever registered, whether or not it was called — the
---accurate disk-only substitute for "how many functions are wrapped right
---now"). `running` is always false — nothing here is live.
---@param namespace string
---@param data RA.Telemetry.Data
---@param cache_opts Lib.Cache.Opts
---@param report_opts? RA.Telemetry.ReportOpts
---@return RA.Telemetry.Report
local function synth_report(namespace, data, cache_opts, report_opts)
  local modes = { counting = true, args = false, timing = false, errors = false, call_tree = false }
  for _, stats in pairs(data.functions or {}) do
    modes.args = modes.args or stats.args ~= nil
    modes.timing = modes.timing or stats.timing ~= nil
    modes.errors = modes.errors or (stats.errors or 0) > 0 or stats.error_fp ~= nil
    modes.call_tree = modes.call_tree or stats.callers ~= nil
  end

  local meta = {
    running = false,
    disabled = toggle.is_disabled(namespace, cache_opts),
    wrapped = vim.tbl_count(data.modules or {}),
    modes = modes,
  }
  return report_mod.build(namespace, data, meta, report_opts)
end

---Oldest and newest day with a per-day record, as "YYYY-MM-DD" (the keys are sortable); nil for none.
---@param days table<string, any>|nil
---@return string|nil oldest
---@return string|nil newest
local function day_range(days)
  local oldest, newest
  for day in pairs(days or {}) do
    if oldest == nil or day < oldest then
      oldest = day
    end
    if newest == nil or day > newest then
      newest = day
    end
  end
  return oldest, newest
end

---The code state of this plugin itself (`code_info` of its repository), nil when it is not a git checkout.
---@return table<string, string>|nil  # `commit`, and `branch` when HEAD is on one
local function own_code_info()
  local src = debug.getinfo(1, "S").source:gsub("^@", "")
  -- <root>/lua/runtime-analysis/telemetry/init.lua
  local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(src))))
  return M.code_info(root)
end

---The overview of one export: where and when it was made, with which retention and code, and per exported namespace
---the collection start, sessions, function count, day range and code state; namespaces left out stand there with the
---reason, their data does not.
---@param host string
---@param exported { namespace: string, data: RA.Telemetry.Data, gaps?: RA.Telemetry.Gaps }[]
---@param skipped { namespace: string, reason: string }[]
---@return table
local function build_manifest(host, exported, skipped)
  local namespaces = {}
  for _, e in ipairs(exported) do
    local oldest, newest = day_range(e.data.days)
    namespaces[#namespaces + 1] = {
      namespace = e.namespace,
      started_at = e.data.started_at,
      sessions = e.data.sessions,
      functions = vim.tbl_count(e.data.functions or {}),
      oldest_day = oldest,
      newest_day = newest,
      info = e.data.info,
      -- absent without a running instance: unknown, not zero
      coverage = e.gaps and { modules = e.gaps.modules, functions = e.gaps.functions } or nil,
    }
  end
  return {
    host = host,
    exported_at = os.time(),
    retention_days = DEFAULTS.retention_days,
    code = own_code_info(),
    namespaces = namespaces,
    skipped = skipped,
  }
end

---Name and version of the `<ns>.json` envelope `export_all` writes. Separate from the data's own `version`
---(the store's layout): this one says which fields surround `data`.
local EXPORT_SCHEMA = "runtime-telemetry-export/1"

---The function keys the running instances of this process wrap for `namespace`, sorted and without duplicates.
---nil when no running instance records into this store: a reader must be able to tell "unknown" from "none".
---@param namespace string
---@param dir string
---@return string[]|nil keys
---@return table<string, string> modules  # key -> module path the running instances resolved
---@return RA.Telemetry.Gaps|nil gaps  # what they do not measure
local function wrapped_of(namespace, dir)
  local keys, modules, gaps
  for _, inst in ipairs(instances) do
    if inst.namespace == namespace and inst.is_running() and inst._cache_opts.dir == dir then
      keys, modules = keys or {}, modules or {}
      for _, key in ipairs(inst.wrapped_keys()) do
        keys[key] = true
      end
      for key, path in pairs(inst.resolved_modules()) do
        modules[key] = path
      end
      gaps = require("runtime-analysis.telemetry.gaps").merge(gaps, inst.gaps())
    end
  end
  if not keys then
    return nil, {}
  end
  local out = vim.tbl_keys(keys)
  table.sort(out)
  return out, modules, gaps
end

---Startup cost of the module roots this namespace's keys resolve to, or nil when startup attribution did not run in
---this session or knows none of them. The join is the one `cost_vs_use` makes (real module paths, no name guessing).
---@param namespace string
---@param modules table<string, string>  # key -> module path
---@param startup_report RA.Telemetry.Startup.Report
---@return { root: string, self_ms: number }[]|nil
local function startup_of(namespace, modules, startup_report)
  local matched =
    require("runtime-analysis.telemetry.cost_vs_use").build(namespace, modules, 0, startup_report)
  if #matched.matched_roots == 0 then
    return nil
  end
  local self_ms = {}
  for _, r in ipairs(startup_report.roots) do
    self_ms[r.root] = r.self_ms
  end
  local out = {}
  for _, root in ipairs(matched.matched_roots) do
    out[#out + 1] = { root = root, self_ms = self_ms[root] }
  end
  return out
end

local export_prepare

---Render every namespace's aggregate to its own Markdown file under
---`target_dir` — live this process, live a different one, or no live
---instance at all. `markdown_all()`'s own combined document only ever sees
---`instances` (this process's live ones); this instead starts from
---`store.namespaces()`, so a namespace nothing has loaded THIS session still
---gets exported from whatever it last flushed. See `synth_report` for how a
---disk-only namespace's report is built.
---
---Beside each `<ns>.md` goes `<ns>.json`: the raw aggregate as the store holds it, wrapped with `schema`, the
---namespace, the time and the host it was exported on, the `wrapped` keys of this process's running instances (absent
---without one) and the `startup` cost of the module roots the namespace resolves to (absent without a measurement). The Markdown is for reading; a later analysis needs the numbers the Markdown
---rounds or leaves out (per-day timing, buckets, argument fingerprints) and must be able to tell two machines apart.
---Live instances of this process are flushed first, so the export is not up to a flush interval behind.
---
---`opts.exclude` (else the list `set_export_exclude` configured) leaves namespaces out; `opts.only` exports just
---these and ignores the exclude list, which is how an excluded namespace still gets exported somewhere else.
---
---With the JSON files goes `manifest.json`, the overview of the whole export (see `build_manifest`), so an inventory
---reads one file instead of guessing from commit addresses and report timestamps.
---@param target_dir string
---@param opts? { dir?: string, report_opts?: RA.Telemetry.ReportOpts, exclude?: string[], only?: string[], json?: boolean }
---@return string[] written  # Markdown paths written, one per exported namespace
---@return string[] failed   # namespaces that had data but could not be read or written
---@return string[] json_written  # the `<ns>.json` beside each Markdown file (empty with `json = false`)
---@return string|nil manifest  # the `manifest.json` written with the JSON files, nil with `json = false` or on a failed write
function M.export_all(target_dir, opts)
  -- the export's own calls into the libraries it measures are not the reader's
  return registry.quietly(function()
    local job = export_prepare(target_dir, opts)
    for _, namespace in ipairs(job.namespaces) do
      job.step(namespace)
    end
    return job.finish()
  end)
end

---`export_all` spread over the event loop, one namespace per turn, for a run nobody asked for and that must not be
---felt. The files are the same.
---@param target_dir string
---@param opts? table  # as `export_all`; `ready` (a function): a step waits while it answers false
---@param done fun(written: string[], failed: string[])
function M.export_all_async(target_dir, opts, done)
  local job = registry.quietly(export_prepare, target_dir, opts)
  local at = 0
  local function next_step()
    if opts and opts.ready and not opts.ready() then
      return vim.defer_fn(next_step, 500)
    end
    at = at + 1
    local namespace = job.namespaces[at]
    local ok, err = pcall(registry.quietly, namespace and job.step or job.finish, namespace)
    if not ok then
      done({}, { tostring(err) })
    elseif namespace then
      vim.defer_fn(next_step, 20)
    else
      done(job.written, job.failed)
    end
  end
  vim.defer_fn(next_step, 20)
end

---@param target_dir string
---@param opts table|nil
function export_prepare(target_dir, opts)
  opts = opts or {}
  local cache_opts = { dir = opts.dir or paths.dir() }
  local only = opts.only and #opts.only > 0 and opts.only or nil
  local exclude = only and {} or (opts.exclude or M.export_exclude())

  pcall(M.flush_all)

  -- `share` changes what goes out, for a copy that leaves the machine by itself (telemetry/drop.lua)
  local share = opts.share or {}
  local host = share.host or (vim.uv or vim.loop).os_gethostname()
  local startup_report = require("runtime-analysis.telemetry.startup").report()
  local written, failed, json_written = {}, {}, {}
  local exported, skipped = {}, {}
  local job = { namespaces = store.namespaces(cache_opts), written = written, failed = failed }
  function job.step(namespace)
    local wanted = (not only or vim.tbl_contains(only, namespace))
      and not vim.tbl_contains(exclude, namespace)
    if not wanted then
      skipped[#skipped + 1] = {
        namespace = namespace,
        reason = vim.tbl_contains(exclude, namespace) and "excluded by export.exclude"
          or "not in the --only list",
      }
    end
    local data, load_err
    if wanted then
      data, load_err = store.load_readonly(namespace, cache_opts)
      if
        not data
        and not load_err
        and not vim.uv.fs_stat(store.data_path(namespace, cache_opts))
      then
        -- removed between listing and reading: there is nothing left to export
        skipped[#skipped + 1] = { namespace = namespace, reason = "removed while exporting" }
      elseif not data then
        -- the store lists it, so there is data: an export without it must not look complete
        skipped[#skipped + 1] =
          { namespace = namespace, reason = "unreadable: " .. tostring(load_err or "read failed") }
        -- the daily copy keeps what it has of such a namespace and goes on
        if not opts.share then
          failed[#failed + 1] = namespace
        end
      end
    end
    if data and share.data then
      data = share.data(data)
    end
    if data then
      local base = target_dir .. "/" .. store.sanitize(namespace)
      local gaps
      local report = synth_report(namespace, data, cache_opts, opts.report_opts)
      local main = base .. (share.markdown == false and ".json" or ".md")
      local ok = share.markdown == false
        or report_file.write(base .. ".md", report_mod.markdown(report))
      if ok and opts.json ~= false then
        local wrapped, live_modules
        wrapped, live_modules, gaps = wrapped_of(namespace, cache_opts.dir)
        local modules = vim.tbl_extend("force", {}, data.modules or {}, live_modules)
        -- per function, only additions: `class` and `role` of the ones a factory led to
        for key, meta in pairs(data.classes or {}) do
          local stats = data.functions[key]
          if stats then
            stats.class, stats.role, stats.module = meta.class, meta.role, meta.module
          end
        end
        local record = {
          schema = EXPORT_SCHEMA,
          namespace = namespace,
          exported_at = os.time(),
          host = host,
          wrapped = wrapped,
          gaps = gaps,
          startup = startup_of(namespace, modules, startup_report),
          data = data,
        }
        if share.record then
          share.record(base .. ".json", record)
          gaps = record.gaps
        end
        local encoded = require("lib.lua.json").encode(record)
        ok = encoded ~= nil and report_file.write(base .. ".json", { encoded }) or false
        if ok then
          json_written[#json_written + 1] = base .. ".json"
        end
      end
      if ok then
        written[#written + 1] = main
        exported[#exported + 1] = { namespace = namespace, data = data, gaps = gaps }
      else
        failed[#failed + 1] = namespace
      end
    end
  end

  function job.finish()
    local manifest
    if opts.json ~= false then
      local overview = build_manifest(host, exported, skipped)
      if share.manifest then
        share.manifest(overview)
      end
      local encoded = require("lib.lua.json").encode(overview)
      if encoded ~= nil and report_file.write(target_dir .. "/manifest.json", { encoded }) then
        manifest = target_dir .. "/manifest.json"
      end
    end
    return written, failed, json_written, manifest
  end
  return job
end

---@type string[]
local export_exclude = {}

---Namespaces `export_all` leaves out unless named in `opts.only` (a namespace that belongs in a different archive,
---say a work vault). `nil` or `{}` clears the list.
---@param list string[]|nil
function M.set_export_exclude(list)
  if list ~= nil and type(list) ~= "table" then
    error("telemetry export exclude must be a list of namespaces, got " .. type(list), 2)
  end
  local out = {}
  for _, name in ipairs(list or {}) do
    if type(name) == "string" and name ~= "" then
      out[#out + 1] = name
    end
  end
  export_exclude = out
end

---The namespaces `export_all` leaves out by default (a copy).
---@return string[]
function M.export_exclude()
  return vim.list_slice(export_exclude, 1, #export_exclude)
end

---@type string|(fun(): string|nil)|nil
local export_spec = nil

---Set where `:RATelemetry export-all` writes when it is given no directory: a path, or a function that returns one
---(or nil for "no target", so the command still asks for an argument). `nil` clears it.
---@param spec string|(fun(): string|nil)|nil
function M.set_export_dir(spec)
  if spec ~= nil and type(spec) ~= "string" and type(spec) ~= "function" then
    error("telemetry export dir must be a string or a function, got " .. type(spec), 2)
  end
  export_spec = (spec ~= "" and spec) or nil
end

---The directory `export-all` uses without an argument, with `~` and environment variables expanded, or nil when none
---is configured (or the function gave none).
---@return string|nil
function M.export_dir()
  local spec = export_spec
  if type(spec) == "function" then
    local ok, got = pcall(spec)
    spec = ok and got or nil
  end
  if type(spec) ~= "string" or spec == "" then
    return nil
  end
  -- A configured "~/..." or "$VAR/..." is meant as the user's folder, not a folder named "~" in the cwd.
  return vim.fs.normalize(spec)
end

---`dir` itself when it does not exist yet, else the first free `dir_2`, `dir_3`, ...: an export is never written
---over an earlier one by accident.
---@param dir string
---@return string
function M.fresh_dir(dir)
  local candidate, n = dir, 1
  while vim.uv.fs_stat(candidate) do
    n = n + 1
    candidate = ("%s_%d"):format(dir, n)
  end
  return candidate
end

---Every namespace this plugin knows about by name, sorted — live in this
---process (`instances`) unioned with everything ever persisted
---(`store.namespaces()`). Neither source alone is "every namespace": a
---plugin loaded this session but never flushed is missing from the second,
---and one that recorded last week and has not loaded yet is missing from
---the first.
---
---Names only, and deliberately cheap: `M.status_reports()` below builds a
---whole report per namespace (and flushes every live instance to do it),
---which is far too much work for `:RATelemetry <Tab>`'s own completion
---list — the other caller of this.
---@param opts? { dir?: string }
---@return string[] namespaces
function M.known_namespaces(opts)
  local cache_opts = { dir = (opts and opts.dir) or paths.dir() }

  local names, seen = {}, {}
  for _, namespace in ipairs(store.namespaces(cache_opts)) do
    if not seen[namespace] then
      seen[namespace] = true
      names[#names + 1] = namespace
    end
  end
  for _, inst in ipairs(instances) do
    if not seen[inst.namespace] then
      seen[inst.namespace] = true
      names[#names + 1] = inst.namespace
    end
  end

  table.sort(names)
  return names
end

---Every namespace this plugin knows about, live this process right now or
---only ever persisted — `:RATelemetry status`'s one building block. Neither
---`M.report_all()` (`instances`, this process's live ones only) nor
---`store.namespaces()` (the cache directory only) answers "every namespace"
---on its own; this is the union of both, one row each, sorted by namespace.
---
---A live instance is flushed and asked for its own `report()` — the
---authoritative answer for "which mode is it recording in *right now*",
---since a fresh `:RATelemetry setup` can change that before any call under
---the new policy has been persisted. Everything else falls back to
---`synth_report` — inferred from whatever the data on disk actually
---contains.
---
---**Best-effort across cache directories, like `M.disabled()`/
---`M.export_all()` before it.** `store.namespaces()` only scans one
---directory (`opts.dir` or the default); a namespace persisted under a
---live instance's own custom `dir` is still found via `instances` even so —
---but one persisted under a custom `dir` with NO live instance this session
---stays invisible here, the same acknowledged gap those two already have.
---@param opts? { dir?: string, report_opts?: RA.Telemetry.ReportOpts }
---@return RA.Telemetry.StatusRow[]
function M.status_reports(opts)
  opts = opts or {}
  local cache_opts = { dir = opts.dir or paths.dir() }

  local live_by_ns = {}
  for _, inst in ipairs(instances) do
    live_by_ns[inst.namespace] = inst
  end

  local names = M.known_namespaces({ dir = cache_opts.dir })

  local rows = {}
  for _, namespace in ipairs(names) do
    local inst = live_by_ns[namespace]
    local this_cache_opts = (inst and inst._cache_opts) or cache_opts

    local report
    if inst then
      inst.flush()
      report = inst.report(opts.report_opts)
    else
      -- `namespace` came from `store.namespaces(cache_opts)` or a live
      -- instance's own table — either way something was persisted for it,
      -- so `load_readonly` cannot come back nil here.
      local data = store.load_readonly(namespace, this_cache_opts)
      assert(data, ("status_reports(): %q listed but nothing persisted"):format(namespace))
      report = synth_report(namespace, data, this_cache_opts, opts.report_opts)
    end

    local path = store.data_path(namespace, this_cache_opts)
    local stat = uv.fs_stat(path)

    rows[#rows + 1] = {
      report = report,
      live = inst ~= nil,
      data_path = path,
      data_bytes = stat and stat.size or nil,
    }
  end
  return rows
end

---Start every live instance that is not already running. Symmetric with
---`M.stop_all()` — added alongside it rather than left as the inline loop
---`:RATelemetry start` (bare) already had, so a caller wanting "every
---instance" has one real function to call instead of reaching into
---`M.instances()` itself.
---@return integer started
function M.start_all()
  local n = 0
  for _, inst in ipairs(instances) do
    if inst.start() then
      n = n + 1
    end
  end
  return n
end

---@return integer flushed
function M.flush_all()
  local n = 0
  for _, inst in ipairs(instances) do
    if inst.flush() then
      n = n + 1
    end
  end
  return n
end

---@return integer stopped
function M.stop_all()
  local n = 0
  for _, inst in ipairs(instances) do
    if inst.stop() then
      n = n + 1
    end
  end
  return n
end

---Persistently disable a namespace: survives restarts, and takes effect
---without the caller who wired up `t.start()` needing to change anything —
---see `runtime-analysis.telemetry.toggle` for why this is not just `inst.stop()`.
---Stops a live instance immediately if one exists; works even if none does
---(e.g. disabling a plugin before it has loaded this session).
---
---If a live instance already exists, the flag is persisted to ITS cache dir
---(same one `inst.start()` will check) rather than the default — matters
---only for an instance created with a custom `opts.dir`. Disabling a
---not-yet-created namespace always uses the default dir, since nothing yet
---knows what dir a future instance will pick.
---@param namespace string
---@return boolean saved  # false: stopped for this session only, the flag could not be written
function M.disable(namespace)
  local inst = M.get(namespace)
  local saved = toggle.disable(namespace, inst and inst._cache_opts or nil)
  if inst then
    inst.stop()
  end
  return saved
end

---Clear a persistent disable. Resumes a live instance immediately if one
---exists (with whatever `start()` options it was last given).
---@param namespace string
---@return boolean saved  # false: the flag could not be changed on disk
function M.enable(namespace)
  local inst = M.get(namespace)
  local saved = toggle.enable(namespace, inst and inst._cache_opts or nil)
  if inst then
    inst.start()
  end
  return saved
end

---@param namespace string
---@return boolean
function M.is_disabled(namespace)
  local inst = M.get(namespace)
  return toggle.is_disabled(namespace, inst and inst._cache_opts or nil)
end

---Every namespace currently persisted as disabled, sorted. Best-effort: only
---sees the default cache dir, so a namespace disabled under a live instance's
---custom `opts.dir` will not appear here even though `is_disabled()` for that
---exact namespace still returns correctly.
---@return string[]
function M.disabled()
  return toggle.disabled_list()
end

---Is any of `main` itself or `main.*` loaded yet? The same check `M.auto()`
---already makes before standing up an instance, exposed for a caller (
---`telemetry.lazy`'s own `M.candidates()`, `:RATelemetrySetupAll`'s source
---list) that needs to know *whether* wrapping `main` would find anything to
---wrap without actually calling `M.auto()` and creating an instance to find
---out.
---@type fun(main: string): boolean
M.module_loaded = module_tree_loaded

---The `module_filter` `M.auto()` applies by default: excludes `@types`
---scaffolding and this module's own telemetry internals (wrapping
---`fingerprint.of` recurses into itself without bound — see the function's
---own doc-comment). Exported so any other caller building a `wrap_loaded()`
---call by hand (`telemetry.setup_all`'s own re-wrap step, chiefly) gets the
---identical default rather than a second copy that could drift from it.
---@type fun(name: string): boolean
M.default_module_filter = default_module_filter

---@type RA.Telemetry
return M
