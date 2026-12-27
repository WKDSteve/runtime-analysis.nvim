---@module 'runtime-analysis.bindings.usrcmds'
--- Registers `:RA <subcommand>` (`request`/`send`/`yank`/`cancel`/
--- `history`/`history clear`/`traffic`, via `lib.nvim.bindings.usercmd.composer`, the same
--- verb-first shape `:DocMap`, `:MDView` and `:Replace` already use) plus
--- two flat convenience aliases, `:RARequest` and `:RASend`, for this
--- plugin's two most-used actions. Split out of `init.lua` into its own
--- `bindings/` module to match the `bindings/{keymaps,usrcmds,autocmds}.lua`
--- shape every sibling plugin uses. `:RATelemetry` is not registered here:
--- it stays a second, separate compound command on its own terms (see
--- `telemetry/command.lua`'s doc comment) — the same split
--- docmap.nvim draws between `:DocMap` (writes/verifies) and
--- `:DocBrowse` (only reads), here drawn between "runs a request" and
--- "reports on what already ran".
---
--- **Why both `:RA request`/`:RA send` and `:RARequest`/`:RASend` exist.**
--- `NEW_PROJECT.md`'s own checklist prefers one compound verb per plugin, and
--- `:RA` is that verb. But `:RARequest`/`:RASend` are this plugin's oldest,
--- most-referenced public surface — docmap.nvim's `:DocBrowse`
--- Endpoints mode already opens a request buffer via `open_request()`
--- directly (not through either command name), so no integration depends on
--- the *names* staying flat, but a user's own keymap to either flat command
--- would break silently on a bare rename. Keeping both costs four lines and
--- breaks nothing; dropping the flat pair would be a breaking change for a
--- purely cosmetic gain. `:RA yank`/`:RA cancel`/`:RA history`/`:RA
--- inspect` get no flat alias: all are new, have no external references,
--- and no keymap could already exist for any of them.
---
--- **`:RA history`** reads `runtime-analysis.history`,
--- a per-project record of method/url/status/timestamp for every send this
--- module makes — see that module's own doc-comment for exactly what is
--- and is not recorded, and why. Every outcome records: a real response, a
--- transport failure, a cancellation, and even a *superseded* send's real
--- eventual result once it is known — the one thing that is never recorded
--- twice for the same send.
---
--- **`:RA send`/`:RASend` are non-blocking** — see
--- `runner.run_async`'s own doc-comment for why every callback through it is
--- guaranteed to run outside Neovim's fast-event context, and see the
--- pending-request tracking below for what "cancel" actually means here: a
--- *logical* discard of whatever `curl` eventually returns, not a process
--- kill — `lib.nvim.net.curl.fetch_raw` does not hand back a `vim.SystemObj`
--- to kill, and extending it to do so is real, separate work in a different
--- repository, not attempted here.
---
--- No `keymaps.lua` or `autocmds.lua` sit beside this file: this plugin sets
--- zero default keymaps and zero autocmds, by design — every entry point is a
--- command, the same "no global keymaps at all" choice docmap.nvim's
--- own `:DocBrowse` keymap sheet documents for the identical reason (a request
--- buffer's own edits are what drive this plugin, not a keybinding). An empty
--- placeholder file for either would be scaffolding with nothing to scaffold.

local composer = require("lib.nvim.bindings.usercmd.composer")
local notify = require("lib.nvim.notify").create("[runtime-analysis]")
local list = require("lib.nvim.ui.list")

-- A dynamic completer, registered once: `M.setup` may run more than once in
-- a session (`:source`-ing config during development), and
-- `composer.register_type` overwriting an existing name is exactly what
-- that needs — registering here, at require-time, means `:RA env <Tab>`
-- always reflects whatever `runtime-analysis.env`'s files say *right now*,
-- not a list frozen when `setup()` first ran.
composer.register_type("RA_ENV_NAME", {
  desc = "Environment to select (omit to pick from a list)",
  validate = function(raw)
    return true, raw, nil
  end,
  complete = function(arg_lead)
    local names = require("runtime-analysis.env").list_names()
    return vim.tbl_filter(function(n)
      return n:find(arg_lead or "", 1, true) == 1
    end, names)
  end,
})

-- Same shape, for `:RA inspect <Tab>` — completes against whatever is
-- actually in `package.loaded` right now, read live at completion time
-- for the identical reason `RA_ENV_NAME` above reads `list_names()` live
-- rather than a list frozen when `setup()` ran.
composer.register_type("RA_LOADED_MODULE", {
  desc = "Module id from package.loaded, e.g. lib.nvim.notify",
  validate = function(raw)
    return true, raw, nil
  end,
  complete = function(arg_lead)
    local names = {}
    for name in pairs(package.loaded) do
      names[#names + 1] = name
    end
    table.sort(names)
    return vim.tbl_filter(function(n)
      return n:find(arg_lead or "", 1, true) == 1
    end, names)
  end,
})

-- `:RA provenance <Tab>`. Same live-read posture as the two above, but the
-- resolution it has to mirror is `provenance.resolve_container`'s, which is a
-- two-step: split the dotted path at its LAST dot into container + field, then
-- resolve the container either as a `_G` walk or as `require(container_path)`.
--
-- **The completer deliberately does not do the `require()` half.** Tab is not
-- a command, and completing `lib.nvim.` by `require`-ing every candidate would
-- load modules — running their top-level code, registering their autocmds — as
-- a side effect of a keypress. docmap.nvim skips its module completion
-- until a scan has already happened for the same reason. So this reads only
-- what is already there: the `_G` walk (pure table indexing) and
-- `package.loaded` (what `require` has *already* returned). A module that is
-- not loaded yet does not complete; typing its path out by hand still works,
-- because `inspect` does call `require`.
--
-- Both function and table fields are offered. Functions are the actual target;
-- tables are the way down to one, so completing `lib.nvim` then `.` then Tab
-- walks the tree a level at a time.
composer.register_type("RA_PROVENANCE_PATH", {
  desc = "Dotted path to a function, e.g. vim.notify",
  -- Soft on purpose. `provenance.inspect` already distinguishes "no dot in the
  -- path", "container does not resolve", "no such field" and "that field is a
  -- table, not a function" — four specific, actionable messages. Validating
  -- here would replace whichever one applies with a generic rejection.
  validate = function(raw)
    return true, raw, nil
  end,
  complete = function(arg_lead)
    arg_lead = arg_lead or ""

    ---Resolve a dotted container path without ever calling `require`.
    ---Mirrors `provenance.resolve_container`, minus its `require` branch.
    ---@param container_path string
    ---@return table|nil
    local function loaded_container(container_path)
      local ok, walked = pcall(function()
        local cur = _G
        for part in container_path:gmatch("[^.]+") do
          if type(cur) ~= "table" then
            return nil
          end
          cur = cur[part]
        end
        return cur
      end)
      if ok and type(walked) == "table" then
        return walked
      end
      local mod = package.loaded[container_path]
      if type(mod) == "table" then
        return mod
      end
      return nil
    end

    ---Every dotted path we can offer as a *container* to descend into.
    ---@param lead string
    ---@return string[]
    local function container_candidates(lead)
      local seen, out = {}, {}
      local function add(name)
        if not seen[name] and name:find(lead, 1, true) == 1 then
          seen[name] = true
          out[#out + 1] = name
        end
      end
      for name, mod in pairs(package.loaded) do
        if type(mod) == "table" then
          add(name)
        end
      end
      for name, value in pairs(_G) do
        if type(value) == "table" and type(name) == "string" then
          add(name)
        end
      end
      table.sort(out)
      return out
    end

    local container_path, partial = arg_lead:match("^(.+)%.([^.]*)$")
    if not container_path then
      return container_candidates(arg_lead)
    end

    local container = loaded_container(container_path)
    if not container then
      -- The container is not loaded (or is not a table). The lead may still be
      -- the prefix of a longer loaded path -- `lib.nv` on the way to
      -- `lib.nvim.notify` -- so fall back to matching whole paths.
      return container_candidates(arg_lead)
    end

    local out = {}
    for key, value in pairs(container) do
      if
        type(key) == "string"
        and (type(value) == "function" or type(value) == "table")
        and key:find(partial, 1, true) == 1
      then
        out[#out + 1] = container_path .. "." .. key
      end
    end
    table.sort(out)
    return out
  end,
})

local M = {}

-- Pending-request tracking. One token per send;
-- firing a new `:RA send` bumps it, which makes an earlier in-flight
-- request's own callback a silent no-op when it eventually arrives — a
-- *logical* supersession, not a queue and not a "one at a time" refusal.
-- `:RA cancel` works the same way: see `runner.run_async`'s own doc-comment
-- for why this can only ever discard the eventual result, not stop the
-- `curl` process actually producing it.
local pending_token = 0
local in_flight = false
---@type Lib.Progress.Handle?
local pending_handle = nil
---The method/url of the currently in-flight request — tracked as module
---state (not just a `send_current_buffer` local) purely so `cancel_pending`
---can record a history entry for it; `send_current_buffer`'s own success/
---error path already has `request` in scope via closure and does not read
---this.
---@type { method: string, url: string }?
local pending_request = nil

---@internal
---@param my_token integer
---@return boolean
local function is_current(my_token)
  return in_flight and my_token == pending_token
end

---@internal
---@param ra RA
local function cancel_pending(ra)
  if not in_flight then
    notify.warn("no request in flight")
    return
  end
  if pending_request then
    require("runtime-analysis.history").record(
      pending_request.method,
      pending_request.url,
      nil,
      "cancelled"
    )
  end
  if pending_handle then
    -- Runs the `on_cancel` callback registered below (which flips
    -- `in_flight` to false) before rendering the handle's own "cancelled"
    -- state — the single path both this command and any future
    -- interactive progress style's own cancel gesture would go through.
    pending_handle:request_cancel()
  else
    in_flight = false
  end
  require("runtime-analysis.view").show({ "✗ cancelled" }, { split = ra.opts.split })
end

---Check an `@expect status N` directive against a send's real outcome —
---`actual` is `nil` for a transport failure (no
---response at all), itself a mismatch when an assertion was expected. A
---mismatch populates the quickfix list (never auto-opened — the same
---"never steals focus from the request buffer" posture `:RA send` itself
---already keeps) rather than only a `vim.notify`, easy to miss once the
---editor has moved on to something else.
---@param expect { status: integer, line: integer }?
---@param expect_line integer? absolute buffer line, for the quickfix entry
---@param source_bufnr integer
---@param actual integer? the real HTTP status, or `nil` on transport failure
---@internal
local function check_assertion(expect, expect_line, source_bufnr, actual)
  if not expect then
    return
  end
  if actual == expect.status then
    notify.info(("✓ expect status %d"):format(expect.status))
    return
  end
  local actual_str = actual and tostring(actual) or "no response"
  -- ERR-33: this runs from inside `runner.run_async`'s scheduled callback,
  -- an HTTP round trip after `source_bufnr` was captured -- the request
  -- buffer may have been wiped in between. `setqflist` raises E92 on a
  -- stale bufnr, so re-check at execution time rather than only at capture.
  local item = {
    lnum = expect_line or 1,
    text = ("expected status %d, got %s"):format(expect.status, actual_str),
  }
  if vim.api.nvim_buf_is_valid(source_bufnr) then
    item.bufnr = source_bufnr
  end
  list.qf({ item }, "runtime-analysis: response assertions", { open = false })
  notify.error(("✗ expect status %d, got %s — see :copen"):format(expect.status, actual_str))
end

---This buffer's own directory, for resolving a multipart `< ./path`
---reference — the request buffer's real file directory when it has one
---(a committed `.http`/`.rest` file), the cwd otherwise (an ad-hoc `:RA
---request` scratch buffer has no file of its own to be relative to).
---@internal
---@param source_bufnr integer
---@return string
local function request_base_dir(source_bufnr)
  local name = vim.api.nvim_buf_get_name(source_bufnr)
  if name ~= "" then
    return vim.fn.fnamemodify(name, ":h")
  end
  return vim.fn.getcwd()
end

---GraphQL and multipart both transform a resolved
---request's own *shape* rather than a placeholder inside it — a
---GraphQL-shorthand query+variables body becomes the real JSON payload a
---server expects; a multipart body's `< ./path` references become the
---real file bytes. Neither applies to an ordinary request, which passes
---through unchanged. Mutually exclusive by construction (a request is
---marked as one or the other via a different header), so at most one
---branch below ever actually runs.
---@param request { method: string, url: string, headers: table<string, string>, body: string?, auth_shorthand: boolean? }
---@param source_bufnr integer
---@return { method: string, url: string, headers: table<string, string>, body: string?, auth_shorthand: boolean? }? request
---@return string? err
---@internal
local function resolve_request_shape(request, source_bufnr)
  local graphql = require("runtime-analysis.graphql")
  if graphql.is_graphql(request.headers) then
    return graphql.resolve(request)
  end

  local multipart = require("runtime-analysis.multipart")
  if multipart.is_multipart(request.headers) and request.body then
    local content_type
    for name, value in pairs(request.headers) do
      if name:lower() == "content-type" then
        content_type = value
      end
    end
    local resolved_body, merr =
      multipart.resolve(request.body, content_type or "", request_base_dir(source_bufnr))
    if not resolved_body then
      return nil, merr
    end
    return {
      method = request.method,
      url = request.url,
      headers = request.headers,
      body = resolved_body,
    },
      nil
  end

  return request, nil
end

---Parse the current buffer as a request and send it asynchronously,
---showing the response in the split `view.lua` manages once it arrives.
---
---`###`-aware: the buffer is always split into
---blocks first, and the block the cursor is in (or nearest above it) is
---the one parsed and sent — never the whole buffer verbatim, never a
---picker. A buffer with no `###` line at all splits into exactly one
---block covering everything, so this behaves exactly as it did before
---`###` support existed.
---
---Non-blocking: the editor stays responsive while
---curl runs. The response pane shows a "sending" placeholder immediately,
---then either the real response or an error/cancelled message — never
---silence while nothing visibly happens.
---@param ra RA
---@param asked_block? { text: string, first: integer }  the block that was asked about before a question: the request is sent only if the same block (same text, same place) is under the cursor now
---@internal
local function send_current_buffer(ra, asked_block)
  local parse = require("runtime-analysis.parse")
  local source_bufnr = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(source_bufnr, 0, -1, false)
  local blocks = parse.split(lines)
  local block_lines = lines
  local block_first = 1
  if #blocks > 0 then
    local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
    local block = parse.block_at(blocks, cursor_line)
    block_lines = block and block.lines or lines
    block_first = block and block.first or 1
  end
  if
    asked_block
    and (asked_block.first ~= block_first or asked_block.text ~= table.concat(block_lines, "\n"))
  then
    notify.warn(
      "the request changed or the cursor moved while the environment was chosen -- send it again"
    )
    return
  end

  -- an `@expect status N` directive is read (and
  -- stripped) before `parse.parse` ever sees the block — that module has
  -- no comment syntax of its own, so a directive left in would otherwise
  -- fail as a malformed request/header line.
  local assertions = require("runtime-analysis.assertions")
  local expect, expect_err = assertions.extract(block_lines)
  if expect_err then
    notify.error(expect_err)
    return
  end
  local expect_line = expect and (block_first - 1 + expect.line)

  local request, err = parse.parse(assertions.strip(block_lines))
  if not request then
    notify.error(err or "could not parse the request block")
    return
  end

  -- `{{name}}` placeholders resolve against the
  -- selected environment right here, immediately before the request goes
  -- out — `request` itself stays untouched below (the "sending" summary,
  -- the pending-request record, and the history entry all read `request`,
  -- never `resolved_request`), so a `{{token}}` renders as `{{token}}`
  -- everywhere except inside the one real outgoing request.
  local env = require("runtime-analysis.env")
  local resolved_request, resolve_err, reason = env.resolve(request)
  if not resolved_request then
    -- no environment selected: the ones there are are offered, the choice is set, and the request goes out after it
    local available = reason == "no_environment" and env.list_names() or {}
    if #available > 0 then
      env.choose(available, function(choice)
        if not choice then
          notify.info("request not sent: no environment chosen")
          return
        end
        local ok_set, set_err = env.set_current(choice)
        if not ok_set then
          notify.error(set_err or "could not select the environment")
          return
        end
        if vim.api.nvim_get_current_buf() ~= source_bufnr then
          notify.warn(
            "environment "
              .. choice
              .. " selected; the request buffer is not the current one any more -- send it again"
          )
          return
        end
        send_current_buffer(ra, { text = table.concat(block_lines, "\n"), first = block_first })
      end)
      return
    end
    notify.error(resolve_err or "could not resolve the {{...}} placeholders")
    return
  end

  -- GraphQL and multipart both transform the
  -- request's own shape (query+variables -> real JSON body; `< ./file`
  -- references -> real bytes) *after* {{var}} resolution above, so a
  -- placeholder used inside either — a token in the variables block, in
  -- a literal form field, even in a file path — resolves the ordinary
  -- way first and is indistinguishable from one typed there directly.
  -- A separate local rather than reassigning `resolved_request` in place: the
  -- guard above narrowed that one, and writing an optional back into it would
  -- widen it again for everything below.
  local shaped, resolve_shape_err = resolve_request_shape(resolved_request, source_bufnr)
  if not shaped then
    notify.error(resolve_shape_err or "could not build the request body")
    return
  end
  resolved_request = shaped

  pending_token = pending_token + 1
  local my_token = pending_token
  in_flight = true
  pending_request = { method = request.method, url = request.url }

  local view = require("runtime-analysis.view")
  local summary = ("%s %s"):format(request.method, request.url)
  view.show({ ("→ sending %s ..."):format(summary) }, { split = ra.opts.split })

  -- Soft dependency, `pcall`-guarded like every other optional lib.nvim
  -- piece this plugin touches: async sending still works with no visible
  -- spinner if `lib.nvim.progress` is ever unavailable, it just loses the
  -- "sending..." notification and the ability to cancel *through the
  -- handle* — `cancel_pending`'s `else` branch still lets `:RA cancel`
  -- discard the result directly in that case.
  local ok_progress, progress = pcall(require, "lib.nvim.progress")
  local handle
  if ok_progress then
    handle = progress.create({ title = "[runtime-analysis]" })
    handle:update({ text = "sending " .. summary })
    handle:on_cancel(function()
      if my_token == pending_token then
        in_flight = false
      end
    end)
  end
  pending_handle = handle

  require("runtime-analysis.runner").run_async(resolved_request, function(resp_lines, run_err, meta)
    if not is_current(my_token) then
      -- Two different reasons land here, and only one still needs a
      -- history entry: a cancelled request (`pending_token == my_token`,
      -- `in_flight` already false) was already recorded with note
      -- "cancelled" at cancel time — recording it again here with its real,
      -- now-irrelevant outcome would just double it up. A *superseded*
      -- request (`pending_token ~= my_token`, some later send moved it on)
      -- was never recorded at all yet, and its real outcome is worth
      -- keeping even though nothing renders it — the request genuinely
      -- happened.
      if pending_token ~= my_token then
        require("runtime-analysis.history").record(
          request.method,
          request.url,
          meta and meta.status,
          (not resp_lines) and run_err or nil,
          nil,
          meta
        )
      end
      return
    end
    in_flight = false
    pending_request = nil
    if pending_handle == handle then
      pending_handle = nil
    end

    -- `meta` carries duration, body size and shape; `history.record`
    -- keeps exactly those three and nothing else of it.
    require("runtime-analysis.history").record(
      request.method,
      request.url,
      meta and meta.status,
      (not resp_lines) and run_err or nil,
      nil,
      meta
    )

    if not resp_lines then
      if handle then
        handle:cancel("failed")
      end
      notify.error(run_err)
      -- curl's own message ends in a newline ("curl: (7) Failed to connect ...\n"): a buffer line may
      -- not hold one, so split it (and drop the trailing one) instead of failing inside set_lines.
      view.show(
        vim.split(("✗ %s"):format(vim.trim(run_err)), "\n", { plain = true }),
        { split = ra.opts.split }
      )
      check_assertion(expect, expect_line, source_bufnr, nil)
      return
    end

    if handle then
      handle:finish("done")
    end
    view.show(resp_lines, {
      split = ra.opts.split,
      body_start = meta and meta.body_start,
      is_json = meta and meta.is_json,
    })
    check_assertion(expect, expect_line, source_bufnr, meta and meta.status)
  end)
end

---@class RA.PickOneOpts
---@field title string                              Prompt / float title
---@field format_item? fun(item: any): string
---@field on_select fun(choice: any)

---@internal
---"Pick exactly one thing": ui.kit's chooser when installed, `vim.ui.select`
---otherwise. `respect_override` defers to the reader's own configured picker
---(telescope/fzf-lua/snacks/...) when one has replaced `vim.ui.select`, same as
---the plain call would have -- kit's own chooser is only the fallback when
---nothing else is installed. One adapter for every caller, so the two paths
---cannot drift apart per command.
---@param items any[]
---@param opts RA.PickOneOpts
local function pick_one(items, opts)
  local ok_kit, kit = pcall(require, "ui.kit")
  if ok_kit then
    kit.select({
      selection = items,
      title = opts.title,
      format_item = opts.format_item,
      respect_override = true,
      on_select = opts.on_select,
    })
  else
    vim.ui.select(items, { prompt = opts.title, format_item = opts.format_item }, opts.on_select)
  end
end

---`vim.ui.select` rather than the quickfix list docmap.nvim's own
---commands favor — this is "pick exactly one thing and act on it", not
---"here are several locations to jump through", so the native
---pick-one primitive is the right one, and it defers to whatever picker UI
---(telescope, fzf-lua, snacks, or Neovim's own default) the reader already
---has configured rather than this plugin inventing its own.
---@param ra RA
---@internal
local function browse_history(ra)
  local history = require("runtime-analysis.history")
  local entries, list_err = history.list()
  -- ERR-11: a history file that exists but fails to decode is reported
  -- here explicitly, distinct from "nothing recorded yet" — both collapse
  -- to an empty `entries` list otherwise, and the corrupt one would
  -- otherwise look exactly like a project that has simply never sent a
  -- request.
  if list_err then
    notify.warn(("this project's request history could not be read: %s"):format(list_err))
  end
  if #entries == 0 then
    notify.info("no request history for this project yet")
    return
  end

  ---@param e RA.History.Entry
  local function format_item(e)
    -- One line and one column width, whatever the note holds: curl's own message is long and ends in a newline,
    -- which moved the columns, or made a second row (of nothing) in a picker that lists lines. The entry keeps it.
    local safe, width = require("lib.lua.strings.safe"), require("lib.lua.strings.width")
    local outcome = e.status and tostring(e.status)
      or safe.one_line(vim.trim(tostring(e.note or "?")))
    outcome = width.pad_end(width.truncate(outcome, 10, { ellipsis = "…" }), 10)
    local traffic = require("runtime-analysis.traffic")
    return ("%s  %s %8s %9s  %-6s %s"):format(
      os.date("%Y-%m-%d %H:%M", e.at),
      outcome,
      traffic.format_ms(e.duration_ms),
      traffic.format_bytes(e.bytes),
      e.method,
      e.url
    )
  end

  -- The list stays open while another window is entered: the request replaces the buffer of the window it was asked
  -- for in, never of that one.
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()

  ---@param choice RA.History.Entry?
  local function on_select(choice)
    if not choice then
      return
    end
    if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then
      notify.warn(
        ("not opened, the window of the history is closed or shows another buffer: %s %s"):format(
          choice.method,
          choice.url
        )
      )
      return
    end
    vim.api.nvim_set_current_win(win)
    -- Reopens exactly the way docmap.nvim's own Endpoints mode
    -- already does — method and path pre-filled, nothing else assumed —
    -- since this history entry is, by design, exactly that much and no
    -- more (see history.lua's own doc-comment for why headers and body
    -- were never recorded to begin with).
    ra.open_request({ ("%s %s"):format(choice.method, choice.url), "" })
  end

  pick_one(entries, {
    title = "runtime-analysis: request history (newest first)",
    format_item = format_item,
    on_select = on_select,
  })
end

---`:RA env [name]`. With `name`, selects it directly
---(or reports the available names if it doesn't exist); with no argument,
---offers every name the project's env files define via `vim.ui.select`, the
---same picker `browse_history` above already uses for the identical "pick
---exactly one thing" shape.
---@param name string?
---@internal
local function select_environment(name)
  local env = require("runtime-analysis.env")

  if name and name ~= "" then
    local ok, err = env.set_current(name)
    if ok then
      notify.info("environment set to " .. name)
    else
      notify.error(err or "could not set the environment")
    end
    return
  end

  local names = env.list_names()
  if #names == 0 then
    notify.info("no environments defined — create " .. env.SHARED_FILE .. " at the project root")
    return
  end

  local prompt = ("runtime-analysis: select environment (current: %s)"):format(
    env.current() or "none"
  )

  local function on_select(choice)
    if not choice then
      return
    end
    local ok, err = env.set_current(choice)
    if ok then
      notify.info("environment set to " .. choice)
    else
      notify.error(err or "could not set the environment")
    end
  end

  pick_one(names, { title = prompt, on_select = on_select })
end

---`:RA import` — parses a `curl` command line into a
---new request buffer via `ra.open_request`, the same entry point
---docmap.nvim's own Endpoints mode already uses. Two sources, in
---order of precedence: a real visual/line-range invocation (`'<,'>RA
---import`) reads the selected lines; a bare `:RA import` reads the system
---clipboard (`+`), falling back to the unnamed register — "paste a curl
---command" is the roadmap entry's own framing, and a real OS paste is
---exactly what that means for a bare invocation with nothing selected.
---@param ra RA
---@param ctx table composer's handler context — only `ctx.range` is read
---@internal
local function do_import(ra, ctx)
  local source
  if ctx.range and ctx.range.range and ctx.range.range > 0 then
    local lines = vim.api.nvim_buf_get_lines(0, ctx.range.line1 - 1, ctx.range.line2, false)
    source = table.concat(lines, "\n")
  else
    local clipboard = vim.fn.getreg("+")
    source = (clipboard ~= "" and clipboard) or vim.fn.getreg('"')
  end

  if not source or vim.trim(source) == "" then
    notify.warn("nothing to import — select a curl command, or copy one to the clipboard first")
    return
  end

  local request, err = require("runtime-analysis.curl").parse(source)
  if not request then
    notify.error(err or "could not parse the curl command")
    return
  end
  if request.body_from then
    notify.warn(
      ("curl would read the body from the file %s; the request holds the text as written -- paste the content"):format(
        request.body_from
      )
    )
  end

  local lines = { ("%s %s"):format(request.method, request.url) }
  local names = vim.tbl_keys(request.headers)
  table.sort(names)
  for _, name in ipairs(names) do
    lines[#lines + 1] = ("%s: %s"):format(name, request.headers[name])
  end
  if request.body then
    lines[#lines + 1] = ""
    vim.list_extend(lines, vim.split(request.body, "\n", { plain = true }))
  end

  ra.open_request(lines)
end

---`:RA export` — the reverse of `:RA import`: parses
---whichever `###` block the cursor is in (the identical resolution `:RA
---send` uses) and formats it as a `curl` command line via
---`runtime-analysis.curl.format`, yanked to the unnamed register the same
---way `:RA yank` already yanks a response body.
---
---**Never resolves `{{var}}` placeholders** — `runtime-analysis.curl.format`
---is handed the raw, unresolved request `parse.parse` returns, the same
---request `send_current_buffer` keeps for history/the "sending ..."
---placeholder. Exporting is sharing, and `runtime-analysis.env`'s own trap
---applies here identically: a `{{token}}` must render as `{{token}}`,
---never the value it would resolve to.
---@internal
local function do_export()
  local parse = require("runtime-analysis.parse")
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local blocks = parse.split(lines)
  local block_lines = lines
  if #blocks > 0 then
    local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
    local block = parse.block_at(blocks, cursor_line)
    block_lines = block and block.lines or lines
  end

  -- An `@expect status N` line is a directive for `:RA send`, not part of the request: `parse.parse` has no
  -- comment syntax, so it is stripped first, exactly as `send_current_buffer` does.
  local request, err = parse.parse(require("runtime-analysis.assertions").strip(block_lines))
  if not request then
    notify.error(err or "could not parse the request block")
    return
  end

  -- GraphQL only: turns the query+variables
  -- shorthand into the real JSON body a `curl` command actually needs to
  -- send, same as `send_current_buffer`'s own pipeline. Deliberately NOT
  -- `resolve_request_shape` (which also handles multipart) -- a
  -- multipart request's `< ./file` references must stay literal here;
  -- `curl.lua`'s own `M.format` reads them straight out of the body to
  -- build real `-F` flags, the same "never bake in this machine's own
  -- resolution" reasoning `{{var}}` already gets for export.
  local graphql = require("runtime-analysis.graphql")
  if graphql.is_graphql(request.headers) then
    local resolved, gerr = graphql.resolve(request)
    if not resolved then
      notify.error(gerr or "could not build the GraphQL request")
      return
    end
    request = resolved
  end

  local cmd = require("runtime-analysis.curl").format(request)
  vim.fn.setreg('"', cmd)
  notify.info("curl command yanked to the unnamed register")
end

---`:RA provenance <path>` — "who wrapped this
---function", the narrow slice of `:RA inspect` (§5.1) the roadmap entry
---itself named as worth shipping first. `path` is a dotted string like
---`"vim.notify"` or `"lib.nvim.notify.create"`; see
---`runtime-analysis.provenance`'s own doc-comment for exactly how it
---resolves and what "best-effort" means for anything this plugin's own
---telemetry did not wrap itself.
---@param path string
---@internal
local function do_provenance(path)
  local provenance = require("runtime-analysis.provenance")
  local info, err = provenance.inspect(path)
  if not info then
    notify.error(err or ("could not inspect " .. path))
    return
  end
  notify.info(table.concat(provenance.lines(info), "\n"))
end

---`:RA loaded snapshot <prefix> [name]` — capture
---every currently-loaded module under `prefix` as a named, persisted
---snapshot, so it can be viewed later (or from a different process — a
---`:DocMap serve` session, say) rather than only in the live one that took
---it. Always explicit, the same posture `:RATelemetry snapshot` already
---has — nothing here ever snapshots on its own.
---@param prefix string?
---@param name string?
---@internal
local function do_loaded_snapshot(prefix, name)
  if not prefix or prefix == "" then
    notify.error("usage: :RA loaded snapshot <prefix> [name]")
    return
  end
  local loaded = require("runtime-analysis.loaded")
  local saved = loaded.snapshot(prefix, name)
  if not saved then
    notify.warn(("nothing loaded under prefix %q — nothing to snapshot"):format(prefix))
    return
  end
  notify.info(("loaded snapshot %q saved for prefix %q"):format(saved, prefix))
end

---`:RA loaded snapshots <prefix>` — list every
---saved snapshot for `prefix`, newest first. The same read
---docmap.nvim's own Loaded panel picker does over the server API,
---exposed here as a plain command for a quick local check.
---@param prefix string?
---@internal
local function do_loaded_snapshots(prefix)
  if not prefix or prefix == "" then
    notify.error("usage: :RA loaded snapshots <prefix>")
    return
  end
  local loaded = require("runtime-analysis.loaded")
  local snapshots = loaded.list_snapshots(prefix)
  if #snapshots == 0 then
    notify.info(("no snapshots saved for prefix %q"):format(prefix))
    return
  end
  local lines = { ("%d snapshot(s) for prefix %q:"):format(#snapshots, prefix) }
  for _, s in ipairs(snapshots) do
    lines[#lines + 1] = ("  %s (%s)"):format(s.name, os.date("%Y-%m-%d %H:%M:%S", s.saved_at))
  end
  notify.info(table.concat(lines, "\n"))
end

---`:RA inspect <module>` — walk a live
---`package.loaded` table and render it: functions with upvalue counts and
---source, tables with their own shape, metatables, and what a direct key
---shadows through `__index`. See `runtime-analysis.inspect`'s own
---doc-comment for the three design questions this resolves — inherited
---unanswered from lib.nvim's own rejection of this exact idea as
---`:LibInspect`. The narrower `:RA provenance` (§5.2) answers "who
---wrapped this one function"; this answers "what does this whole module
---actually contain, right now".
---@param module_id string
---@internal
local function do_inspect(module_id)
  local inspect = require("runtime-analysis.inspect")
  local report, err = inspect.inspect(module_id)
  if not report then
    notify.error(err or ("could not inspect " .. module_id))
    return
  end

  local lines = inspect.lines(report)
  local ok_kit, kit = pcall(require, "ui.kit")
  if ok_kit then
    kit.viewer({
      lines = lines,
      title = (" runtime-analysis: inspect %s "):format(module_id),
      width = math.min(110, math.max(60, vim.o.columns - 8)),
    })
  else
    notify.info(table.concat(lines, "\n"))
  end
end

---`:RA usage [start|stop]` — keymap/command usage,
---the one feature in this plugin that records *what the person did* rather
---than *what the code did* (see `runtime-analysis.usage`'s own doc-comment
---for the caveat that shapes it). Opt-in like everything else it touches:
---`start`/`stop` toggle collection explicitly, nothing here runs on
---`setup()` alone. A bare `:RA usage` reports current counts — a kit float
---if available, `vim.notify` otherwise, the same soft-dependency fallback
---`telemetry.command`'s own `show` helper already uses.
---@param sub string?
---@internal
local function do_usage(sub)
  local usage = require("runtime-analysis.usage")

  if sub == "start" then
    local started = usage.start()
    notify.notify(
      started and "usage tracking started" or "usage tracking is already running",
      started and vim.log.levels.INFO or vim.log.levels.WARN
    )
    return
  end

  if sub == "stop" then
    local stopped = usage.stop()
    notify.notify(
      stopped and "usage tracking stopped" or "usage tracking is not running",
      stopped and vim.log.levels.INFO or vim.log.levels.WARN
    )
    return
  end

  if not usage.is_running() then
    notify.warn("usage tracking is not running — :RA usage start first")
    return
  end

  local lines = usage.lines({ sort = "calls", top = 60 })
  local ok_kit, kit = pcall(require, "ui.kit")
  if ok_kit then
    kit.viewer({
      lines = lines,
      title = " runtime-analysis: usage ",
      width = math.min(110, math.max(60, vim.o.columns - 8)),
    })
  else
    notify.info(table.concat(lines, "\n"))
  end
end

---`:RA startup profile [runs]` — start Neovim `runs` times under
---`--startuptime`, average the logs, and show the per-file cost in the same
---float `:RATelemetry` uses.
---
---Everything here is the command's job rather than the module's: the
---progress handle, the float, and the one key the module supplies the data
---for (`gf` on a row opens the file that row measured).
---
---The composer's `INT` type already rejects a non-integer with its own
---message; the upper bound is this command's own, because `:RA startup
---profile 500` is a typo whose cost is a coffee break — and finding that out
---by waiting is not how anyone should learn it.
---@param runs_arg integer|nil
---@internal
local function do_startup_profile(runs_arg)
  local profile = require("runtime-analysis.startup.profile")

  local runs = 5
  if runs_arg then
    if runs_arg < 1 or runs_arg > 50 then
      notify.warn(("runs must be between 1 and 50, got %d"):format(runs_arg))
      return
    end
    runs = runs_arg
  end

  -- Asked before a progress handle exists, rather than left to `run`'s own
  -- refusal: a spinner that appears and is cancelled in the same frame reads
  -- like a crash. `run` still refuses on its own -- this is the message, not
  -- the guard.
  if profile.is_running() then
    notify.warn("a startup profile is already running — let it finish")
    return
  end

  -- Soft dependency, `pcall`-guarded like every other optional lib.nvim
  -- piece this plugin touches: the measurement runs either way, it just
  -- goes unannounced while it does.
  local ok_progress, progress = pcall(require, "lib.nvim.progress")
  local handle = ok_progress and progress.create({ title = "[runtime-analysis]" }) or nil
  if handle then
    handle:update({ text = ("startup profile: 0/%d runs"):format(runs) })
  end

  local opts = {
    runs = runs,
    on_progress = function(done, total)
      if handle then
        handle:update({ text = ("startup profile: %d/%d runs"):format(done, total) })
      end
    end,
  }

  -- The runs take seconds: the float takes the focus only from who is still where the profile was asked for, not typing.
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local function still_here()
    return vim.api.nvim_get_current_win() == win
      and vim.api.nvim_get_current_buf() == buf
      and vim.api.nvim_get_mode().mode:sub(1, 1) == "n"
  end

  profile.run(opts, function(report, err)
    if handle then
      if report then
        handle:finish(("startup profile: %d run(s)"):format(report.runs))
      else
        handle:cancel("startup profile failed")
      end
    end

    if not report then
      notify.error("startup profile: " .. (err or "no data"))
      return
    end

    local enter = still_here()
    if not enter then
      notify.info(
        "the startup profile is shown without the focus, since you moved on: <C-w>w enters it"
      )
    end
    require("runtime-analysis.ui.float").show(
      profile.lines(report),
      ("runtime-analysis — startup profile · %d run(s)"):format(report.runs),
      {
        enter = enter,
        table_view = true,
        keys = {
          {
            lhs = "gf",
            desc = "Open the file this row measured",
            legend = "Open file",
            run = function()
              local row = vim.api.nvim_win_get_cursor(0)[1]
              local path = profile.path_at(report, row)
              if not path then
                notify.warn("no readable file on this row")
                return
              end
              -- Out of the float and into a real window: the float closes
              -- on focus loss, so editing the file in it would mean editing
              -- a buffer in a window about to disappear.
              vim.cmd("close")
              require("lib.nvim.buffer.open_literal")(path)
            end,
          },
        },
      }
    )
  end)
end

---@param ra RA The plugin's own module table — read for `ra.opts` and called
---back into for `ra.open_request` so every command stays in sync with a
---`setup()` that has already run.
function M.setup(ra)
  composer.verb("RA", {
    desc = "runtime-analysis.nvim: the HTTP request runner",
    -- A word no argument takes is refused instead of dropped: `history clear all`
    -- must not clear anything. Arguments that may hold blanks are `greedy`.
    strict = true,
    routes = {
      {
        path = { "request" },
        desc = "Open a new HTTP request buffer",
        run = function()
          ra.open_request()
        end,
      },
      {
        path = { "send" },
        desc = "Send the current buffer as an HTTP request",
        run = function()
          send_current_buffer(ra)
        end,
      },
      {
        path = { "yank" },
        desc = "Yank just the last response's body to the unnamed register",
        run = function()
          require("runtime-analysis.view").yank_body()
        end,
      },
      {
        path = { "cancel" },
        desc = "Cancel the in-flight request, if any",
        run = function()
          cancel_pending(ra)
        end,
      },
      {
        path = { "transcript", "on" },
        desc = "Keep a Markdown protocol of this session's sends, live in mdview",
        run = function()
          local path, err = require("runtime-analysis.transcript").on()
          if not path then
            notify.warn("could not start the transcript: " .. tostring(err))
          end
        end,
      },
      {
        path = { "transcript", "off" },
        desc = "Stop the protocol of this session's sends and remove its file",
        run = function()
          require("runtime-analysis.transcript").off()
        end,
      },
      {
        path = { "diagnose" },
        desc = "Write the plugin's state to a file to attach to a bug report",
        run = function()
          local path, err = require("runtime-analysis.diagnostics").run()
          if path then
            notify.info("diagnostics written to " .. path)
          else
            notify.warn("could not write the diagnostics: " .. tostring(err))
          end
        end,
      },
      {
        path = { "history" },
        desc = "Browse this project's request history and reopen one",
        run = function()
          browse_history(ra)
        end,
      },
      {
        path = { "traffic" },
        desc = "Per-endpoint sends, status, duration, size and shape from the history",
        run = function()
          local entries, list_err = require("runtime-analysis.history").list()
          if list_err then
            notify.warn(("this project's request history could not be read: %s"):format(list_err))
          end
          require("runtime-analysis.view").show(
            require("runtime-analysis.traffic").lines(entries),
            { split = ra.opts.split }
          )
        end,
      },
      {
        path = { "history", "clear" },
        desc = "Clear this project's request history",
        run = function()
          require("runtime-analysis.history").clear()
          notify.info("request history cleared")
        end,
      },
      {
        path = { "env" },
        desc = "Show/select the environment {{vars}} resolve against",
        args = { { name = "name", type = "RA_ENV_NAME", optional = true, greedy = true } },
        run = function(ctx)
          select_environment(ctx.args.name)
        end,
      },
      {
        path = { "import" },
        desc = "Import a curl command (visual selection, or the clipboard) into a new request buffer",
        range = true,
        run = function(ctx)
          do_import(ra, ctx)
        end,
      },
      {
        path = { "export" },
        desc = "Export the request under the cursor as a curl command, yanked to the unnamed register",
        run = function()
          do_export()
        end,
      },
      {
        path = { "provenance" },
        desc = "Who wrapped a function right now — e.g. :RA provenance vim.notify",
        args = { { name = "path", type = "RA_PROVENANCE_PATH" } },
        run = function(ctx)
          do_provenance(ctx.args.path)
        end,
      },
      {
        path = { "inspect" },
        desc = "Walk a live package.loaded table -- functions, tables, metatables, what's shadowed",
        args = { { name = "module_id", type = "RA_LOADED_MODULE" } },
        run = function(ctx)
          do_inspect(ctx.args.module_id)
        end,
      },
      {
        path = { "usage" },
        desc = "Report which of your own keymaps/commands you actually press",
        run = function()
          do_usage(nil)
        end,
      },
      {
        path = { "usage", "start" },
        desc = "Start counting keymap/command presses (opt-in, local only)",
        run = function()
          do_usage("start")
        end,
      },
      {
        path = { "usage", "stop" },
        desc = "Stop counting keymap/command presses",
        run = function()
          do_usage("stop")
        end,
      },
      {
        path = { "loaded", "snapshot" },
        desc = "Persist a loaded-vs-declared snapshot for <prefix>",
        args = {
          { name = "prefix", type = "STRING", desc = "Module prefix to snapshot, e.g. lib.nvim" },
          {
            name = "name",
            type = "STRING",
            optional = true,
            greedy = true,
            desc = "Snapshot name (default: a timestamp)",
          },
        },
        run = function(ctx)
          do_loaded_snapshot(ctx.args.prefix, ctx.args.name)
        end,
      },
      {
        path = { "loaded", "snapshots" },
        desc = "List saved loaded snapshots for <prefix>",
        args = {
          {
            name = "prefix",
            type = "STRING",
            desc = "Module prefix whose saved snapshots are listed",
          },
        },
        run = function(ctx)
          do_loaded_snapshots(ctx.args.prefix)
        end,
      },
      {
        path = { "startup", "start" },
        desc = "Start watching for main-loop stalls (reports after 12s)",
        run = function()
          if require("runtime-analysis.startup").start() then
            notify.info("watching for main-loop stalls — reproduce the hang now")
          end
        end,
      },
      {
        path = { "startup", "watch" },
        desc = "Like `startup start`, but keeps measuring until `startup report`",
        run = function()
          if require("runtime-analysis.startup").start({ duration_ms = 0 }) then
            notify.info("watching until `:RA startup report`")
          end
        end,
      },
      {
        path = { "startup", "report" },
        desc = "Stop measuring and show the stall timeline",
        run = function()
          require("runtime-analysis.startup").report()
        end,
      },
      {
        path = { "startup", "profile" },
        desc = "Start Neovim N times (default 5) and report the averaged per-file startup cost",
        args = { { name = "runs", type = "INT", optional = true } },
        run = function(ctx)
          do_startup_profile(ctx.args.runs)
        end,
      },
      {
        path = { "startup", "probe" },
        desc = "Print the --cmd line that measures a startup from the very beginning",
        run = function()
          local cmd = require("runtime-analysis.startup").probe_command()
          notify.info("measure a startup with: " .. cmd)
          -- Yanked as well: this is a long path nobody wants to retype.
          pcall(vim.fn.setreg, '"', cmd)
          pcall(vim.fn.setreg, "+", cmd)
        end,
      },
    },
  })

  -- Flat aliases — see the module doc-comment for why these stay alongside
  -- the `:RA` verb above rather than being replaced by it (composer).
  local usercmd = require("lib.nvim.bindings.usercmd")
  usercmd.create("RARequest", function()
    ra.open_request()
  end, {
    desc = "Open a new HTTP request buffer (alias: :RA request)",
  })
  usercmd.create("RASend", function()
    send_current_buffer(ra)
  end, {
    desc = "Send the current buffer as an HTTP request (alias: :RA send)",
  })
end

return M
