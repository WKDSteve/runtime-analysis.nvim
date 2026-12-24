-- Feature sheet: an answer whose keys are data (IDs, tokens), not field names, from the local test server
-- (127.0.0.1, _helpers.lua): `:RA traffic` names the two real fields and counts the others (`+5 opaque`), and none
-- of those keys is in the history file or in the text of `:RA traffic`. The response window shows them: it is the
-- answer itself.
return {
  id = "runtime-analysis.traffic-map",
  feature = "runtime-analysis.requests",
  title = "An answer whose keys are IDs and tokens: :RA traffic counts them, the history file holds none",
  task = "runtime-analysis.nvim/abnahme-runde-runtime-analysis-nvim-im-echten-editor",
  sizes = { { rows = 40, cols = 160 } },
  requires = {
    { lua = [[vim.fn.executable("curl") == 1]], reason = "curl is not installed" },
  },
  steps = {
    { lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()]] },
    {
      lua = [[vim.api.nvim_buf_set_lines(0, 0, -1, false, { ("GET http://127.0.0.1:%d/map"):format(_G.port) })]],
      note = "a request to the route that answers a map",
    },
    { keys = ":RA send<CR>" },
    {
      wait = [[(function()
        for _, key in ipairs(_G.MAP_KEYS) do
          if not _G.response():find(key, 1, true) then return false end
        end
        return #require("runtime-analysis.history").list() == 1
      end)()]],
      timeout = 15000,
      note = "the answer is there with every key, and the send is recorded",
    },
    { keys = ":RA traffic<CR>" },
    {
      expect = [[_G.response():find("object{name,total,+5 opaque}", 1, true) ~= nil]],
      note = ":RA traffic: the two field names, the five others only counted",
    },
    {
      expect = [[(function()
        local text = _G.response()
        for _, key in ipairs(_G.MAP_KEYS) do
          assert(not text:find(key, 1, true), ":RA traffic shows " .. key)
        end
        return true
      end)()]],
      note = "none of them by name",
    },
    {
      expect = [[(function()
        local path = require("runtime-analysis.history").data_path()
        local text = table.concat(vim.fn.readfile(path), "\n")
        assert(text:find("total", 1, true) and text:find("/map", 1, true), "not the record of this send: " .. text)
        for _, key in ipairs(_G.MAP_KEYS) do
          assert(not text:find(key, 1, true), "the history file holds " .. key)
        end
        return true
      end)()]],
      note = "the history file has the send and its field names, and none of the five keys",
    },
  },
}
