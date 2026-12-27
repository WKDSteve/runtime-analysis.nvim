-- TESTS/history_unread_spec.lua -- a history file that is there but cannot be read just now is not replaced by a list
-- holding only the newest request.

return function(H)
  local eq, ok = H.eq, H.ok
  local history = require("runtime-analysis.history")
  local disk = require("lib.nvim.cache.disk")

  local dir = vim.fn.tempname()
  history.record("GET", "https://api.example.com/1", 200, nil, { dir = dir })
  history.record("GET", "https://api.example.com/2", 200, nil, { dir = dir })

  local had_load = disk.load
  disk.load = function()
    return nil, "read failed: locked"
  end
  local done, err =
    pcall(history.record, "GET", "https://api.example.com/3", 200, nil, { dir = dir })
  disk.load = had_load
  ok(done, tostring(err))

  eq(#history.list({ dir = dir }), 2, "the two earlier requests are still there")
  history.record("GET", "https://api.example.com/4", 200, nil, { dir = dir })
  eq(#history.list({ dir = dir }), 3, "and recording goes on once the file reads again")
end
