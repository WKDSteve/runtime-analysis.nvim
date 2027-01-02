-- The HTML dashboard of the telemetry in a real browser: `:RATelemetry open` writes the page (the opener is a recording
-- stand-in, as in ra-telemetry-reports.sheet.lua), chromium opens that file. A column header sorts, the search field
-- filters, a click on a row opens its details, and a text of the analysed code stays a text.
-- Needs playwright-core and a browser: without them a reported skip, so no `feature`.
return {
  id = "runtime-analysis.telemetry-dashboard-page",
  title = "runtime-analysis: the HTML dashboard sorts, filters and opens the details of a row",
  task = "runtime-analysis.nvim/abnahme-runde-runtime-analysis-nvim-im-echten-editor",
  engine = "multi",
  targets = {
    editor = { engine = "rpc", size = { rows = 40, cols = 120 } },
    page = { engine = "browser", size = { rows = 700, cols = 1200 } },
  },
  fakes = { "explorer", "open", "xdg-open", "explorer.exe", "rundll32.exe" },
  steps = {
    {
      on = "editor",
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.catch_openers(); _G.boot()
      local calc = {
        fast = function(text) return text end,
        mid = function(ms) vim.uv.sleep(ms) end,
        slow = function(ms) vim.uv.sleep(ms) end,
      }
      local t = require("runtime-analysis.telemetry").new({ namespace = "demo", flush_interval_ms = 0 })
      t.wrap(calc, "calc")
      t.start({ profile_args = true, time = true, call_tree = true })
      for _ = 1, 9 do calc.fast("text") end
      for _ = 1, 3 do calc.mid(3) end
      for _ = 1, 5 do calc.slow(150) end
      t.flush()
      _G.keep = t
      require("runtime-analysis.telemetry").setup({ report_style = "html" })]],
      timeout = 15000,
      note = "recorded calls: fast 9 (< 1 ms), slow 5 (< 1 s), mid 3 (< 10 ms)",
    },
    { on = "editor", keys = ":RATelemetry open demo<CR>" },
    {
      on = "editor",
      wait = [[#_G.opened() == 1]],
      timeout = 10000,
      note = "the page goes to the opener",
    },
    {
      on = "editor",
      lua = [[return vim.uri_from_fname(vim.fs.normalize(_G.opened_last()))]],
      as = "link",
    },

    { on = "page", open = "${link}" },
    {
      on = "page",
      wait = [[(window.names = () => [...document.querySelectorAll("tr.fnrow .k")].map((e) => e.textContent).join(" "),
        window.errors = [], window.addEventListener("error", (e) => window.errors.push(e.message)), names())
        === "calc.fast calc.slow calc.mid"]],
      note = "a row per function, the most called first",
    },
    {
      on = "page",
      click = "th[data-sort='calls']",
      note = "the same column again turns the order",
    },
    { on = "page", expect = [[names() === "calc.mid calc.slow calc.fast"]] },
    { on = "page", click = { text = "Mean" } },
    {
      on = "page",
      expect = [[names() === "calc.slow calc.mid calc.fast"]],
      note = "the slowest first",
    },
    { on = "page", click = { text = "Median" } },
    {
      on = "page",
      expect = [[names() === "calc.slow calc.mid calc.fast"]],
      note = "'< 1 s' comes before '< 10 ms': by time, not by letter",
    },

    { on = "page", fill = "#q", value = "SLOW" },
    {
      on = "page",
      expect = [[names() === "calc.slow"]],
      note = "the filter, upper and lower case alike",
    },
    { on = "page", fill = "#q", value = "nothing like it" },
    { on = "page", wait = { text = "no rows match this filter" } },
    { on = "page", fill = "#q", value = "" },
    {
      on = "page",
      expect = [[names() === "calc.slow calc.mid calc.fast"]],
      note = "all of them, in the order from before",
    },

    { on = "page", click = "tr.fnrow:nth-of-type(5)", note = "a click on the row of fast" },
    {
      on = "page",
      wait = [[(() => { const d = [...document.querySelectorAll(".detail")].filter((e) => e.offsetHeight > 0)
        return d.length === 1 && d[0].innerText.includes("(<string:4:") && /callers/i.test(d[0].innerText) })()]],
      note = "its details are on the page: the arguments and the callers",
    },
    {
      on = "page",
      expect = [[document.querySelector("tbody string") === null]],
      note = "'<string:4:...>', as a text is recorded, is no markup",
    },
    { on = "page", shot = "details" },
    { on = "page", click = "tr.fnrow:nth-of-type(5)" },
    {
      on = "page",
      expect = [[[...document.querySelectorAll(".detail")].every((e) => e.offsetHeight === 0)]],
      note = "a second click closes them",
    },
    { on = "page", expect = "window.errors.length === 0", note = "no script error on the way" },
  },
  judge = { "the table and the opened details read well" },
}
