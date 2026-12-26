---@module 'runtime-analysis.health'
--- `:checkhealth runtime-analysis`.
---
--- Scoped to what actually breaks a command silently rather than every
--- theoretical gap: `curl` missing turns `:RASend` into a confusing "request
--- failed" with no obvious cause; `lib.nvim` missing is a hard failure on
--- `require` this plugin cannot recover from; mdview absent only degrades one
--- `report_style` value, so it is reported, not erred. Same posture
--- docmap.nvim's own `editor/health.lua` uses, mirrored here rather
--- than reinvented.

local M = {}

local H = vim.health or {}
local h_start = H.start or H.report_start
local h_ok = H.ok or H.report_ok
local h_warn = H.warn or H.report_warn
local h_error = H.error or H.report_error
local h_info_raw = H.info or H.report_info

---An info line, with the advice `vim.health.info` has no parameter for.
---
---`warn` and `error` take advice as varargs and render it under the message;
---`info` takes the message and nothing else, so the second argument four of
---the calls below pass was being dropped on the floor -- none of that advice
---ever reached `:checkhealth`. It is rendered into the message here instead,
---in the shape `vim.health`'s own `format_report_message` gives a warning's
---advice, so an info line and a warning line read alike. Same wrapper, same
---reason, as docmap.nvim's `editor/health.lua`.
---@param msg string
---@param advice string[]? Rendered under the message, one line each.
local function h_info(msg, advice)
  if advice and #advice > 0 then
    msg = msg .. "\n- ADVICE:\n  - " .. table.concat(advice, "\n  - ")
  end
  h_info_raw(msg)
end

local MIN_NVIM = { 0, 11, 0 }

---The lib.nvim modules this plugin actually requires — as module paths
---rather than one `lib.nvim` probe, so a missing piece is named rather than
---only "something is missing". See `docs/installation.md` for
---which feature needs which.
---@type string[]
local DEPS = {
  "lib.nvim.net.curl",
  "lib.nvim.cross.platform.is_windows",
  "lib.nvim.cache.disk",
  "lib.nvim.fs.project_key",
  "lib.nvim.fs.find_root",
  "lib.nvim.fs.json",
  "lib.nvim.git",
  "lib.nvim.bindings.usercmd",
  "lib.nvim.bindings.usercmd.composer",
  "lib.nvim.notify",
  "lib.nvim.bindings.autocmd",
}

local version_ok = require("lib.nvim.health").version_ok

-- From `telemetry/paths.lua`, which requires nothing else: requiring the
-- whole telemetry module just to read one path string would pull its
-- `vim.uv`/`cache.disk` setup into a health check that must still report
-- *something* useful when those very dependencies are the problem.
local telemetry_paths = require("runtime-analysis.telemetry.paths")
local DEFAULT_TELEMETRY_CACHE_DIR = telemetry_paths.DIR

---The store's own findings: backups of undecodable files (lost data) and, per namespace, since when it has been
---collecting, so an unexpected reset stands out. Split from `check` so a spec can point it at a built store.
---@param dir? string store root, default the real one
function M.check_store(dir)
  local ok_store, store = pcall(require, "runtime-analysis.telemetry.store")
  if not ok_store then
    return
  end
  local opts = dir and { dir = dir } or nil
  local corrupt = store.corrupt_files(opts)
  if #corrupt == 0 then
    h_ok("no *.json.corrupt files in the store")
  end
  for _, c in ipairs(corrupt) do
    h_warn(
      ("%s (%s, %d bytes%s)"):format(
        c.name,
        os.date("%Y-%m-%d", c.mtime),
        c.size,
        c.zeros_only and ", only null bytes" or ""
      ),
      {
        "A telemetry file failed to decode and was backed up here; the counts it held are gone.",
        "Delete the backup once looked at: " .. c.path,
      }
    )
  end
  for _, row in ipairs(store.overview(opts)) do
    if row.err then
      h_warn(row.namespace .. ": data file unreadable (" .. tostring(row.err) .. ")")
    else
      h_info(
        ("%s: collecting since %s, %d session(s)"):format(
          row.namespace,
          os.date("%Y-%m-%d", row.started_at),
          row.sessions or 0
        )
      )
    end
  end
end

function M.check()
  h_start("runtime-analysis.nvim: environment")

  local v = vim.version()
  local vstr = ("%d.%d.%d"):format(v.major, v.minor, v.patch)
  if version_ok(MIN_NVIM) then
    h_ok(("Neovim %s (>= %d.%d.%d)"):format(vstr, MIN_NVIM[1], MIN_NVIM[2], MIN_NVIM[3]))
  else
    h_warn(
      ("Neovim %s is older than the required %d.%d.%d"):format(
        vstr,
        MIN_NVIM[1],
        MIN_NVIM[2],
        MIN_NVIM[3]
      ),
      {
        "Upgrade Neovim to "
          .. ("%d.%d.%d"):format(MIN_NVIM[1], MIN_NVIM[2], MIN_NVIM[3])
          .. "+ — the request runner uses vim.system, telemetry uses vim.uv.hrtime.",
      }
    )
  end

  if vim.fn.executable("curl") == 1 then
    h_ok("curl on PATH — required by :RASend")
  else
    h_error("curl not on PATH", {
      "lib.nvim.net.curl shells out to curl for every request.",
      ":RASend will fail on every send until curl is installed.",
    })
  end

  h_start("runtime-analysis.nvim: lib.nvim")

  local missing = {}
  for _, mod in ipairs(DEPS) do
    if not pcall(require, mod) then
      missing[#missing + 1] = mod
    end
  end
  if #missing == 0 then
    h_ok(("all %d required lib.nvim modules load"):format(#DEPS))
  else
    h_error(("%d of %d lib.nvim modules failed to load"):format(#missing, #DEPS), {
      "Missing: " .. table.concat(missing, ", "),
      "lib.nvim is a hard dependency: https://github.com/WKDSteve/lib.nvim",
      'Add it to this plugin\'s spec: dependencies = { "WKDSteve/lib.nvim" }',
    })
  end

  h_start("runtime-analysis.nvim: telemetry")

  local ok_telemetry, telemetry = pcall(require, "runtime-analysis.telemetry")
  if ok_telemetry then
    local names = {}
    for _, inst in ipairs(telemetry.instances()) do
      names[#names + 1] = inst.namespace
    end
    table.sort(names)
    if #names == 0 then
      h_info("no live telemetry instances in this session")
    else
      h_ok(("%d live instance(s): %s"):format(#names, table.concat(names, ", ")))
    end

    local disabled = telemetry.disabled()
    if disabled and #disabled > 0 then
      h_info(("persistently disabled: %s"):format(table.concat(disabled, ", ")))
    end
  else
    h_warn("runtime-analysis.telemetry failed to load", { tostring(telemetry) })
  end
  local drop_ok, drop = pcall(require, "runtime-analysis.telemetry.drop")
  local folder = drop_ok and drop.folder() or nil
  if folder then
    if vim.fn.isdirectory(folder) == 1 then
      h_ok("daily state goes to " .. drop.target(folder))
    else
      h_info("daily state is off here: the folder " .. folder .. " is not there")
    end
  end

  -- Runs the one-time move first, so whatever is still in an old folder
  -- afterwards really is a conflict and not just "not migrated yet".
  pcall(telemetry_paths.dir)
  h_info("store dir: " .. DEFAULT_TELEMETRY_CACHE_DIR)
  for _, legacy in ipairs(telemetry_paths.LEGACY_DIRS) do
    if vim.fn.isdirectory(legacy .. "/telemetry") == 1 then
      h_warn("old telemetry data left in " .. legacy .. "/telemetry", {
        "Everything in it already exists in the store dir as well, so it was not moved (nothing is overwritten).",
        "Compare and merge by hand, then delete the old folder.",
      })
    end
  end
  if vim.fn.isdirectory(DEFAULT_TELEMETRY_CACHE_DIR) == 1 then
    local writable = vim.fn.filewritable(DEFAULT_TELEMETRY_CACHE_DIR) == 2
    if writable then
      h_ok("store directory exists and is writable")
    else
      h_warn("store directory exists but is not writable", {
        "Telemetry persistence (`persist = true`, the default) needs this.",
      })
    end
  else
    h_info("store directory does not exist yet — created on first flush")
  end

  M.check_store(DEFAULT_TELEMETRY_CACHE_DIR)

  h_start("runtime-analysis.nvim: request history")

  local ok_history, history = pcall(require, "runtime-analysis.history")
  if ok_history then
    local ok_list, entries, list_err = pcall(history.list)
    if ok_list then
      h_ok(("%d entr%s for this project"):format(#entries, #entries == 1 and "y" or "ies"))
      -- ERR-11: a history file that exists but fails to decode is reported
      -- here explicitly, distinct from "no history yet" — both collapse to
      -- an empty `entries` list otherwise (see `runtime-analysis.env`'s
      -- identical check just below for the same reasoning).
      if list_err then
        h_warn("this project's history file could not be read as JSON", { list_err })
      end
    else
      h_warn("failed to read this project's history", { tostring(entries) })
    end
  else
    h_warn("runtime-analysis.history failed to load", { tostring(history) })
  end

  h_start("runtime-analysis.nvim: environments")

  local ok_env, env = pcall(require, "runtime-analysis.env")
  if ok_env then
    local ok_names, names, load_err = pcall(env.list_names)
    if ok_names then
      -- ERR-11: an env file that exists but fails to decode is reported
      -- here explicitly, distinct from "no environments defined" — both
      -- collapse to an empty `names` list otherwise.
      if load_err then
        h_warn("an environment file could not be read as JSON", { load_err })
      end
      if #names == 0 then
        h_info(
          ("no environments defined — create %s at the project root"):format(env.SHARED_FILE)
        )
      else
        h_ok(("%d defined: %s"):format(#names, table.concat(names, ", ")))
      end
      h_info("active: " .. (env.current() or "none selected — :RA env <name>"))
    else
      h_warn("failed to read this project's environment files", { tostring(names) })
    end
  else
    h_warn("runtime-analysis.env failed to load", { tostring(env) })
  end

  h_start("runtime-analysis.nvim: config")

  -- ERR-22: `opts.split`'s key is checked (config.validate above), but its
  -- value never is -- an invalid Ex command only surfaces the first time
  -- `:RA send` actually needs to open the response split. Report it here so
  -- a bad value is visible without having to send a request first.
  local ok_view, view = pcall(require, "runtime-analysis.view")
  if ok_view then
    local bad_split = view.bad_split_value()
    if bad_split then
      h_warn(("opts.split %q is not a valid Ex command"):format(bad_split), {
        'The response split fell back to the default "vsplit" for this session.',
        "Fix opts.split in your setup({ split = ... }) call.",
      })
    else
      h_ok("opts.split has not failed to open this session")
    end
  else
    h_warn("runtime-analysis.view failed to load", { tostring(view) })
  end

  h_start("runtime-analysis.nvim: keymap/command usage")

  local ok_usage, usage = pcall(require, "runtime-analysis.usage")
  if ok_usage then
    -- `usage.report()` returns nil exactly when nothing is running, so the
    -- report itself is the running check -- one question instead of two that
    -- have to agree.
    local report = usage.report()
    if report then
      h_ok(
        ("tracking — %d mapping(s)/command(s) seen, %d press(es) total"):format(
          report.wrapped,
          report.total_calls
        )
      )
    else
      h_info("not tracking — opt-in, :RA usage start to begin")
    end
  else
    h_warn("runtime-analysis.usage failed to load", { tostring(usage) })
  end

  h_start("runtime-analysis.nvim: optional tools")

  local ok_mdview = pcall(require, "mdview")
  if ok_mdview then
    h_ok('mdview.nvim — report_style "auto"/"mdview" can open a live browser report')
    h_ok('mdview.nvim — report_style "preview-tab" can open an in-editor report tab')
  else
    h_info("mdview.nvim not installed", {
      'report_style "auto" and "preview-tab" both fall back to the in-editor kit float.',
      "Everything else (:RARequest, :RASend, :RATelemetry) works without it.",
    })
  end

  local ok_kit = pcall(require, "ui.kit")
  if not ok_kit then
    h_info("ui.kit not available — :RATelemetry's report float falls back to :messages")
  end

  local ok_pp, pdfport = pcall(require, "pdfport")
  if ok_pp and type(pdfport.can_create) == "function" and pdfport.can_create("markdown") then
    h_ok("pdfport.nvim — :RATelemetry export report.pdf can be written")
  elseif ok_pp then
    h_info("pdfport.nvim installed, but no markdown producer is available", {
      ":RATelemetry export report.pdf would fail until pandoc + a PDF engine",
      "are installed. See pdfport.nvim's :checkhealth for which is missing.",
    })
  else
    h_info("pdfport.nvim not installed", {
      "Only :RATelemetry export report.pdf needs it; .md and .json export",
      "work without it. https://github.com/WKDSteve/pdfport.nvim",
    })
  end

  local ok_images = pcall(require, "images")
  if ok_images then
    h_ok("images.nvim — :RATelemetry flamegraph is drawn in the terminal")
  else
    h_info("images.nvim not installed", {
      ":RATelemetry flamegraph still writes the SVG and opens it with the system viewer.",
    })
  end

  local ok_progress = pcall(require, "lib.nvim.progress")
  if ok_progress then
    h_ok("lib.nvim.progress — :RA send shows a sending/cancel indicator")
  else
    h_info("lib.nvim.progress not available", {
      ":RA send still works asynchronously without it, just with no visible",
      "indicator; :RA cancel still discards the result directly.",
    })
  end

  h_start("runtime-analysis.nvim: siblings")
  -- The one list `:RA diagnose` shows too.
  for _, sib in ipairs(require("runtime-analysis.diagnostics").siblings()) do
    if sib.error then
      h_warn(("%s fails to load"):format(sib.name), { sib.error })
    elseif sib.found then
      h_ok(("%s at %s (%s)"):format(sib.name, sib.root, sib.commit or "no git checkout"))
    else
      h_info(sib.name .. " not installed")
    end
  end

  h_start("runtime-analysis.nvim: commands")
  -- All four checked here are registered unconditionally by `require("runtime-analysis")
  -- .setup()` — nothing here is independently opt-in the way `telemetry`'s
  -- own auto-instrumentation is (that is the `opts.telemetry` check above).
  local cmds = vim.api.nvim_get_commands({})
  if cmds.RA and cmds.RARequest and cmds.RASend and cmds.RATelemetry then
    h_ok(":RA, :RARequest, :RASend, :RATelemetry are registered")
  else
    h_info("setup() has not run yet in this session — no commands registered")
  end

  -- runtime-analysis.nvim's own docs/install.json via lib.nvim.deps — the
  -- same curl check above, but with its declared `why` and a pointer to
  -- `:Lib deps show`. Does nothing if lib.nvim.deps is unavailable (older
  -- lib.nvim).
  local ok_deps, deps_health = pcall(require, "lib.nvim.deps.health")
  if ok_deps then
    h_start("runtime-analysis.nvim: declared tools (lib.nvim.deps)")
    deps_health.report_for("runtime-analysis.nvim")
  end
end

return M
