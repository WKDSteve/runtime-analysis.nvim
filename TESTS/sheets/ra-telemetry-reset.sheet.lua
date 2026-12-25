-- Live check of the commands that throw collected data away: `:RATelemetry reset`, `:RATelemetryResetAll`,
-- `:RATelemetry setup` and `full`. One question before, with three answers: a folder (backup, then reset), nothing
-- (reset without a backup), <Esc> (nothing happens). The data are those of the demo module (_helpers.lua) in the
-- child's own state directory, the backups go to a temp folder.
return {
  id = "runtime-analysis.telemetry-reset",
  feature = "runtime-analysis.telemetry-reset",
  title = ":RATelemetry reset, setup, full and :RATelemetryResetAll ask for a backup folder before data go",
  -- without ui.nvim the question is Neovim's own prompt
  prompts = "real",
  sizes = { { rows = 40, cols = 120 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      _G.boot()
      _G.tmp = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(_G.tmp, "p")
      vim.cmd.cd(vim.fn.fnameescape(_G.tmp))
      vim.fn.writefile({ "a file" }, "taken")
      _G.demo()
      require("runtime-analysis.telemetry.lazy").setup({
        extra = { { namespace = "demo", mains = { "demo" }, wrap_at = "manual" } },
      })
      -- how often demo.calc.add is counted on disk
      _G.count = function()
        _G.tdemo.flush()
        local data = require("runtime-analysis.telemetry").load("demo") or {}
        local n = 0
        for name, f in pairs(data.functions or {}) do
          if name:find("add", 1, true) then n = n + (f.calls or f.count or 0) end
        end
        return n
      end
      _G.backups = function(dir) return vim.fn.glob(dir .. "/demo-*.json", true, true) end]],
      note = "a namespace demo with its module",
    },
    { keys = ":RATelemetry start demo<CR>" },
    { lua = [[_G.use_demo(10)]] },
    { expect = [[_G.count() == 10]], note = "ten calls are counted" },

    { input = ":RATelemetry reset demo<CR><Esc><Esc>", note = "reset asks; <Esc>" },
    {
      wait = [[_G.noted("reset aborted") and _G.count() == 10]],
      timeout = 5000,
      note = "aborts: the data are as they were",
    },
    {
      input = ":RATelemetry reset demo<CR><C-u>taken/below<CR>",
      note = "a folder that cannot be made",
    },
    {
      wait = [[_G.noted("could not create backup directory") and _G.count() == 10]],
      timeout = 5000,
      note = "is said, and nothing is reset",
    },
    { input = ":RATelemetry reset demo<CR><C-u>one<CR>", note = "a new folder" },
    {
      wait = [[_G.noted("backed up 1 with existing data to one") and _G.count() == 0]],
      timeout = 5000,
      note = "reset",
    },
    {
      expect = [[#_G.backups("one") == 1 and vim.json.decode(table.concat(vim.fn.readfile(_G.backups("one")[1]), "\n")).namespace == "demo"]],
      note = "after the backup was written",
    },

    { lua = [[_G.forget(); _G.use_demo(4)]] },
    { expect = [[_G.count() == 4]], note = "it goes on counting" },
    { input = ":RATelemetryResetAll<CR><C-u><CR>", note = "an empty answer" },
    {
      wait = [[_G.noted("collected data cleared for") and _G.count() == 0]],
      timeout = 5000,
      note = "resets without a backup",
    },
    { expect = [[#_G.backups("one") == 1 and not _G.noted("backed up")]] },

    { lua = [[_G.forget(); _G.use_demo(3)]] },
    { input = ":RATelemetry setup demo<CR><Esc><Esc>", note = "setup asks the same" },
    {
      wait = [[_G.noted("abort") and _G.count() == 3]],
      timeout = 5000,
      note = "and leaves the data on <Esc>",
    },
    { input = ":RATelemetry setup demo<CR><C-u>two<CR>" },
    {
      wait = [[#_G.backups("two") == 1 and _G.count() == 0]],
      timeout = 5000,
      note = "with a folder: backup, reset",
    },
    { lua = [[_G.forget(); _G.use_demo(2)]] },
    { expect = [[_G.count() == 2]], note = "and it runs again" },
    { input = ":RATelemetry full demo<CR><C-u>three<CR>" },
    {
      wait = [[#_G.backups("three") == 1 and _G.count() == 0]],
      timeout = 5000,
      note = "full: the same way",
    },
    { expect = [[vim.v.errmsg == ""]], note = "no error" },
    {
      lua = [[vim.cmd.cd(vim.fn.fnameescape(vim.fs.dirname(_G.tmp)))]],
      note = "out of the folder",
    },
  },
}
