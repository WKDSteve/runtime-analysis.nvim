-- `gs` on a route of the real docmap.nvim: `:DocBrowse endpoints` lists the routes of the map, `gs` on the second one
-- closes the browser and opens that route as a request buffer of this plugin; nothing is sent. docmap.nvim generates
-- the map of a small project itself; the two routes are then written into its module_map.json, because finding them
-- in JavaScript takes a tree-sitter parser that Neovim does not ship (docmap's own specs cover that half).
-- No `feature`: the feature's sheet is ra-docmap-join, and docmap.nvim is no dependency of this repository.
return {
  id = "runtime-analysis.docmap-browse",
  title = "gs on a route in :DocBrowse endpoints of the real docmap.nvim opens the request buffer",
  task = "runtime-analysis.nvim/performance-pruefung-luecken-schliessen-katalog-feature-shee",
  sizes = { { rows = 40, cols = 160 } },
  requires = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_pickers.lua").add("docmap.nvim", "ui.nvim")]],
      reason = "docmap.nvim or ui.nvim (its browser needs it) is not to be found",
    },
  },
  steps = {
    {
      lua = [[local sheets = vim.fn.getcwd() .. "/TESTS/sheets/"
        dofile(sheets .. "_helpers.lua"); _G.boot()
        dofile(sheets .. "_pickers.lua")
        vim.fn.mkdir("lua/app", "p")
        vim.fn.writefile({ "local M = {}", "", "---List the users.", "function M.users() end", "", "return M" }, "lua/app/init.lua")
        require("docmap").setup({ root = vim.fn.getcwd(), source = "lua/app", lua_root = "lua", title = "app" })]],
      note = "both plugins, and a project with one module",
    },
    { input = ":DocMap<CR>" },
    {
      wait = [[vim.fn.filereadable("docs/map/module_map.json") == 1]],
      timeout = 30000,
      note = "docmap.nvim generated the map",
    },
    {
      lua = [[local file = "docs/map/module_map.json"
        local map = vim.json.decode(table.concat(vim.fn.readfile(file), "\n"))
        local _, node = next(map.nodes)
        for _, n in pairs(map.nodes) do if n.source and n.source:find("init.lua", 1, true) then node = n end end
        node.endpoints = {
          { method = "get", path = "/users", handler = "users", line = 4, documented = true },
          { method = "delete", path = "/users/:id", line = 5, documented = false },
        }
        vim.fn.writefile({ vim.json.encode(map) }, file)]],
      note = "with two routes in it",
    },
    { input = ":DocBrowse endpoints<CR>" },
    {
      wait = [[P.screen():find("GET     /users", 1, true) ~= nil and P.screen():find("DELETE  /users/:id", 1, true) ~= nil]],
      timeout = 15000,
      note = "the browser lists both routes",
    },
    { input = "j", note = "to the second one" },
    { wait = [[vim.api.nvim_get_current_line():find("DELETE", 1, true) ~= nil]], timeout = 5000 },
    { input = "gs" },
    {
      wait = [[P.gone() and vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "DELETE /users/:id"]],
      timeout = 5000,
      note = "the browser is closed, the request buffer holds this route",
    },
    { expect = [[vim.bo.filetype == "http"]] },
    {
      expect = [[#_G.served == 0 and #require("runtime-analysis.history").list() == 0]],
      note = "and nothing was sent",
    },
  },
}
