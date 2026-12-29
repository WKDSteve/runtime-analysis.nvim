---@module 'runtime-analysis.telemetry.gaps'
--- What an instance does NOT measure. A telemetry number only says something about the code that was wrapped; this
--- says how much of what is loaded that is, so "not measured" is never read as "never called".
---
--- Two kinds of gap:
---
---   * countable: a module or function that is loaded under a prefix `wrap_loaded()` was asked for and has no wrapper —
---     filtered out (`module-filtered`, `filtered`), loaded or added after the last look (`loaded-later`), or a module
---     that is not a table and so has no field to wrap (`not-a-table`);
---   * not countable (`LIMITS`), true for every wrapped function: a copy of the function taken before it was wrapped,
---     calls made before that, functions that are local to their module, and methods of objects a function returns.
---
--- Nothing is required or walked on disk: only `package.loaded` and the instance's own targets are read, on demand.

require("runtime-analysis.telemetry.@types")

local M = {}

---The gaps no count can show, with the sentence a reader gets.
---@type { id: string, text: string }[]
M.LIMITS = {
  {
    id = "early-reference",
    text = "a function copied into a local before it was wrapped is called past the wrapper",
  },
  {
    id = "before-wrap",
    text = "calls made before a function was first wrapped (startup) are not counted",
  },
  { id = "local-functions", text = "functions local to their module are not reachable" },
  { id = "returned-objects", text = "methods of objects a function returns are not wrapped" },
}

---How many names a list keeps; the counts are always complete.
M.MAX_NAMES = 200

---@param list { name: string, reason: string }[]
---@param name string
---@param reason string
local function add(list, name, reason)
  list[#list + 1] = { name = name, reason = reason }
end

---@param list { name: string, reason: string }[]
---@return { name: string, reason: string }[]
local function capped(list)
  table.sort(list, function(a, b)
    return a.name < b.name
  end)
  return vim.list_slice(list, 1, M.MAX_NAMES)
end

---@class RA.Telemetry.Gaps.Rules
---@field module_in_scope fun(name: string, opts: table): boolean
---@field in_scope fun(name: string, fn: function, opts: table): boolean
---@field measured? table<function, true> Dispatchers of modules that are a function.

---@param targets table[] The instance's targets (`container`, `field`).
---@param scopes table<string, RA.Telemetry.WrapLoadedOpts> prefix -> options of `wrap_loaded()`
---@param rules RA.Telemetry.Gaps.Rules
---@return RA.Telemetry.Gaps
function M.of(targets, scopes, rules)
  local wrapped = {} ---@type table<table, table<string, true>>
  for _, tgt in ipairs(targets) do
    wrapped[tgt.container] = wrapped[tgt.container] or {}
    wrapped[tgt.container][tgt.field] = true
  end

  local limits = {}
  for _, l in ipairs(M.LIMITS) do
    limits[#limits + 1] = l.id
  end

  -- Without a `wrap_loaded()` prefix there is nothing to count "loaded" against: the numbers are unknown, not zero.
  if next(scopes) == nil then
    return { scoped = false, wrapped = #targets, limits = limits }
  end

  local modules = { loaded = 0, wrapped = 0, unwrapped = 0 }
  local functions = { loaded = 0, wrapped = 0, unwrapped = 0, elsewhere = 0 }
  local missing_modules, missing_functions = {}, {}
  local seen = {} ---@type table<table, true>

  local names = vim.tbl_keys(package.loaded)
  table.sort(names, function(a, b)
    return tostring(a) < tostring(b)
  end)
  for _, name in ipairs(names) do
    local value = package.loaded[name]
    local opts
    for prefix, o in pairs(scopes) do
      if
        type(name) == "string" and (name == prefix or name:sub(1, #prefix + 1) == prefix .. ".")
      then
        opts = o
        break
      end
    end
    if opts then
      if type(value) == "function" and rules.measured and rules.measured[value] then
        -- wrapped at load: the module is its one function
        modules.loaded = modules.loaded + 1
        modules.wrapped = modules.wrapped + 1
        functions.loaded = functions.loaded + 1
        functions.wrapped = functions.wrapped + 1
      elseif type(value) == "function" then
        modules.loaded = modules.loaded + 1
        modules.unwrapped = modules.unwrapped + 1
        add(missing_modules, name, "not-a-table")
      elseif type(value) == "table" and not seen[value] then
        seen[value] = true
        local module_ok = rules.module_in_scope(name, opts)
        local own, count, hit, elsewhere = wrapped[value] or {}, 0, 0, 0
        for field, fn in pairs(value) do
          if type(field) == "string" and type(fn) == "function" then
            count = count + 1
            if own[field] then
              hit = hit + 1
            elseif opts.skip and opts.skip(value, field) then
              -- left to another namespace on purpose, so that no call is counted twice
              elsewhere = elsewhere + 1
            else
              local reason = not module_ok and "module-filtered"
                or (not rules.in_scope(field, fn, opts) and "filtered" or "loaded-later")
              add(missing_functions, name .. "." .. field, reason)
            end
          end
        end
        if count > 0 then
          modules.loaded = modules.loaded + 1
          functions.loaded = functions.loaded + count
          functions.wrapped = functions.wrapped + hit
          functions.unwrapped = functions.unwrapped + (count - hit - elsewhere)
          functions.elsewhere = functions.elsewhere + elsewhere
          if hit + elsewhere > 0 then
            modules.wrapped = modules.wrapped + 1
          else
            modules.unwrapped = modules.unwrapped + 1
            add(missing_modules, name, module_ok and "loaded-later" or "module-filtered")
          end
        end
      end
    end
  end

  return {
    scoped = true,
    wrapped = #targets,
    modules = modules,
    functions = functions,
    unwrapped_modules = capped(missing_modules),
    unwrapped_functions = capped(missing_functions),
    limits = limits,
  }
end

---The gaps of two running instances of one namespace, for the export: the larger picture wins (they read the same
---`package.loaded`; adding them would count it twice).
---@param a RA.Telemetry.Gaps|nil
---@param b RA.Telemetry.Gaps
---@return RA.Telemetry.Gaps
function M.merge(a, b)
  if not a or (b.scoped and not a.scoped) or (b.wrapped > a.wrapped and b.scoped == a.scoped) then
    return b
  end
  return a
end

---@param namespace string
---@param gaps RA.Telemetry.Gaps
---@param names boolean Also list what is missing.
---@return string[]
function M.lines(namespace, gaps, names)
  local m, f = gaps.modules, gaps.functions
  -- the numbers are there exactly when `scoped` is true
  if not (gaps.scoped and m and f) then
    return {
      ("%s — %d function(s) measured; how many are loaded is unknown (wrapped one by one, not by module prefix)"):format(
        namespace,
        gaps.wrapped
      ),
    }
  end
  local out = {
    ("%s — modules: %d loaded, %d measured, %d not; functions: %d loaded, %d measured, %d not"):format(
      namespace,
      m.loaded,
      m.wrapped,
      m.unwrapped,
      f.loaded,
      f.wrapped,
      f.unwrapped
    ),
  }
  if (f.elsewhere or 0) > 0 then
    out[1] = out[1] .. (", %d measured by another namespace"):format(f.elsewhere)
  end
  if not names then
    return out
  end
  local missing = gaps.unwrapped_functions or {}
  for _, e in ipairs(missing) do
    out[#out + 1] = ("  · %s (%s)"):format(e.name, e.reason)
  end
  for _, e in ipairs(gaps.unwrapped_modules or {}) do
    if e.reason == "not-a-table" then
      out[#out + 1] = ("  · %s (%s)"):format(e.name, e.reason)
    end
  end
  if f.unwrapped > #missing then
    out[#out + 1] = ("  … %d more"):format(f.unwrapped - #missing)
  end
  out[#out + 1] = "  and in every measured function:"
  for _, l in ipairs(M.LIMITS) do
    out[#out + 1] = "  · " .. l.text
  end
  return out
end

return M
