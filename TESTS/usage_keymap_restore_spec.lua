-- TESTS/usage_keymap_restore_spec.lua -- after usage.stop(), a kept reference to the counting `vim.keymap.set` still
-- maps, and a wrapper somebody else installed on top stays.

return function(H)
  local eq, ok = H.eq, H.ok
  local usage = require("runtime-analysis.usage")
  local real = vim.keymap.set
  local dir = vim.fn.tempname()

  local function mapped(lhs)
    return vim.fn.maparg(lhs, "n") ~= ""
  end

  -- `local map = vim.keymap.set` in a module loaded while counting
  ok(usage.start({ persist = false, dir = dir }))
  local map = vim.keymap.set
  ok(usage.stop())
  eq(vim.keymap.set, real, "the original is back")
  map("n", "<Plug>(ra-kept)", "<Nop>")
  ok(mapped("<Plug>(ra-kept)"), "a mapping made through the kept reference exists")

  -- another plugin wraps on top while counting
  ok(usage.start({ persist = false, dir = dir }))
  local below = vim.keymap.set
  local seen = 0
  local function other(...)
    seen = seen + 1
    return below(...)
  end
  vim.keymap.set = other
  ok(usage.stop())
  eq(vim.keymap.set, other, "the other wrapper is not thrown away")
  vim.keymap.set("n", "<Plug>(ra-other)", "<Nop>")
  eq(seen, 1)
  ok(mapped("<Plug>(ra-other)"), "and it still maps")

  -- counting again on top of it: one count per press, no loop
  ok(usage.start({ persist = false, dir = dir }))
  vim.keymap.set("n", "<Plug>(ra-again)", function() end)
  eq(seen, 2)
  vim.fn.maparg("<Plug>(ra-again)", "n", false, true).callback()
  eq(usage.report().total_calls, 1, "counted once")
  ok(usage.stop())
  eq(vim.keymap.set, other)

  vim.keymap.set = real
  for _, lhs in ipairs({ "<Plug>(ra-kept)", "<Plug>(ra-other)", "<Plug>(ra-again)" }) do
    pcall(vim.keymap.del, "n", lhs)
  end
end
