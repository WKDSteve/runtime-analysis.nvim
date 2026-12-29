---@module 'runtime-analysis.runner'
--- Executes a parsed request via `lib.nvim.net.curl` and formats the result
--- into plain lines for `view.lua` to display.
---
--- One entry point, `M.run_async`: what `:RA send` uses, non-blocking, with its
--- callback guaranteed to run outside Neovim's fast event context. (A blocking
--- twin existed once; nothing called it and a caller would have frozen the editor
--- until the curl timeout.) Pending-request tracking and
--- `:RA cancel` live in `bindings/usrcmds.lua`, not here — this module has
--- no request state machine of its own.
---
--- A transport failure (unreachable host, timeout) comes back as an error
--- string; a real-but-unwelcome HTTP status (404, 500, …) is not an error
--- at all and renders as an ordinary response.

local curl = require("lib.nvim.net.curl")
local json_encode = require("lib.lua.json.encode")
local null = require("lib.lua.null")
local is_windows = require("lib.nvim.cross.platform.is_windows")
local shape = require("runtime-analysis.shape")
local uv = vim.uv or vim.loop

local M = {}

---@internal
---@param body string
---@return string[]
local function body_lines(body)
  return vim.split(body, "\n", { plain = true })
end

---Whether `headers` name this response's body as JSON — a substring match
---on `Content-Type`'s value (`application/json`, `application/json;
---charset=utf-8`, `application/vnd.api+json`, …) rather than an exact
---match, since real APIs vary the parameters and the `+json` suffix
---convention (RFC 6839) is common enough to be worth catching.
---@internal
---@param headers table<string, string>
---@return boolean
local function is_json_response(headers)
  for name, value in pairs(headers) do
    if name:lower() == "content-type" and value:lower():find("json", 1, true) then
      return true
    end
  end
  return false
end

---A copy of `value` the pure-Lua encoder takes: it knows its own null sentinel, not `vim.NIL`, and
---refused every answer that held one. The metatable stays, it is what tells `{}` from `[]`.
---@internal
---@param value any
---@return any
local function for_encoder(value)
  if value == vim.NIL then
    return null.NULL
  end
  if type(value) ~= "table" then
    return value
  end
  local out = setmetatable({}, getmetatable(value))
  for k, v in pairs(value) do
    out[k] = for_encoder(v)
  end
  return out
end

---Whether every number in the JSON text `body` survives decoding and printing digit for digit. Lua
---numbers are doubles and the encoder writes at most 14 significant digits (integers below 2^53 in
---full), so a 64-bit id or a long float would be shown as a different value.
---@internal
---@param body string
---@return boolean
local function numbers_survive(body)
  local bare = body:gsub("\\.", ""):gsub('"[^"]*"', '""')
  for token in bare:gmatch("%-?%d[%d%.eE%+%-]*") do
    if token:find("[%.eE]") then
      local digits = token:gsub("[eE].*$", ""):gsub("[^%d]", ""):gsub("^0+", ""):gsub("0+$", "")
      if #digits > 14 then
        return false
      end
    elseif math.abs(tonumber(token) or 0) >= 2 ^ 53 then
      return false
    end
  end
  return true
end

---Pretty-print `body` if it decodes as JSON, or `nil` to fall back to the
---raw text verbatim. `vim.json.encode(value, { indent = N })` was tried
---first and rejected: verified against a real call on this Neovim version,
---it does not indent at all — it inserts the literal text of `N` (`"2"`,
---unindented) before each key instead of two spaces. `lib.lua.json.encode`
---is a real, correct, pure-Lua encoder with a genuine `.pretty` mode, which
---is what makes this safe to do automatically now where it was not before.
---
---A body with a number this cannot print exactly (`numbers_survive`) is left as it came.
---
---Both `vim.json.decode` and `encode.pretty` are wrapped defensively: a
---`Content-Type: application/json` header is a claim, not a guarantee — a
---misconfigured server can send that header over a body that is not
---actually valid JSON, and showing the reader the real (if compact)
---response is strictly better than an error where a response used to be.
---@internal
---@param body string
---@return string[]? pretty_lines
---@return any decoded The decoded value, for `shape.of`; set whenever the body is JSON
local function try_pretty_json(body)
  local ok_decode, decoded = pcall(vim.json.decode, body)
  if not ok_decode then
    return nil
  end
  if not numbers_survive(body) then
    return nil, decoded
  end
  local pretty = json_encode.pretty(for_encoder(decoded))
  if not pretty then
    return nil
  end
  return body_lines(pretty), decoded
end

---@class RA.Runner.Meta : RA.History.Measure
---@field status integer? HTTP status; `nil` when curl itself failed
---@field body_start integer? First body line, for `view.lua`
---@field is_json boolean? Whether the body is shown pretty-printed as JSON
---@field duration_ms integer Wall time from handing the request to curl until curl answered
---@field bytes integer? Size of the response body in bytes; `nil` when curl failed
---@field shape RA.Shape? Shape of the answer (never its content), see `runtime-analysis.shape`

---Milliseconds since `start` (an `uv.hrtime()` reading), rounded.
---@internal
---@param start number
---@return integer
local function elapsed_ms(start)
  return math.floor((uv.hrtime() - start) / 1e6 + 0.5)
end

---Turn a raw `Lib.Net.Curl.RawResponse` into lines ready for `view.lua`,
---shared by the blocking and async paths below so neither can drift from
---the other's formatting.
---@internal
---@param resp Lib.Net.Curl.RawResponse
---@param duration_ms integer
---@return string[] lines
---@return RA.Runner.Meta meta
---`body_start`/`is_json` are `view.lua`'s (folding/syntax, "yank just the
---body"); `status`, `duration_ms`, `bytes` and `shape` are
---`bindings/usrcmds.lua`'s own, for a request history entry, so a caller
---never has to re-parse anything back out of `lines`.
local function format_response(resp, duration_ms)
  local lines = { ("%d %s"):format(resp.status, resp.status_text) }
  local header_names = vim.tbl_keys(resp.headers)
  table.sort(header_names)
  for _, name in ipairs(header_names) do
    lines[#lines + 1] = ("%s: %s"):format(name, resp.headers[name])
  end
  lines[#lines + 1] = ""

  local body_start = #lines + 1
  local is_json = false
  local decoded

  if resp.body and resp.body ~= "" then
    local pretty_lines
    if is_json_response(resp.headers) then
      pretty_lines, decoded = try_pretty_json(resp.body)
      is_json = pretty_lines ~= nil
    end
    vim.list_extend(lines, pretty_lines or body_lines(resp.body))
  end

  return lines,
    {
      status = resp.status,
      body_start = body_start,
      is_json = is_json,
      duration_ms = duration_ms,
      bytes = type(resp.body) == "string" and #resp.body or 0,
      shape = shape.of(resp.headers, decoded ~= nil, decoded),
    }
end

---The longest body that goes into curl's config. Older curl versions read at most 100 KiB per line of it, and
---escaping can double a body: up to this size it fits whatever the version and the content.
local CONFIG_BODY_MAX = 48 * 1024

---Whether curl's config can carry `body`. It cannot hold a NUL byte, and Windows ends it at a Ctrl-Z.
---@internal
---@param body string
---@return boolean
local function fits_config(body)
  return #body <= CONFIG_BODY_MAX
    and not body:find("%z")
    and not (is_windows() and body:find("\26", 1, true) ~= nil)
end

---Windows hands curl its command line in the ANSI code page: "€" becomes one byte of it and "日" a "?", so the request
---goes to another address than the one written. Everything but the host is therefore percent-encoded, as a browser
---does it; the host stays, curl turns it into its ASCII form itself.
---@internal
---@param url string
---@return string
local function ascii_url(url)
  if not is_windows() or not url:find("[\128-\255]") then
    return url
  end
  local function encode(text)
    return (text:gsub("[\128-\255]", function(c)
      return ("%%%02X"):format(c:byte())
    end))
  end
  local scheme = url:match("^%a[%w+.%-]*://") or ""
  local authority, rest = url:sub(#scheme + 1):match("^([^/?#]*)(.*)$")
  local userinfo, host = authority:match("^(.*@)(.*)$")
  return scheme .. encode(userinfo or "") .. (host or authority) .. encode(rest)
end

---The headers for curl's command line, and those for its config on stdin: on Windows a value that is not ASCII
---would be changed on the command line (see `ascii_url`), the config keeps its bytes.
---@internal
---@param headers table<string, string>?
---@return table<string, string> plain
---@return table<string, string> in_config
---@return boolean uses_config  also for a credential header, which `lib.nvim.net.curl` puts there itself
local function split_headers(headers)
  local plain, in_config, uses_config = {}, {}, false
  for name, value in pairs(headers or {}) do
    if is_windows() and value:find("[\128-\255]") then
      in_config[name] = value
      uses_config = true
    else
      plain[name] = value
      uses_config = uses_config or curl.is_secret_header(name)
    end
  end
  return plain, in_config, uses_config
end

---How `body` reaches curl. A request body is data, never an argument: a command line ends at the first
---NUL byte (a binary upload was cut off), a leading "@" means "read this file" to curl (a body could make
---it send a local file), a long one does not start the process, and every other process on the machine can
---read it. So it goes through stdin. With a header that goes there too (`split_headers`) stdin carries curl's
---config, and the body is a line of it (`lib.nvim.net.curl`); one the config cannot carry (`fits_config`) goes
---through a temporary file, in Neovim's own temp directory (private to the user).
---@internal
---@param uses_config boolean  stdin carries curl's config
---@param body string?
---@return table opts Fields to merge into the `fetch_raw` options
---@return string? temp_path File to delete once curl is done
---@return string? err
local function body_options(uses_config, body)
  if not body then
    return {}
  end
  if not uses_config or fits_config(body) then
    return { body = body, body_stdin = true }
  end
  local path = vim.fn.tempname()
  local file, open_err = io.open(path, "wb")
  if not file then
    return {}, nil, "could not write the request body: " .. tostring(open_err)
  end
  local written, write_err = file:write(body)
  local closed, close_err = file:close()
  if not (written and closed) then
    os.remove(path)
    return {}, nil, "could not write the request body: " .. tostring(write_err or close_err)
  end
  return { body_file = path }, path
end

---Run `request` without blocking and hand response lines ready for `view.lua` to `cb`,
---or an error string when curl itself failed (unreachable host, timeout): a different
---failure shape from a real-but-unwelcome HTTP status, which is not an error at all, a
---404 is a real answer and is rendered as one. `cb` always runs
---through `vim.schedule` — `lib.nvim.net.curl.fetch_raw`'s own completion
---callback fires in a **fast event context** (verified: a bare
---`nvim_create_buf` call inside it raises `E5560`), so every caller of this
---function would otherwise have to remember to schedule its own callback
---before touching any buffer/window/`vim.notify` API. Guaranteeing that
---here, once, is cheaper than documenting it as a caller's own
---responsibility and hoping nobody forgets.
---
---No cancellation lives here — see `bindings/usrcmds.lua`'s own pending-
---request tracking for what `:RA cancel` actually does and why it is a
---*logical* cancel (the in-flight `curl` process keeps running to
---completion; only its eventual result is discarded) rather than a real
---process kill: `fetch_raw` does not hand back the `vim.SystemObj` a hard
---kill would need, and extending `lib.nvim.net.curl` for that is real,
---separate work in a different repository, not attempted here.
---@param request { method: string, url: string, headers: table<string, string>, body: string? }
---
---`meta.duration_ms` is taken in curl's own completion callback, before the
---hop through `vim.schedule`, so a busy editor loop does not count as
---network time.
---@param cb fun(lines: string[]?, err: string?, meta: RA.Runner.Meta)
function M.run_async(request, cb)
  local start = uv.hrtime()
  ---@param err string
  local function fail(err)
    vim.schedule(function()
      cb(nil, err, { duration_ms = elapsed_ms(start) })
    end)
  end

  -- The URL is a plain argument to curl: one that starts with "-" would be read as an option (`-K<file>`
  -- loads a whole curl config, `-o<file>` writes one).
  if request.url:sub(1, 1) == "-" then
    fail(("not a URL: %q"):format(request.url))
    return
  end

  local plain, in_config, uses_config = split_headers(request.headers)
  local opts, temp_path, body_err = body_options(uses_config, request.body)
  if body_err then
    fail(body_err)
    return
  end
  opts.method = request.method
  opts.headers = plain
  opts.secret_headers = in_config
  -- `-X HEAD` only renames the method: curl then waits for the body the answer announces and fails with
  -- "end of response with N bytes missing". `-I` is what tells it there is none.
  if request.method == "HEAD" and not request.body then
    opts.raw_args = { "-I" }
  end

  -- `fetch_raw` raises when the process cannot be started (no curl, a command line too long): that is a
  -- failed request like any other, not an error inside the caller.
  local started, start_err = pcall(curl.fetch_raw, ascii_url(request.url), opts, function(ok, resp)
    local duration_ms = elapsed_ms(start)
    vim.schedule(function()
      if temp_path then
        os.remove(temp_path)
      end
      if not ok then
        -- `resp` is the error string in this branch too, same contract
        -- `fetch_raw` documents.
        ---@cast resp string
        cb(nil, resp, { duration_ms = duration_ms })
        return
      end
      ---@cast resp Lib.Net.Curl.RawResponse
      local lines, meta = format_response(resp, duration_ms)
      cb(lines, nil, meta)
    end)
  end)
  if not started then
    if temp_path then
      os.remove(temp_path)
    end
    local message = tostring(start_err)
    if message:find("body_stdin cannot be combined", 1, true) then
      message =
        "this lib.nvim is too old to send a body next to a credential header: update lib.nvim"
    end
    fail(message)
  end
end

return M
