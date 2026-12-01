-- `:RATelemetry flamegraph` with images.nvim installed (plugin roadmap testplan M12 Z.358; task
-- ALL/blaetter-fuer-den-plugin-roadmap-testplan-7-bloecke): the SVG goes to images.nvim to be drawn in the terminal,
-- not to the system opener. images.nvim is the real one (the checkout beside this one, put on the runtimepath); its
-- `show` is wrapped by a recorder that answers "drawn", since a child editor has no graphics protocol. The openers are
-- recording stand-ins as in `runtime-analysis.telemetry-reports`, which covers the way without images.nvim. Whether
-- the drawn graph reads well stays with a person (`manual`).
local IMAGES = "vim.fs.joinpath(vim.fs.dirname(vim.fn.getcwd()), 'images.nvim')"

return {
  id = "runtime-analysis.flamegraph-images",
  task = "ALL/blaetter-fuer-den-plugin-roadmap-testplan-7-bloecke",
  title = ":RATelemetry flamegraph hands the SVG to images.nvim when it is there, not to the system opener",
  sizes = { { rows = 40, cols = 120 } },
  fakes = { "explorer", "open", "xdg-open", "explorer.exe", "rundll32.exe" },
  requires = {
    {
      lua = "vim.uv.fs_stat(" .. IMAGES .. " .. '/lua/images/init.lua') ~= nil",
      reason = "no checkout of images.nvim beside this one",
    },
  },
  steps = {
    {
      lua = "local dir = vim.fs.normalize(" .. IMAGES .. [[)
      dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.catch_openers(); _G.boot()
      vim.opt.rtp:append(dir)
      package.path = dir .. "/lua/?.lua;" .. dir .. "/lua/?/init.lua;" .. package.path
      local images = require("images")
      _G.shown = {}
      images.show = function(path)
        _G.shown[#_G.shown + 1] = path
        return true
      end
      local startup = require("runtime-analysis.telemetry.startup")
      startup.reset(); startup.start()
      package.loaded["runtime-analysis.bench"] = nil; require("runtime-analysis.bench")
      package.loaded["runtime-analysis.graphql"] = nil; require("runtime-analysis.graphql")
      startup.stop()]],
      note = "images.nvim on the runtimepath, its show recorded; the startup attribution saw two modules load",
    },
    { keys = ":RATelemetry flamegraph<CR>" },
    {
      wait = [[#_G.shown == 1]],
      timeout = 10000,
      note = "M12: the flamegraph goes to images.nvim",
    },
    {
      expect = [[_G.shown[1]:match("%.svg$") ~= nil and vim.fn.filereadable(_G.shown[1]) == 1]],
      note = "M12: the SVG that was written",
    },
    { steady = 500, timeout = 5000 },
    {
      expect = [[#_G.opened() == 0 and _G.noted("wrote ") and not _G.noted("wrote and opened")]],
      note = "M12: the system opener is not asked, and the message says only that it was written",
    },
  },
  manual = {
    "with images.nvim in a terminal with a graphics protocol: :RATelemetry flamegraph draws the graph",
  },
}
