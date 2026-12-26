-- TESTS/telemetry_drop_spec.lua -- export.drop: the state of the machine goes into its own subfolder of a folder of
-- the user's, once a day, and a missing folder is left alone.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop
  local drop = require("runtime-analysis.telemetry.drop")
  local telemetry = require("runtime-analysis.telemetry")

  local root = vim.fn.tempname():gsub("\\", "/")
  local store = root .. "/store"
  local vault = root .. "/vault"
  vim.fn.mkdir(vault, "p")
  -- invented folders only: the store of this machine is not read
  local paths = require("runtime-analysis.telemetry.paths")
  local had_state, had_dir = drop.state_dir, paths.dir
  drop.state_dir = root .. "/state"
  paths.dir = function()
    return store
  end

  local mod = {
    work = function(a)
      return a
    end,
  }
  local t = telemetry.new({ namespace = "dropspec", dir = store, flush_interval_ms = 0 })
  t.wrap(mod)
  t.start({ profile_args = true })
  mod.work("invented")
  t.flush()

  local function run()
    local outcome
    drop.run(function(o)
      outcome = o
    end)
    vim.wait(10000, function()
      return outcome ~= nil
    end, 10)
    return outcome
  end

  eq(run(), "off", "no folder configured: nothing")
  drop.setup(root .. "/nowhere")
  eq(run(), "missing", "a folder that is not there")
  eq(uv.fs_stat(root .. "/nowhere"), nil, "and it is not made")

  drop.setup(function()
    return vault
  end)
  eq(run(), "written", "the first run of the day")
  local target = drop.target(vault)
  ok(target:match("/vault/[^/]+/aktuell$") ~= nil, "a subfolder per machine: " .. target)
  ok(uv.fs_stat(target .. "/manifest.json") ~= nil, "the manifest of export-all")
  local json = table.concat(vim.fn.readfile(target .. "/dropspec.json"), "\n")
  ok(json:find("runtime-telemetry-export/1", 1, true) ~= nil, "the format of export-all")
  ok(json:find("<string:8:", 1, true) ~= nil, "the argument is there as a fingerprint")
  ok(json:find("invented", 1, true) == nil, "no argument in clear text")
  eq(uv.fs_stat(target .. "/.lock"), nil, "no lock or note in the folder")
  eq(run(), "done", "once a day")

  -- another session holds the day
  drop.setup(root .. "/other")
  vim.fn.mkdir(root .. "/other", "p")
  local mark = drop.state_dir .. "/" .. vim.fn.sha256(drop.target(root .. "/other")):sub(1, 16)
  vim.fn.writefile({}, mark .. ".lock")
  eq(run(), "busy", "a lock of another session")
  assert(uv.fs_utime(mark .. ".lock", 1, 1))
  eq(run(), "written", "a stale lock does not stop the day")

  drop.setup(nil)
  t.stop()
  t.unwrap()
  drop.state_dir, paths.dir = had_state, had_dir
  vim.fn.delete(root, "rf")
end
