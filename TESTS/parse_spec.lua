-- Test code: when something here comes back nil -- a `pcall(require, ...)`,
-- a fixture read, a uv handle -- this file must crash and name it. The nil
-- guards LuaLS asks for below would hide the very failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/parse_spec.lua — runtime-analysis.parse
--
-- Pure logic, no I/O: every case here is a plain buffer-lines array in,
-- a request table (or an error) out.

return function(H)
  local eq, ok = H.eq, H.ok
  local parse = require("runtime-analysis.parse")

  -- The common case: method, url, headers, a blank line, a body.
  do
    local req = parse.parse({
      "POST https://api.example.com/users",
      "Content-Type: application/json",
      "Authorization: Bearer abc123",
      "",
      '{"name":"Alice"}',
    })
    eq(req.method, "POST", "parse: method read from the request line")
    eq(req.url, "https://api.example.com/users", "parse: url read from the request line")
    eq(req.headers["Content-Type"], "application/json", "parse: a header parsed")
    eq(req.headers["Authorization"], "Bearer abc123", "parse: ... and another")
    eq(req.body, '{"name":"Alice"}', "parse: body is everything after the blank line, verbatim")
  end

  -- No headers, no body: just a request line.
  do
    local req = parse.parse({ "GET https://example.com/" })
    eq(req.method, "GET", "parse: bare request line, method")
    eq(req.url, "https://example.com/", "parse: bare request line, url")
    eq(next(req.headers), nil, "parse: no headers at all is an empty table, not nil")
    eq(req.body, nil, "parse: no blank line at all means no body")
  end

  -- A blank line present, but nothing meaningful after it: still no body —
  -- trailing whitespace-only lines are not a body any more than an absent
  -- blank line is.
  do
    local req = parse.parse({ "GET https://x", "", "", "  " })
    eq(req.body, nil, "parse: whitespace-only trailer is not a body")
  end

  -- Leading blank lines before the request line are tolerated — the first
  -- non-blank line is what counts, not strictly the first line.
  do
    local req = parse.parse({ "", "  ", "GET https://x" })
    eq(req.method, "GET", "parse: leading blank lines are skipped")
  end

  -- Error paths: each must report `nil` plus a real, specific message —
  -- never a crash, never a silently wrong guess.
  do
    local req, err = parse.parse({ "", "  ", "" })
    eq(req, nil, "parse: an all-blank buffer has no request")
    ok(err:match("empty buffer") ~= nil, "parse: ... and says so specifically")
  end

  do
    local req, err = parse.parse({ "this is not a request line" })
    eq(req, nil, "parse: a first line with no METHOD url shape is rejected")
    ok(err:match("METHOD url") ~= nil, "parse: ... with a message naming the expected shape")
  end

  do
    local req, err = parse.parse({ "GET https://x", "not-a-header-line" })
    eq(req, nil, "parse: a header line with no colon is rejected")
    ok(err:match("header line") ~= nil, "parse: ... with a message naming which line")
  end

  -- Lowercase method: rejected rather than silently uppercased — a typo in
  -- the method is worth surfacing, not guessing past.
  do
    local req, err = parse.parse({ "get https://x" })
    eq(req, nil, "parse: a lowercase method does not match — only %u is accepted")
    ok(err ~= nil, "parse: ... and reports why")
  end

  -- The `Auth:` shorthand.
  do
    local req = parse.parse({ "GET https://x", "Auth: Bearer abc123" })
    eq(
      req.headers["Authorization"],
      "Bearer abc123",
      "parse: Auth: Bearer passes through verbatim as Authorization"
    )
    eq(req.headers["Auth"], nil, "parse: ... and Auth itself is not left as a header")
  end

  do
    local req = parse.parse({ "GET https://x", "Auth: Basic alice:s3cret" })
    eq(
      req.headers["Authorization"],
      "Basic " .. require("lib.lua.strings.encoding").base64_encode("alice:s3cret"),
      "parse: Auth: Basic user:pass is base64-encoded into Authorization"
    )
  end

  do
    -- No colon in the value: assumed already base64-encoded, passed through.
    local req = parse.parse({ "GET https://x", "Auth: Basic YWxpY2U6czNjcmV0" })
    eq(
      req.headers["Authorization"],
      "Basic YWxpY2U6czNjcmV0",
      "parse: Auth: Basic with no colon passes through unencoded"
    )
  end

  do
    -- An unrecognized scheme: passed through as the Authorization value,
    -- not rejected — a generic fallback, not an error.
    local req = parse.parse({ "GET https://x", "Auth: Digest username=alice" })
    eq(
      req.headers["Authorization"],
      "Digest username=alice",
      "parse: an unrecognized Auth scheme still passes through, unmodified"
    )
  end

  do
    -- A literal Authorization header still works exactly as before —
    -- the shorthand only intercepts the Auth: name, not Authorization:.
    local req = parse.parse({ "GET https://x", "Authorization: Bearer already-full" })
    eq(
      req.headers["Authorization"],
      "Bearer already-full",
      "parse: a literal Authorization header is untouched by the shorthand"
    )
  end

  -- `###`-separated multi-request buffers.
  do
    -- No `###` at all: one block, the whole buffer — unchanged behavior
    -- from before this existed.
    local lines = { "GET https://a", "", "body a" }
    local blocks = parse.split(lines)
    eq(#blocks, 1, "split: no ### at all is one block")
    eq(blocks[1].first, 1, "split: ... covering line 1")
    eq(blocks[1].last, 3, "split: ... through the last line")
    eq(
      table.concat(blocks[1].lines, "|"),
      table.concat(lines, "|"),
      "split: ... the whole buffer verbatim"
    )
  end

  do
    -- Two requests, ### between them.
    local lines =
      { "GET https://a", "", "### ", "POST https://b", "Content-Type: text/plain", "", "body b" }
    local blocks = parse.split(lines)
    eq(#blocks, 2, "split: two ###-separated blocks")
    eq(blocks[1].first, 1, "split: block 1 starts at line 1")
    eq(blocks[1].last, 2, "split: block 1 ends right before the ### line")
    eq(table.concat(blocks[1].lines, "|"), "GET https://a|", "split: block 1's own lines")
    eq(blocks[2].first, 4, "split: block 2 starts right after the ### line")
    eq(blocks[2].last, 7, "split: block 2 runs to the end")

    local req1 = parse.parse(blocks[1].lines)
    eq(req1.method, "GET", "split: block 1 parses as its own request")
    local req2 = parse.parse(blocks[2].lines)
    eq(req2.method, "POST", "split: block 2 parses as a separate request")
    eq(req2.body, "body b", "split: block 2's body is its own, not block 1's")
  end

  do
    -- A leading ### before the very first request: still excluded from
    -- the block that follows it, the same rule every separator gets.
    local lines = { "###", "GET https://a" }
    local blocks = parse.split(lines)
    eq(#blocks, 1, "split: a leading ### produces one block, not an empty one plus a real one")
    eq(blocks[1].lines[1], "GET https://a", "split: ... and the ### itself is excluded from it")
  end

  do
    -- block_at: cursor inside each block resolves to that block.
    local lines = { "GET https://a", "", "###", "POST https://b", "", "body" }
    local blocks = parse.split(lines)
    eq(parse.block_at(blocks, 1).first, 1, "block_at: cursor on block 1's first line")
    eq(parse.block_at(blocks, 2).first, 1, "block_at: cursor anywhere else inside block 1")
    eq(parse.block_at(blocks, 4).first, 4, "block_at: cursor inside block 2")
    eq(parse.block_at(blocks, 6).first, 4, "block_at: cursor on block 2's last line")
  end

  do
    -- block_at: cursor exactly on a ### separator resolves to the block
    -- above it, not the one below — "still the request you were editing".
    local lines = { "GET https://a", "###", "POST https://b" }
    local blocks = parse.split(lines)
    eq(
      parse.block_at(blocks, 2).first,
      1,
      "block_at: cursor on the ### line itself favors the block above it"
    )
  end

  -- `.rest` ftdetect. `*.http` already resolves to
  -- filetype `http` in stock Neovim with no plugin at all — verified
  -- separately, not re-asserted here, since nothing in this repo could
  -- meaningfully break that. `ftdetect/runtime-analysis.lua` is a plain
  -- script, not a `require`-able module (Neovim's own convention for the
  -- whole `ftdetect/` directory), so it is `dofile`d directly rather than
  -- `require`d.
  do
    local dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
    -- One level up, not two: this suite sits at the repository root
    -- (`TESTS/`), not under `docs/`, where it used to.
    dofile(dir .. "../ftdetect/runtime-analysis.lua")
    eq(
      vim.filetype.match({ filename = "requests.rest" }),
      "http",
      "ftdetect: *.rest resolves to filetype http"
    )
  end

  -- `Auth: Basic` with placeholders is encoded after they are resolved, not before: base64 of
  -- "{{user}}:{{pw}}" holds no placeholder any more and was sent as the credential.
  do
    local env = require("runtime-analysis.env")
    local curl = require("runtime-analysis.curl")
    local base64 = require("lib.lua.strings.encoding")
    local root = H.tmpfile("")
    vim.fn.mkdir(root, "p")
    vim.fn.writefile(
      { '{"dev":{"user":"ann","pw":"s3cret","pair":"bo:x"}}' },
      root .. "/http-client.env.json"
    )
    env._reset_for_test()
    env.set_current("dev", { root = root })
    local function sent(header)
      local req = parse.parse({ "GET http://x", header })
      return env.resolve(req, { root = root }).headers.Authorization, req
    end
    local value, raw = sent("Auth: Basic {{user}}:{{pw}}")
    eq(value, "Basic " .. base64.base64_encode("ann:s3cret"), "auth: two placeholders, then base64")
    eq(
      sent("Auth: Basic ann:{{pw}}"),
      "Basic " .. base64.base64_encode("ann:s3cret"),
      "auth: one of them"
    )
    eq(
      sent("Auth: Basic {{pair}}"),
      "Basic " .. base64.base64_encode("bo:x"),
      "auth: user:pass in one"
    )
    local cmd = curl.format(raw)
    ok(
      cmd:find("-u '{{user}}:{{pw}}'", 1, true),
      "auth: export keeps the placeholders as curl's -u"
    )
    ok(not cmd:find("Authorization", 1, true), "auth: and no second, unencoded header")
    env._reset_for_test()
    vim.fn.delete(root, "rf")
  end

  -- A header name is an HTTP token: `_`, `.` and the other token characters are legal.
  do
    local req = parse.parse({ "GET http://x", "X_Api_Key: 1", "x.trace~id: 2" })
    eq(req and req.headers["X_Api_Key"], "1", "header: an underscore is a legal name")
    eq(req and req.headers["x.trace~id"], "2", "header: so are the other token characters")
    eq(parse.parse({ "GET http://x", "not a header: 1" }), nil, "header: a space is still refused")
  end

  -- Braces that are no placeholder do not postpone the encoding: nothing would ever encode it later.
  do
    local req = parse.parse({ "GET http://x", "Auth: Basic ann:p{{w" })
    eq(
      req.headers.Authorization,
      "Basic " .. require("lib.lua.strings.encoding").base64_encode("ann:p{{w"),
      "auth: literal braces are encoded at once"
    )
  end

  -- "#" is a legal header character, but at the start of a line it is a comment: a commented-out
  -- credential must not be sent under another name.
  do
    local req, err = parse.parse({ "GET http://x", "#Authorization: Bearer s3cret" })
    eq(req, nil, "header: a commented-out header is not a header")
    ok(err and err:find("malformed header line 2", 1, true), "header: and the line is named")
  end
end
