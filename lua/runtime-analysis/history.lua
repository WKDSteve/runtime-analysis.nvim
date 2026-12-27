---@module 'runtime-analysis.history'
--- Request history — Persists via
--- `lib.nvim.cache.disk`, namespaced per project via
--- `lib.nvim.fs.project_key()` (the Git root of the cwd, or the cwd
--- itself), so `.http`/`.rest` collections in different repositories never
--- share one history.
---
--- **Request-only, per the roadmap entry's own stated answer to its open
--- question.** The four fields it names — method, url, status, timestamp —
--- plus metadata *about* the answer, never the answer itself: how long it
--- took (`duration_ms`), how many bytes its body had (`bytes`) and its
--- `shape` (top-level JSON type and key names with types, see
--- `runtime-analysis.shape`). No headers, no body, on either side; all
--- three extras are optional, so an entry written before they existed
--- stays valid.
--- Deliberately narrower than "the request" in full: a header is very
--- often where the real secret actually lives (`Authorization: Bearer
--- ...`, the `Auth:` shorthand's own whole reason for existing), and a
--- response body can be large and can itself contain secrets from a real
--- API. Storing neither is the safe default; the roadmap entry's own
--- wording for response bodies was "behind an explicit opt-in, if at all",
--- and no opt-in for either is implemented here — a real gap this file
--- does not pretend to close silently. The url field is stored verbatim
--- and is the one remaining limit, now narrowed: the *value* of a
--- query (or fragment) parameter whose key is on `history_secret_keys`
--- (`api_key`, `token`, ...) is replaced by `REDACTED` before saving -- never
--- the query truncated, because `:RA history` reopening needs it. The limit
--- that remains: a secret under a key not on the list, or in the path.

local disk = require("lib.nvim.cache.disk")
local project_key = require("lib.nvim.fs.project_key")
local notify = require("lib.nvim.notify").create("[runtime-analysis]")
local shape = require("runtime-analysis.shape")

local M = {}

---What replaces a secret query value. Not `{{...}}`: that would be resolved
---as an `env` variable on reopening and could silently send something else.
M.REDACTED = "<redacted>"

---The effective key list (lower-cased set): `history_secret_keys` from
---`setup()`, else the shipped default (single source: `config.DEFAULTS`). An
---empty list is a valid choice: it switches redaction off.
---@internal
---@return table<string, true>
local function secret_key_set()
  local keys = require("runtime-analysis.config").DEFAULTS.history_secret_keys
  local ok, ra = pcall(require, "runtime-analysis")
  if ok then
    local custom = (ra.opts or {}).history_secret_keys
    if type(custom) == "table" then
      keys = custom
    end
  end
  local set = {}
  for _, k in ipairs(keys) do
    if type(k) == "string" then
      set[k:lower()] = true
    end
  end
  return set
end

---@internal
---@param s string
---@return string
local function pct_decode(s)
  return (s:gsub("%%(%x%x)", function(h)
    return string.char(tonumber(h, 16))
  end))
end

---Whether `v` has a literal part. A value that is only `{{var}}` templates
---is a reference, not a secret; `abc{{var}}` still has a literal part that
---may be the secret.
---@internal
---@param v string
---@return boolean
local function has_literal(v)
  return (v:gsub("{{[^}]*}}", "")) ~= ""
end

---Redact the values of listed keys in one `a=b&c=d` string (`;` separates
---too).
---@internal
---@param str string
---@param set table<string, true>
---@return string
local function redact_pairs(str, set)
  return (
    str:gsub("[^&;]+", function(part)
      local k, v = part:match("^([^=]*)=(.*)$")
      if k and has_literal(v) and set[pct_decode(k):lower()] then
        return k .. "=" .. M.REDACTED
      end
    end)
  )
end

---`https://user:password@host/` carries its secret in the authority, which
---no key list can name. Only the password part is replaced.
---@internal
---@param url string
---@return string
local function redact_userinfo(url)
  local scheme, auth, rest = url:match("^(%a[%w+.%-]*://)([^/?#]*)(.*)$")
  local at = auth and auth:match("^.*()@")
  if not at then
    return url
  end
  local user, pw = auth:sub(1, at - 1):match("^([^:]*):(.*)$")
  if not user or not has_literal(pw) then
    return url
  end
  return scheme .. user .. ":" .. M.REDACTED .. auth:sub(at) .. rest
end

---@internal
---@param url string
---@param set table<string, true>
---@return string
local function redact(url, set)
  if type(url) ~= "string" or next(set) == nil or not url:find("[?#@]") then
    return url
  end
  url = redact_userinfo(url)
  local base, frag = url:match("^([^#]*)#(.*)$")
  base = base or url
  local path, query = base:match("^([^?]*)%?(.*)$")
  local out = base
  if path then
    out = path .. "?" .. redact_pairs(query, set)
  end
  if frag then
    -- `#access_token=..` (implicit OAuth) or `#/route?token=..` (SPA router)
    local route, fquery = frag:match("^([^?]*)%?(.*)$")
    if route then
      frag = route .. "?" .. redact_pairs(fquery, set)
    elseif frag:find("=", 1, true) then
      frag = redact_pairs(frag, set)
    end
    out = out .. "#" .. frag
  end
  return out
end

---Replace the value of every secret-looking query/fragment parameter in
---`url`, and the password of a `user:password@` authority, by
---`M.REDACTED`. A value made only of `{{...}}` templates is not a secret
---and stays; a URL without any of these comes back byte-equal.
---@param url string
---@return string
function M.redact_url(url)
  if type(url) ~= "string" or not url:find("[?#@]") then
    return url
  end
  return redact(url, secret_key_set())
end

--- Entries are tiny (a handful of fields, no bodies) so a count cap is
--- simpler than a time-based one and just as effective — the same
--- "cardinality is bounded" discipline `runtime-analysis.telemetry`'s own
--- argument fingerprinting already applies, for the identical reason: the
--- size of this file must be a function of how much it is used, not of how
--- long ago it was started.
---How many past requests the history file keeps.
---
---`history_max_entries`: the ring size is a preference about how far back
---`:RAHistory` should reach, and the discipline it protects -- "the file's
---size is a function of use, not of age" -- holds at any bound.
---@return integer
local function max_entries()
  local ok, ra = pcall(require, "runtime-analysis")
  if not ok then
    return 200
  end
  local n = (ra.opts or {}).history_max_entries
  return (type(n) == "number" and n > 0) and n or 200
end

--- Everything but these becomes `_` — the same rule
--- `runtime-analysis.telemetry.store.sanitize` already applies to its own
--- namespaces, and for the identical reason: `cache.disk` builds its path
--- as `dir .. "/" .. namespace .. ".json"` with no escaping of its own, and
--- `project_key()` returns an absolute path (slashes, drive letters,
--- colons on Windows) that would otherwise either escape the cache
--- directory or simply fail to open. Duplicated rather than required from
--- telemetry: a three-line pure-string function, and pulling in an
--- unrelated module's internal helper is worse than repeating it.
local SAFE = "[^%w%-%._]"

---@internal
---@param key string
---@return string
local function sanitize(key)
  local s = tostring(key or ""):gsub(SAFE, "_")
  s = s:gsub("^%.+", "")
  if s == "" then
    s = "unnamed"
  end
  return s
end

---@internal
---@param root? string Absolute repository root — see `M.list`'s own
---doc-comment for why a reader (unlike a recorder) sometimes needs one
---other than cwd.
---@return string
local function cache_key(root)
  return "history/" .. sanitize(project_key(root))
end

---Load this project's stored entries, distinguishing "no file yet" from
---"file exists but failed to decode" (ERR-11) — the same shape
---`runtime-analysis.env`'s own `read_env_file` already returns for the
---identical reason. Both `M.record` and `M.list` are a load-*-save cycle
---or a plain read on top of the same file, and `disk.load` itself already
---backs up the original bytes to `<path>.corrupt` once on a decode
---failure -- this only carries that distinction one level up instead of
---collapsing it back into a silently-empty list.
---@internal
---@param key string
---@param opts? Lib.Cache.Opts
---@return RA.History.Entry[] entries empty when missing *or* corrupt
---@return string? err set only when the file exists but could not be decoded
local function read_entries(key, opts)
  local entries, err = disk.load(key, opts)
  return entries or {}, err
end

---@class RA.History.Measure
---@field duration_ms integer? Wall time of the request
---@field bytes integer? Size of the response body
---@field shape RA.Shape? Shape of the answer, never its content

---@internal
---@param v any
---@return integer?
local function count(v)
  if type(v) == "number" and v >= 0 and v < math.huge then
    return math.floor(v)
  end
  return nil
end

---Copy the valid parts of `measure` onto `entry`. Used on write and, with
---the entry itself as `measure`, on read: a history file is untrusted
---input (SEC-33), so a hand-edited `shape` or a string `bytes` is dropped
---rather than handed on to docmap.nvim or a picker.
---@internal
---@param entry table
---@param measure any
local function apply_measure(entry, measure)
  if type(measure) ~= "table" then
    measure = {}
  end
  entry.duration_ms = count(measure.duration_ms)
  entry.bytes = count(measure.bytes)
  entry.shape = shape.sanitize(measure.shape)
end

---Record one send attempt for the current project. Best-effort — a disk
---write failing here must never be the reason a request appears to fail;
---`disk.save`'s own `ok` return is deliberately not checked, the same
---"a report file is a convenience artifact, not data" posture
---`telemetry.report_file.write` already documents for an analogous case.
---
---That posture covers the *write* only. The *read* that starts this
---load-modify-save cycle is different: a corrupt history file must not
---silently reset to a single-entry list with nothing said about it (ERR-11)
----- the original bytes are safe (`disk.load` already backed them up), but
---the live file this project's `:RA history` reads from is about to be
---overwritten all the same, so this warns once rather than staying silent.
---@param method string
---@param url string
---@param status integer?
---@param note string?
---@param opts? Lib.Cache.Opts Cache dir override — real callers never need
---this (the default `stdpath("cache")`-rooted dir is what every other
---entry point in this plugin already uses); it exists so a test can point
---history at an isolated directory instead of the real cache, the same
---reason `runtime-analysis.telemetry`'s own `new({ dir = ... })` exists.
---@param measure? RA.History.Measure What the runner measured about the
---answer; every field optional, wrong types are dropped.
function M.record(method, url, status, note, opts, measure)
  require("runtime-analysis.transcript").add(method, M.redact_url(url), status, note)
  local key = cache_key()
  local entries, load_err = read_entries(key, opts)
  if load_err and load_err:find("^read failed") then
    -- the file is there and was not read: saving now would replace all it holds with this one request
    notify.warn(
      ("this request was not added to the history, which could not be read just now (%s)"):format(
        load_err
      )
    )
    return
  end
  if load_err then
    notify.warn(
      ("this project's request history was unreadable and is being rebuilt; the original file was kept as a backup (%s)"):format(
        load_err
      )
    )
  end
  -- Not `status and nil or note`: that's the classic Lua `a and b or c`
  -- trap — when `b` (here `nil`) is itself falsy, the `or c` branch always
  -- wins regardless of `a`, so `note` would never actually be dropped.
  -- Found by the spec asserting it, not by inspection.
  local final_note = nil
  if not status then
    final_note = note
  end
  -- Entries stored before redaction existed (or under a shorter key list)
  -- still carry their secrets on disk; redaction is idempotent, so one pass
  -- per write cleans them without a migration step. The measured fields get
  -- the same one pass (SEC-33): a hand-edited value `vim.json.encode`
  -- refuses would otherwise make this and every later save fail silently.
  local set = secret_key_set()
  for _, e in ipairs(entries) do
    if type(e) == "table" then
      e.url = redact(e.url, set)
      apply_measure(e, e)
    end
  end
  local entry = {
    method = method,
    url = redact(url, set),
    status = status,
    note = final_note,
    at = os.time(),
  }
  apply_measure(entry, measure)
  entries[#entries + 1] = entry
  local cap = max_entries()
  if #entries > cap then
    entries = vim.list_slice(entries, #entries - cap + 1, #entries)
  end
  disk.save(key, entries, opts)
end

---This project's history, newest first — the order a picker should show
---it in, so the most likely entry to want is at the top rather than
---requiring a scroll to the bottom.
---
---`opts.root`, unlike `M.record`, is a real feature here rather than a
---test-only escape hatch: `M.record` always writes for wherever the reader
---is *currently working* (cwd), which is the only sensible meaning for "I
---just sent a request" — but a cross-repo reader (docmap.nvim's own
---endpoint-coverage join) analyzes a tree via
---`opts.root`, which is not necessarily cwd at all, and needs *that*
---project's history, not whichever one Neovim happens to be sitting in.
---@param opts? Lib.Cache.Opts|{ root?: string } `root` overrides the
---project key (default cwd, via `project_key()`); the rest is `M.record`'s
---own cache-dir override, unchanged.
---@return RA.History.Entry[] entries empty both when nothing was ever
---recorded and when the file exists but failed to decode — check `err` to
---tell the two apart (ERR-11).
---@return string? err set only when the history file exists but could not
---be decoded; `nil` (including when `entries` is empty) means genuinely no
---history yet.
function M.list(opts)
  opts = opts or {}
  local entries, err = read_entries(cache_key(opts.root), opts)
  local out = {}
  local set = secret_key_set()
  for i = #entries, 1, -1 do
    local e = entries[i]
    -- Read-side too: an entry written before redaction existed must not be
    -- shown (or handed to docmap.nvim) in clear while it waits for
    -- the next write to clean the file.
    if type(e) == "table" then
      e.url = redact(e.url, set)
      apply_measure(e, e)
    end
    out[#out + 1] = e
  end
  return out, err
end

---@param opts? Lib.Cache.Opts|{ root?: string } See `M.list`'s own note on `root`.
---@return boolean ok
function M.clear(opts)
  opts = opts or {}
  return disk.clear(cache_key(opts.root), opts)
end

---Where this project's history actually lives on disk. Mirrors
---`telemetry.store.data_path`'s own reasoning and the same disclaimer:
---nothing in this module reads it, it exists so a caller (or a test
---exercising the ERR-11 corrupt-file path) can find the file `M.record`/
---`M.list` resolve to without duplicating `cache_key`'s own sanitizing and
---project-keying logic.
---@param opts? Lib.Cache.Opts|{ root?: string } See `M.list`'s own note on `root`.
---@return string
function M.data_path(opts)
  opts = opts or {}
  local dir = opts.dir or (vim.fn.stdpath("cache") .. "/lib.nvim/cache")
  return dir .. "/" .. cache_key(opts.root) .. ".json"
end

--- The effective cap, for tests and for anything that wants to say what it
--- is. A function rather than the old `M.MAX_ENTRIES` constant, because the
--- answer now depends on `setup({ history_max_entries = N })`.
---@return integer
M.max_entries = max_entries

return M
