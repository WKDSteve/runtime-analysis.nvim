-- TESTS/telemetry_export_unreadable_spec.lua -- export_all() names a namespace whose file cannot be read instead of
-- leaving it out of an export that then looks complete.

return function(H)
  local eq, ok, same = H.eq, H.ok, H.same
  local telemetry = require("runtime-analysis.telemetry")
  local store = require("runtime-analysis.telemetry.store")

  local root = vim.fn.tempname():gsub("\\", "/")
  local dir = root .. "/store"

  local data = store.empty()
  data.functions.f = { calls = 3 }
  ok(store.save("fine.nvim", data, { dir = dir }), "seed")
  vim.fn.writefile({ "{ not json" }, dir .. "/telemetry/broken.nvim.json")

  local out = root .. "/out"
  local written, failed, _, manifest = telemetry.export_all(out, { dir = dir })
  eq(#written, 1, "the readable namespace is written")
  same(failed, { "broken.nvim" }, "the unreadable one is reported as failed")

  local overview = vim.json.decode(table.concat(vim.fn.readfile(manifest), "\n"))
  eq(#overview.skipped, 1, "and the manifest names it")
  eq(overview.skipped[1].namespace, "broken.nvim")
  ok(overview.skipped[1].reason:find("unreadable", 1, true), overview.skipped[1].reason)

  -- left out on purpose is not a failure
  local _, not_failed = telemetry.export_all(root .. "/only", { dir = dir, only = { "fine.nvim" } })
  same(not_failed, {}, "a namespace that was not asked for is not read, so not failed")

  -- listed, but its file is gone by the time it is read: left out, not a failure
  vim.fn.delete(dir .. "/telemetry/broken.nvim.json")
  local listed = store.namespaces
  store.namespaces = function()
    return { "fine.nvim", "gone.nvim" }
  end
  local good, problem = pcall(function()
    local _, gone_failed, _, gone_manifest = telemetry.export_all(root .. "/gone", { dir = dir })
    same(gone_failed, {}, "a removed file is not a failure")
    local listing = vim.json.decode(table.concat(vim.fn.readfile(gone_manifest), "\n"))
    eq(#listing.skipped, 1, "but the manifest names it")
    eq(listing.skipped[1].namespace, "gone.nvim")
    eq(listing.skipped[1].reason, "removed while exporting")
  end)
  store.namespaces = listed
  if not good then
    error(problem, 0)
  end
end
