---@module 'runtime-analysis.telemetry.toggle'
--- Persistent per-namespace enable/disable, independent of any instance's own
--- collected data.
---
--- WHY THIS IS SEPARATE FROM start()/stop()
--- `inst.stop()` only affects the current process; the next `require(...).new()`
--- + `t.start()` in tomorrow's session installs the wrapper again exactly as
--- before. That is correct for "pause it for a minute" but wrong for "I looked
--- at markdown.nvim's numbers, I'm done, stop wrapping it" — the caller that
--- calls `t.start()` (a config, wired once at startup) has no idea a user
--- decided that mid-session, and re-editing that caller's source every time is
--- exactly the friction a `:RATelemetry disable <ns>` command should remove.
---
--- So the "disabled" flag lives on disk (same `cache.disk` backend the counts
--- themselves use, but its own file — a namespace's toggle state is not part
--- of that namespace's data, and clearing counts with `:RATelemetry reset`
--- must not also silently re-enable it). `inst.start()` checks it and is a
--- no-op while disabled; the CALLER's `t.start()` call does not need to
--- change at all, which is the point — the toggle takes effect without
--- touching whoever wired the instance up in the first place.
---
--- This is deliberately GLOBAL, not per-namespace-dir: unlike an instance's
--- own counts (which follow that instance's `opts.dir`), "should this even
--- run" is a cross-session user decision that has to be readable before any
--- particular instance's options are known — a namespace can be disabled
--- before it has ever loaded. The optional `opts.dir` on every function below
--- exists only so tests do not read/write the real store (`telemetry/paths.lua`); real
--- callers never pass it.

local disk = require("lib.nvim.cache.disk")
local notify = require("lib.nvim.notify").create("[runtime-analysis.telemetry]")

local M = {}

local CACHE_KEY = "telemetry/_control"
-- `disk`'s own hardcoded default is `stdpath("cache")/lib.nvim/cache` — wrong
-- root (and a temp folder on Windows), so real callers (opts == nil below)
-- get `paths.dir()` threaded through explicitly instead.
local paths = require("runtime-analysis.telemetry.paths")

---@type table<string, boolean>|nil
local disabled = nil

-- Warned at most once per session: `load()` runs on every `is_disabled()`
-- call while the module-level cache is cold, and a decode failure does not
-- change between those calls, so repeating the warning would just be noise.
local warned_corrupt = false

---@internal
---@param err string
local function warn_corrupt_once(err)
  if warned_corrupt then
    return
  end
  warned_corrupt = true
  notify.warn(
    ("the telemetry enable/disable state could not be read and is being rebuilt; the original file was kept as a backup (%s)"):format(
      err
    )
  )
end

---ERR-11: `M.disable`/`M.enable` are a load-modify-save cycle over this
---exact table -- they call this, flip one namespace's flag, and hand the
---WHOLE table to `persist()`, which rewrites the WHOLE control file. A
---decode failure collapsing straight to `{}` here means the very next
---`:RATelemetry disable <ns>` (for any namespace) silently drops every
---*other* namespace's disabled flag, with nothing said about it. The
---original bytes are already safe -- `disk.load` backs them up to
---`<path>.corrupt` once before ever returning an error -- so this only
---makes the distinction visible instead of silent.
---@internal
---@param opts? Lib.Cache.Opts
---@return table<string, boolean>
local function load(opts)
  -- An explicit `dir` (tests only) always bypasses the module-level cache —
  -- otherwise the first test to run would pin `disabled` to its own tmp dir's
  -- contents for every test after it in the same process.
  if opts and opts.dir then
    local ok, data, err = pcall(disk.load, CACHE_KEY, opts)
    if ok and type(data) == "table" and type(data.disabled) == "table" then
      return data.disabled
    end
    if ok and err then
      warn_corrupt_once(err)
    end
    return {}
  end

  if disabled then
    return disabled
  end
  local ok, data, err = pcall(disk.load, CACHE_KEY, { dir = paths.dir() })
  if ok and type(data) == "table" and type(data.disabled) == "table" then
    disabled = data.disabled
  else
    disabled = {}
    if ok and err then
      warn_corrupt_once(err)
    end
  end
  return disabled
end

---@internal
---@param d table<string, boolean>
---@param opts? Lib.Cache.Opts
---@return boolean saved
local function persist(d, opts)
  local ok, saved = pcall(disk.save, CACHE_KEY, { disabled = d }, opts or { dir = paths.dir() })
  return ok and saved == true
end

---The table to change, from the file as it is now: the session's copy may be older than a change made through
---an instance's own `dir` or by another Neovim, and saving that copy would undo it.
---@internal
---@param opts? Lib.Cache.Opts
---@return table<string, boolean>|nil  # nil: the file is there and could not be read, so it must not be written
local function load_for_change(opts)
  local ok, data, err = pcall(disk.load, CACHE_KEY, opts or { dir = paths.dir() })
  if not ok or (err and err:find("^read failed")) then
    return nil
  end
  if err then
    warn_corrupt_once(err)
  end
  if type(data) == "table" and type(data.disabled) == "table" then
    return data.disabled
  end
  return {}
end

---@param namespace string
---@param opts? Lib.Cache.Opts
---@return boolean
function M.is_disabled(namespace, opts)
  return load(opts)[namespace] == true
end

---@param namespace string
---@param opts? Lib.Cache.Opts
---@return boolean saved
function M.disable(namespace, opts)
  local d = load_for_change(opts)
  if not d then
    return false
  end
  d[namespace] = true
  local saved = persist(d, opts)
  -- held for this session even when it could not be written
  if not (opts and opts.dir) then
    disabled = d
  end
  return saved
end

---@param namespace string
---@param opts? Lib.Cache.Opts
---@return boolean saved  # also true when it was not disabled
function M.enable(namespace, opts)
  local d = load_for_change(opts)
  if not d then
    return false
  end
  if d[namespace] then
    d[namespace] = nil
    if not persist(d, opts) then
      return false
    end
  end
  if not (opts and opts.dir) then
    disabled = d
  end
  return true
end

---Every namespace currently marked disabled, sorted.
---@param opts? Lib.Cache.Opts
---@return string[]
function M.disabled_list(opts)
  local out = {}
  for ns in pairs(load(opts)) do
    out[#out + 1] = ns
  end
  table.sort(out)
  return out
end

---Test-only: drop the module-level cache and the once-per-session corrupt
---warning back to their startup state, the same reason
---`runtime-analysis.env._reset_for_test()` exists — so a spec exercising
---`load()`'s corrupt-file path does not leave `warned_corrupt` pinned
---`true` for whatever spec happens to run after it in the same process.
function M._reset_for_test()
  disabled = nil
  warned_corrupt = false
end

return M
