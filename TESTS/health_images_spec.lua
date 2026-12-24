-- TESTS/health_images_spec.lua -- :checkhealth says whether images.nvim can draw the flamegraph.
--
-- `:RATelemetry flamegraph` asks for it softly, so the health report has to name it, installed or not.

return function(H)
  local ok = H.ok

  --- Only the health report's own lines are under test: the modules that read this machine's stores are stood in.
  local STUBS = {
    ["runtime-analysis.telemetry.paths"] = {
      DIR = vim.fn.tempname(),
      LEGACY_DIRS = {},
      dir = function() end,
    },
    ["runtime-analysis.diagnostics"] = {
      siblings = function()
        return {}
      end,
    },
    ["runtime-analysis.history"] = {
      list = function()
        return {}
      end,
    },
    ["lib.nvim.deps.health"] = { report_for = function() end },
  }

  ---@param images table|nil  the stand-in for images.nvim, nil = not installed
  ---@return string lines  every ok and info line of one `:checkhealth runtime-analysis`
  local function report(images)
    local seen, real_health, real_loaded = {}, {}, {}
    for _, kind in ipairs({ "start", "ok", "warn", "error", "info" }) do
      real_health[kind] = vim.health[kind]
      vim.health[kind] = function(msg)
        if kind == "ok" or kind == "info" then
          seen[#seen + 1] = kind .. ": " .. msg
        end
      end
    end
    for name, stub in pairs(STUBS) do
      real_loaded[name] = package.loaded[name]
      package.loaded[name] = stub
    end
    local real_images, preload = package.loaded["images"], package.preload["images"]
    package.loaded["images"] = images
    if not images then
      package.preload["images"] = function()
        error("not installed")
      end
    end

    package.loaded["runtime-analysis.health"] = nil
    local okc, err = pcall(function()
      require("runtime-analysis.health").check()
    end)

    package.loaded["runtime-analysis.health"] = nil
    package.loaded["images"], package.preload["images"] = real_images, preload
    for name in pairs(STUBS) do
      package.loaded[name] = real_loaded[name]
    end
    for kind, fn in pairs(real_health) do
      vim.health[kind] = fn
    end
    assert(okc, err)
    return table.concat(seen, "\n")
  end

  ok(report({}):find("ok: images.nvim", 1, true), "installed: said so")
  ok(report(nil):find("info: images.nvim not installed", 1, true), "missing: said so")
end
