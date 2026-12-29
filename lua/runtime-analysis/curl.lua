---@module 'runtime-analysis.curl'
--- curl import/export — `M.parse` turns a pasted
--- `curl` command line (bash-quoted, the shape every API's own docs and
--- every browser's "copy as cURL" already produce) into the same request
--- table `runtime-analysis.parse.parse` returns; `M.format` is the
--- reverse, for sharing a request buffer as a curl command elsewhere.
---
--- **Import is the higher-value half by a lot**, per the roadmap entry's
--- own note, and most of this module is import's real argument parsing —
--- a genuine (if bounded) tokenizer, not string templating. No shared
--- shell-tokenizer exists anywhere in lib.nvim (checked before writing
--- this), so `tokenize` below is this module's own: single-quoted strings
--- (literal, bash semantics — nothing inside is special, not even a
--- backslash), double-quoted strings (`\"`, `\\`, `` \$ ``, `` \` `` are
--- the only recognized escapes, matching bash's own double-quote rules),
--- `$'...'` with bash's ANSI-C escapes (what a browser's "copy as cURL" writes for a body with line
--- breaks), an unquoted backslash escaping exactly the next character, and
--- whitespace as the separator outside any quoting. No `$VAR` expansion,
--- no command substitution — a pasted, static curl command has no
--- business containing either, and if one somehow does, it passes through
--- literally rather than this module pretending to be a shell.
---
--- One other quoting is read: the `^"` of "copy as cURL (cmd)", what a browser offers on Windows
--- (`is_cmd_syntax`, `drop_carets`).

local base64 = require("lib.lua.strings.encoding")

local M = {}

---Bash line-continuation (`\` at end of line) joined into one logical
---line before tokenizing — the shape every multi-header "copy as cURL"
---snippet actually pastes as.
---@internal
---@param cmd string
---@return string
local function join_continuations(cmd)
  return (cmd:gsub("\\[ \t]*\r?\n", " "))
end

local ANSI_ESCAPES = {
  a = "\a",
  b = "\b",
  e = "\27",
  E = "\27",
  f = "\f",
  n = "\n",
  r = "\r",
  t = "\t",
  v = "\v",
  ["\\"] = "\\",
  ["'"] = "'",
  ['"'] = '"',
  ["?"] = "?",
}

---Read one escape of a `$'...'` string, `i` pointing at its backslash.
---@internal
---@param cmd string
---@param i integer
---@return string text
---@return integer next_i
local function ansi_escape(cmd, i)
  local c = cmd:sub(i + 1, i + 1)
  if ANSI_ESCAPES[c] then
    return ANSI_ESCAPES[c], i + 2
  end
  local digits = cmd:match("^x(%x%x?)", i + 1)
  if digits then
    return string.char(tonumber(digits, 16)), i + 2 + #digits
  end
  -- A character beyond U+FFFF is written as a surrogate pair by a browser that works in UTF-16.
  local high, low = cmd:match("^u([dD][89abAB]%x%x)\\u([dD][c-fC-F]%x%x)", i + 1)
  if high then
    local code = (tonumber(high, 16) - 0xD800) * 0x400 + (tonumber(low, 16) - 0xDC00) + 0x10000
    return vim.fn.nr2char(code, true), i + 12
  end
  digits = cmd:match("^u(%x%x?%x?%x?)", i + 1) or cmd:match("^U(%x%x?%x?%x?%x?%x?%x?%x?)", i + 1)
  local code = digits and tonumber(digits, 16)
  -- Beyond the last code point there is no character (and `nr2char` raises): kept as written.
  if code and code <= 0x10FFFF then
    return vim.fn.nr2char(code, true), i + 2 + #digits
  end
  digits = cmd:match("^([0-7][0-7]?[0-7]?)", i + 1)
  if digits then
    return string.char(tonumber(digits, 8) % 256), i + 1 + #digits
  end
  return "\\", i + 1
end

---Whether `cmd` is written for cmd.exe: a browser on Windows offers "copy as cURL (cmd)", with `^"` around every
---argument and `^` at the end of a line. Outside of quotes neither means anything in a POSIX shell.
---@internal
---@param cmd string
---@return boolean
local function is_cmd_syntax(cmd)
  local i, n = 1, #cmd
  while i <= n do
    local c = cmd:sub(i, i)
    local ansi = c == "$" and cmd:sub(i + 1, i + 1) == "'"
    if c == "'" then
      i = cmd:find("'", i + 1, true) or n
    elseif c == '"' or ansi then
      local close = ansi and "'" or c
      i = i + (ansi and 2 or 1)
      while i <= n and cmd:sub(i, i) ~= close do
        i = i + (cmd:sub(i, i) == "\\" and 2 or 1)
      end
    elseif c == "\\" then
      i = i + 1
    elseif c == "^" and (cmd:find("^\r?\n", i + 1) or cmd:find('^%s^"', i - 1)) then
      return true
    end
    i = i + 1
  end
  return false
end

---What cmd.exe makes of its carets: `^x` is `x`, a caret at the end of a line joins the next one (whose first
---character is literal, a line break included: that is how a body carries one). Between plain quotes a caret is
---text. The quotes and `\"` that remain are read by `tokenize` like the ones of a POSIX shell.
---@internal
---@param cmd string
---@return string
local function drop_carets(cmd)
  local out = {}
  local quoted = false
  local i, n = 1, #cmd
  while i <= n do
    local c = cmd:sub(i, i)
    if c == "^" and not quoted then
      local _, line_end = cmd:find("^\r?\n", i + 1)
      i = (line_end or i) + 1
      _, line_end = cmd:find("^\r?\n", i)
      out[#out + 1] = line_end and "\n" or cmd:sub(i, i)
      i = (line_end or i) + 1
    else
      if c == '"' then
        quoted = not quoted
      end
      out[#out + 1] = c
      i = i + 1
    end
  end
  return table.concat(out)
end

---@internal
---@param cmd string
---@return string[]
local function tokenize(cmd)
  local tokens = {}
  local buf = {}
  local has_token = false
  local i, n = 1, #cmd

  local function flush()
    if has_token then
      tokens[#tokens + 1] = table.concat(buf)
      buf = {}
      has_token = false
    end
  end

  while i <= n do
    local c = cmd:sub(i, i)
    if c == "$" and cmd:sub(i + 1, i + 1) == "'" then
      has_token = true
      i = i + 2
      while i <= n do
        local d = cmd:sub(i, i)
        if d == "'" then
          i = i + 1
          break
        elseif d == "\\" and i < n then
          local text
          text, i = ansi_escape(cmd, i)
          buf[#buf + 1] = text
        else
          buf[#buf + 1] = d
          i = i + 1
        end
      end
    elseif c == "'" then
      has_token = true
      local close = cmd:find("'", i + 1, true)
      if not close then
        buf[#buf + 1] = cmd:sub(i + 1)
        i = n + 1
      else
        buf[#buf + 1] = cmd:sub(i + 1, close - 1)
        i = close + 1
      end
    elseif c == '"' then
      has_token = true
      i = i + 1
      while i <= n do
        local d = cmd:sub(i, i)
        if d == '"' then
          i = i + 1
          break
        elseif d == "\\" and i < n and cmd:sub(i + 1, i + 1):find('["\\$`]') then
          buf[#buf + 1] = cmd:sub(i + 1, i + 1)
          i = i + 2
        else
          buf[#buf + 1] = d
          i = i + 1
        end
      end
    elseif c == "\\" and i < n then
      has_token = true
      buf[#buf + 1] = cmd:sub(i + 1, i + 1)
      i = i + 2
    elseif c:match("%s") then
      flush()
      i = i + 1
    else
      has_token = true
      buf[#buf + 1] = c
      i = i + 1
    end
  end
  flush()
  return tokens
end
M._tokenize = tokenize -- test-only

---Flags that consume the following token as a value, and what that value
---means. `"ignore"` is a flag curl itself understands but that has no
---representation in this plugin's request shape (output redirection,
---timeouts, TLS material, ...) — listed explicitly and consumed anyway so
---its value is never mistaken for the URL. Not exhaustive: a *truly*
---unrecognized value-flag is the one real gap this parser has (see the
---fallback branch in `M.parse` below).
---@type table<string, string>
local VALUE_FLAGS = {
  ["-X"] = "method",
  ["--request"] = "method",
  ["-H"] = "header",
  ["--header"] = "header",
  ["-d"] = "data",
  ["--data"] = "data",
  ["--data-raw"] = "data",
  ["--data-binary"] = "data",
  ["--data-ascii"] = "data",
  ["--json"] = "json",
  -- Real curl URL-encodes this value; that step is not replicated here —
  -- an explicit, stated gap rather than a silent wrong answer, since a
  -- common `key=plain-value` case still comes out identical either way.
  ["--data-urlencode"] = "data",
  ["-u"] = "auth",
  ["--user"] = "auth",
  ["-b"] = "cookie",
  ["--cookie"] = "cookie",
  ["-A"] = "user_agent",
  ["--user-agent"] = "user_agent",
  ["-e"] = "referer",
  ["--referer"] = "referer",
  ["--url"] = "url",
  ["-o"] = "ignore",
  ["--output"] = "ignore",
  ["-w"] = "ignore",
  ["--write-out"] = "ignore",
  ["-m"] = "ignore",
  ["--max-time"] = "ignore",
  ["--connect-timeout"] = "ignore",
  ["--retry"] = "ignore",
  ["--cacert"] = "ignore",
  ["--cert"] = "ignore",
  ["--key"] = "ignore",
  ["-c"] = "ignore",
  ["--cookie-jar"] = "ignore",
}

---Flags that take no value at all — recognized so they are never
---mistaken for an unrecognized value-flag whose argument would otherwise
---get consumed. Every one of these is meaningless to a request this
---plugin sends itself (verbosity, redirect-following, TLS verification,
---IP version, ...), so all are simply dropped.
---@type table<string, true>
local BOOL_FLAGS = {}
for _, f in ipairs({
  "-s",
  "--silent",
  "-S",
  "--show-error",
  "-v",
  "--verbose",
  "-k",
  "--insecure",
  "-L",
  "--location",
  "--compressed",
  "-i",
  "--include",
  "-f",
  "--fail",
  "-G",
  "--get",
  "-I",
  "--head",
  "-#",
  "--progress-bar",
  "-4",
  "--ipv4",
  "-6",
  "--ipv6",
  "--http1.1",
  "--http2",
}) do
  BOOL_FLAGS[f] = true
end

---Split a cluster of short flags the way curl reads it: `-sXPUT` is `-s`, then `-X` with the value
---`PUT`. A letter that takes a value takes the rest of the token, or the next token when nothing is
---left. A cluster with a letter this module does not know stays whole.
---@internal
---@param tokens string[]
---@return string[]
local function split_clusters(tokens)
  local out = {}
  local raw_value = false
  for _, tok in ipairs(tokens) do
    local parts
    if not raw_value and tok:find("^%-[^%-].") then
      parts = {}
      for i = 2, #tok do
        local flag = "-" .. tok:sub(i, i)
        if VALUE_FLAGS[flag] then
          parts[#parts + 1] = flag
          if i < #tok then
            parts[#parts + 1] = tok:sub(i + 1)
          end
          break
        elseif BOOL_FLAGS[flag] then
          parts[#parts + 1] = flag
        else
          parts = nil
          break
        end
      end
    end
    if parts then
      vim.list_extend(out, parts)
      raw_value = VALUE_FLAGS[parts[#parts]] ~= nil
    else
      out[#out + 1] = tok
      raw_value = not raw_value and VALUE_FLAGS[tok] ~= nil
    end
  end
  return out
end

---Parse a pasted `curl` command line into the same request shape
---`runtime-analysis.parse.parse` returns.
---@param cmd string
---@return { method: string, url: string, headers: table<string, string>, body: string?, body_from: string? }? request
---`body_from` is the file real curl would read (part of) the body from (`-d @file`): this parser reads no
---file, the body then holds the text `@file` as written, and the caller has to say so.
---@return string? err
function M.parse(cmd)
  local tokens = tokenize(is_cmd_syntax(cmd) and drop_carets(cmd) or join_continuations(cmd))

  -- A leading `curl`/`curl.exe` token is dropped; a paste that already
  -- omits it (everything copied *after* `curl `) works identically either
  -- way — this module never requires either shape specifically.
  if tokens[1] and (tokens[1] == "curl" or tokens[1]:lower() == "curl.exe") then
    table.remove(tokens, 1)
  end

  if #tokens == 0 then
    return nil, "empty curl command"
  end
  tokens = split_clusters(tokens)

  local url
  local method
  local headers = {}
  local data_parts = {}
  local body_from
  local is_json = false
  local as_query, head = false, false

  local i = 1
  while i <= #tokens do
    local tok = tokens[i]
    local kind = VALUE_FLAGS[tok]
    if kind then
      local value = tokens[i + 1]
      if value == nil then
        return nil, ("%s expects a value"):format(tok)
      end
      if kind == "method" then
        method = value:upper()
      elseif kind == "header" then
        local name, hval = value:match("^([^:]+):%s*(.*)$")
        if name then
          headers[vim.trim(name)] = hval
        end
      elseif kind == "data" or kind == "json" then
        if tok ~= "--data-raw" and tok ~= "--data-urlencode" then
          body_from = body_from or value:match("^@(.+)$")
        end
        if kind == "json" then
          is_json = true
          -- curl joins data with "&", but a `--json` value directly to what is there.
          if #data_parts > 0 then
            value = table.remove(data_parts) .. value
          end
        end
        data_parts[#data_parts + 1] = value
      elseif kind == "auth" then
        headers["Authorization"] = "Basic " .. base64.base64_encode(value)
      elseif kind == "cookie" then
        headers["Cookie"] = value
      elseif kind == "user_agent" then
        headers["User-Agent"] = value
      elseif kind == "referer" then
        headers["Referer"] = value
      elseif kind == "url" then
        url = value
      end
      -- "ignore": consumed, nothing recorded.
      i = i + 2
    elseif BOOL_FLAGS[tok] then
      as_query = as_query or tok == "-G" or tok == "--get"
      head = head or tok == "-I" or tok == "--head"
      i = i + 1
    elseif tok:sub(1, 1) == "-" then
      -- An unrecognized flag: treated as boolean, the safer of two wrong
      -- guesses. Swallowing the next token as this flag's own value risks
      -- eating the real URL if the guess is wrong; leaving it instead
      -- means it is picked up as a stray positional on the next
      -- iteration — visible (a garbled request) rather than a silently
      -- lost URL.
      i = i + 1
    else
      if not url then
        url = tok
      end
      i = i + 1
    end
  end

  if not url then
    return nil, "no URL found in the curl command"
  end

  -- `--json` also sets these two, unless the command names its own.
  if is_json then
    local own = {}
    for name in pairs(headers) do
      own[name:lower()] = true
    end
    for _, name in ipairs({ "Content-Type", "Accept" }) do
      if not own[name:lower()] then
        headers[name] = "application/json"
      end
    end
  end

  if head then
    method = method or "HEAD"
  end

  local body
  if #data_parts > 0 and as_query then
    url = url .. (url:find("?", 1, true) and "&" or "?") .. table.concat(data_parts, "&")
  elseif #data_parts > 0 then
    body = table.concat(data_parts, "&")
    if not method then
      -- curl's own default: any -d/--data implies POST unless -X said
      -- otherwise, and that default is replicated here rather than left
      -- for the reader to notice the buffer says GET with a body.
      method = "POST"
    end
  end

  return {
    method = method or "GET",
    url = url,
    headers = headers,
    body = body,
    body_from = body_from,
  },
    nil
end

---POSIX single-quote escaping: close the quote, emit a literal escaped
---quote, reopen — the portable way to embed an arbitrary string in a
---single-quoted shell token. Deliberately not `vim.fn.shellescape`, which
---escapes for Neovim's own `&shell` (cmd.exe/PowerShell syntax on
---Windows) — wrong here, since a curl command is bash/POSIX syntax
---regardless of which OS this plugin happens to run on, and `M.format`'s
---whole point is producing something safe to paste into any real shell or
---share verbatim in a doc.
---@internal
local shq = require("lib.nvim.cross.shell_quote.single")

---@internal
---@param headers table<string, string>
---@return string?
local function content_type_of(headers)
  for name, value in pairs(headers or {}) do
    if name:lower() == "content-type" then
      return value
    end
  end
  return nil
end

---The reverse of `M.parse`: a request table back into a runnable,
---shareable `curl` command line, multi-line for readability (the same
---shape a browser's own "copy as cURL" produces). **Never resolves
---`{{var}}` placeholders** — `bindings/usrcmds.lua` hands this the raw,
---unresolved request for exactly the reason `runtime-analysis.env`'s own
---doc-comment states its trap: a `{{token}}` must render as `{{token}}`
---everywhere a request is shown or shared, and export is exactly that, no
---different from request history or the "sending ..." placeholder.
---
---A multipart/form-data body is never emitted as
---`--data-raw`: a file reference's real bytes are not safe, shareable
---shell text, and `runtime-analysis.multipart.to_curl_flags` already
---turns each part into curl's own `-F "field=@path"` shape instead, which
---reads the file itself when the command actually runs rather than
---inlining it now. A malformed multipart body (no `boundary=`) falls back
---to `--data-raw` with the literal, unresolved text — a degraded but
---accurate export beats silently dropping the body.
---@param request { method: string, url: string, headers: table<string, string>, body: string?, auth_shorthand: boolean? }
---@return string
function M.format(request)
  local parts = { "curl " .. shq(request.url) }

  if request.method == "HEAD" and not request.body then
    -- `-X HEAD` would make curl wait for the body the answer announces.
    parts[#parts + 1] = "--head"
  elseif request.method and request.method ~= "GET" then
    parts[#parts + 1] = "-X " .. request.method
  end

  local content_type = content_type_of(request.headers)
  local flags, literal
  if content_type and request.body then
    local multipart = require("runtime-analysis.multipart")
    if multipart.is_multipart(request.headers) then
      local _
      flags, _, literal = multipart.to_curl_flags(request.body, content_type)
    end
  end

  local names = vim.tbl_keys(request.headers or {})
  table.sort(names)
  -- A templated `Auth: Basic user:pass` is still unencoded here; `-u` is curl's own way to say that.
  local credentials = request.auth_shorthand
    and (request.headers.Authorization or ""):match("^[Bb][Aa][Ss][Ii][Cc]%s+(.*:.*)$")
  if credentials then
    parts[#parts + 1] = "-u " .. shq(credentials)
    names = vim.tbl_filter(function(name)
      return name ~= "Authorization"
    end, names)
  end
  for _, name in ipairs(names) do
    -- With `-F`, curl writes the Content-Type itself, with the boundary it really uses.
    if not (flags and name:lower() == "content-type") then
      parts[#parts + 1] = ("-H %s"):format(shq(name .. ": " .. request.headers[name]))
    end
  end

  if flags then
    for i, flag in ipairs(flags) do
      parts[#parts + 1] = (literal and literal[i] and "--form-string " or "-F ") .. shq(flag)
    end
  elseif request.body then
    parts[#parts + 1] = "--data-raw " .. shq(request.body)
  end

  return table.concat(parts, " \\\n  ")
end

return M
