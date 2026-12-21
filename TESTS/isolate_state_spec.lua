-- TESTS/isolate_state_spec.lua — no spec run touches the user's real
-- telemetry store under stdpath("state").
--
-- testing.nvim runs every spec file in a child editor with one throwaway folder
-- per child: XDG_STATE_HOME is `<sandbox>/state` and the temp directory is
-- `<sandbox>/tmp`. That this is so in this very editor is what keeps the
-- specs off the real store. That XDG_STATE_HOME is merely set proves nothing:
-- a machine may set it to the real state folder.

return function(H)
  ---@param path string|nil
  ---@return string
  local function norm(path)
    return (vim.fs.normalize(path or ""):gsub("/+$", ""))
  end

  local xdg = norm(vim.env.XDG_STATE_HOME)
  local sandbox = vim.fs.dirname(xdg)
  H.eq(
    norm(vim.env.TMPDIR),
    sandbox .. "/tmp",
    "XDG_STATE_HOME and the temp directory belong to one sandbox of this editor"
  )
  local state = norm(vim.fn.stdpath("state"))
  H.eq(state:sub(1, #xdg + 1), xdg .. "/", "stdpath('state') lies below that XDG_STATE_HOME")
end
