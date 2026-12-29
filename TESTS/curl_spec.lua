-- TESTS/curl_spec.lua — runtime-analysis.curl
--
-- Pure logic, no I/O: a pasted curl command line in, a request table (or
-- an error) out — and the reverse, `M.format`.

return function(H)
  local eq, ok = H.eq, H.ok
  local curl = require("runtime-analysis.curl")

  -- Tokenizer: single quotes are literal (bash semantics — nothing inside
  -- is special), double quotes recognize \" and \\ only, an unquoted
  -- backslash escapes exactly the next character, and adjacent
  -- quoted/unquoted segments with no space between them join into one
  -- token.
  do
    local toks = curl._tokenize([['a b' "c\"d" e\ f g'h'i]])
    eq(#toks, 4, "tokenize: four tokens")
    eq(toks[1], "a b", "tokenize: single-quoted content is literal, spaces included")
    eq(toks[2], 'c"d', 'tokenize: \\" inside double quotes is an escaped quote')
    eq(toks[3], "e f", "tokenize: an unquoted backslash escapes the next char (a space)")
    eq(toks[4], "ghi", "tokenize: adjacent unquoted/quoted segments join into one token")
  end

  -- The common case: a browser's real "copy as cURL", multi-line with
  -- bash line continuations.
  do
    local request, err = curl.parse([[
curl 'https://api.example.com/users' \
  -H 'Content-Type: application/json' \
  -H 'Authorization: Bearer abc123' \
  --data-raw '{"name":"Alice"}'
]])
    eq(err, nil, "parse: no error on a real multi-line copy-as-cURL snippet")
    assert(request, "parse: succeeds on a real multi-line copy-as-cURL snippet")
    eq(request.url, "https://api.example.com/users", "parse: url")
    eq(
      request.method,
      "POST",
      "parse: method defaults to POST once --data-raw is present, curl's own default"
    )
    eq(request.headers["Content-Type"], "application/json", "parse: a header")
    eq(request.headers["Authorization"], "Bearer abc123", "parse: another header")
    eq(request.body, '{"name":"Alice"}', "parse: body from --data-raw")
  end

  -- A bare GET, no data at all: method defaults to GET, not POST.
  do
    local request = assert(curl.parse("curl https://example.com/x"))
    eq(request.method, "GET", "parse: no data at all — method defaults to GET")
    eq(request.url, "https://example.com/x", "parse: url with no quoting needed")
    eq(request.body, nil, "parse: no body")
  end

  -- -X explicitly overrides the data-implies-POST default.
  do
    local request = assert(curl.parse("curl -X PUT 'https://x' -d 'a=1'"))
    eq(request.method, "PUT", "parse: explicit -X wins over the data-implies-POST default")
    eq(request.body, "a=1", "parse: body from -d")
  end

  -- Repeated -d/--data segments join with & — real curl's own behavior.
  do
    local request = assert(curl.parse("curl 'https://x' -d 'a=1' -d 'b=2'"))
    eq(request.body, "a=1&b=2", "parse: repeated -d segments join with &")
  end

  -- -u/--user becomes a real Authorization: Basic header, base64-encoded —
  -- the same value-add parse.lua's own Auth: shorthand already provides,
  -- just arriving from a different source.
  do
    local request = assert(curl.parse("curl 'https://x' -u 'alice:s3cret'"))
    local base64 = require("lib.lua.strings.encoding")
    eq(
      request.headers.Authorization,
      "Basic " .. base64.base64_encode("alice:s3cret"),
      "parse: -u becomes a base64-encoded Authorization header"
    )
  end

  -- A flag curl itself understands but this plugin has no use for (-o, a
  -- value-flag) is consumed along with its value, not left to be
  -- misread as the URL.
  do
    local request, err = curl.parse("curl -o out.json 'https://x' -s -L")
    eq(err, nil, "parse: no error with an ignored value-flag and boolean flags present")
    assert(request, "parse: succeeds with -o/-s/-L present")
    eq(request.url, "https://x", "parse: -o's own value never becomes the url")
  end

  -- No URL at all: a real error, not a request with an empty url.
  do
    local request, err = curl.parse("curl -H 'X: 1'")
    eq(request, nil, "parse: nil result when no URL is present at all")
    ok(err ~= nil, "parse: a real error string, not a silent nil-nil")
  end

  -- format: the reverse. GET omits -X; a body uses --data-raw; headers
  -- come out sorted (deterministic output, not insertion-order-dependent).
  do
    local cmd = curl.format({
      method = "GET",
      url = "https://api.example.com/x",
      headers = { B = "2", A = "1" },
    })
    ok(not cmd:find("-X ", 1, true), "format: GET omits -X entirely")
    local a_pos = cmd:find("-H 'A: 1'", 1, true)
    local b_pos = cmd:find("-H 'B: 2'", 1, true)
    ok(a_pos and b_pos and a_pos < b_pos, "format: headers are sorted by name")
  end

  -- format: a value containing a single quote is escaped with the
  -- standard POSIX '\'' trick, not left to break the shell it's pasted
  -- into.
  do
    local cmd = curl.format({
      method = "POST",
      url = "https://x",
      headers = {},
      body = "it's a test",
    })
    ok(
      cmd:find("it'\\''s a test", 1, true) ~= nil,
      "format: embedded single quote is shell-escaped"
    )
  end

  -- Round-trip: parse -> format -> parse again yields the same request —
  -- the correct test that format's own output is itself valid curl syntax
  -- this module's own tokenizer can read back.
  do
    local original = assert(
      curl.parse(
        [[curl 'https://api.example.com/users' -X POST -H 'Content-Type: application/json' -H 'X-Trace: a b' --data-raw '{"n":1}']]
      )
    )
    local roundtripped = assert(curl.parse(curl.format(original)))
    eq(roundtripped.method, original.method, "round-trip: method survives")
    eq(roundtripped.url, original.url, "round-trip: url survives")
    eq(roundtripped.body, original.body, "round-trip: body survives")
    eq(
      roundtripped.headers["Content-Type"],
      original.headers["Content-Type"],
      "round-trip: a header survives"
    )
    eq(
      roundtripped.headers["X-Trace"],
      original.headers["X-Trace"],
      "round-trip: a header with an embedded space survives"
    )
  end

  -- format: a multipart/form-data request emits real -F flags, one per
  -- part, never --data-raw -- A file part's own
  -- bytes are never inlined into the shell text, only the field name and
  -- path curl's own -F "field=@path" needs to read the file itself.
  do
    local boundary = "----WebKitFormBoundary7MA4YWxkTrZu0gW"
    local body = table.concat({
      "--" .. boundary,
      'Content-Disposition: form-data; name="text"',
      "",
      "title",
      "--" .. boundary,
      'Content-Disposition: form-data; name="image"; filename="1.png"',
      "Content-Type: image/png",
      "",
      "< ./1.png",
      "--" .. boundary .. "--",
    }, "\n")
    local cmd = curl.format({
      method = "POST",
      url = "https://api.example.com/upload",
      headers = { ["Content-Type"] = "multipart/form-data; boundary=" .. boundary },
      body = body,
    })
    ok(not cmd:find("--data-raw", 1, true), "format: multipart never uses --data-raw")
    ok(cmd:find("-F 'text=title'", 1, true) ~= nil, "format: a literal field becomes -F")
    ok(
      cmd:find("-F 'image=@./1.png;filename=1.png;type=image/png'", 1, true) ~= nil,
      "format: a file reference becomes -F with the path kept exactly as written"
    )
  end

  -- format: a malformed multipart body (no boundary= in Content-Type)
  -- degrades to --data-raw with the literal text -- an explicit fallback,
  -- not a dropped body.
  do
    local cmd = curl.format({
      method = "POST",
      url = "https://x",
      headers = { ["Content-Type"] = "multipart/form-data" },
      body = "whatever was typed",
    })
    ok(
      cmd:find("--data-raw 'whatever was typed'", 1, true) ~= nil,
      "format: no boundary= falls back to --data-raw rather than dropping the body"
    )
  end

  -- Export of a multipart request: curl writes its own Content-Type (with its own boundary), and a
  -- literal field starting with "@" or "<" must not make it read a local file.
  do
    local cmd = curl.format({
      method = "POST",
      url = "http://x",
      headers = { ["Content-Type"] = "multipart/form-data; boundary=B", ["X-A"] = "1" },
      body = table.concat({
        "--B",
        'Content-Disposition: form-data; name="a"',
        "",
        "@secret",
        "--B",
        'Content-Disposition: form-data; name="b"',
        "",
        "<tag/>",
        "--B",
        'Content-Disposition: form-data; name="f"',
        "",
        "< ./file.bin",
        "--B--",
      }, "\n"),
    })
    ok(not cmd:find("boundary=B", 1, true), "export: no stale boundary header next to -F")
    ok(cmd:find("-H 'X-A: 1'", 1, true), "export: other headers stay")
    ok(cmd:find("--form-string 'a=@secret'", 1, true), "export: a literal @ is a form string")
    ok(cmd:find("--form-string 'b=<tag/>'", 1, true), "export: and a literal <")
    ok(cmd:find("-F 'f=@./file.bin'", 1, true), "export: a file reference stays -F")
  end

  -- A short flag's value may be written against its letter, also at the end of a cluster.
  do
    local req = curl.parse("curl -XDELETE -H'X-A: 1' -d'k=v' http://x")
    eq(req.method, "DELETE", "import: -XDELETE is the method")
    eq(req.headers["X-A"], "1", "import: an attached -H")
    eq(req.body, "k=v", "import: an attached -d")
    eq(curl.parse("curl -sSLXPUT http://x").method, "PUT", "import: at the end of a cluster")
    eq(curl.parse("curl -sX PUT http://x").method, "PUT", "import: value in the next token")
    eq(curl.parse("curl -sX PUT http://x").url, "http://x", "import: and it is not the url")
  end

  -- -G and -I mean what they mean to curl, and an exported HEAD must not wait for a body.
  do
    local get = curl.parse("curl -G -d a=1 -d b=2 http://x/s")
    eq(get.method, "GET", "import: -G stays a GET")
    eq(get.url, "http://x/s?a=1&b=2", "import: -G puts the data on the url")
    eq(get.body, nil, "import: -G leaves no body")
    eq(
      curl.parse("curl --get -d c=3 'http://x/s?a=1'").url,
      "http://x/s?a=1&c=3",
      "import: appends"
    )
    eq(curl.parse("curl -I http://x").method, "HEAD", "import: -I is HEAD")
    eq(curl.parse("curl -sI http://x").method, "HEAD", "import: -I in a cluster")
    eq(curl.parse("curl --head http://x").method, "HEAD", "import: --head too")
    local out = curl.format({ method = "HEAD", url = "http://x", headers = {} })
    ok(out:find("--head", 1, true), "export: HEAD is --head")
    ok(not out:find("-X HEAD", 1, true), "export: not -X HEAD")
  end

  -- "Copy as cURL" writes a body with line breaks or quotes as bash's $'...'.
  do
    local req = curl.parse(
      [==[curl http://x -H $'X-B: it\'s' --data-raw $'{\n\t"a": "x\\y \u00e9 \x41"\r\n}' -H 'X-A: 1']==]
    )
    eq(req.body, '{\n\t"a": "x\\y é A"\r\n}', "import: $'...' is unescaped")
    eq(req.headers["X-B"], "it's", "import: an escaped quote does not end the string")
    eq(req.headers["X-A"], "1", "import: and what follows is still read")
  end

  -- `--json` is data plus two headers; unknown, its value became the url.
  do
    local req = curl.parse([[curl --json '{"a":1}' http://x]])
    eq(req.url, "http://x", "import: --json's value is not the url")
    eq(req.method, "POST", "import: --json posts")
    eq(req.body, '{"a":1}', "import: --json is the body")
    eq(req.headers["Content-Type"], "application/json", "import: --json sets the content type")
    eq(req.headers["Accept"], "application/json", "import: --json sets Accept")
    local own = curl.parse([[curl -H 'content-type: text/x' --json '{}' http://x]])
    eq(own.headers["content-type"], "text/x", "import: an own header wins")
    eq(own.headers["Content-Type"], nil, "import: and is not doubled")
  end

  -- What `-F` would read as something else than text is not written as plain `-F` text.
  do
    local function export(head, content)
      local body = { "--B", 'Content-Disposition: form-data; name="a"' .. head[1], head[2] or "" }
      if head[2] then
        body[#body + 1] = ""
      end
      vim.list_extend(body, { content, "--B--" })
      return curl.format({
        method = "POST",
        url = "http://x",
        headers = { ["Content-Type"] = "multipart/form-data; boundary=B" },
        body = table.concat(body, "\n"),
      })
    end
    for _, text in ipairs({ "x;type=text/html", "one;two", '"q" r', "(open", " lead" }) do
      local cmd = export({ "" }, text)
      ok(cmd:find("--form-string 'a=" .. text .. "'", 1, true), "export: literal text: " .. text)
    end
    ok(export({ "" }, "plain"):find("-F 'a=plain'", 1, true), "export: plain text stays -F")
    ok(
      export({ "", "Content-Type: application/json" }, '{"k":"a;b\\n"}'):find(
        [[-F 'a="{\"k\":\"a;b\\n\"}";type=application/json']],
        1,
        true
      ),
      "export: a typed text part keeps its type"
    )
    ok(
      export({ '; filename="n;1.txt"' }, "< ./x;y,z.txt"):find(
        [[-F 'a=@"./x;y,z.txt";filename="n;1.txt"']],
        1,
        true
      ),
      "export: a path or file name with a separator is quoted"
    )
  end

  -- `--json` values are joined directly, not with "&".
  do
    eq(
      curl.parse([[curl --json '{"a":' --json '1}' http://x]]).body,
      '{"a":1}',
      "import: --json twice"
    )
    eq(curl.parse("curl -d a=1 -d b=2 http://x").body, "a=1&b=2", "import: -d still takes &")
  end

  -- `-d @file` names a file this parser does not read: said, not silently sent as "@file".
  do
    eq(curl.parse("curl -d @b.json http://x").body_from, "b.json", "import: -d @file is reported")
    eq(curl.parse("curl --json @b.json http://x").body_from, "b.json", "import: --json @file too")
    eq(curl.parse("curl --data-raw @b http://x").body_from, nil, "import: --data-raw is literal")
    eq(curl.parse("curl -d a=1 http://x").body_from, nil, "import: ordinary data is not a file")
  end

  -- `$'...'` beyond the basic plane, and an escape that names no character.
  do
    local body = curl.parse([==[curl http://x --data-raw $'\ud83d\ude00 \U0001F600']==]).body
    eq(body, "😀 😀", "import: a surrogate pair is one character")
    local good, req = pcall(curl.parse, [==[curl http://x --data-raw $'a\UFFFFFFFFb']==])
    ok(good and req.body == "a\\UFFFFFFFFb", "import: an impossible code point stays as written")
  end

  -- "Copy as cURL (cmd)" of a browser on Windows: `^"` around every argument, `^` at the end of a line, `^` before
  -- every other special character. The carets went into the URL, the header names and the body.
  do
    local pasted = [[
curl ^"https://example.com/a?x=1^&y=50^%^25^" ^
  -H ^"content-type: application/json^" ^
  -H ^"sec-ch-ua: ^\^"Chromium^\^";v=^\^"130^\^"^" ^
  --data-raw ^"^{^\^"dir^\^":^\^"C:^\^\tmp^\^",^\^"p^\^":^\^"a^^b^\^"^}^

second line^"
]]
    for name, text in pairs({ lf = pasted, crlf = (pasted:gsub("\n", "\r\n")) }) do
      local request = assert(curl.parse(text))
      eq(request.url, "https://example.com/a?x=1&y=50%25", "cmd, " .. name .. ": url")
      eq(request.method, "POST", "cmd, " .. name .. ": method")
      H.same(request.headers, {
        ["content-type"] = "application/json",
        ["sec-ch-ua"] = '"Chromium";v="130"',
      }, "cmd, " .. name .. ": headers")
      eq(request.body, '{"dir":"C:\\tmp","p":"a^b"}\nsecond line', "cmd, " .. name .. ": body")
    end

    local request = assert(curl.parse('curl "https://x/a?b=1&c=^2" ^\n  -H "A: b^c"'))
    eq(request.url, "https://x/a?b=1&c=^2", "cmd: a caret between plain quotes is text")
    eq(request.headers.A, "b^c", "cmd: in a header as well")
  end

  -- A caret in a command of a POSIX shell stays what it is.
  do
    local request =
      assert(curl.parse("curl https://x/^a -H 'If: ^\"b' \\\n --data-raw $'x ^\\\n ^\"y'"))
    eq(request.url, "https://x/^a", "posix: a caret in the URL")
    eq(request.headers.If, '^"b', "posix: a caret in single quotes")
    request = assert(curl.parse("curl https://x -d $'it\\'s ^\"^a^\" ^\nb'"))
    eq(request.body, 'it\'s ^"^a^" ^\nb', "posix: carets behind an escaped quote of $'...'")
  end
end
