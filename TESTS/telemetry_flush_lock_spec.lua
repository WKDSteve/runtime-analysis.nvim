-- TESTS/telemetry_flush_lock_spec.lua -- several Neovims, one store: a flush does not write while another holds the
-- file or when the file cannot be read, and a session that ends then puts its counts beside it for the next one.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop
  local telemetry = require("runtime-analysis.telemetry")
  local store = require("runtime-analysis.telemetry.store")
  local dir = vim.fn.tempname():gsub("\\", "/")
  vim.fn.mkdir(dir .. "/telemetry", "p")
  local opts = { dir = dir }

  local mod = { work = function() end }
  local t = telemetry.new({ namespace = "locked", dir = dir, flush_interval_ms = 0 })
  t.wrap(mod)
  t.start()

  local function calls()
    local data = store.load_readonly("locked", opts)
    local n = 0
    for _, stats in pairs(data and data.functions or {}) do
      n = n + stats.calls
    end
    return n
  end
  local function parked()
    return #store.parked("locked", opts)
  end
  local base = store.lock_base(opts)
  local lock = vim.fs.dirname(base) .. "/." .. vim.fs.basename(base) .. ".lock"

  mod.work()
  eq(t.flush(), true, "a free file is written")
  eq(calls(), 1, "one call")
  eq(uv.fs_stat(lock), nil, "and the lock is gone")

  -- another session holds the file
  vim.fn.writefile({ "1", "x" }, lock)
  mod.work()
  eq(t.flush(), false, "a held file is not written")
  eq(calls(), 1, "nothing changed")
  eq(parked(), 0, "and nothing put aside: a later flush takes it")
  local from = uv.hrtime()
  eq(t.flush(true), false, "the last flush does not wait it out")
  ok((uv.hrtime() - from) / 1e6 < 2000, "no long wait at exit")
  eq(calls(), 1, "still nothing written")
  eq(parked(), 1, "the counts are beside the file")
  eq(table.concat(store.namespaces(opts), ","), "locked", "which is no namespace")
  assert(uv.fs_unlink(lock))
  mod.work()
  eq(t.flush(), true, "free again")
  eq(calls(), 3, "all three calls")
  eq(parked(), 0, "taken in once")

  -- the file cannot be read just now: it is not replaced
  local load = store.load
  store.load = function()
    return store.empty(), "read failed: busy"
  end
  mod.work()
  eq(t.flush(), false, "unread: not written")
  store.load = load
  eq(calls(), 3, "the file keeps what it had")
  eq(t.flush(), true, "read again")
  eq(calls(), 4, "and the call is not lost")

  -- the end of the session: two instances, one lock for both; a held one is waited for once
  local others = { work = function() end }
  local u = telemetry.new({ namespace = "second", dir = dir, flush_interval_ms = 0 })
  u.wrap(others)
  u.start()
  mod.work()
  others.work()
  vim.fn.writefile({ "1", "x" }, lock)
  from = uv.hrtime()
  vim.api.nvim_exec_autocmds("VimLeavePre", {})
  ok((uv.hrtime() - from) / 1e6 < 2000, "one wait for all")
  eq(parked(), 1, "exit, held: the first is put aside")
  eq(#store.parked("second", opts), 1, "exit, held: and the second")
  assert(uv.fs_unlink(lock))
  eq(t.flush(), true, "taken in later")
  eq(u.flush(), true, "both")
  eq(calls(), 5, "the call of the exit is there")
  mod.work()
  others.work()
  vim.api.nvim_exec_autocmds("VimLeavePre", {})
  eq(calls(), 6, "exit, free: written")
  eq(parked(), 0, "nothing aside")
  u.stop()
  u.unwrap()

  -- a reset removes what waits, too
  store.park("locked", { version = store.VERSION, functions = {} }, opts)
  t.reset()
  eq(parked(), 0, "reset: nothing waits")

  t.stop()
  t.unwrap()
  vim.fn.delete(dir, "rf")
end
