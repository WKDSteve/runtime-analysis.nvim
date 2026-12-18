std = "luajit"
max_line_length = false

globals = {
  "vim",
}

read_globals = {
  -- Neovim's bundled LuaJIT ships 5.2-style table.pack/unpack and math.type
  -- as compat shims; luacheck's stock luajit std predates them.
  table = { fields = { "pack", "unpack" } },
  math = { fields = { "type" } },
}

-- 212: unused argument — colon-syntax methods (`function M:name()`) that
-- close over their data via upvalues rather than `self` are idiomatic here
-- (see doc/lib.nvim-window.txt's `attach` construct).
-- 212/...: stand-in functions in the specs are declared `function(...) end`
-- on purpose — the point of the fake is that it accepts whatever the wrapped
-- call hands it, and the `...` says so at the call site.
-- 542: empty if/else branch — used deliberately as a documented no-op
-- (each instance carries an explanatory comment, e.g. a commented-out debug
-- notify call kept for local debugging).
ignore = {
  "212/self",
  "212/%.%.%.",
  "542",
}

exclude_files = {
  -- Pure `---@meta` LuaCATS annotation scaffolding: `local x ---@type T` /
  -- `return {}` patterns luacheck has no way to know are intentional.
  "**/@types/**",
  -- Gitignored dependency checkouts (lib.nvim, ...): their code is not this repo's to lint.
  ".deps/**",
}

-- The specs under TESTS/ are busted style (`describe`/`it`).
files["TESTS/"] = { std = "+busted" }
