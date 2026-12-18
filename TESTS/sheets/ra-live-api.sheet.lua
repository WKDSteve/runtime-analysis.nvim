-- A live sheet (testing.nvim, docs/SHEETS.md "Live sheets"): `:RA send` against the real GitHub API (task
-- runtime-analysis.nvim/abnahme-runde-runtime-analysis-nvim-im-echten-editor, the first part). Two real requests (an
-- object and a route that answers an array, with a query) and one that fails (`GET http://127.0.0.1:1/`, nothing
-- listens there): `:RA traffic` lists one row per endpoint without the query, names the limit ("never content") and
-- shows the shapes (`array<object>`; a body with many keys shows its content type); the history file holds no value of an answer. No key: GitHub
-- answers these reads unauthenticated (60 an hour). The map-shaped answer (`+N opaque`) and the look of the
-- columns stay by hand. No `feature`: it is a skip on CI.
--
-- Runs only with:  testing sheets run --live --sheet runtime-analysis.live-api --root <runtime-analysis.nvim>
return {
  id = "runtime-analysis.live-api",
  title = "Live: :RA send against api.github.com, :RA traffic and the history file keep shapes and no values",
  task = "runtime-analysis.nvim/abnahme-runde-runtime-analysis-nvim-im-echten-editor",
  live = {
    env = {},
    hosts = { "api.github.com", "127.0.0.1" },
    programs = { "curl" },
    cost = "two unauthenticated GET requests to api.github.com (the rate limit is 60 an hour)",
  },
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("curl") == 1]], reason = "curl is not installed" },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()]],
      note = "the plugin, with a throw-away history",
    },
    {
      lua = [[vim.api.nvim_buf_set_lines(0, 0, -1, false, { "GET https://api.github.com/repos/neovim/neovim", "Accept: application/vnd.github+json", "User-Agent: runtime-analysis-sheet" }); _G.forget()]],
      note = "a real request: one repository",
    },
    { keys = ":RA send<CR>" },
    {
      wait = [[_G.response():find("200 OK", 1, true) ~= nil]],
      timeout = 30000,
      note = "the real API answers 200",
    },
    {
      lua = [[_G.node_id = _G.response():match('"node_id":%s*"([^"]+)"')
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "GET https://api.github.com/repos/neovim/neovim/releases?per_page=2", "Accept: application/vnd.github+json", "User-Agent: runtime-analysis-sheet" }); _G.forget()]],
      note = "a route that answers an array, with a query",
    },
    { keys = ":RA send<CR>" },
    {
      wait = [[_G.response():find("200 OK", 1, true) ~= nil and _G.response():find("tag_name", 1, true) ~= nil]],
      timeout = 30000,
      note = "the releases arrive",
    },
    {
      lua = [[vim.api.nvim_buf_set_lines(0, 0, -1, false, { "GET http://127.0.0.1:1/" }); _G.forget()]],
      note = "a request that fails: nothing listens on port 1",
    },
    { keys = ":RA send<CR>" },
    {
      wait = [[#require("runtime-analysis.history").list() >= 3]],
      timeout = 30000,
      note = "the failed send is in the history too",
    },
    { keys = ":RA traffic<CR>" },
    {
      expect = [[_G.response():find("never content", 1, true) ~= nil]],
      note = ":RA traffic names the limit in its header",
    },
    {
      expect = [[_G.response():find("array<object>", 1, true) ~= nil and _G.response():find("application/json", 1, true) ~= nil and _G.response():find("http://127.0.0.1:1/", 1, true) ~= nil]],
      note = "the releases read as array<object>, the repository (too many keys for a shape) as its content type, the failed send has a row",
    },
    {
      expect = [[_G.response():find("api.github.com/repos/neovim/neovim/releases", 1, true) ~= nil and _G.response():find("per_page", 1, true) == nil]],
      note = "the ENDPOINT column holds no query",
    },
    {
      expect = [[(function()
        local path = require("runtime-analysis.history").data_path()
        if vim.fn.filereadable(path) ~= 1 then return false end
        local text = table.concat(vim.fn.readfile(path), "\n")
        return _G.node_id ~= nil and #_G.node_id > 6 and not text:find(_G.node_id, 1, true)
          and not text:find("tag_name", 1, true) and text:find("api.github.com", 1, true) ~= nil
      end)()]],
      note = "the history file has the endpoints, and no value of an answer (neither the node_id nor a release's tag_name)",
    },
  },
  judge = { "the columns of :RA traffic stand cleanly under each other" },
  manual = {
    "a map-shaped answer (keys are IDs or tokens): :RA traffic shows +N opaque and the history file holds none of the keys",
    ":RA history in the real picker (ui.kit, telescope, fzf-lua, snacks): duration and size per line, nothing shifted",
  },
}
