-- TESTS/telemetry_classes_spec.lua — methods of objects are counted per class, from the factories the caller names.

return function(H)
  local eq, ok = H.eq, H.ok

  local telemetry = require("runtime-analysis.telemetry")

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/lua/clsfix", "p")
  local function write(rel, lines)
    vim.fn.writefile(lines, dir .. "/lua/clsfix/" .. rel)
  end
  write("queue.lua", {
    "---@class Fix.Queue",
    "local Q = {}",
    "Q.__index = Q",
    "function Q:push(v)",
    "  self[#self + 1] = v",
    "end",
    "function Q.kind()",
    "  return 'queue'",
    "end",
    "local M = {}",
    "function M.new()",
    "  return setmetatable({}, Q), 'second'",
    "end",
    "return M",
  })
  write("handle.lua", {
    "local M = {}",
    "---@return Fix.Handle",
    "function M.new()",
    "  return { call = function() return 1 end }",
    "end",
    "---@return function",
    "function M.fn()",
    "  return function() return 2 end",
    "end",
    "function M.nothing() end",
    "function M.fn_again()",
    "  return M.fn()",
    "end",
    "function M.again()",
    "  return M.new()",
    "end",
    "function M.locked()",
    "  return setmetatable({ call = function() end }, { __metatable = false })",
    "end",
    "return M",
  })
  vim.opt.rtp:prepend(dir)
  local queue, handle = require("clsfix.queue"), require("clsfix.handle")
  local plain_new = queue.new

  local store_dir = vim.fn.tempname()
  local t = telemetry.new({ namespace = "clsfix", dir = store_dir, flush_interval_ms = 0 })
  t.start()
  t.wrap_loaded("clsfix", {
    factories = {
      ["clsfix.queue"] = { "new" },
      ["clsfix.handle"] = { "new", "fn", "nothing", "locked" },
    },
  })

  local a, second = queue.new()
  local b = queue.new()
  eq(second, "second", "all return values pass through")
  a:push(1)
  b:push(2)
  eq(#a, 1, "the object behaves as before")
  eq(queue.new().kind(), "queue", "a function without self")
  local h = handle.new()
  eq(h.call(), 1, "a closure")
  handle.new().call()
  eq(handle.fn()(), 2, "a returned function")
  eq(select("#", handle.nothing()), 0, "a factory that returns nothing still returns nothing")
  local locked = handle.locked()
  eq(vim.tbl_count(locked), 1, "no key is added")
  locked.call()

  local function entry(key)
    for _, e in ipairs(t.report().entries) do
      if e.key == key then
        return e.calls
      end
    end
  end
  eq(entry("queue:Fix.Queue.push"), 2, "methods count per class, not per instance")
  eq(entry("queue:Fix.Queue.kind"), 1, "static ones too")
  eq(entry("queue.new"), 3, "the factory itself is counted as before")
  eq(entry("handle:Fix.Handle.call"), 2, "closures share one key")
  eq(entry("handle.fn()"), 1, "the returned function")
  eq(entry("handle:locked.call"), nil, "a locked metatable is left alone")

  local export_dir = vim.fn.tempname()
  vim.fn.mkdir(export_dir, "p")
  telemetry.export_all(export_dir, { dir = store_dir })
  local data =
    vim.json.decode(table.concat(vim.fn.readfile(export_dir .. "/clsfix.json"), "\n")).data
  local f = data.functions
  eq(f["queue:Fix.Queue.push"].class, "Fix.Queue", "class from ---@class")
  eq(f["queue:Fix.Queue.push"].role, "method")
  eq(f["queue:Fix.Queue.push"].module, "clsfix.queue", "the full require name")
  eq(f["queue.new"].class, "Fix.Queue", "the constructor names what it builds")
  eq(f["queue:Fix.Queue.kind"].role, "static")
  eq(f["queue.new"].role, "constructor")
  eq(f["queue.new"].instances, 3, "instances built")
  eq(f["handle:Fix.Handle.call"].class, "Fix.Handle", "class from ---@return")

  t.stop()
  t.unwrap()
  ok(queue.new == plain_new, "unwrap puts the factory back")
  -- the order `lazy.setup()` uses: registered before the instance runs, then started, then looked at again
  local u = telemetry.new({ namespace = "clslate", dir = vim.fn.tempname(), flush_interval_ms = 0 })
  local late = { factories = { ["clsfix.handle"] = { "new", "again", "fn", "fn_again" } } }
  u.wrap_loaded("clsfix", late)
  u.start()
  u.wrap_loaded("clsfix", late)
  u.start()
  handle.new().call()
  handle.again().call() -- a factory built on a factory: the object passes both
  handle.fn_again()() -- and so does a returned function
  local keys = {}
  for _, e in ipairs(u.report().entries) do
    keys[#keys + 1] = e.key .. " " .. e.calls
  end
  table.sort(keys)
  eq(
    table.concat(keys, ", "),
    "handle.again 1, handle.fn 1, handle.fn() 1, handle.fn_again 1, handle.new 2, handle:Fix.Handle.call 2",
    "one layer only"
  )
  u.stop()
  u.unwrap()

  package.loaded["clsfix.queue"], package.loaded["clsfix.handle"] = nil, nil
  vim.opt.rtp:remove(dir)
end
