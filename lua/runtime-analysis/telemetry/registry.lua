---@module 'runtime-analysis.telemetry.registry'
--- Module-level bookkeeping for every installed wrapper, shared by all
--- telemetry instances.
---
--- WHY THIS IS SHARED RATHER THAN PER-INSTANCE
--- If two instances (say lib.nvim's and lsp.nvim's) both wrapped the same
--- function, the naive design nests wrappers: both count the call, and the
--- inner one restoring first leaves the outer holding a wrapper it will later
--- reinstall as "the original" — instrumentation stuck on with nothing to
--- notice it. So a function is wrapped at most ONCE, here, and instances
--- subscribe to it. Restore happens when the last subscriber detaches, and
--- double counting is structurally impossible rather than merely unlikely.
---
--- Everything in this file is on the hot path when telemetry is running. It
--- does exactly two things per call in the cheapest mode: index a table and
--- add one integer. No clock reads, no `vim.*`, nothing that would make a
--- wrapper unsafe in a fast event context.

local uv = vim.uv or vim.loop

local fingerprint = require("runtime-analysis.telemetry.fingerprint")

local M = {}

local unpack_ = table.unpack or unpack

--- `{ original(...) }` loses everything after a nil, and a wrapped function
--- returning `1, nil, 3` must still return `1, nil, 3`. Capture the arity.
local pack = table.pack or function(...)
  return { n = select("#", ...), ... }
end

--- Above 0 while telemetry does its own work (a flush, an export): it calls the same libraries it measures, and
--- those calls are not the reader's.
M.quiet_depth = 0

---Run `fn` without counting what it calls. `fn` must not yield: the depth is restored when it returns, and a
---coroutine left suspended would keep everything uncounted. Flush and export do not (a spec checks it); `vim.wait`
---inside them does not yield, but callbacks it runs meanwhile are not counted either.
---@param fn function
---@return any ...
function M.quietly(fn, ...)
  M.quiet_depth = M.quiet_depth + 1
  local res = pack(pcall(fn, ...))
  M.quiet_depth = M.quiet_depth - 1
  if not res[1] then
    error(res[2], 0)
  end
  return unpack_(res, 2, res.n)
end

--- container table -> field name -> site
---@type table<table, table<string, table>>
local sites = setmetatable({}, { __mode = "k" })

--- wrapper -> its site. Weak on both sides: the site holds its wrapper, so weak keys alone would never free an entry
--- (LuaJIT has no ephemerons), and the wrapper keeps its site alive anyway.
---@type table<function, table>
local by_wrapper = setmetatable({}, { __mode = "kv" })

---True when every subscriber of `site` gives way to `namespace` (`wants.yields_to`).
---@param site table
---@param namespace string|nil
---@return boolean
local function all_yield_to(site, namespace)
  for _, s in ipairs(site.subs) do
    if s.yields_to ~= namespace then
      return false
    end
  end
  return namespace ~= nil and #site.subs > 0
end

-- ---------------------------------------------------------------------------
-- Flags
-- ---------------------------------------------------------------------------

---Recompute the per-site "does anyone want this?" flags. Called whenever the
---subscriber set or an instance's mode changes — never per call.
---@internal
---@param site table
local function refresh(site)
  local args, time, errors, outermost, callers = false, false, false, false, false
  local sample_rate, sample_blocked = nil, false
  local inner_root = nil
  local subs = site.subs
  for i = 1, #subs do
    local s = subs[i]
    args = args or s.args
    time = time or s.time
    errors = errors or s.errors
    outermost = outermost or s.outermost_only
    callers = callers or s.callers
    inner_root = inner_root or s.inner

    -- sampling is the MINIMUM (most eager) rate any
    -- subscriber that actually wants expensive work asks for -- so the
    -- pickiest subscriber's own sample size is never starved by a laxer
    -- one. A subscriber that wants expensive work with NO sample opt of
    -- its own needs every call in full, which makes sampling unsafe for
    -- this site at all: `sample_blocked` overrides any rate collected
    -- from other subscribers rather than the two silently coexisting.
    if s.args or s.time or s.errors or s.outermost_only or s.callers then
      if s.sample then
        if not sample_rate or s.sample < sample_rate then
          sample_rate = s.sample
        end
      else
        sample_blocked = true
      end
    end
  end
  site.needs_args = args
  site.needs_time = time
  site.needs_errors = errors
  site.needs_depth = outermost
  site.needs_callers = callers
  site.inner_root = inner_root
  site.sample_rate = (not sample_blocked) and sample_rate or nil
end

---@param site table
---@param fp string|nil
---@param dur number|nil
---@param errored boolean
---@param err_fp string|nil
---@param caller_key string|nil `"short_src:currentline"` of the immediate caller, or nil when nobody wants it or `debug.getinfo` returned nothing (a C caller, e.g. `vim.schedule`'s own dispatch)
---@internal
local function dispatch(site, fp, dur, errored, err_fp, caller_key, inner)
  if M.quiet_depth > 0 then
    return
  end
  local subs = site.subs
  for i = 1, #subs do
    local s = subs[i]
    s.inst._record(
      s.key,
      s.args and fp or nil,
      s.time and dur or nil,
      errored,
      s.errors and err_fp or nil,
      s.callers and caller_key or nil,
      s.inner and inner or nil
    )
  end
end

-- ---------------------------------------------------------------------------
-- The wrapper
-- ---------------------------------------------------------------------------

---@internal
---@param site table
---@return function
local function make_wrapper(site)
  return function(...)
    local original = site.original

    -- Cheapest path, and the one that must stay cheap: counting only.
    -- Tail-called, so the wrapper adds no frame to the callee's stack and
    -- multiple return values pass through untouched.
    if
      not (
        site.needs_args
        or site.needs_time
        or site.needs_errors
        or site.needs_depth
        or site.needs_callers
        or site.inner_root
      )
    then
      dispatch(site, nil, nil, false)
      return original(...)
    end

    -- Sampling: decide once per call whether THIS
    -- call pays for the expensive path below at all, or takes the same
    -- cheap counting-only path the branch above already uses. `calls`
    -- stays exact regardless — it was already free — only args/timing/
    -- errors/depth/callers become an estimate from the sampled subset,
    -- which is exactly what makes them affordable on a hot surface in the
    -- first place (README.md's own "Sampling" section states the correct
    -- limit this creates).
    if site.sample_rate then
      site.sample_tick = (site.sample_tick or 0) + 1
      if site.sample_tick % site.sample_rate ~= 0 then
        dispatch(site, nil, nil, false)
        return original(...)
      end
    end

    -- called from inside the library itself (a tail call has no caller to ask and counts as from outside)
    local inner
    if site.inner_root then
      local info = debug.getinfo(2, "S")
      inner = info ~= nil and info.source:find(site.inner_root, 1, true) ~= nil
    end

    local fp
    if site.needs_args then
      fp = fingerprint.of(select("#", ...), ...)
    end

    -- one frame of `debug.getinfo`, at the cheapest
    -- field set that still names a real call site — `"Sl"` (source +
    -- current line), not `"Sln"` (+ name resolution), which measured
    -- ~1.5x more expensive for a caller *name* this already has a cheaper,
    -- unambiguous substitute for: a source:line pair identifies the exact
    -- call site, which is the same join key `docmap.nvim`'s own
    -- static `calls` extraction already uses (a call edge's `line`, not a
    -- resolved caller name). Level 2 from inside this wrapper is the
    -- wrapper's own caller — the immediate caller of the wrapped function,
    -- exactly what "by whom" asks. `nil` when the caller has no Lua frame
    -- to report (a C caller, e.g. `vim.schedule`'s own dispatch) rather
    -- than a placeholder string a report would have to special-case.
    local caller_key
    if site.needs_callers then
      local info = debug.getinfo(2, "Sl")
      if info and info.short_src then
        caller_key = info.short_src .. ":" .. (info.currentline or 0)
      end
    end

    -- Depth tracking, error counting and timing all need the call to return through
    -- us even when it raises (a raising call is still a call), which means pcall —
    -- hence all three are opt-in.
    if site.needs_depth or site.needs_errors or site.needs_time then
      site.depth = site.depth + 1
      local outermost = site.depth == 1

      local t0 = site.needs_time and uv.hrtime() or nil
      local res = pack(pcall(original, ...))
      local dur = t0 and (uv.hrtime() - t0) / 1e6 or nil

      site.depth = site.depth - 1

      if outermost or not site.needs_depth then
        -- Fingerprinted the same way an argument would be (§2.5's roadmap
        -- entry: "reuses the existing argument-fingerprint machinery,
        -- pointed at errors instead of arguments") -- only computed on the
        -- branch that already pays for `pcall` and only when a raised
        -- error actually happened, so the success-path cost this module's
        -- whole premise rests on is untouched either way.
        local err_fp = (not res[1] and site.needs_errors) and fingerprint.value(res[2]) or nil
        dispatch(site, fp, dur, site.needs_errors and not res[1], err_fp, caller_key, inner)
      end

      if not res[1] then
        error(res[2], 0)
      end
      return unpack_(res, 2, res.n)
    end

    dispatch(site, fp, nil, false, nil, caller_key, inner)
    return original(...)
  end
end

-- ---------------------------------------------------------------------------
-- Attach / detach
-- ---------------------------------------------------------------------------

--- How many closures deep `references` follows upvalues. A replacement
--- wrapping a replacement wrapping our wrapper is already exotic; the cap
--- keeps the scan cheap and bounds it on cyclic closure graphs.
local MAX_UPVALUE_DEPTH = 4

---True when `fn` reaches `target` through its upvalues (directly, as a
---function value of a captured table one level deep, or via closures it
---captured, up to MAX_UPVALUE_DEPTH levels).
---@internal
---@param fn function
---@param target function
---@param depth integer|nil
---@param seen table<function|table, integer>|nil  # closure -> shallowest depth it was scanned at; captured tables are scanned once
---@return boolean
local function references(fn, target, depth, seen)
  depth = depth or 1
  seen = seen or {}
  -- Skip a closure only when it was already scanned at this depth or
  -- shallower. A plain visited flag is not enough: the depth-first walk can
  -- first meet a closure through a long chain, right at the cap where its
  -- own upvalues are not followed, and would then skip it on a shorter path
  -- that still has the depth left to reach the target.
  if seen[fn] and seen[fn] <= depth then
    return false
  end
  seen[fn] = depth
  local i = 1
  while true do
    local name, value = debug.getupvalue(fn, i)
    if name == nil then
      return false
    end
    if value == target then
      return true
    end
    -- A replacement may park the old wrapper in a table instead of a plain
    -- upvalue (`local saved = { f = M.f }`). Look one level into captured
    -- tables, comparing function values only: no recursion into nested
    -- tables or into the functions found there, so capturing a big table
    -- (a module table, `package.loaded`) costs one shallow pass and never
    -- walks a whole object graph. `next` is raw, so no metamethod runs.
    -- Known limit: a module table holding the wrapper only to restore it later
    -- (`P._orig = C.f`) counts as a reference too, so that replacement stays
    -- uncounted (telemetry/README.md, "Limits").
    if type(value) == "table" and not seen[value] then
      seen[value] = depth
      for _, v in next, value do
        if v == target then
          return true
        end
      end
    end
    if
      type(value) == "function"
      and depth < MAX_UPVALUE_DEPTH
      and references(value, target, depth + 1, seen)
    then
      return true
    end
    i = i + 1
  end
end

---Subscribe `inst` to calls of `container[field]`, installing the wrapper if
---this is the first subscriber.
---@param container table
---@param field string
---@param key string            # the label reported for this instance
---@param inst table            # must expose `_record(key, fp, dur_ms, errored, err_fp)`
---@param wants table           # { args, time, errors, outermost_only, callers, sample }
---@return boolean ok
function M.attach(container, field, key, inst, wants)
  local original = rawget(container, field)
  if type(original) ~= "function" then
    return false
  end

  local by_field = sites[container]
  if not by_field then
    by_field = {}
    sites[container] = by_field
  end

  local site = by_field[field]
  if site and wants.yields_to then
    -- the namespace this one gives way to is here already: it alone counts
    for _, s in ipairs(site.subs) do
      if s.inst.namespace == wants.yields_to then
        return true
      end
    end
  elseif site then
    -- and the other way round, when it arrives second
    for i = #site.subs, 1, -1 do
      if site.subs[i].yields_to == inst.namespace then
        table.remove(site.subs, i)
      end
    end
  end
  if not site then
    -- `original` can be the wrapper of a namespace that gives way to this one (a facade holding a module's
    -- function): wrap what is behind it, so a call through here is not counted twice
    local inside = by_wrapper[original]
    if inside and all_yield_to(inside, inst.namespace) then
      original = inside.original
    end
    site = { container = container, field = field, original = original, subs = {}, depth = 0 }
    site.wrapper = make_wrapper(site)
    by_wrapper[site.wrapper] = site
    by_field[field] = site
    container[field] = site.wrapper
  elseif container[field] ~= site.wrapper then
    local current = container[field]
    -- Someone replaced the field after we wrapped it (hot reload, a plugin
    -- monkey-patching the same function). Their value is the one callers
    -- should reach, so adopt it as the new original instead of silently
    -- shadowing it — and re-install so we still see the calls.
    --
    -- Except when the replacement wraps OUR wrapper (`local orig = M.f;
    -- M.f = function(...) return orig(...) end`): adopting it would close
    -- the loop wrapper -> replacement -> wrapper -> ... as an endless tail
    -- call (no stack overflow, just 100% CPU). Every call of such a
    -- replacement already passes through the wrapper and is counted there,
    -- so the field is left alone.
    if not (type(current) == "function" and references(current, site.wrapper)) then
      site.original = current
      container[field] = site.wrapper
    end
  end

  for i = 1, #site.subs do
    if site.subs[i].inst == inst then
      local s = site.subs[i]
      s.key, s.args, s.time = key, wants.args, wants.time
      s.errors, s.outermost_only = wants.errors, wants.outermost_only
      s.callers = wants.callers
      s.inner = wants.inner
      s.yields_to = wants.yields_to
      s.sample = wants.sample
      refresh(site)
      return true
    end
  end

  site.subs[#site.subs + 1] = {
    inst = inst,
    key = key,
    args = wants.args or false,
    time = wants.time or false,
    errors = wants.errors or false,
    outermost_only = wants.outermost_only or false,
    callers = wants.callers or false,
    inner = wants.inner,
    yields_to = wants.yields_to,
    sample = wants.sample,
  }
  refresh(site)
  return true
end

---Unsubscribe `inst`; restores the original once nobody is left.
---@param container table
---@param field string
---@param inst table
function M.detach(container, field, inst)
  local by_field = sites[container]
  local site = by_field and by_field[field]
  if not site then
    return
  end

  for i = #site.subs, 1, -1 do
    if site.subs[i].inst == inst then
      table.remove(site.subs, i)
    end
  end

  if #site.subs > 0 then
    refresh(site)
    return
  end

  -- Last one out restores. Only if the field is still *our* wrapper — if
  -- something replaced it since, overwriting would undo their change.
  if container[field] == site.wrapper then
    container[field] = site.original
  end
  by_field[field] = nil
  if next(by_field) == nil then
    sites[container] = nil
  end
end

---The function behind `fn` when `fn` is one of the wrappers, else `fn`.
---@param fn function
---@return function
function M.original_of(fn)
  local site = by_wrapper[fn]
  return site and site.original or fn
end

---True while `container[field]` is an installed wrapper.
---@param container table
---@param field string
---@return boolean
function M.is_wrapped(container, field)
  local by_field = sites[container]
  local site = by_field and by_field[field]
  return site ~= nil and container[field] == site.wrapper
end

---Which telemetry instance(s), if any, currently wrap `container[field]` —
---Precise, unlike anything about a *non*-telemetry
---wrapper this plugin might sit next to: this registry is the one shared
---wrap layer every telemetry instance goes through (see the module
---doc-comment on why), so it genuinely knows every subscriber by name.
---@param container table
---@param field string
---@return { wrapped: boolean, namespaces: string[] }
function M.info(container, field)
  local by_field = sites[container]
  local site = by_field and by_field[field]
  if not site or container[field] ~= site.wrapper then
    return { wrapped = false, namespaces = {} }
  end
  local namespaces = {}
  for i = 1, #site.subs do
    namespaces[#namespaces + 1] = site.subs[i].inst.namespace
  end
  table.sort(namespaces)
  return { wrapped = true, namespaces = namespaces }
end

return M
