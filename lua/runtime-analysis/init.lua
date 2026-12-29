---@module 'runtime-analysis'
--- runtime-analysis.nvim: runtime truth, paired with docmap.nvim's
--- static truth — see that plugin's `docs/ECOSYSTEM.md` for the full split.
---
--- This plugin's first feature (`docmap.nvim/docs/ECOSYSTEM.md` step 5): an in-editor
--- HTTP request runner. `:RARequest` opens a new request buffer (one
--- request per buffer, `METHOD url` on the first line, `Name: value`
--- headers, a blank line, then an optional body — the same shape VS Code's
--- REST Client / IntelliJ's HTTP Client already use). `:RASend`, run from
--- inside that buffer, parses it, sends it via `lib.nvim.net.curl`, and
--- shows the response in a persistent split beside it.
---
--- No browser, no server, no CORS, no token — the cheap first version
--- `docmap.nvim/docs/ECOSYSTEM.md` calls for specifically, because none of those
--- problems exist for a request Neovim itself sends.
---
--- `M.open_request` is this plugin's one public integration surface for
--- another plugin to build on — `docmap.nvim/docs/ECOSYSTEM.md` §7 states the rule this
--- follows explicitly: "the join should be written against a small named
--- interface from the start", not against this module's internal file
--- layout. docmap.nvim's Endpoints browser mode (step 6) is the
--- first consumer: a route found by static analysis has a path but no base
--- URL and no real values for any `:param` in it — genuinely nothing this
--- plugin could send correctly on its own — so the integration hands the
--- method and path over pre-filled and lets the reader complete the
--- request before sending it themselves, rather than guessing at either.
---
--- `docmap.nvim/docs/ECOSYSTEM.md` step 7 moved `runtime-analysis.telemetry` here from
--- lib.nvim: opt-in call counting and usage statistics for any plugin,
--- registered as `:RATelemetry` below. See that module's own README.md for
--- its API; lib.nvim keeps a thin caller, `lib.strategies.telemetry_wrap`,
--- for instrumenting its own `require("lib")` aggregate specifically.

local notify = require("lib.nvim.notify").create("[runtime-analysis]")

local M = {}

local DEFAULTS = require("runtime-analysis.config").DEFAULTS

-- The keys `M.setup(opts)` takes are the keys of DEFAULTS plus `telemetry`, which has no default
-- (LUA-86: its absence is what means "off") and is declared by hand. An unknown key (with a
-- did-you-mean hint) or a value of the wrong type is reported through `notify` and left out, so
-- the default applies.
local cfg = require("lib.lua.config").new(DEFAULTS, {
  name = "runtime-analysis",
  optional = { telemetry = "table|boolean" },
  notify = function(message)
    notify.warn(message)
  end,
})

---@type { split: string, request_filetype: string, deps_popup: boolean, history_max_entries: integer, history_secret_keys: string[] }
M.opts = cfg.get()

---@internal
---Whether `lines` is usable as request-buffer content: a non-empty table of
---strings. `nil` (no argument) is handled separately, by the caller, since
---that is the documented "use the default template" case, not a bad one.
---@param lines any
---@return boolean
local function valid_lines(lines)
  if type(lines) ~= "table" or #lines == 0 then
    return false
  end
  for _, line in ipairs(lines) do
    if type(line) ~= "string" then
      return false
    end
  end
  return true
end

---Open a new request buffer. With no `lines`, pre-filled with a template —
---the shape a reader needs to see to know what to fill in, the same reason
---a fresh `.http`/`.rest` file in either sibling tool starts non-empty. With
---`lines`, that content is used instead — what `docmap.nvim`'s
---Endpoints mode hands over (`METHOD path`, blank line), leaving the base
---URL and any path params for the reader to fill in before `:RASend`.
---
---This is this plugin's one public integration surface for another plugin
---to build on (see the module doc-comment), so `lines` is validated rather
---than trusted: an empty table, a non-table, or a table with a non-string
---entry all fall back to the default template instead of raising from
---inside this plugin on a caller's malformed argument.
---@param lines string[]?
function M.open_request(lines)
  vim.cmd("enew")
  local bufnr = vim.api.nvim_get_current_buf()
  vim.bo[bufnr].buftype = "acwrite"

  -- ERR-22: `opts.request_filetype`'s KEY is checked (config.validate
  -- above), but its VALUE never was -- a non-string (a typo'd
  -- `request_filetype = 42` instead of `"http"`) reached
  -- `vim.bo[bufnr].filetype = ...` unfiltered and raised "Invalid value for
  -- option 'filetype': expected string, got number", aborting `:RARequest`
  -- entirely instead of degrading. Same fallback shape `view.lua`'s own
  -- `opts.split` guard already uses for the identical class of bug.
  local ft = M.opts.request_filetype
  if type(ft) ~= "string" or ft == "" then
    notify.warn(
      ("opts.request_filetype (%s) is not a valid filetype string — falling back to %q"):format(
        vim.inspect(ft),
        DEFAULTS.request_filetype
      )
    )
    ft = DEFAULTS.request_filetype
  end
  vim.bo[bufnr].filetype = ft

  if not lines or not valid_lines(lines) then
    lines = { "GET https://", "" }
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  -- End of the first line, not a hardcoded column: `lines` may not be the
  -- default template, and a cursor position tuned for "GET https://"
  -- would land mid-word on anything else.
  vim.api.nvim_win_set_cursor(0, { 1, #lines[1] })
end

---Plugin entry point.
---@param opts? { split?: string, request_filetype?: string, deps_popup?: boolean, history_max_entries?: integer, history_secret_keys?: string[], telemetry?: RA.Telemetry.LazyOpts|boolean }
function M.setup(opts)
  -- Every call starts from the defaults.
  cfg.setup(opts)
  M.opts = cfg.get()

  require("runtime-analysis.bindings.usrcmds").setup(M)

  require("runtime-analysis.telemetry.command").setup()

  -- Opt-in: no `telemetry` key means no auto-instrumentation, same as never
  -- calling `telemetry.auto()`/`.new()` at all. A no-op if lazy.nvim is not
  -- the caller's plugin manager (see that module's own doc-comment for why
  -- only lazy.nvim gets an adapter here).
  -- `true` is "on" with no targets named, the same as `{}`; `false` is the same as absent. Any
  -- other type was already reported by `cfg.setup()` and is left out here too.
  local telemetry = opts and opts.telemetry
  if telemetry == true then
    telemetry = {}
  end
  if type(telemetry) == "table" then
    require("runtime-analysis.telemetry.lazy").setup(telemetry)
  end

  -- One-time (persisted across restarts) popup on the first setup() after
  -- installing this plugin: which CLI tools it wants and why
  -- (docs/install.json). `:Lib deps show runtime-analysis.nvim` thereafter.
  -- Opt-in: only `M.opts.deps_popup = true` (set right in the setup() spec,
  -- config/DEFAULTS.lua) shows it. pcall'd:
  -- an older lib.nvim without lib.nvim.deps mustn't break setup() over an
  -- informational popup.
  if M.opts.deps_popup == true then
    local ok_deps, deps = pcall(require, "lib.nvim.deps")
    if ok_deps then
      deps.show_once("runtime-analysis.nvim")
    end
  end
end

return M
