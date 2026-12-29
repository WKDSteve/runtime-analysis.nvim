---@module 'runtime-analysis.telemetry.command'
--- The `:RATelemetry` control command.
---
--- Opt-in on purpose: requiring this module registers nothing. Call
--- `require("runtime-analysis.telemetry.command").setup()` from your config if you want
--- the command — a library that silently claims a user-command name is a
--- library that collides with someone's own mapping.
---
---   :RATelemetry                 report across every live instance
---   :RATelemetry lsp.nvim        report for one namespace
---   :RATelemetry status          one aligned ROW per namespace this plugin
---                                knows about -- live this session or only
---                                ever persisted -- with its state, mode,
---                                wrapped/call/session counts, size on disk
---                                and start date, closed by a fleet summary.
---                                `<CR>` on a row opens that namespace's own
---                                full report, `r` re-reads, `?` lists the
---                                keys (they are also in the winbar)
---   :RATelemetry start [ns]      start every instance, or just one
---   :RATelemetry stop [ns]       stop every instance, or just one
---   :RATelemetry flush [ns]      write what has been collected so far to
---                                disk, without stopping anything -- every
---                                instance, or just one. Counters are also
---                                flushed on a timer (`flush_interval_ms`,
---                                60s by default), on `stop`, and on
---                                `VimLeavePre`, so this is for the moment
---                                you want the file to be current *now*
---                                rather than within the minute
---   :RATelemetry reset [ns]      back up (prompted once, only if anything
---                                would be lost), then drop collected data --
---                                every instance, or just one
---   :RATelemetry disable [ns]    stop + persist "off" across restarts
---   :RATelemetry enable [ns]     clear a persisted disable, resume now
---   :RATelemetry disabled        list namespaces currently disabled
---   :RATelemetry coverage        which wrapped functions were never called
---   :RATelemetry export [path]   write a snapshot (JSON, Markdown if path
---                                ends .md, PDF via pdfport.nvim if .pdf)
---   :RATelemetry export-all [<dir>] [--only=<ns>,...]  <ns>.md and the raw
---                                <ns>.json per namespace found on disk into
---                                <dir> -- unlike `export`, not limited to
---                                this session's live instances
---   :RATelemetry rescan          wrap what followed targets required since
---                                their last look, without a reset
---   :RATelemetry open [ns]       render + open (report_style: auto/kit/preview-tab/mdview/file/html)
---   :RATelemetry compare [ns] [days]  this window vs the one before it (default 7d)
---   :RATelemetry startup [top]   which module a plugin's startup cost sits in
---   :RATelemetry flamegraph [path]  the same startup data as a flamegraph SVG
---                                -- width is time, depth is require nesting.
---                                Drawn in the terminal by images.nvim when
---                                it is installed, otherwise handed to the
---                                system opener. Without a path it lands in
---                                the disposable cache directory
---   :RATelemetry cost            startup cost vs. call count, worst first
---   :RATelemetry snapshot <ns> [name]  save a named capture of ns's current
---                                aggregate -- always
---                                explicit, nothing ever snapshots on its own
---   :RATelemetry snapshots <ns>  list ns's saved snapshots, newest first
---   :RATelemetry snapshot-compare <ns> <a> <b>  diff two named snapshots'
---                                call counts directly -- not a calendar
---                                window like `compare` above, two
---                                deliberate captures possibly taken on
---                                different machines (see `snapshot`'s own
---                                `device` tag)
---   :RATelemetry setup [ns]      backup+reset+re-wrap+(re)start -- every
---                                configured target, or just one. Same
---                                operation as :RATelemetrySetupAll, with a
---                                namespace to narrow it
---   :RATelemetry full [ns]       same, forcing arguments + timing on --
---                                `ns = "lib.nvim"` (or bare, fleet-wide) also
---                                reaches lib.nvim's own aggregate, which sits
---                                outside every other target's candidate list
---                                (see `do_setup_all`'s own doc-comment)
---
--- `setup`/`full` are the forms that reach a target no plugin manager can
--- resolve -- above all the reader's OWN Neovim config, declared as
--- `opts.telemetry.extra` (see `RA.Telemetry.ExtraTarget`). A config has no
--- repo to select it by, so `:RATelemetry full nvim-config` is how it is
--- named; everything else here (report, compare, coverage, snapshot,
--- export, the dashboard) already treats it as an ordinary namespace.
---
--- Standalone aliases, registered alongside `:RATelemetry` by the same
--- `setup()` call — `:RATelemetry start`/`stop`/`reset` (bare) already do
--- exactly this, these exist only because "every instance" is reached for
--- often enough to earn its own command name rather than a remembered
--- subcommand:
---   :RATelemetryStartAll         same as `:RATelemetry start` (bare)
---   :RATelemetryStopAll          same as `:RATelemetry stop` (bare)
---   :RATelemetryResetAll         same as `:RATelemetry reset` (bare)
---
--- `reset` (both the bare form and `ResetAll`) asks the same one-prompt-for-
--- the-whole-run backup question `:RATelemetrySetupAll` below already does,
--- via the identical `setup_all.write_backup` routine — see `do_reset_all`
--- for why this earned the same treatment instead of resetting silently:
--- dropping a namespace's whole aggregate is exactly the kind of action
--- that deserves the chance to keep a copy first. Declining
--- (`<Esc>`/empty input) aborts the reset entirely, same semantics as
--- `do_setup_all`.
---
--- Two more, the bare-form aliases of `:RATelemetry setup`/`full` above —
--- see `runtime-analysis.telemetry.setup_all`'s own module doc-comment for
--- the full mechanism. Both act on every target `opts.telemetry.plugins`
--- and `opts.telemetry.extra` configure (the same list
--- `telemetry.lazy.setup()` already auto-wraps) that is currently loaded:
---   :RATelemetrySetupAll         back up (prompted once, only if anything
---                                would be overwritten), reset, re-wrap
---                                (picks up any submodule loaded after the
---                                first wrap — see setup_all.lua for why
---                                this is also the fix for "some functions'
---                                arguments never show up"), and (re)start
---                                every configured plugin with ITS OWN
---                                already-configured profile_args/timing
---   :RATelemetrySetupAllFull     same, but forces profile_args + timing on
---                                for every plugin regardless of its own
---                                configured policy — the `setup_all`
---                                equivalent of `:DocMap full`'s LuaLS
---                                enrichment: more expensive, on request only.
---                                Also upgrades lib.nvim's own aggregate, if
---                                a live instance already exists — see
---                                `do_setup_all`'s own doc-comment for why
---                                that needs separate handling from every
---                                other target here. Only reaches what is
---                                already loaded/running AT THIS MOMENT — a
---                                plugin that lazy-loads afterward gets
---                                wrapped by the ordinary `User LazyLoad`
---                                path instead, under ITS OWN configured
---                                policy, not forced full. Configure
---                                `timing = true` (and `lib_profile_args`/
---                                the lib.nvim `timing` field) as the actual
---                                DEFAULT policy instead of relying on this
---                                command if every plugin should always come
---                                up in full mode, regardless of load order.

local usercmd = require("lib.nvim.bindings.usercmd")
local expand_path = require("lib.nvim.cross.fs.expand_path")
local notify = require("lib.nvim.notify").create("[runtime-analysis.telemetry]")
local report_file = require("runtime-analysis.telemetry.report_file")
local resolve_report_style = require("runtime-analysis.telemetry.report_style")
local preview_tab_renderer = require("runtime-analysis.telemetry.renderers.preview_tab")
local telemetry_config = require("runtime-analysis.telemetry.config")
local mdview_renderer = require("runtime-analysis.telemetry.renderers.mdview")
local html_renderer = require("runtime-analysis.telemetry.renderers.html")

local M = {}

---One backup directory for every prompt that offers one -- `:RATelemetry
---setup|full`/`:RATelemetrySetupAll*` and `:RATelemetry reset`/
---`:RATelemetryResetAll` used to suggest two different sibling dirs, which
---scattered backups of the same data across the cache root depending on
---which command happened to ask. It sits under the telemetry store
---(`telemetry/paths.lua`, outside `stdpath("cache")`) so a backup lives next
---to the data it is a copy of and survives a temp-folder cleanup just as
---long. Still only a *default*: the prompt is editable and any answer is
---honoured.
local DEFAULT_BACKUP_DIR = require("runtime-analysis.telemetry.paths").DIR .. "/telemetry/Backups"

---What every backup prompt asks, naming the file it is about to write.
---
---A directory is what the prompt takes, and the file name is not the
---reader's to choose — `setup_all.write_backup` builds it as
---`<namespace>-YYYYMMDD-HHMMSS.json` so two backups of the same namespace
---never collide and the newest sorts last. That was already true and
---invisible: the prompt asked for a path and said nothing about what would
---appear there, which reads like "pick a filename" and answers a question
---nobody could otherwise answer without opening the directory afterwards.
---
---Also spells out the two ways to *not* get a path prompt in return:
---submitting empty (`<CR>` on a cleared line) means "proceed, no backup" --
---`<Esc>` means "abort, touch nothing". See `prompt_backup_dir` for why
---those are two different outcomes rather than one.
local BACKUP_PROMPT = "runtime-analysis.telemetry: back up existing data to "
  .. "(created if missing; files are <namespace>-YYYYMMDD-HHMMSS.json; "
  .. "empty = proceed without backup, <Esc> = abort): "

---Prompt for a backup directory, shared by `do_setup_all`/`do_reset_all`.
---Distinguishes three outcomes rather than collapsing them into two:
---  - a typed path       -> back up there, then proceed
---  - submitted empty    -> proceed WITHOUT a backup (explicit, not a mistake)
---  - `<Esc>`            -> abort the whole run, existing data untouched
---`vim.ui.input`'s own contract already keeps "submitted empty" and
---"cancelled" apart -- the callback gets `nil` on `<Esc>` and the (possibly
---empty) typed string on `<CR>` -- so this only has to route the two rather
---than invent a sentinel to tell them apart.
---@param on_backup fun(dir: string|nil)  # nil means "proceed without a backup"
---@param on_abort fun()
local function prompt_backup_dir(on_backup, on_abort)
  local function on_input(input)
    if input == nil then
      on_abort()
      return
    end
    local dir = vim.trim(input)
    if dir == "" then
      on_backup(nil)
      return
    end
    local ok_mkdir = require("lib.nvim.fs.mkdirp")(dir)
    if not ok_mkdir or vim.fn.isdirectory(dir) == 0 then
      notify.error("could not create backup directory: " .. dir)
      return
    end
    on_backup(dir)
  end

  local ok_kit, kit = pcall(require, "ui.kit")
  if ok_kit then
    kit.input({
      title = BACKUP_PROMPT,
      default = DEFAULT_BACKUP_DIR,
      on_submit = on_input,
      on_cancel = on_abort,
    })
  else
    vim.ui.input({
      prompt = BACKUP_PROMPT,
      default = DEFAULT_BACKUP_DIR,
    }, on_input)
  end
end

local SUBCOMMANDS = {
  "report",
  "status",
  "start",
  "stop",
  "flush",
  "reset",
  "disable",
  "enable",
  "disabled",
  "coverage",
  "gaps",
  "export",
  "export-all",
  "open",
  "compare",
  "startup",
  "flamegraph",
  "cost",
  "snapshot",
  "snapshots",
  "snapshot-compare",
  "setup",
  "full",
  "rescan",
}

---@internal
---@return RA.Telemetry
local function telemetry()
  return require("runtime-analysis.telemetry")
end

---@internal
---Namespaces with a live instance in THIS process, sorted — the correct
---completion list for a subcommand that acts on a running instance and
---warns when there is none (`start`/`stop`/`flush`/`reset`).
---@return string[]
local function live_namespaces()
  local out = {}
  for _, inst in ipairs(telemetry().instances()) do
    out[#out + 1] = inst.namespace
  end
  table.sort(out)
  return out
end

---@internal
---Every namespace known by name, live or merely persisted — for the
---subcommands that genuinely work without a live instance (`disable` before
---a plugin has ever loaded this session is the documented common case;
---`open`/`compare`/`snapshot*` read from disk).
---@return string[]
local function known_namespaces()
  return telemetry().known_namespaces()
end

---@internal
---What `:RATelemetry setup|full <ns>` can actually act on: the configured,
---currently-loaded targets `telemetry.lazy` resolves — which is a different
---set from "has a live instance" (an `extra` target declared but not yet
---wrapped is a candidate with no instance). `pcall`ed: without lazy.nvim
---there are no candidates, which is a shorter completion list, not an error.
---
---`lib.nvim` is appended separately when configured — it never appears in
---`candidates()` itself (see `do_setup_all`'s own `namespace == "lib.nvim"`
---branch for why), but `:RATelemetry full lib.nvim` is a real, supported
---target and deserves to complete like every other one.
---@return string[]
local function candidate_namespaces()
  local ok, lazy_mod = pcall(require, "runtime-analysis.telemetry.lazy")
  if not ok then
    return {}
  end
  local out = {}
  for _, candidate in ipairs(lazy_mod.candidates()) do
    out[#out + 1] = candidate.namespace
  end
  local configured = lazy_mod.configured()
  if configured and configured.lib_nvim then
    out[#out + 1] = "lib.nvim"
  end
  table.sort(out)
  return out
end

---Which namespace list each subcommand's second token completes from — and,
---by being a lookup rather than a boolean, also which subcommands take a
---namespace at all. A subcommand absent here completes nothing in that
---position, which is right for `disabled`/`coverage`/`cost`/`startup`/
---`status` (no second token) and for `export`/`export-all`/`flamegraph`
---(a path, not a namespace — and offering namespaces where a path belongs
---is worse than offering nothing).
local NAMESPACE_SUBCOMMANDS = {
  -- Act on a live instance, and say so when there is none.
  start = live_namespaces,
  stop = live_namespaces,
  flush = live_namespaces,
  reset = live_namespaces,
  gaps = live_namespaces,
  -- Configured + loaded, which is not the same set as "live".
  setup = candidate_namespaces,
  full = candidate_namespaces,
  -- Work off what is on disk just as well as off a live instance.
  report = known_namespaces,
  open = known_namespaces,
  compare = known_namespaces,
  disable = known_namespaces,
  enable = known_namespaces,
  snapshot = known_namespaces,
  snapshots = known_namespaces,
  ["snapshot-compare"] = known_namespaces,
}

---@internal
---A header row's namespace, if `line` is one — every per-instance block in
---`report.lines()`/`report_lines()` starts with exactly
---`("%s  —  %s"):format(namespace, state)` (see report.lua).
---@param line string
---@return string|nil
local function header_namespace(line)
  return line:match("^(%S[^\n]-)  —  %S+$")
end

---Extmark namespace for the `:RATelemetry status` table's own heading and
---summary highlights. One per module, reused on every redraw — extmarks in a
---namespace are cleared wholesale by that namespace, which is what makes a
---refresh idempotent instead of stacking a second set on top of the first.
local STATUS_NS = vim.api.nvim_create_namespace("runtime_analysis_telemetry_status")

---@internal
---Highlight the status table's heading row and its trailing fleet summary.
---
---Linked to built-in groups (`Title`, `Comment`) rather than to groups of
---this plugin's own: two rows of a float do not justify a highlight-group
---vocabulary a colorscheme would then have to know about.
---@param bufnr integer
---@param lines string[]
---@return nil
local function status_highlights(bufnr, lines)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, STATUS_NS, 0, -1)
  if #lines == 0 then
    return
  end
  vim.api.nvim_buf_set_extmark(bufnr, STATUS_NS, 0, 0, { end_col = #lines[1], hl_group = "Title" })
  local last = #lines
  if last > 1 then
    vim.api.nvim_buf_set_extmark(
      bufnr,
      STATUS_NS,
      last - 1,
      0,
      { end_col = #lines[last], hl_group = "Comment" }
    )
  end
end

---@internal
---`runtime-analysis.ui.float`'s `show` with this module's own defaults: the
---row key under the cursor is read off the `"<ns>  —  <state>"` header row
---every report block opens with unless a view overrides it, and the keymap
---descriptions name telemetry rather than the plugin at large.
---
---The float itself — winbar legend, `?` cheatsheet, refresh/drilldown/HTML
---keys — moved out of this file the moment `:RA startup profile` needed the
---same one. Two copies would have meant two legends drifting apart, and the
---legend's whole point is that it is built from the entries that were
---actually wired up.
---@param lines string[]
---@param title string
---@param opts table|nil See `RA.UI.Float.Opts`. `namespace_at` is accepted as the telemetry-flavoured spelling of `row_key_at`.
---@return nil
local function show(lines, title, opts)
  opts = vim.tbl_extend("force", {}, opts or {})
  opts.row_key_at = opts.namespace_at or header_namespace
  opts.namespace_at = nil
  opts.desc_prefix = "runtime-analysis.telemetry"
  require("runtime-analysis.ui.float").show(lines, title, opts)
end

---@internal
---@param opts RA.Telemetry.ReportOpts
---@param namespace string|nil
---@return string[]
local function report_lines(opts, namespace)
  local mod = telemetry()
  local out = {}

  local list = mod.instances()
  if namespace then
    local inst = mod.get(namespace)
    list = inst and { inst } or {}
    if #list == 0 then
      return { ("no telemetry instance for namespace %q"):format(namespace) }
    end
  end

  if #list == 0 then
    return {
      "no telemetry instances.",
      "",
      'Create one with require("runtime-analysis.telemetry").new({ namespace = "…" }).',
    }
  end

  for i, inst in ipairs(list) do
    if i > 1 then
      out[#out + 1] = ""
      out[#out + 1] = ("─"):rep(60)
      out[#out + 1] = ""
    end
    vim.list_extend(out, inst.lines(opts))
  end
  return out
end

---`:RATelemetry compare [namespace] [days]` — Same
---"every instance, or just one" shape `report_lines` above already uses;
---`days` (default 7, `inst.compare`'s own) applies to every instance shown,
---not per-instance.
---@internal
---@param namespace string|nil
---@param days integer|nil
---@return string[]
local function compare_lines(namespace, days)
  local mod = telemetry()
  local out = {}

  local list = mod.instances()
  if namespace then
    local inst = mod.get(namespace)
    list = inst and { inst } or {}
    if #list == 0 then
      return { ("no telemetry instance for namespace %q"):format(namespace) }
    end
  end

  if #list == 0 then
    return {
      "no telemetry instances.",
      "",
      'Create one with require("runtime-analysis.telemetry").new({ namespace = "…" }).',
    }
  end

  for i, inst in ipairs(list) do
    if i > 1 then
      out[#out + 1] = ""
      out[#out + 1] = ("─"):rep(60)
      out[#out + 1] = ""
    end
    out[#out + 1] = inst.namespace .. ":"
    vim.list_extend(out, inst.compare_lines({ days = days }))
  end
  return out
end

---@internal Soft dependency on pdfport.nvim (github.com/WKDSteve/
---pdfport.nvim), same content export()'s `.md` branch writes, handed to
---pdfport as text instead of read back from a written .md file.
---@param target string
---@param callback fun(written: string|nil, err: string|nil)
local function export_pdf(target, callback)
  local mod = telemetry()

  local ok_pp, pdfport = pcall(require, "pdfport")
  if not ok_pp or type(pdfport.create) ~= "function" then
    callback(nil, "pdfport.nvim not installed -- PDF export unavailable")
    return
  end
  if type(pdfport.can_create) ~= "function" or not pdfport.can_create("markdown") then
    callback(nil, "pdfport.nvim has no available markdown producer (needs pandoc + a PDF engine)")
    return
  end

  pdfport.create({
    text = table.concat(mod.markdown_all(), "\n"),
    from = "markdown",
    output = target,
    on_conflict = "overwrite",
    __callback = function(result)
      if result.status == "ok" then
        callback(target, nil)
      else
        callback(nil, result.error or "pdfport export failed")
      end
    end,
  })
end

---@internal
---@param path string|nil
---@param pdf_callback fun(written: string|nil, err: string|nil)|nil Required
---when `path` ends `.pdf` -- that branch is asynchronous (pdfport.nvim
---shells out to pandoc) and returns nothing itself; every other branch
---stays synchronous and ignores this.
---@return string|nil written Only for the synchronous (json/markdown) branches.
local function export(path, pdf_callback)
  local mod = telemetry()

  -- expand_path, not vim.fn.expand (SEC-34): the raw command argument, `~` included.
  local target = path and path ~= "" and expand_path(path) or nil
  if not target then
    target = ("%s/runtime-analysis.nvim-telemetry-%s.json"):format(
      vim.fn.stdpath("cache"),
      os.date("%Y%m%d-%H%M%S")
    )
  end

  -- Format inferred from the target's own extension rather than a separate
  -- `--format` flag: this command's argument parsing is deliberately
  -- positional-only (see the module doc-comment), and ".md means Markdown"
  -- needs no flag grammar to be unambiguous.
  if target:sub(-4):lower() == ".pdf" then
    -- Required for this branch and only this branch (see the @param above):
    -- without it the asynchronous result would have nowhere to go.
    assert(pdf_callback, "export(): a .pdf target needs a callback")
    export_pdf(target, pdf_callback)
    return nil
  end

  if target:sub(-3):lower() == ".md" then
    local ok = report_file.write(target, mod.markdown_all())
    return ok and target or nil
  end

  local payload = { exported_at = os.time(), reports = mod.report_all() }

  local ok = require("lib.nvim.fs.json").write(target, payload)
  if not ok then
    return nil
  end
  return target
end

---@class RA.Telemetry.ReportCtx
---@field lines string[]      The Markdown report
---@field path string         Where the "file" style writes it
---@field kit_lines string[]  The float's own lines (also the fallback of the rendered styles)
---@field title string
---@field show_opts table     Refresh/drilldown wiring for every "kit" float
---@field open_html fun()     Write and open the HTML dashboard

---@internal
---One entry per `report_style` that `resolve_report_style` can return. A style
---that fails to open falls back to the kit float, which is why the context
---carries both line sets.
---@type table<string, fun(c: RA.Telemetry.ReportCtx)>
local REPORT_STYLES = {
  kit = function(c)
    show(c.kit_lines, c.title, c.show_opts)
  end,
  mdview = function(c)
    local ok, err = mdview_renderer.open(c.lines, c.path)
    if not ok then
      notify.warn(("mdview open failed (%s) — falling back to the kit float"):format(err))
      show(c.kit_lines, c.title, c.show_opts)
    end
  end,
  ["preview-tab"] = function(c)
    -- `lines`, not `kit_lines`: this is the Markdown report, rendered by
    -- mdview's conceal rather than flattened for a float. The float's own
    -- lines are what the fallback below uses, which is the whole reason
    -- both are passed in.
    local ok, err = preview_tab_renderer.open(c.lines, c.title)
    if not ok then
      notify.warn(("in-editor preview failed (%s) — falling back to the kit float"):format(err))
      show(c.kit_lines, c.title, c.show_opts)
    end
  end,
  file = function(c)
    local ok, err = report_file.write(c.path, c.lines)
    if ok then
      notify.info("wrote " .. c.path)
    else
      notify.error("failed to write report: " .. tostring(err))
    end
  end,
  html = function(c)
    c.open_html()
  end,
}

---Names of the report styles `:RATelemetry open` can dispatch to, sorted.
---@return string[]
function M.report_styles()
  local out = vim.tbl_keys(REPORT_STYLES)
  table.sort(out)
  return out
end

---`:RATelemetry open [ns]` — render + hand the report to whatever
---`report_style` resolves to. Always forces a flush first: the limits
---note in the roadmap doc is explicit that the browser shows the *last*
---flush, and `open` is the one moment that promise should hold as tightly as
---possible.
---@internal
---@param namespace string|nil
local function open_report(namespace)
  local mod = telemetry()
  local style = resolve_report_style(telemetry_config.report_style())

  ---@param lines string[]
  ---@param path string
  ---@param kit_lines string[]
  ---@param title string
  ---@param reports RA.Telemetry.Report[] only the "html" branch reads this; every other branch already has what it needs in `lines`/`kit_lines`.
  ---@param html_path string
  local function dispatch(lines, path, kit_lines, title, reports, html_path)
    local function open_html()
      local html = html_renderer.render(reports)
      local ok, err = report_file.write(html_path, { html })
      if not ok then
        notify.error("failed to write dashboard: " .. tostring(err))
        return
      end
      local ok_open = pcall(function()
        require("lib.nvim.cross.open_default")(html_path)
      end)
      if ok_open then
        notify.info("wrote and opened " .. html_path)
      else
        notify.info("wrote " .. html_path .. " — open it yourself, no system opener available")
      end
    end

    -- Wired onto every "kit" float this dispatch can produce (the primary
    -- style itself, or its mdview/preview-tab failure fallback) so `r`/`gO`
    -- work the same regardless of which branch below actually opened it.
    -- `<CR>`-drilldown only makes sense on the bare "every instance" view —
    -- a single-namespace float's only header row is already itself.
    local show_opts = { on_open_html = open_html }
    if namespace and namespace ~= "" then
      show_opts.on_refresh = function()
        local inst = mod.get(namespace)
        if not inst then
          return nil
        end
        inst.flush()
        return inst.lines()
      end
    else
      show_opts.on_refresh = function()
        for _, inst in ipairs(mod.instances()) do
          inst.flush()
        end
        return report_lines({ sort = "calls", top = 40 }, nil)
      end
      show_opts.on_drilldown = function(ns)
        local inst = mod.get(ns)
        if not inst then
          return nil
        end
        inst.flush()
        return inst.lines(), ("runtime-analysis.telemetry — %s"):format(ns)
      end
    end

    -- An unrecognized style opens the kit float, as the final `else` always did.
    local run = REPORT_STYLES[style] or REPORT_STYLES.kit
    run({
      lines = lines,
      path = path,
      kit_lines = kit_lines,
      title = title,
      show_opts = show_opts,
      open_html = open_html,
    })
  end

  if namespace and namespace ~= "" then
    local inst = mod.get(namespace)
    if not inst then
      notify.warn(("no telemetry instance for namespace %q"):format(namespace))
      return
    end
    inst.flush()
    dispatch(
      inst.markdown(),
      report_file.namespace_path(namespace, inst._cache_opts),
      inst.lines(),
      ("runtime-analysis.telemetry — %s"):format(namespace),
      { inst.report() },
      report_file.namespace_html_path(namespace, inst._cache_opts)
    )
    return
  end

  -- Bare: every instance, combined — a snapshot at invocation time. Only a
  -- per-namespace open can be truly self-updating (see report_file.lua):
  -- the combined file has no single flush cycle that owns it.
  for _, inst in ipairs(mod.instances()) do
    inst.flush()
  end
  dispatch(
    mod.markdown_all({ sort = "calls", top = 40 }),
    report_file.combined_path(),
    report_lines({ sort = "calls", top = 40 }, nil),
    "runtime-analysis.telemetry",
    mod.report_all({ sort = "calls", top = 40 }),
    report_file.combined_html_path()
  )
end

---`:RATelemetrySetupAll` / `:RATelemetrySetupAllFull` — the UI half of
---`runtime-analysis.telemetry.setup_all`; see that module's own doc-comment
---for what "setup" actually does to each candidate.
---
---**One prompt for the whole run, not one per plugin.** Backing up N
---plugins' worth of existing data behind N separate `vim.ui.input()`
---dialogs is the kind of tedium that trains a reader to mash Enter without
---reading any of them — the same failure mode a repeated confirmation
---dialog always has. So every candidate with existing data shares one
---directory, chosen once, before anything is touched; a candidate with
---nothing on disk needs no backup and is never why the prompt appeared.
---Submitting empty proceeds without a backup; `<Esc>` aborts the entire run
---instead — existing data is either backed up everywhere it exists, or
---nothing is reset anywhere, never a partial run silently dropping some of
---it. See `prompt_backup_dir` for why those are two different outcomes.
---@internal
---@param full boolean
---@param namespace string|nil When set, only that candidate is acted on
---(`:RATelemetry setup|full <ns>`); the whole prompt/backup/report flow is
---otherwise identical, so both forms share this one function rather than
---growing a second near-copy of it.
local function do_setup_all(full, namespace)
  local mod = telemetry()

  -- lib.nvim's aggregate is wired through its own `wrap_lib_nvim` path
  -- (`telemetry.lazy`'s own module doc-comment) and therefore never appears
  -- in `telemetry.lazy.candidates()` below -- the candidates loop can only
  -- ever see `opts.telemetry.plugins`/`.extra` targets. `:RATelemetry full
  -- lib.nvim` is handled directly here instead of falling through to that
  -- loop, which would otherwise reject it as "not a configured,
  -- currently-loaded target" even though it plainly is one.
  if namespace == "lib.nvim" then
    if not full then
      notify.warn(
        "lib.nvim has no `setup` form -- its own configured policy "
          .. "(opts.telemetry.lib_nvim) already applies from the moment it is wrapped; "
          .. "only `:RATelemetry full lib.nvim` (forcing arguments + timing on) is supported"
      )
      return
    end
    local inst = mod.get("lib.nvim")
    if not inst then
      notify.warn("lib.nvim has no live telemetry instance yet -- nothing to force full on")
      return
    end
    -- `inst.start` is a sticky OR (see `init.lua`'s own doc-comment on
    -- `inst.start`) -- this only ever turns profile_args/timing ON, never
    -- off, regardless of what was already running.
    inst.start({ profile_args = true, time = true })
    notify.info("forced lib.nvim to full: arguments + timing")
    return
  end

  local lazy_adapter = require("runtime-analysis.telemetry.lazy")
  local candidates = lazy_adapter.candidates()
  -- Configured but not loaded: `setup_all.run()` resets their data too. Only the ones with data matter here.
  local dormant = vim.tbl_filter(function(d)
    local data = mod.load(d.namespace, d.dir and { dir = d.dir } or nil)
    return data ~= nil and next(data.functions or {}) ~= nil
  end, lazy_adapter.dormant())
  if namespace and namespace ~= "" then
    candidates = vim.tbl_filter(function(c)
      return c.namespace == namespace
    end, candidates)
    dormant = vim.tbl_filter(function(d)
      return d.namespace == namespace
    end, dormant)
    if #candidates == 0 and #dormant == 0 then
      notify.warn(
        ("%q is not a configured, currently-loaded target -- nothing to set up "):format(namespace)
          .. "(see opts.telemetry.plugins / opts.telemetry.extra passed to runtime-analysis.setup())"
      )
      return
    end
  end

  -- Fleet-wide (`namespace == nil`) `full` runs reach lib.nvim too, the same
  -- way the explicit `namespace == "lib.nvim"` branch above does -- computed
  -- here rather than folded into the `#candidates == 0` check right below,
  -- which must stay about `plugins`/`extra` targets only (a namespace-scoped
  -- run for anything other than "lib.nvim" has no business with it).
  local lib_inst = (full and not namespace) and mod.get("lib.nvim") or nil

  if #candidates == 0 and #dormant == 0 and not lib_inst then
    notify.warn(
      "no configured plugin or extra target is loaded yet -- nothing to set up "
        .. "(see opts.telemetry.plugins / opts.telemetry.extra passed to runtime-analysis.setup())"
    )
    return
  end

  local any_existing = #dormant > 0
  for _, c in ipairs(candidates) do
    -- `c.settings.dir`, not `load`'s own default: a target with a custom
    -- cache directory keeps its data THERE, and checking the default
    -- instead would report "nothing to lose" for it -- skipping the backup
    -- prompt before `setup_all.run()` resets exactly the data the prompt
    -- exists to protect. Same reasoning `setup_all.run()` already applies
    -- for its own `had_data` check.
    --
    -- `nil` when there is no override, NOT `{ dir = nil }`: `M.load` falls
    -- back to this plugin's own cache root only when `opts` itself is nil,
    -- and an empty table would instead reach `cache.disk`'s unrelated
    -- built-in default (lib.nvim's root) -- reading the wrong directory for
    -- every ordinary target, which is most of them.
    --
    -- Flushed first: calls this session collected but has not written yet are
    -- data too, and without the prompt `setup_all.run()` would reset them
    -- with no backup asked for.
    local live = mod.get(c.namespace)
    local flushed = not live or live.flush() ~= false
    local existing = mod.load(c.namespace, c.settings.dir and { dir = c.settings.dir } or nil)
    if not flushed or (existing and next(existing.functions or {}) ~= nil) then
      any_existing = true
      break
    end
  end

  ---@param backup_dir string|nil
  local function proceed(backup_dir)
    local results = require("runtime-analysis.telemetry.setup_all").run({
      full = full,
      backup_dir = backup_dir,
      namespace = namespace,
    })

    -- Same sticky-OR reasoning as the `namespace == "lib.nvim"` branch above
    -- -- only ever raises what is already running.
    if lib_inst then
      lib_inst.start({ profile_args = true, time = true })
    end

    local backed_up, reset_dormant, kept = 0, 0, {}
    for _, r in ipairs(results) do
      if r.backed_up then
        backed_up = backed_up + 1
      end
      if r.backup_failed then
        kept[#kept + 1] = r.namespace
      elseif r.dormant then
        reset_dormant = reset_dormant + 1
      end
    end
    if #kept > 0 then
      notify.error(
        ("could not back up %s to %s -- left as they were, NOT reset"):format(
          table.concat(kept, ", "),
          backup_dir
        )
      )
    end

    -- "target(s)", not "plugin(s)": an `extra` entry is typically the
    -- reader's own config, which is not a plugin and reads as a mistake if
    -- called one.
    notify.info(
      ("set up %d target(s)%s%s (%s)%s"):format(
        #results - reset_dormant - #kept,
        lib_inst and " + lib.nvim" or "",
        reset_dormant > 0 and (", reset %d not loaded yet"):format(reset_dormant) or "",
        full and "full: deep + arguments + timing" or "each target's own configured policy",
        backed_up > 0 and (", backed up %d with existing data to %s"):format(backed_up, backup_dir)
          or ""
      )
    )
  end

  if not any_existing then
    proceed(nil)
    return
  end

  prompt_backup_dir(proceed, function()
    notify.warn("setup aborted -- existing telemetry data left untouched")
  end)
end

---`:RATelemetry reset [ns]` / `:RATelemetryResetAll` — same one-prompt-for-
---the-whole-run backup question `do_setup_all` above already asks, applied
---to a plain reset instead of the fuller backup+reset+re-wrap+start
---sequence: a namespace's whole aggregate is gone either way, and `reset`
---deserves the same chance to keep a copy first that `setup`/`full` already
---have. Reuses `setup_all.write_backup` for the actual backup write rather
---than a second copy of that JSON-encoding logic.
---
---Unlike `do_setup_all`, this walks LIVE instances (`mod.instances()`), not
---`telemetry.lazy.candidates()` — `reset` has always acted on whatever is
---currently running in this session, configured or not, and that scope does
---not change just because a backup step was added in front of it.
---@internal
---@param namespace string|nil When set, only that instance is reset
---(`:RATelemetry reset <ns>`); omitted, every live instance is (bare
---`:RATelemetry reset` / `:RATelemetryResetAll`).
local function do_reset_all(namespace)
  local mod = telemetry()
  local setup_all = require("runtime-analysis.telemetry.setup_all")

  local list = mod.instances()
  if namespace and namespace ~= "" then
    local inst = mod.get(namespace)
    if not inst then
      notify.warn(("no telemetry instance for namespace %q"):format(namespace))
      return
    end
    list = { inst }
  end

  if #list == 0 then
    notify.info("no telemetry instances -- nothing to reset")
    return
  end

  -- Flush BEFORE deciding `any_existing`, same reasoning `do_setup_all`
  -- gives for its own candidate loop: calls already collected but not yet
  -- flushed to disk must count as "existing data" too, or a backup taken
  -- right after would silently miss them.
  local any_existing = false
  for _, inst in ipairs(list) do
    local flushed = inst.flush() ~= false
    local existing = mod.load(inst.namespace, inst._cache_opts)
    if not flushed or (existing and next(existing.functions or {}) ~= nil) then
      any_existing = true
      break
    end
  end

  ---@param backup_dir string|nil
  local function proceed(backup_dir)
    local backed_up, kept = 0, {}
    for _, inst in ipairs(list) do
      local failed = false
      if backup_dir then
        -- Again, for every instance: the loop above stops at the first one with data, and the prompt
        -- was open in between. What cannot be written cannot be backed up either.
        failed = inst.flush() == false
        local existing = mod.load(inst.namespace, inst._cache_opts)
        if existing and next(existing.functions or {}) ~= nil then
          if setup_all.write_backup(backup_dir, inst.namespace, existing) then
            backed_up = backed_up + 1
          else
            failed = true
          end
        end
      end
      if failed then
        kept[#kept + 1] = inst.namespace
      else
        inst.reset()
      end
    end

    if #kept > 0 then
      notify.error(
        ("could not back up %s to %s -- their data was NOT reset"):format(
          table.concat(kept, ", "),
          backup_dir
        )
      )
    end
    notify.info(
      ("collected data cleared for %d instance(s)%s"):format(
        #list - #kept,
        backed_up > 0 and (", backed up %d with existing data to %s"):format(backed_up, backup_dir)
          or ""
      )
    )
  end

  if not any_existing then
    proceed(nil)
    return
  end

  prompt_backup_dir(proceed, function()
    notify.warn("reset aborted -- existing telemetry data left untouched")
  end)
end

---The context of one `:RATelemetry` call, for the handlers below.
---@class RuntimeAnalysis.TelemetryCall
---@field mod table # the telemetry module
---@field first string|nil # the subcommand as typed
---@field rest string|nil # the second token, usually a namespace
---@field fargs string[]

---`:RATelemetry reset`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_reset(call)
  local rest = call.rest
  -- Its own branch, not folded into start/stop below: unlike those two,
  -- a reset may prompt for a backup directory first (`do_reset_all`),
  -- and that async-ish confirm flow doesn't fit the other two's
  -- immediate-and-done shape.
  do_reset_all(rest)
end

---`:RATelemetry start | stop`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_start(call)
  local mod = call.mod
  local first = call.first
  local rest = call.rest
  -- A bare `rest` is a namespace, e.g. `:RATelemetry stop markdown.nvim`
  -- — every other subcommand that takes one puts it in the same slot, so
  -- this stays consistent with `:RATelemetry <namespace>` (report).
  if rest and rest ~= "" then
    local inst = mod.get(rest)
    if not inst then
      notify.warn(("no telemetry instance for namespace %q"):format(rest))
      return
    end
    if first == "start" then
      inst.start()
      notify.info(("started %s"):format(rest))
    else
      inst.stop()
      -- Naming the file, because `stop` is where "is it saved?" gets
      -- asked and a path answers it outright. `stop` flushes.
      notify.info(("stopped %s — written to %s"):format(rest, inst.data_path()))
    end
    return
  end

  if first == "start" then
    notify.info(("started %d instance(s)"):format(mod.start_all()))
  else
    notify.info(("stopped %d instance(s), each written to its cache file"):format(mod.stop_all()))
  end
end

---`:RATelemetry flush`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_flush(call)
  local mod = call.mod
  local rest = call.rest
  -- Write now, keep recording. The periodic flush already does this
  -- every `flush_interval_ms`, and `stop`/`VimLeavePre` do it too — so
  -- this command buys one thing only: certainty at a chosen moment,
  -- without ending the run to get it. That is worth a command name
  -- because the alternative people actually reach for is `stop`, which
  -- costs them the wrappers and the session's continuity.
  if rest and rest ~= "" then
    local inst = mod.get(rest)
    if not inst then
      notify.warn(("no telemetry instance for namespace %q"):format(rest))
      return
    end
    if inst.flush() then
      notify.info(("flushed %s — %s"):format(rest, inst.data_path()))
    else
      notify.error(("could not write %s"):format(inst.data_path()))
    end
    return
  end

  -- `mod.flush_all()` exists and is deliberately not used here: it
  -- returns only the number that succeeded, so "no instance is running"
  -- and "every write failed" both come back as 0. For a command whose
  -- entire job is confirming that a write happened, those are the two
  -- answers that must not be spelled the same.
  local written, failed = 0, 0
  for _, inst in ipairs(mod.instances()) do
    if inst.flush() then
      written = written + 1
    else
      failed = failed + 1
    end
  end
  if written == 0 and failed == 0 then
    notify.warn("no live telemetry instance to flush")
  elseif failed > 0 then
    notify.error(("flushed %d instance(s), %d could not be written"):format(written, failed))
  else
    notify.info(("flushed %d instance(s)"):format(written))
  end
end

---`:RATelemetry disable | enable`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_disable(call)
  local mod = call.mod
  local first = call.first
  local rest = call.rest
  -- Unlike start/stop/reset, a namespace here does NOT need a live
  -- instance to exist — disabling something before it has ever loaded
  -- this session is the common case, not an edge case.
  if rest and rest ~= "" then
    if mod[first](rest) then
      notify.info(("%sd %s"):format(first, rest))
    else
      notify.error(
        ("could not save that %s is %sd -- it does not hold after a restart"):format(rest, first)
      )
    end
    return
  end

  local n, unsaved = 0, {}
  for _, inst in ipairs(mod.instances()) do
    if mod[first](inst.namespace) then
      n = n + 1
    else
      unsaved[#unsaved + 1] = inst.namespace
    end
  end
  notify.info(("%sd %d instance(s)"):format(first, n))
  if #unsaved > 0 then
    notify.error(("could not save the change for: %s"):format(table.concat(unsaved, ", ")))
  end
end

---`:RATelemetry disabled`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_disabled(call)
  local mod = call.mod
  local list = mod.disabled()
  show(
    #list > 0 and list or { "no namespace is currently disabled." },
    "runtime-analysis.telemetry — disabled"
  )
end

---`:RATelemetry status`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_status(call)
  local mod = call.mod
  -- One ROW per namespace this plugin knows about — live this session or
  -- only ever persisted — rather than `report`'s own function-by-function
  -- dump of every instance at once. Answers "which repos are recording,
  -- in what mode, and is there anything on disk worth reading", the
  -- whole-fleet question `report` was never shaped to answer quickly once
  -- more than a couple of namespaces exist. `<CR>` still reaches the full
  -- per-function report for the namespace under the cursor, the same
  -- drilldown every other multi-instance view already offers.
  local report_mod_ = require("runtime-analysis.telemetry.report")
  local by_ns = {}
  local count = 0

  local function build()
    -- `top = 40`, the same cap the bare report view uses: these reports
    -- are what `<CR>` hands straight to `report.lines()`, and a namespace
    -- with 800 wrapped functions would otherwise drill down into a
    -- three-thousand-line float. The board's own numbers are unaffected —
    -- `report.build` totals every entry before it truncates.
    local rows = mod.status_reports({ report_opts = { sort = "calls", top = 40 } })
    by_ns, count = {}, #rows
    for _, row in ipairs(rows) do
      by_ns[row.report.namespace] = row
    end
    return report_mod_.status_lines(rows)
  end

  local lines = build()
  show(lines, ("runtime-analysis.telemetry — status · %d namespaces"):format(count), {
    table_view = true,
    on_refresh = build,
    -- Not `header_namespace`: a table row is `<namespace> <state> …`, so
    -- the namespace is the first column rather than the left half of a
    -- `"<ns>  —  <state>"` header. A row that names something `by_ns`
    -- does not know (the heading row's "NAMESPACE", the summary line)
    -- resolves to nothing and `<CR>` is a no-op there, which is the
    -- correct behaviour for both.
    namespace_at = function(line)
      return line:match("^(%S+)")
    end,
    on_lines = status_highlights,
    on_drilldown = function(ns)
      local row = by_ns[ns]
      if not row then
        return nil
      end
      return report_mod_.lines(row.report, {
        data_path = row.data_path,
        data_bytes = row.data_bytes,
      }),
        ("runtime-analysis.telemetry — %s"):format(ns)
    end,
  })
end

---`:RATelemetry coverage`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_coverage(call)
  local mod = call.mod
  local lines = {}
  for _, inst in ipairs(mod.instances()) do
    local cov = inst.coverage()
    lines[#lines + 1] = ("%s — %d called, %d never called"):format(
      inst.namespace,
      #cov.called,
      #cov.uncalled
    )
    local missing = inst.gaps().functions
    if missing and missing.unwrapped > 0 then
      lines[#lines + 1] = ("  %d loaded function(s) are not measured at all (:RATelemetry gaps %s)"):format(
        missing.unwrapped,
        inst.namespace
      )
    end
    for _, key in ipairs(cov.uncalled) do
      lines[#lines + 1] = "  · " .. key
    end
    lines[#lines + 1] = ""
  end
  show(#lines > 0 and lines or { "no telemetry instances." }, "runtime-analysis.telemetry coverage")
end

---`:RATelemetry gaps [namespace]` — what is loaded and not measured, per running instance.
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_gaps(call)
  local mod = call.mod
  local gaps = require("runtime-analysis.telemetry.gaps")
  local lines = {}
  for _, inst in ipairs(mod.instances()) do
    if not call.rest or inst.namespace == call.rest then
      vim.list_extend(lines, gaps.lines(inst.namespace, inst.gaps(), call.rest ~= nil))
      lines[#lines + 1] = ""
    end
  end
  if #lines == 0 then
    lines = { "no telemetry instances" .. (call.rest and (" named " .. call.rest) or "") .. "." }
  end
  show(lines, "runtime-analysis.telemetry gaps")
end

---Everything after the subcommand, for the handlers whose argument is a path: a path may hold spaces.
---@param call RuntimeAnalysis.TelemetryCall
---@return string|nil
local function path_argument(call)
  if call.fargs and #call.fargs > 2 then
    return table.concat(call.fargs, " ", 2)
  end
  return call.rest
end

---`:RATelemetry export`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_export(call)
  local rest = path_argument(call)
  if rest and rest:sub(-4):lower() == ".pdf" then
    export(rest, function(written, err)
      if written then
        notify.info("wrote " .. written)
      else
        notify.error("export failed: " .. tostring(err))
      end
    end)
  else
    local written = export(rest)
    if written then
      notify.info("wrote " .. written)
    else
      notify.error("export failed")
    end
  end
end

---Split a trailing `--only=a,b` off the argument of `export-all`. The directory comes first and may contain
---spaces, so the flag is only recognised as the last word.
---@param rest string|nil
---@return string|nil dir
---@return string[]|nil only
function M._split_only(rest)
  if not rest then
    return nil, nil
  end
  local dir, list = rest:match("^(.-)%s*%-%-only=(%S+)%s*$")
  if not list then
    return rest, nil
  end
  local only = vim.split(list, ",", { trimempty = true })
  return (dir ~= "" and dir or nil), (#only > 0 and only or nil)
end

---`:RATelemetry export-all [<dir>] [--only=<ns>,...]`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_export_all(call)
  local mod = call.mod
  -- Every word after `export-all`, not just the next one: `--only=` follows the directory as its own word.
  local words = call.fargs and #call.fargs > 1 and table.concat(call.fargs, " ", 2) or call.rest
  local rest, only = M._split_only(words)
  if not rest or rest == "" then
    -- No argument: the configured target (`telemetry.export.dir`), never written over an earlier export
    local configured = mod.export_dir and mod.export_dir()
    if not configured then
      notify.warn("usage: :RATelemetry export-all <dir>  (or set telemetry.export.dir)")
      return
    end
    rest = mod.fresh_dir(configured)
  end
  local written, failed = mod.export_all(rest, { only = only })
  if #failed > 0 then
    notify.warn(
      ("wrote %d report(s) to %s, %d failed: %s"):format(
        #written,
        rest,
        #failed,
        table.concat(failed, ", ")
      )
    )
  elseif #written == 0 then
    notify.warn("no telemetry data found to export")
  else
    notify.info(("wrote %d report(s) (Markdown + JSON) to %s"):format(#written, rest))
  end
end

---`:RATelemetry rescan`: wrap now what the followed targets have required since their last look,
---without resetting anything. The same look runs by itself after VimEnter and in idle moments.
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_rescan(call)
  local function count()
    local n = 0
    for _, inst in ipairs(call.mod.instances()) do
      n = n + #inst.wrapped_keys()
    end
    return n
  end
  local before = count()
  require("runtime-analysis.telemetry.lazy").rescan()
  notify.info(("rescan: %d function(s) newly wrapped"):format(count() - before))
end

---`:RATelemetry open`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_open(call)
  local rest = call.rest
  open_report(rest)
end

---`:RATelemetry startup`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_startup(call)
  local rest = call.rest
  -- Namespace-free on purpose: this measures
  -- module loads, not one namespace's wrapped functions, so the
  -- second slot every other subcommand uses for a namespace is a
  -- `top` count here instead.
  local startup = require("runtime-analysis.telemetry.startup")
  show(
    startup.lines(startup.report({ top = tonumber(rest) or 40 })),
    "runtime-analysis.telemetry — startup"
  )
end

---`:RATelemetry flamegraph`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_flamegraph(call)
  local rest = path_argument(call)
  -- Namespace-free for the same reason `startup` above is: this draws
  -- module loads, of which a session has exactly one set. `rest` is
  -- therefore an output path rather than a namespace -- pass one to keep
  -- the file (next to a ticket, in a repo), leave it out and it lands in
  -- the disposable cache directory beside the other reports.
  local startup = require("runtime-analysis.telemetry.startup")
  local flamegraph = require("runtime-analysis.telemetry.renderers.flamegraph")
  local report = startup.report()

  if #(report.order or {}) == 0 then
    notify.warn(
      "no startup data recorded — telemetry.startup.autostart() has to run before the "
        .. "modules you want to see (see its own docs for where that line belongs)"
    )
    return
  end

  -- expand_path, not vim.fn.expand (SEC-34): `rest` is the raw command
  -- argument the user typed.
  local path = (rest and rest ~= "") and vim.fn.fnamemodify(expand_path(rest), ":p")
    or report_file.flamegraph_path()
  local ok_write, err = report_file.write(path, { flamegraph.svg(report) })
  if not ok_write then
    notify.error("failed to write flamegraph: " .. tostring(err))
    return
  end

  -- images.nvim first, and only as a soft dependency: it draws the SVG
  -- in the terminal through its own cached SVG->PNG conversion, which is
  -- the whole reason this renderer emits SVG. Without it the file still
  -- exists and the system opener still shows it -- the graphic is the
  -- deliverable, the viewer is a convenience.
  local ok_images, images = pcall(require, "images") ---@type boolean, table
  if ok_images and type(images.show) == "function" and images.show(path) then
    notify.info("wrote " .. path)
    return
  end

  local ok_open = pcall(function()
    require("lib.nvim.cross.open_default")(path)
  end)
  notify.info(
    ok_open and ("wrote and opened " .. path)
      or ("wrote " .. path .. " — open it yourself, no system opener available")
  )
end

---`:RATelemetry cost`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_cost(call)
  local mod = call.mod
  -- No arguments: this is inherently cross-
  -- namespace (a per-namespace `cost` would just repeat `report`'s own
  -- call count with one extra number), and it reads live startup data
  -- rather than anything this instance itself persists.
  local startup = require("runtime-analysis.telemetry.startup")
  local cost_vs_use = require("runtime-analysis.telemetry.cost_vs_use")
  local namespaces = {}
  for _, inst in ipairs(mod.instances()) do
    namespaces[#namespaces + 1] = {
      namespace = inst.namespace,
      resolved_modules = inst.resolved_modules(),
      total_calls = inst.report().total_calls,
    }
  end
  show(
    cost_vs_use.lines(cost_vs_use.build_all(namespaces, startup.report())),
    "runtime-analysis.telemetry — cost vs use"
  )
end

---`:RATelemetry snapshot`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_snapshot(call)
  local mod = call.mod
  local rest = call.rest
  -- `rest` is the namespace, same slot every other subcommand puts it
  -- in; a third token, if present, is the snapshot's own name. Requires
  -- a namespace explicitly (unlike start/stop/reset's "every instance"
  -- fallback) -- a bare `:RATelemetry snapshot` snapshotting every live
  -- instance at once under the same auto-generated timestamp would be a
  -- surprising amount of silent disk writing for a command whose whole
  -- point is being explicit.
  if not rest or rest == "" then
    notify.warn("usage: :RATelemetry snapshot <namespace> [name]")
    return
  end
  local saved_name, err = mod.snapshot(rest, call.fargs[3])
  if saved_name then
    notify.info(("saved snapshot %q for %s"):format(saved_name, rest))
  elseif err then
    notify.error(("snapshot of %s: %s"):format(rest, err))
  else
    notify.warn(
      ("nothing to snapshot for %q -- no live instance and nothing persisted yet"):format(rest)
    )
  end
end

---`:RATelemetry snapshots`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_snapshots(call)
  local mod = call.mod
  local rest = call.rest
  if not rest or rest == "" then
    notify.warn("usage: :RATelemetry snapshots <namespace>")
    return
  end
  local list = mod.list_snapshots(rest)
  if #list == 0 then
    show(
      { ("no snapshots saved for %s yet."):format(rest) },
      "runtime-analysis.telemetry — snapshots"
    )
    return
  end
  local lines = {}
  for _, s in ipairs(list) do
    lines[#lines + 1] = ("%s — %s"):format(s.name, os.date("%Y-%m-%d %H:%M:%S", s.saved_at))
  end
  show(lines, ("runtime-analysis.telemetry — snapshots (%s)"):format(rest))
end

---`:RATelemetry snapshot-compare`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_snapshot_compare(call)
  local mod = call.mod
  local rest = call.rest
  local name_a, name_b = call.fargs[3], call.fargs[4]
  if not rest or rest == "" or not name_a or not name_b then
    notify.warn("usage: :RATelemetry snapshot-compare <namespace> <name_a> <name_b>")
    return
  end
  local cmp = mod.compare_snapshots(rest, name_a, name_b)
  if not cmp then
    notify.warn(("%q or %q not found among %s's saved snapshots"):format(name_a, name_b, rest))
    return
  end
  show(
    require("runtime-analysis.telemetry.report").compare_snapshots_lines(cmp),
    "runtime-analysis.telemetry — snapshot compare"
  )
end

---`:RATelemetry setup | full`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_setup(call)
  local first = call.first
  local rest = call.rest
  -- `:RATelemetry setup|full [namespace]` -- the same backup/reset/
  -- re-wrap/start `:RATelemetrySetupAll`/`SetupAllFull` run, narrowed to
  -- one target when a namespace is given. `full` forces argument
  -- profiling + timing on regardless of that target's own policy, the
  -- identical meaning it has in `:RATelemetrySetupAllFull`.
  --
  -- This is the form that reaches a NON-plugin target -- chiefly the
  -- reader's own config, declared as `opts.telemetry.extra` -- since a
  -- config has no repo to name and could never be selected the way a
  -- plugin is. `:RATelemetry full nvim-config` is the motivating case.
  do_setup_all(first == "full", rest)
end

---`:RATelemetry compare`
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_compare(call)
  local rest = call.rest
  -- `rest` is a namespace exactly the way every other subcommand's
  -- second slot already is; a third token, if numeric, overrides
  -- inst.compare()'s own default window (7 days) — deliberately not
  -- validated beyond `tonumber` (a non-numeric third token is simply
  -- ignored, same posture `report`'s own bare-namespace fallthrough
  -- takes on anything it does not specifically recognize).
  local days = tonumber(call.fargs[3])
  show(compare_lines(rest, days), "runtime-analysis.telemetry — compare")
end

---`:RATelemetry [report] [namespace]`: anything no handler claims is a namespace to report on.
---@param call RuntimeAnalysis.TelemetryCall
local function cmd_report(call)
  local mod, first, rest = call.mod, call.first, call.rest
  -- "report" (explicit or implied) — a bare namespace is the common case.
  local namespace = first
  if first == nil or first == "report" then
    namespace = rest
  end
  local report_show_opts = {
    on_refresh = function()
      if namespace and namespace ~= "" then
        local inst = mod.get(namespace)
        if inst then
          inst.flush()
        end
      else
        for _, inst in ipairs(mod.instances()) do
          inst.flush()
        end
      end
      return report_lines({ sort = "calls", top = 40 }, namespace)
    end,
  }
  -- Same reasoning as open_report's dispatch: a single-namespace view's
  -- only header row is already itself, so drilldown is only offered on
  -- the bare "every instance" report.
  if not namespace or namespace == "" then
    report_show_opts.on_drilldown = function(ns)
      local inst = mod.get(ns)
      if not inst then
        return nil
      end
      inst.flush()
      return inst.lines(), ("runtime-analysis.telemetry — %s"):format(ns)
    end
  end
  show(
    report_lines({ sort = "calls", top = 40 }, namespace),
    "runtime-analysis.telemetry",
    report_show_opts
  )
end

---Subcommand -> handler. A word not listed here is the report's namespace.
---@type table<string, fun(call: RuntimeAnalysis.TelemetryCall)>
local HANDLERS = {
  reset = cmd_reset,
  start = cmd_start,
  stop = cmd_start,
  flush = cmd_flush,
  disable = cmd_disable,
  enable = cmd_disable,
  disabled = cmd_disabled,
  status = cmd_status,
  coverage = cmd_coverage,
  gaps = cmd_gaps,
  export = cmd_export,
  ["export-all"] = cmd_export_all,
  open = cmd_open,
  startup = cmd_startup,
  flamegraph = cmd_flamegraph,
  cost = cmd_cost,
  snapshot = cmd_snapshot,
  snapshots = cmd_snapshots,
  ["snapshot-compare"] = cmd_snapshot_compare,
  setup = cmd_setup,
  full = cmd_setup,
  rescan = cmd_rescan,
  compare = cmd_compare,
}

---Register `:RATelemetry`. Idempotent (`usercmd.create` defaults to `force`).
function M.setup()
  usercmd.create("RATelemetry", function(args)
    local first = args.fargs[1]
    local handler = first and HANDLERS[first] or cmd_report
    handler({ mod = telemetry(), first = first, rest = args.fargs[2], fargs = args.fargs })
  end, {
    nargs = "*",
    desc = "runtime-analysis.telemetry: report|status|start|stop|flush|reset|disable|enable|disabled|coverage|gaps|export|export-all|open|compare|startup|flamegraph|cost|snapshot|snapshots|snapshot-compare|setup|full|rescan [namespace] [days]",
    complete = function(arg_lead, cmd_line)
      local before = cmd_line:sub(1, #cmd_line - #arg_lead)
      local sub = before:match("^%S+%s+(%S+)%s+%S*$")

      local function matches(list)
        return vim.tbl_filter(function(c)
          return c:find(arg_lead or "", 1, true) == 1
        end, list)
      end

      -- Second token of a namespace-taking subcommand is a namespace, never
      -- another subcommand — narrow completion there instead of offering
      -- "start"/"stop"/... again as if it were a third grammar position.
      -- `compare`'s own third token (a day count) has no useful completion
      -- list, so it is left uncompleted rather than offering namespaces there.
      if sub then
        local namespaces = NAMESPACE_SUBCOMMANDS[sub]
        if not namespaces then
          return {}
        end
        return matches(namespaces())
      end

      -- FIRST token. Subcommands only while nothing has been typed yet:
      -- appending forty-odd namespaces to a twenty-entry subcommand list
      -- makes the list this command's own vocabulary lives in unreadable —
      -- and the order they are returned in cannot fix that, since a
      -- completion front-end is free to re-sort (a fuzzy cmdline engine does,
      -- which is exactly how plugin names end up interleaved between
      -- `snapshot` and `startup`). Namespaces join in as soon as a prefix
      -- narrows the list, which is when a bare `:RATelemetry <namespace>` is
      -- actually being typed — and both are offered then, since a namespace
      -- may well share a prefix with a subcommand (`open` / `open.nvim`).
      if arg_lead == "" then
        return vim.list_slice(SUBCOMMANDS, 1, #SUBCOMMANDS)
      end
      local out = matches(SUBCOMMANDS)
      vim.list_extend(out, matches(known_namespaces()))
      return out
    end,
  })

  -- Standalone aliases for the bare (no-namespace) start/stop forms above —
  -- see the module doc-comment for why these exist alongside, not instead
  -- of, `:RATelemetry start`/`stop`.
  usercmd.create(
    "RATelemetryStartAll",
    function()
      notify.info(("started %d instance(s)"):format(telemetry().start_all()))
    end,
    { desc = "runtime-analysis.telemetry: start every live instance (same as :RATelemetry start)" }
  )

  usercmd.create(
    "RATelemetryStopAll",
    function()
      notify.info(("stopped %d instance(s)"):format(telemetry().stop_all()))
    end,
    { desc = "runtime-analysis.telemetry: stop every live instance (same as :RATelemetry stop)" }
  )

  usercmd.create("RATelemetryResetAll", function()
    do_reset_all(nil)
  end, {
    desc = "runtime-analysis.telemetry: reset every live instance, prompting once for a backup "
      .. "directory if anything would be lost (same as :RATelemetry reset)",
  })

  usercmd.create("RATelemetrySetupAll", function()
    do_setup_all(false, nil)
  end, {
    desc = "runtime-analysis.telemetry: backup+reset+re-wrap+start every configured, loaded target "
      .. "(own profile_args/timing policy)",
  })

  usercmd.create("RATelemetrySetupAllFull", function()
    do_setup_all(true, nil)
  end, {
    desc = "runtime-analysis.telemetry: same as :RATelemetrySetupAll, forcing profile_args + timing on",
  })
end

M.SUBCOMMANDS = SUBCOMMANDS

return M
