-- TESTS/lazy_cmd_list_spec.lua — the `cmd` list of the lazy.nvim examples
--
-- A `cmd` trigger only loads the plugin for the commands it names, so a command
-- missing from the list is "not an editor command" until something else loads
-- the plugin. Every example must name exactly what `setup()` registers.

return function(H)
  local root = vim.fs.dirname(
    vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
  )

  require("runtime-analysis").setup({})

  local registered = {}
  for name in pairs(vim.api.nvim_get_commands({})) do
    if name:match("^RA") then
      registered[#registered + 1] = name
    end
  end
  table.sort(registered)
  H.ok(#registered > 0, "setup() registers the :RA* commands")

  local files = { root .. "/README.md" }
  vim.list_extend(files, vim.fn.glob(root .. "/doc/*.txt", true, true))
  vim.list_extend(files, vim.fn.glob(root .. "/docs/**/*.md", true, true))

  local seen = {}
  for _, file in ipairs(files) do
    local text = table.concat(H.read_lines(file), "\n")
    for body in text:gmatch("cmd%s*=%s*(%b{})") do
      local listed = {}
      for name in body:gmatch([["(RA[%w_]*)"]]) do
        listed[#listed + 1] = name
      end
      if #listed > 0 then
        table.sort(listed)
        local rel = vim.fs.normalize(file):sub(#root + 2)
        H.same(listed, registered, "cmd list in " .. rel)
        seen[rel] = true
      end
    end
  end

  -- A renamed file or a reworded example must not turn this spec into a no-op.
  H.ok(seen["doc/runtime-analysis.txt"], "the help's lazy example was checked")
  H.ok(seen["docs/installation.md"], "the installation guide's lazy example was checked")
end
