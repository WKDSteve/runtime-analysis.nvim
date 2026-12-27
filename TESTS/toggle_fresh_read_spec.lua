-- TESTS/toggle_fresh_read_spec.lua -- disable/enable change the control file as it is on disk, not as this session
-- read it earlier, and say when the change could not be saved.

return function(H)
  local eq, ok, same = H.eq, H.ok, H.same
  local toggle = require("runtime-analysis.telemetry.toggle")
  local paths = require("runtime-analysis.telemetry.paths")
  local disk = require("lib.nvim.cache.disk")

  local dir = vim.fn.tempname()
  local had_dir, had_load, had_save = paths.dir, disk.load, disk.save
  paths.dir = function()
    return dir
  end
  toggle._reset_for_test()

  local done, err = pcall(function()
    eq(#toggle.disabled_list(), 0, "read once, so the session has a copy")
    -- written past that copy: by a live instance's own dir, or by another Neovim
    toggle.disable("a.nvim", { dir = dir })
    eq(toggle.disable("b.nvim"), true)
    same(toggle.disabled_list({ dir = dir }), { "a.nvim", "b.nvim" }, "the first flag survives")

    toggle.disable("c.nvim", { dir = dir })
    eq(toggle.enable("b.nvim"), true)
    same(toggle.disabled_list({ dir = dir }), { "a.nvim", "c.nvim" })

    -- the file is there and cannot be read: nothing is written over it
    local saves = 0
    disk.save = function(...)
      saves = saves + 1
      return had_save(...)
    end
    disk.load = function()
      return nil, "read failed: locked"
    end
    eq(toggle.disable("d.nvim"), false, "said, not claimed")
    eq(saves, 0, "not overwritten")
    disk.load = had_load

    disk.save = function()
      return false, "write failed"
    end
    eq(toggle.disable("e.nvim"), false, "a failed write is not a success")
  end)

  paths.dir, disk.load, disk.save = had_dir, had_load, had_save
  toggle._reset_for_test()
  ok(done, tostring(err))
end
