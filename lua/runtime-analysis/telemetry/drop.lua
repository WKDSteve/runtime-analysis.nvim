---@module 'runtime-analysis.telemetry.drop'
--- The state of this machine, put once a day into a folder of the user's: `<folder>/<host>/aktuell/`, in the format of
--- `export-all`. Off unless `export.drop` names a folder (a vault shared by several machines, say: each writes only
--- into its own subfolder).
---
--- It runs a while after the start, one namespace per turn of the event loop, and not at all at the end of a session. A
--- folder that is not there is not made: the checkout may be missing on this machine, `:checkhealth` says so.
---
--- Two Neovims: one takes the day by creating a lock file; every file is written to a new one and renamed.

local uv = vim.uv or vim.loop

local M = {}

---After the start, so that it is not part of it.
M.DELAY_MS = 60000
---A lock older than this belongs to a session that ended half way.
M.STALE_S = 600

---@type string|(fun(): string|nil)|nil
local spec = nil
local armed = false
---Where the day and the lock of each target are noted: not in the target, which may be under version control.
M.state_dir = vim.fn.stdpath("state") .. "/runtime-analysis.nvim/drop"

---The configured folder, expanded; nil when none is configured (or the function gave none).
---@return string|nil
function M.folder()
  local value = spec
  if type(value) == "function" then
    local ok, got = pcall(value)
    value = ok and got or nil
  end
  if type(value) ~= "string" or value == "" then
    return nil
  end
  return vim.fs.normalize(value)
end

---@param folder string
---@return string
function M.target(folder)
  local host = uv.os_gethostname():gsub("[^%w%._-]", "_")
  return folder .. "/" .. host .. "/aktuell"
end

---@param path string
---@return string|nil
local function read(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read("*l")
  file:close()
  return text
end

---@param path string
---@return boolean taken
local function take(path)
  local stat = uv.fs_stat(path)
  if stat and os.time() - stat.mtime.sec > M.STALE_S then
    uv.fs_unlink(path)
  end
  local fd = uv.fs_open(path, "wx", 420)
  if not fd then
    return false
  end
  uv.fs_close(fd)
  return true
end

---Write today's state now, unless it is there already, another session is at it or there is no folder.
---@param done? fun(outcome: "written"|"failed"|"off"|"missing"|"done"|"busy")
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
  local today = os.date("%Y-%m-%d")
  if read(mark .. ".day") == today then
    return done("done")
  end
  if not take(mark .. ".lock") then
    return done("busy")
  end
  local function finish(outcome)
    uv.fs_unlink(mark .. ".lock")
    done(outcome)
  end
  local ok = pcall(function()
    vim.fn.mkdir(target, "p")
    require("runtime-analysis.telemetry").export_all_async(target, nil, function(_, failed)
      if #failed > 0 then
        return finish("failed")
      end
      local file = io.open(mark .. ".day", "w")
      if file then
        file:write(today)
        file:close()
      end
      finish("written")
    end)
  end)
  if not ok then
    finish("failed")
  end
end

---Set the folder (nil: off) and, the first time there is one, plan the run of this session.
---@param value string|(fun(): string|nil)|nil
function M.setup(value)
  if value ~= nil and type(value) ~= "string" and type(value) ~= "function" then
    error("telemetry export drop must be a string or a function, got " .. type(value), 2)
  end
  spec = (value ~= "" and value) or nil
  if spec and not armed then
    armed = true
    vim.defer_fn(function()
      M.run()
    end, M.DELAY_MS)
  end
end

return M
