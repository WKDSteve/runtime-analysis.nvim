-- TESTS/open_literal_spec.lua — `gf` in the startup profile opens the file of the row, and `:MDView standalone` gets
-- the path of the report, whatever a folder on the way is called: a blank, a `$NAME` with that variable set, a line
-- break, a leading `+`, `%`, `#`, `|`.

---@diagnostic disable: duplicate-set-field

return function(H)
  local float = require("runtime-analysis.ui.float")
  local profile = require("runtime-analysis.startup.profile")
  local renderer = require("runtime-analysis.telemetry.renderers.mdview")

  local NAME = "RA_NVIM_OPEN_SPEC"
  local MARK = "let ra_open_spec = 1" -- a global variable; without `g:`, as Windows takes no `:` in a name
  local names = { "a b", "$" .. NAME, "+" .. MARK, "50%", "a#b", "a'b" }
  if vim.fn.has("win32") == 0 then
    -- the last one: `:edit` reads "`=" in its argument as the start of an expression, escaped or not
    vim.list_extend(names, { "a\n" .. MARK, "a|" .. MARK, "`=(`" })
  end

  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  base = assert(vim.uv.fs_realpath(base)):gsub("\\", "/")
  for _, name in ipairs(vim.list_extend({ "val" }, names)) do
    vim.fn.mkdir(base .. "/" .. name, "p")
    vim.fn.writefile({ "return 1" }, base .. "/" .. name .. "/a.lua")
  end

  local saved = { show = float.show, run = profile.run, lines = profile.lines }
  saved.mdview = package.loaded["mdview"]
  local entry, handed, keys
  profile.lines = function()
    return { "head", "row" }
  end
  profile.run = function(_, cb)
    cb({ runs = 1, entries = { entry } })
  end
  float.show = function(_, _, opts)
    keys = opts.keys
  end
  package.loaded["mdview"] = {}
  require("runtime-analysis").setup({})
  vim.api.nvim_create_user_command("MDView", function(o)
    handed = o.fargs
  end, { nargs = "*" })
  vim.env[NAME] = "val"

  local places = {
    ["gf in the startup profile"] = function(dir)
      entry = { kind = "sourced", name = dir .. "/a.lua" }
      vim.cmd("RA startup profile 1")
      -- the float: a window of its own, the cursor on the row of the file
      vim.cmd("new")
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "head", "row" })
      vim.bo.buftype = "nofile"
      vim.api.nvim_win_set_cursor(0, { 2, 0 })
      keys[1].run()
      return (vim.api.nvim_buf_get_name(0):gsub("\\", "/")), dir .. "/a.lua"
    end,
    [":MDView standalone"] = function(dir)
      local ok, err = renderer.open({ "# Report" }, dir .. "/r.md")
      H.ok(ok, tostring(err))
      H.eq(handed[1], "standalone", "the subcommand")
      return handed[2], dir .. "/r.md"
    end,
  }

  local bad = {}
  for _, name in ipairs(names) do
    for place, open in vim.spairs(places) do
      vim.cmd("silent! only!")
      vim.cmd("silent! %bwipeout!")
      handed = {}
      local ok, got, want = pcall(open, base .. "/" .. name)
      if not ok or got ~= want or vim.g.ra_open_spec then
        bad[#bad + 1] = ("%s in %s: %s"):format(place, vim.inspect(name), tostring(got))
      end
      vim.g.ra_open_spec = nil
    end
  end

  vim.cmd("silent! only!")
  vim.cmd("silent! %bwipeout!")
  float.show, profile.run, profile.lines = saved.show, saved.run, saved.lines
  package.loaded["mdview"] = saved.mdview
  vim.api.nvim_del_user_command("MDView")
  vim.env[NAME] = nil
  vim.fn.delete(base, "rf")
  H.eq(table.concat(bad, "\n"), "", "every place opened its own file")
end
