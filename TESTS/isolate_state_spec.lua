-- TESTS/isolate_state_spec.lua — no spec run touches the user's real
-- telemetry store under stdpath("state").
--
-- testing.nvim runs every spec file in a child editor with its own stdpaths;
-- this checks that in this very editor.

return function(H)
  -- this editor: its state folder is a redirected one, not the default
  local xdg = vim.env.XDG_STATE_HOME
  H.ok(xdg ~= nil and xdg ~= "", "XDG_STATE_HOME is set for the spec editor")
  local state = vim.fs.normalize(vim.fn.stdpath("state"))
  H.eq(
    state:sub(1, #vim.fs.normalize(xdg)),
    vim.fs.normalize(xdg),
    "stdpath('state') lies below XDG_STATE_HOME"
  )
end
