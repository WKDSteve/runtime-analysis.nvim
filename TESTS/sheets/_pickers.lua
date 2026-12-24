-- TESTS/sheets/_pickers.lua -- what the sheets runtime-analysis.pickers-<engine> do in their child editor (not a
-- sheet): `:RA history` and `:RA env` in a real chooser window. `add(...)` is for `requires`, `use(engine)` sets the
-- chooser up the way its user does. The history is written with fixed durations and sizes, so that the rows are
-- known to the character.

-- luacheck: globals vim

local M = {}

---Put plugins this repository does not depend on on the runtimepath; false when one is not to be found. Looked up in
---$<NAME>_DIR, .deps/<name>, beside the project, and where lazy.nvim installed it on this machine (stdpath() is the
---child's sandbox, so that folder comes from the environment).
---@param ... string
---@return boolean
function M.add(...)
  local root = vim.fn.getcwd()
  local data = vim.env.LOCALAPPDATA and (vim.env.LOCALAPPDATA .. "/nvim-data")
    or "~/.local/share/nvim"
  for _, name in ipairs({ ... }) do
    local hit
    for _, dir in ipairs({
      vim.env[(name:upper():gsub("[^%w]", "_")) .. "_DIR"] or "",
      root .. "/.deps/" .. name,
      vim.fs.dirname(root) .. "/" .. name,
      vim.env.REPOS_DIR and (vim.env.REPOS_DIR .. "/" .. name) or "",
      vim.fn.expand(data) .. "/lazy/" .. name,
    }) do
      if dir ~= "" and vim.fn.isdirectory(dir .. "/lua") == 1 then
        hit = vim.fs.normalize(vim.fn.fnamemodify(dir, ":p"))
        break
      end
    end
    if not hit then
      return false
    end
    vim.opt.rtp:append(hit)
  end
  return true
end

---Telescope has no `vim.ui.select` of its own (its users add an extension): the same few lines here, on its public
---API. The window, the rows and the keys are Telescope's.
---@param items any[]
---@param opts table
---@param on_choice fun(item: any, idx: integer?)
local function telescope_select(items, opts, on_choice)
  local actions, state = require("telescope.actions"), require("telescope.actions.state")
  local conf = require("telescope.config").values
  require("telescope.pickers")
    .new({}, {
      prompt_title = opts.prompt,
      finder = require("telescope.finders").new_table({
        results = items,
        entry_maker = function(item)
          local text = opts.format_item and opts.format_item(item) or tostring(item)
          return { value = item, display = text, ordinal = text }
        end,
      }),
      sorter = conf.generic_sorter({}),
      attach_mappings = function(buf)
        actions.select_default:replace(function()
          local entry = state.get_selected_entry()
          actions.close(buf)
          on_choice(entry and entry.value or nil, entry and entry.index or nil)
        end)
        return true
      end,
    })
    :find()
end

---How an engine becomes the chooser, and whether its window is open and takes keys.
local ENGINES = {
  kit = {
    setup = function()
      require("ui.kit")
    end,
    open = function()
      return vim.api.nvim_win_get_config(0).relative ~= ""
    end,
  },
  telescope = {
    setup = function()
      require("telescope").setup({})
      vim.ui.select = telescope_select
    end,
    open = function()
      return vim.bo.filetype == "TelescopePrompt" and vim.fn.mode() == "i"
    end,
  },
  fzf = {
    setup = function()
      require("fzf-lua").setup({ winopts = { width = 0.95 } })
      require("fzf-lua").register_ui_select()
    end,
    open = function()
      -- fzf drops what is typed before it has drawn its counter
      return vim.bo.filetype == "fzf" and vim.fn.mode() == "t" and M.screen():find("%d/%d") ~= nil
    end,
  },
  snacks = {
    setup = function()
      require("snacks").setup({ picker = { ui_select = true } })
    end,
    open = function()
      return #_G.Snacks.picker.get() > 0 and vim.fn.mode() == "i"
    end,
  },
}

---The screen as text, one row per line.
---@return string
function M.screen()
  vim.cmd("redraw")
  local rows = {}
  for row = 1, vim.o.lines do
    local cells = {}
    for col = 1, vim.o.columns do
      cells[#cells + 1] = vim.fn.screenstring(row, col)
    end
    rows[#rows + 1] = table.concat(cells)
  end
  return table.concat(rows, "\n")
end

---The cell (1-based) in which `part` starts on the screen's row `row`; a cell may hold more than one byte.
---@param row integer
---@param part string
---@return integer|nil
local function cell_of(row, part)
  local cells, starts, bytes = {}, {}, 1
  for col = 1, vim.o.columns do
    cells[col] = vim.fn.screenstring(row, col)
    starts[bytes] = starts[bytes] or col
    bytes = bytes + #cells[col]
  end
  local at = table.concat(cells):find(part, 1, true)
  return at and starts[at] or nil
end

---Whether the chooser is up and shows every one of `parts`, each after the time of its row, and the columns of all
---rows begin in the same cell. A shifted column is an error that shows the screen.
---@param parts string[] what follows the date of the entry, as it has to stand there
---@return boolean
function M.rows_stand(parts)
  if not M.engine.open() then
    return false
  end
  local screen, first = M.screen(), nil
  for _, part in ipairs(parts) do
    if not screen:find(part, 1, true) then
      return false
    end
  end
  for _, part in ipairs(parts) do
    for row = 1, vim.o.lines do
      local col = cell_of(row, part)
      if col then
        first = first or col
        assert(
          col == first,
          ("%q starts in cell %d, the first in %d:\n%s"):format(part, col, first, screen)
        )
        local before = {}
        for c = col - 16, col - 1 do
          before[#before + 1] = vim.fn.screenstring(row, c)
        end
        assert(
          table.concat(before):match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d$"),
          "no date and time in front of " .. part .. ":\n" .. screen
        )
      end
    end
  end
  return true
end

---Whether the chooser is up and the screen shows all `parts`.
---@param ... string
---@return boolean
function M.shows(...)
  if not M.engine.open() then
    return false
  end
  local screen = M.screen()
  for _, part in ipairs({ ... }) do
    if not screen:find(part, 1, true) then
      return false
    end
  end
  return true
end

---No chooser any more: normal mode and no floating window.
---@return boolean
function M.gone()
  if vim.fn.mode() ~= "n" then
    return false
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= "" then
      return false
    end
  end
  return true
end

---Make `name` the chooser and record four sends, the oldest first; the last one failed, with curl's own message.
---@param name "kit"|"telescope"|"fzf"|"snacks"
function M.use(name)
  M.engine = ENGINES[name]
  M.engine.setup()
  local record = require("runtime-analysis.history").record
  record("DELETE", "http://127.0.0.1/slow", nil, "cancelled")
  record("POST", "http://127.0.0.1/items", 404, nil, nil, { duration_ms = 1234, bytes = 4300 })
  record("GET", "http://127.0.0.1/ok", 200, nil, nil, { duration_ms = 7, bytes = 11 })
  M.failure =
    "curl: (7) Failed to connect to 127.0.0.1 port 1 after 0 ms: Couldn't connect to server\n"
  record("PUT", "http://127.0.0.1:1/", nil, M.failure, nil, { duration_ms = 3 })
  _G.forget()
end

_G.P = M
return M
