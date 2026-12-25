-- TESTS/history_late_window_spec.lua -- the list of `:RA history` stays open while another window is entered. The
-- request opens in the window the list was asked in; the buffer of another one is not replaced.

return function(H)
  local eq = H.eq
  local api = vim.api
  local history = require("runtime-analysis.history")
  require("runtime-analysis").setup({})
  local first = api.nvim_get_current_win()
  local before = api.nvim_list_bufs()
  local first_buf = api.nvim_win_get_buf(first)
  local real = { list = history.list, notify = vim.notify, kit = package.loaded["ui.kit"] }

  local answer
  local said = {}
  local function back_to_one()
    api.nvim_set_current_win(first)
    vim.cmd("silent! only!")
  end
  local hidden = vim.o.hidden
  vim.o.hidden = true

  local passed, err = pcall(function()
    history.list = function()
      return { { at = 0, method = "GET", url = "http://x/y", status = 200 } }
    end
    vim.notify = function(msg)
      said[#said + 1] = msg
    end
    package.loaded["ui.kit"] = {
      select = function(o)
        answer = function()
          o.on_select(o.selection[1])
        end
      end,
    }

    ---Ask in one window, answer in another.
    ---@return integer asked, integer other_buf
    local function detour(interlude)
      back_to_one()
      vim.cmd("enew")
      local other = api.nvim_get_current_buf()
      vim.cmd("new")
      local asked = api.nvim_get_current_win()
      said, answer = {}, nil
      vim.cmd("RA history")
      api.nvim_set_current_win(first)
      if interlude then
        interlude(asked)
      end
      assert(answer, "no list was opened")()
      return asked, other
    end

    local asked, other = detour()
    eq(api.nvim_win_get_buf(first), other, "the other window keeps its buffer")
    eq(
      api.nvim_buf_get_lines(api.nvim_win_get_buf(asked), 0, 1, false)[1],
      "GET http://x/y",
      "the request is in the window the list was asked in"
    )
    eq(api.nvim_get_current_win(), asked, "with the focus, to go on editing")

    for how, interlude in pairs({
      closed = function(win)
        api.nvim_win_close(win, true)
      end,
      ["another buffer"] = function(win)
        api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
      end,
    }) do
      other = select(2, detour(interlude))
      eq(api.nvim_win_get_buf(first), other, how .. ": the other window keeps its buffer")
      eq(api.nvim_get_current_win(), first, how .. ": the focus stays")
      H.ok(
        table.concat(said, "\n"):find("GET http://x/y", 1, true) ~= nil,
        how .. ": it is said, with the request"
      )
    end
  end)

  history.list, vim.notify, package.loaded["ui.kit"] = real.list, real.notify, real.kit
  back_to_one()
  api.nvim_win_set_buf(first, first_buf)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if not vim.tbl_contains(before, buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
  end
  vim.o.hidden = hidden
  assert(passed, err)
end
