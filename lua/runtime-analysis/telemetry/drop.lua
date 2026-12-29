---@module 'runtime-analysis.telemetry.drop'
--- The state of this machine, put once a day into a folder of the user's: `<folder>/<host>/current/`, as the JSON files of
--- `export-all`. Off unless `export.drop` names a folder (a vault shared by several machines, say: each writes only
--- into its own subfolder).
---
--- It runs a while after the start, one namespace per turn of the event loop and only while nothing is typed, and not at
--- all at the end of a session. A folder that is not there is not made: the checkout may be missing on this machine,
--- `:checkhealth` says so.
---
--- The copy may end up under version control without anybody reading it first, so it carries less than `export-all`:
--- see `M.share_data` and `M.run`.
---
--- Two Neovims: the whole run holds a lock and leaves a mark of the day; a session that finds it held skips.

local uv = vim.uv or vim.loop
local with_lock = require("lib.nvim.fs.with_lock")

local M = {}

---After the start, so that it is not part of it.
M.DELAY_MS = 60000
---A lock older than this belongs to a session that ended half way.
M.STALE_S = 600
---A step waits until nothing was typed for this long.
M.IDLE_MS = 2000
---A temp file of a write that never finished, older than this, is removed.
M.TMP_S = 3600

---@type string|(fun(): string|nil)|nil
local spec = nil
---@type string|(fun(): string|nil)|nil
local name_spec = nil
local armed = false
local last_key = 0
---Where the day and the lock of each target are noted: not in the target, which may be under version control.
M.state_dir = vim.fn.stdpath("state") .. "/runtime-analysis.nvim/drop"

---@param value string|(fun(): string|nil)|nil
---@return string|nil
local function resolve(value)
  if type(value) == "function" then
    local ok, got = pcall(value)
    value = ok and got or nil
  end
  return type(value) == "string" and value ~= "" and value or nil
end

---The configured folder, expanded; nil when none is configured (or the function gave none).
---@return string|nil
function M.folder()
  local value = resolve(spec)
  return value and vim.fs.normalize(value) or nil
end

---The name of this machine in the folder and in the files: `export.drop_name`, else the host name.
---@return string
function M.name()
  local name = (resolve(name_spec) or uv.os_gethostname()):gsub("[^%w%._-]", "_"):gsub("^%.+", "")
  return name ~= "" and name or "unnamed"
end

---@param folder string
---@return string
function M.target(folder)
  return folder .. "/" .. M.name() .. "/current"
end

---A number of six or more digits says too much (a case, a customer, an account): only its length stays. The digests of
---strings are left alone.
---@param fp string
---@return string
function M.mask(fp)
  local function digits(text)
    return (
      text:gsub("%-?%d+%.?%d*[eE]?[%+%-]?%d*", function(number)
        local mantissa, exponent = number:match("^%-?([%d%.]+)[eE]?%+?(%-?%d*)")
        local count = #mantissa:gsub("%.", "")
        count = math.max(count, (tonumber(exponent) or 0) + 1)
        return count >= 6 and ("<number:%d digits>"):format(count) or number
      end)
    )
  end
  local out, from = {}, 1
  while true do
    local at, to = fp:find("<string:%d+:%x+>", from)
    out[#out + 1] = digits(fp:sub(from, at and at - 1 or #fp))
    if not at then
      break
    end
    out[#out + 1] = fp:sub(at, to)
    from = to + 1
  end
  return table.concat(out)
end

local function mask_bucket(bucket)
  if type(bucket) ~= "table" or type(bucket.values) ~= "table" then
    return
  end
  local values, n = {}, 0
  for fp, count in pairs(bucket.values) do
    local key = M.mask(fp)
    if values[key] == nil then
      n = n + 1
    end
    values[key] = (values[key] or 0) + count
  end
  bucket.values, bucket.n = values, n
end

---What of `info` may leave the machine: it takes any string a caller puts in, so this is a list of what stays.
local SHARED_INFO = { "commit", "version" }

---@param info table|nil
---@return table<string, string>|nil
local function shared_info(info)
  local out = {}
  for _, field in ipairs(SHARED_INFO) do
    local value = type(info) == "table" and info[field] or nil
    if type(value) == "string" or type(value) == "number" then
      out[field] = value
    end
  end
  return next(out) and out or nil
end

---A copy of the stored data as it may leave the machine: long numbers as their length, no callers (paths of source
---files), of `info` only the commit and the version.
---@param data RA.Telemetry.Data
---@return RA.Telemetry.Data
function M.share_data(data)
  local copy = vim.deepcopy(data)
  for _, stats in pairs(copy.functions or {}) do
    stats.callers = nil
    mask_bucket(stats.args)
    mask_bucket(stats.error_fp)
  end
  copy.info = shared_info(copy.info)
  return copy
end

---@param path string
---@return table|nil
local function read_json(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  local ok, value = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  return ok and type(value) == "table" and value or nil
end

---What only a running instance knows. A fresh session has less of it than the one that wrote before: what it does not
---have stays as it was, and `carried` names it.
local function keep_richer(path, record)
  local before = read_json(path)
  for _, field in ipairs({ "wrapped", "gaps", "startup" }) do
    local now = record[field]
    if (now == nil or (type(now) == "table" and next(now) == nil)) and before and before[field] then
      record[field] = before[field]
      record.carried = record.carried or {}
      table.insert(record.carried, field)
    end
  end
end

---@param namespace string
---@return string[] names  # the files of one namespace
local function files_of(namespace)
  local base = require("runtime-analysis.telemetry.store").sanitize(namespace)
  return { base .. ".md", base .. ".json" }
end

---Remove what the last run listed and this one no longer has, and the temp files of such files that a write left
---behind. A file no manifest of ours ever named is left alone.
---@param target string
---@param before table|nil  # the manifest of the last run
---@param gone table<string, boolean>
local function tidy(target, before, gone)
  local ours = { ["manifest.json"] = true }
  for _, entry in ipairs(before and before.namespaces or {}) do
    local remove = gone[entry.namespace]
    for _, file in ipairs(files_of(entry.namespace)) do
      ours[file] = true
      -- the copy has no Markdown: one an earlier run listed goes as well
      if remove or file:match("%.md$") then
        uv.fs_unlink(target .. "/" .. file)
      end
    end
  end
  local handle = uv.fs_scandir(target)
  while handle do
    local name = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local file = name:match("^(.-)%.[%a%-]*tmp%.%d+%.%d+$")
    local stat = file and ours[file] and uv.fs_stat(target .. "/" .. name)
    if stat and os.time() - stat.mtime.sec > M.TMP_S then
      uv.fs_unlink(target .. "/" .. name)
    end
  end
end

---@return boolean  # nothing was typed for a while
function M.idle()
  return uv.now() - last_key >= M.IDLE_MS
end

---@param path string
---@return string|nil
local function first_line(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read("*l")
  file:close()
  return text
end

---Export into `target` and tidy up; runs inside a coroutine, which it suspends while the export goes on.
---@return "written"|"failed"|"empty"
local function export_into(target)
  local telemetry = require("runtime-analysis.telemetry")
  local store = require("runtime-analysis.telemetry.store")
  local co = coroutine.running()
  local namespaces = store.namespaces({ dir = require("runtime-analysis.telemetry.paths").dir() })
  -- nothing there, or nothing readable: that says nothing about what is gone, so nothing is written or removed
  if #namespaces == 0 then
    return "empty"
  end
  vim.fn.mkdir(target, "p")
  local before = read_json(target .. "/manifest.json")

  -- gone: no longer in the store, or excluded by now. One that is only unreadable today keeps its files.
  local there, excluded = {}, {}
  for _, namespace in ipairs(namespaces) do
    there[namespace] = true
  end
  for _, namespace in ipairs(telemetry.export_exclude()) do
    excluded[namespace] = true
  end
  local gone = {}
  for _, entry in ipairs(before and before.namespaces or {}) do
    gone[entry.namespace] = not there[entry.namespace] or excluded[entry.namespace] or nil
  end

  telemetry.export_all_async(target, {
    ready = M.idle,
    share = {
      host = M.name(),
      markdown = false,
      data = M.share_data,
      record = keep_richer,
      manifest = function(overview)
        -- names of what is left out are not for the copy, only how many there are
        overview.skipped_count, overview.skipped = #overview.skipped, nil
        overview.code = shared_info(overview.code)
        local listed = {}
        for _, entry in ipairs(overview.namespaces) do
          listed[entry.namespace] = entry
        end
        for _, entry in ipairs(before and before.namespaces or {}) do
          local now = listed[entry.namespace]
          if now then
            now.coverage = now.coverage or entry.coverage
          elseif not gone[entry.namespace] then
            entry.info = shared_info(entry.info)
            table.insert(overview.namespaces, entry)
          end
        end
      end,
    },
  }, function(_, failed)
    coroutine.resume(co, failed)
  end)
  local failed = coroutine.yield()
  if #failed > 0 then
    return "failed"
  end
  tidy(target, before, gone)
  return "written"
end

---Write today's state now, unless it is there already, another session is at it or there is no folder.
---@param done? fun(outcome: "written"|"failed"|"empty"|"off"|"missing"|"done"|"busy")
function M.run(done)
  done = done or function() end
  local folder = M.folder()
  if not folder then
    return done("off")
  end
  if vim.fn.isdirectory(folder) ~= 1 then
    return done("missing")
  end
  local target = M.target(folder)
  vim.fn.mkdir(M.state_dir, "p")
  local mark = M.state_dir .. "/" .. vim.fn.sha256(target):sub(1, 16)
  local today = os.date("%Y-%m-%d") --[[@as string]]

  coroutine.wrap(function()
    local ok, outcome, _, info = pcall(with_lock, mark, function()
      if first_line(mark) == today then
        return "done"
      end
      local result = export_into(target)
      if result == "written" then
        local file = io.open(mark, "w")
        if file then
          file:write(today)
          file:close()
        end
      end
      return result
      -- a few turns, not none: taking a stale lock over costs one, and a held one is still skipped at once
    end, { wait_ms = 50, stale_s = M.STALE_S })
    if not ok then
      return done("failed")
    end
    done(outcome or (info and info.retryable and "busy") or "failed")
  end)()
end

---Set the folder (nil: off) and, the first time there is one, plan the run of this session.
---@param value string|(fun(): string|nil)|nil
---@param name? string|(fun(): string|nil)  # the name of this machine in the copy
function M.setup(value, name)
  for what, given in pairs({ drop = value, drop_name = name }) do
    if type(given) ~= "string" and type(given) ~= "function" then
      error(
        ("telemetry export %s must be a string or a function, got %s"):format(what, type(given)),
        2
      )
    end
  end
  spec, name_spec = (value ~= "" and value) or nil, name
  if spec and not armed then
    armed = true
    vim.on_key(function()
      last_key = uv.now()
    end, vim.api.nvim_create_namespace("ra_telemetry_drop"))
    vim.defer_fn(function()
      M.run()
    end, M.DELAY_MS)
  end
end

return M
