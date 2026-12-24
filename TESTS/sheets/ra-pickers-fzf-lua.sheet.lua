-- `:RA history` and `:RA env` in the real chooser window of fzf-lua (task
-- runtime-analysis.nvim/abnahme-runde-runtime-analysis-nvim-im-echten-editor). Four recorded sends of different
-- widths, one of them failed with curl's message: status or note, duration, size, method and URL stand in the same
-- cells on every row, and the row that is picked is the one that is used. The steps are the same on every engine
-- (_pickers.lua). No `feature`: the engine is no dependency of this repository, so it is a skip on CI.
return {
  id = "runtime-analysis.pickers-fzf-lua",
  title = ":RA history and :RA env in the real window of fzf-lua: rows in columns, the picked one is used",
  task = "runtime-analysis.nvim/abnahme-runde-runtime-analysis-nvim-im-echten-editor",
  sizes = { { rows = 30, cols = 180 } },
  requires = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_pickers.lua").add("fzf-lua")]],
      reason = "fzf-lua is not to be found",
    },
    { lua = [[vim.fn.executable("fzf") == 1]], reason = "the program fzf is not installed" },
  },
  steps = {
    {
      lua = [[local sheets = vim.fn.getcwd() .. "/TESTS/sheets/"
        dofile(sheets .. "_helpers.lua"); _G.boot()
        dofile(sheets .. "_pickers.lua").use("fzf")]],
      note = "the plugin, the chooser and four recorded sends",
    },
    { input = ":RA history<CR>" },
    {
      wait = [[P.rows_stand({
        "  curl: (7)…     3 ms         -  PUT    http://127.0.0.1:1/",
        "  200            7 ms      11 B  GET    http://127.0.0.1/ok",
        "  404         1234 ms    4.2 KB  POST   http://127.0.0.1/items",
        "  cancelled         -         -  DELETE http://127.0.0.1/slow",
      })]],
      timeout = 45000,
      note = "one row per send with its duration and size, the columns in the same cells on every row",
    },
    { input = "items", note = "to the send with this URL" },
    {
      wait = [[not P.shows("/slow") and P.shows("/items")]],
      timeout = 15000,
      note = "the list narrows to it",
    },
    { input = "<CR>" },
    {
      wait = [[P.gone() and vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "POST http://127.0.0.1/items"]],
      timeout = 15000,
      note = "it, and not another row, is open as a request",
    },
    { expect = [[vim.bo.filetype == "http" and #_G.served == 0]], note = "nothing was sent" },
    {
      expect = [[require("runtime-analysis.history").list()[1].note == P.failure]],
      note = "the history still has the whole message of the failed send",
    },
    { input = ":RA env<CR>" },
    {
      wait = [[P.shows("dev", "prod", "select environment (current: none)")]],
      timeout = 45000,
      note = "both environments of the project under the title with the current one",
    },
    { input = "prod", note = "to the second one" },
    {
      wait = [[not P.shows("dev") and P.shows("prod")]],
      timeout = 15000,
      note = "the list narrows to it",
    },
    { input = "<CR>" },
    {
      wait = [[P.gone() and _G.noted("environment set to prod")]],
      timeout = 15000,
      note = "it is chosen",
    },
    { expect = [[require("runtime-analysis.env").current() == "prod"]] },
    { input = ":RA env<CR>" },
    {
      wait = [[P.shows("dev", "(current: prod)")]],
      timeout = 45000,
      note = "and named in the title",
    },
    { input = "<Esc>", note = "leave without a choice" },
    { wait = [[P.gone()]], timeout = 15000 },
    { expect = [[require("runtime-analysis.env").current() == "prod"]], note = "nothing changed" },
  },
}
