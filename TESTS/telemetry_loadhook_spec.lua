-- TESTS/telemetry_loadhook_spec.lua — wrapped the moment it is loaded: early copies are counted, errors stay what
-- they were, and nothing else is touched.

return function(H)
  local eq, ok = H.eq, H.ok

  local telemetry = require("runtime-analysis.telemetry")
  local loadhook = require("runtime-analysis.telemetry.loadhook")

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/lua/hookfix", "p")
  local function write(rel, text)
    vim.fn.writefile(vim.split(text, "\n"), dir .. "/lua/" .. rel)
  end
  write("hookfix/init.lua", "return { setup = function() return 'set' end }")
  write("hookfix/fn.lua", "return function(a) return a * 2 end")
  write("hookfix/bad.lua", "error('broken on purpose')")
  write("hookfix/sets.lua", "package.loaded['hookfix.sets'] = { go = function() end }")
  write("hookother.lua", "return { f = function() end }")
  vim.opt.rtp:prepend(dir)

  local t = telemetry.new({ namespace = "hookfix", dir = vim.fn.tempname(), flush_interval_ms = 0 })
  t.start()
  loadhook.watch("hookfix", function(name, value)
    return t.wrap_module("hookfix", name, value, { except = { "hidden" } })
  end)

  -- the consumer's early copy is the wrapper already
  local setup = require("hookfix").setup
  local double = require("hookfix.fn")
  eq(setup(), "set", "behaviour is unchanged")
  eq(double(4), 8, "a module that is a function too")
  require("hookfix.sets").go()
  require("hookother").f()

  local function calls(key)
    for _, e in ipairs(t.report().entries) do
      if e.key == key then
        return e.calls
      end
    end
  end
  eq(calls("setup"), 1, "the copy taken at require time is counted")
  eq(calls("fn"), 1, "the function module is counted")
  eq(calls("sets.go"), 1, "a module that sets package.loaded itself")
  eq(calls("f"), nil, "another prefix is not touched")
  local g = t.gaps()
  eq(g.functions.unwrapped, 0, "nothing left out")
  eq(g.modules.unwrapped, 0, "the function module counts as measured")

  local good, err = pcall(require, "hookfix.bad")
  ok(
    not good and tostring(err):find("broken on purpose", 1, true),
    "the module's own error arrives"
  )
  write("hookother_bad.lua", "error('broken on purpose')")
  pcall(require, "hookother_bad")
  eq(
    type(package.loaded["hookfix.bad"]),
    type(package.loaded["hookother_bad"]),
    "as without the hook"
  )
  local missing, why = pcall(require, "hookfix.nothing")
  ok(
    not missing and tostring(why):find("module 'hookfix.nothing' not found", 1, true),
    "not found reads as ever"
  )

  -- a failing watcher does not fail the require
  write("hookfix/late.lua", "return { x = 1 }")
  loadhook.watch("hookfix", function()
    error("watcher broke")
  end)
  eq(require("hookfix.late").x, 1, "the require succeeds")

  -- through `lazy.setup()`: the hook makes the instance, the LazyLoad after it reuses it
  loadhook.clear()
  vim.fn.mkdir(dir .. "/lua/hookplug", "p")
  write("hookplug/init.lua", "return { go = function() end }")
  local saved = { package.loaded["lazy.core.config"], package.loaded["lazy.core.loader"] }
  package.loaded["lazy.core.config"] = { plugins = { hookplug = { "me/hookplug", dir = dir } } }
  package.loaded["lazy.core.loader"] = {
    get_main = function()
      return "hookplug"
    end,
  }
  local lazy = require("runtime-analysis.telemetry.lazy")
  lazy.setup({
    at_load = true,
    plugins = {
      ["me/hookplug"] = { namespace = "hookplug", deep = true, dir = vim.fn.tempname() },
    },
  })
  local go = require("hookplug").go
  go()
  local made = telemetry.get("hookplug")
  vim.api.nvim_exec_autocmds("User", { pattern = "LazyLoad", data = "hookplug" })
  local same = 0
  for _, inst in ipairs(telemetry.instances()) do
    if inst.namespace == "hookplug" then
      same = same + 1
    end
  end
  eq(same, 1, "one instance, reused")
  go()
  local seen = 0
  for _, e in ipairs(made.report().entries) do
    if e.key == "go" then
      seen = e.calls
    end
  end
  eq(seen, 2, "the early copy is counted, before and after LazyLoad")
  made.stop()
  lazy.setup({})
  package.loaded["lazy.core.config"], package.loaded["lazy.core.loader"] = saved[1], saved[2]

  loadhook.clear()
  ok(not vim.tbl_contains(package.loaders, loadhook.searcher), "clear takes the searcher out")
  t.stop()
  for name in pairs(package.loaded) do
    if name:find("^hook") then
      package.loaded[name] = nil
    end
  end
  vim.opt.rtp:remove(dir)
end
