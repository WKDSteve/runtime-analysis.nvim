-- TESTS/telemetry_classes_docmap_spec.lua — the export's `<module>#<class>` is the id docmap.nvim gives the same
-- table, checked against real modules of lib.nvim: a prototype without ---@class, one with it, an object of closures.

return function(H)
  local eq = H.eq

  local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
  for _, dir in ipairs({
    vim.env.DOCMAP_NVIM_DIR,
    here .. "/.deps/docmap.nvim",
    here .. "/../docmap.nvim",
  }) do
    if dir and vim.fn.isdirectory(dir) == 1 then
      vim.opt.rtp:append(dir)
      break
    end
  end
  local ok_docmap, docmap = pcall(require, "docmap.core.classes")
  if not ok_docmap then
    print("n/a  docmap.nvim is not there")
    return
  end

  local telemetry = require("runtime-analysis.telemetry")
  local cases = {
    {
      module = "lib.lua.memo.lru",
      call = function(m)
        m.new(2):put("a", 1)
      end,
    },
    {
      module = "lib.lua.patterns.circuit_breaker",
      call = function(m)
        m.new({}):state()
      end,
    },
    {
      module = "lib.nvim.hooks",
      call = function(m)
        m.new({ events = { "a" } }).count("a")
      end,
    },
  }
  local factories = {}
  for _, case in ipairs(cases) do
    case.value = require(case.module)
    factories[case.module] = { "new" }
  end

  local store_dir = vim.fn.tempname()
  local t = telemetry.new({ namespace = "clsdoc", dir = store_dir, flush_interval_ms = 0 })
  t.start()
  t.wrap_loaded("lib", { factories = factories })
  for _, case in ipairs(cases) do
    case.call(case.value)
  end
  local export_dir = vim.fn.tempname()
  vim.fn.mkdir(export_dir, "p")
  telemetry.export_all(export_dir, { dir = store_dir })
  t.stop()
  t.unwrap()
  local data =
    vim.json.decode(table.concat(vim.fn.readfile(export_dir .. "/clsdoc.json"), "\n")).data

  for _, case in ipairs(cases) do
    local file = vim.api.nvim_get_runtime_file(
      "lua/" .. case.module:gsub("%.", "/") .. ".lua",
      false
    )[1] or vim.api.nvim_get_runtime_file(
      "lua/" .. case.module:gsub("%.", "/") .. "/init.lua",
      false
    )[1]
    local ids = {}
    for _, class in ipairs(docmap.scan_file(file, (file:gsub("\\", "/")))) do
      ids[class.id] = true
    end
    local found = 0
    for _, f in pairs(data.functions) do
      if f.module == case.module and f.role ~= "constructor" then
        found = found + 1
        local id = f.module .. "#" .. f.class
        eq(ids[id], true, id .. " is not in docmap's " .. vim.inspect(vim.tbl_keys(ids)))
      end
    end
    eq(found > 0, true, case.module .. ": something was measured")
  end
end
