-- Test code: when something here comes back nil -- a `pcall(require, ...)`,
-- a fixture read, a uv handle -- this file must crash and name it. The nil
-- guards LuaLS asks for below would hide the very failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/runner_spec.lua — runtime-analysis.runner
--
-- Same hermetic pattern lib.nvim's own TESTS/curl_spec.lua uses: a
-- tiny `vim.uv` TCP server answers with a hand-crafted raw HTTP response,
-- so this exercises the real `lib.nvim.net.curl.fetch_raw` call
-- underneath `runner.run_async` against real sockets, no external test
-- dependency and no mock standing in for curl's own behavior.

return function(H)
  local eq, ok = H.eq, H.ok
  ---Deep equality (`H.eq` compares tables by reference).
  local function same(a, b, msg)
    H.ok(
      vim.deep_equal(a, b),
      ("%s: expected %s, got %s"):format(msg, vim.inspect(b), vim.inspect(a))
    )
  end
  local runner = require("runtime-analysis.runner")
  local uv = vim.uv or vim.loop

  -- How long a callback may take. It measures the machine (process start of curl, a loaded test run, up
  -- to 2 s for a refused connection on Windows) as much as the code, so it is far above any normal answer:
  -- `vim.wait` returns as soon as the callback fired, and only a callback that never comes costs it.
  local CALLBACK_WAIT_MS = 30000

  ---Spec helper: run_async, waited for. The blocking `runner.run` is gone (nothing in
  ---the plugin blocked the editor on a request any more); the formatting cases below
  ---still want a plain return value.
  ---@param request table
  ---@param with? table the runner to use instead
  ---@return string[]? lines
  ---@return string? err
  ---@return RA.Runner.Meta? meta
  local function run_sync(request, with)
    local done, lines, err, meta = false, nil, nil, nil
    (with or runner).run_async(request, function(l, e, m)
      done, lines, err, meta = true, l, e, m
    end)
    vim.wait(CALLBACK_WAIT_MS, function()
      return done
    end, 10)
    ok(done, ("run_async: the callback fired within %d ms"):format(CALLBACK_WAIT_MS))
    return lines, err, meta
  end

  ---The runner and the curl module as they are loaded on Windows (the check of the system is stubbed).
  ---@return table runner
  ---@return table net
  local function on_windows()
    local names =
      { "lib.nvim.cross.platform.is_windows", "lib.nvim.net.curl", "runtime-analysis.runner" }
    local kept = {}
    for _, name in ipairs(names) do
      kept[name], package.loaded[name] = package.loaded[name], nil
    end
    package.loaded[names[1]] = function()
      return true
    end
    local net, windows_runner = require(names[2]), require(names[3])
    for _, name in ipairs(names) do
      package.loaded[name] = kept[name]
    end
    return windows_runner, net
  end

  ---@param response string
  ---@return integer port
  ---@return uv.uv_tcp_t server
  local function start_server(response)
    local server = assert(uv.new_tcp())
    assert(server:bind("127.0.0.1", 0))
    local port = server:getsockname().port
    server:listen(128, function(listen_err)
      assert(not listen_err, listen_err)
      local client = assert(uv.new_tcp())
      server:accept(client)
      client:read_start(function(_, _)
        client:write(response)
        client:shutdown(function()
          client:close()
        end)
      end)
    end)
    return port, server
  end

  -- A real 200 with a header and a JSON body: the body is now pretty-printed
  -- rather than shown compact, and `meta` reports
  -- where the body starts and that it is JSON.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "Content-Type: application/json",
      "",
      '{"ok":true}',
    }, "\r\n"))

    local lines, err, meta = run_sync({
      method = "GET",
      url = ("http://127.0.0.1:%d/"):format(port),
      headers = {},
    })
    eq(err, nil, "runner.run_async: no error on a real 200")
    lines = assert(lines)
    eq(lines[1], "200 OK", "runner.run_async: first line is the real status")
    eq(lines[2], "content-type: application/json", "runner.run_async: headers next, lowercased")
    eq(lines[3], "", "runner.run_async: a blank line separates headers from body")
    eq(
      table.concat(lines, "|", 4, #lines),
      '{|  "ok": true|}',
      "runner.run_async: a json content-type body is pretty-printed, not shown compact"
    )
    ok(meta ~= nil, "runner.run_async: meta is returned alongside lines")
    eq(meta.body_start, 4, "runner.run_async: meta.body_start points at the first body line")
    eq(meta.is_json, true, "runner.run_async: meta.is_json true for a real json body")
    ok(
      type(meta.duration_ms) == "number" and meta.duration_ms >= 0,
      "runner.run_async: meta.duration_ms is measured"
    )
    eq(meta.bytes, #'{"ok":true}', "runner.run_async: meta.bytes is the body size")
    same(
      meta.shape,
      { type = "object", keys = { ok = "boolean" }, content_type = "application/json" },
      "runner.run_async: meta.shape is the answer's shape, not its content"
    )

    server:close()
  end

  -- A `Content-Type: application/json` header is a claim, not a guarantee —
  -- a body that does not actually decode as JSON must render verbatim
  -- rather than error or drop content.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "Content-Type: application/json",
      "",
      "not actually json",
    }, "\r\n"))

    local lines, _, meta = run_sync({
      method = "GET",
      url = ("http://127.0.0.1:%d/"):format(port),
    })
    eq(lines[4], "not actually json", "runner.run_async: malformed json falls back to the raw body")
    eq(meta.is_json, false, "runner.run_async: meta.is_json false when decoding failed")
    same(
      meta.shape,
      { content_type = "application/json" },
      "runner.run_async: a body that does not decode keeps the media type only"
    )

    server:close()
  end

  -- Headers sorted, so the same response renders identically across runs —
  -- a diff between two responses should be about the *data*, not about
  -- table iteration order. Also: no Content-Type at all means no
  -- pretty-printing is even attempted, verbatim body as always.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "Z-Header: last-alphabetically",
      "A-Header: first-alphabetically",
      "",
      "body",
    }, "\r\n"))

    local lines, _, meta = run_sync({ method = "GET", url = ("http://127.0.0.1:%d/"):format(port) })
    ok(
      lines[2]:match("^a%-header") ~= nil,
      "runner.run_async: headers sorted by name, not left in arrival order"
    )
    eq(lines[3]:match("^z%-header"), "z-header", "runner.run_async: ... the other one comes second")
    eq(lines[5], "body", "runner.run_async: body verbatim with no Content-Type header at all")
    eq(meta.is_json, false, "runner.run_async: meta.is_json false with no Content-Type header")

    server:close()
  end

  -- An unreachable target: run_async must report the error, not raise.
  do
    local port, server = start_server("")
    server:close()
    vim.wait(50, function()
      return false
    end, 10)

    local lines, err = run_sync({
      method = "GET",
      url = ("http://127.0.0.1:%d/"):format(port),
    })
    eq(lines, nil, "runner.run_async: no lines when curl itself failed")
    ok(type(err) == "string", "runner.run_async: ... a real error string instead")
  end

  -- runner.run_async — reached non-blockingly, with a callback guaranteed to run outside the
  -- fast-event context `lib.nvim.net.curl.fetch_raw`'s own callback fires
  -- in (verified once, in `bindings/usrcmds.lua`'s own doc-comment; checked
  -- again here directly rather than trusted).
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 201 Created",
      "Content-Type: application/json",
      "",
      '{"id":1}',
    }, "\r\n"))

    local called = false
    local got_lines, got_err, got_meta
    runner.run_async({
      method = "POST",
      url = ("http://127.0.0.1:%d/"):format(port),
      headers = {},
      body = '{"id":1}',
    }, function(lines, err, meta)
      -- The one thing every caller of run_async needs to be able to rely
      -- on without remembering it themselves: this runs somewhere a real
      -- buffer/window API call is legal.
      local ok_buf = pcall(vim.api.nvim_create_buf, false, true)
      ok(ok_buf, "runner.run_async: callback runs outside the fast-event context")
      called = true
      got_lines, got_err, got_meta = lines, err, meta
    end)

    -- Genuinely non-blocking: the call above must have returned before the
    -- callback fired — otherwise this is a blocking call with extra steps.
    eq(called, false, "runner.run_async: does not call back synchronously")

    vim.wait(CALLBACK_WAIT_MS, function()
      return called
    end, 10)

    ok(called, "runner.run_async: the callback eventually fires")
    eq(got_err, nil, "runner.run_async: no error on a real 201")
    eq(got_lines[1], "201 Created", "runner.run_async: same formatting as the formatter's own")
    eq(
      table.concat(got_lines, "|", 4, #got_lines),
      '{|  "id": 1|}',
      "runner.run_async: json body pretty-printed"
    )
    eq(got_meta.is_json, true, "runner.run_async: meta reported the same way too")

    server:close()
  end

  -- runner.run_async on a curl failure: the callback still fires, still
  -- scheduled, with `lines == nil` and a real error string — the async
  -- twin of the "unreachable target" case above.
  do
    local port, server = start_server("")
    server:close()
    vim.wait(50, function()
      return false
    end, 10)

    local called = false
    local got_lines, got_err, got_meta
    runner.run_async({
      method = "GET",
      url = ("http://127.0.0.1:%d/"):format(port),
    }, function(lines, err, meta)
      called = true
      got_lines, got_err, got_meta = lines, err, meta
    end)

    -- A closed local port still takes real time to report "connection
    -- refused" — measured up to ~2s on this environment (Windows' TCP
    -- stack retries before giving up, unlike Linux's near-instant RST).
    vim.wait(CALLBACK_WAIT_MS, function()
      return called
    end, 20)

    ok(called, "runner.run_async: callback fires on failure too")
    eq(got_lines, nil, "runner.run_async: no lines when curl itself failed")
    ok(type(got_err) == "string", "runner.run_async: ... a real error string instead")
    ok(
      got_meta and type(got_meta.duration_ms) == "number",
      "runner.run_async: ... and how long the failure took"
    )
    eq(got_meta and got_meta.shape, nil, "runner.run_async: ... but no shape, there was no answer")
  end

  -- The body is data, never a curl argument: an argv stops at the first NUL byte (binary uploads
  -- were cut off), a leading "@" made curl read and send a local file, and a large body did not
  -- start the process at all.
  do
    ---A server that answers once it has the whole request body, and keeps what it got.
    local function start_capture()
      local got = {}
      local server = assert(uv.new_tcp())
      assert(server:bind("127.0.0.1", 0))
      server:listen(16, function(listen_err)
        assert(not listen_err, listen_err)
        local client = assert(uv.new_tcp())
        server:accept(client)
        local buf = ""
        client:read_start(function(_, chunk)
          if not chunk then
            return
          end
          buf = buf .. chunk
          local head_end = buf:find("\r\n\r\n", 1, true)
          local len = tonumber(buf:match("[Cc]ontent%-[Ll]ength: (%d+)")) or 0
          if not head_end or #buf < head_end + 3 + len then
            return
          end
          got.head, got.body = buf:sub(1, head_end + 1), buf:sub(head_end + 4)
          client:write(
            "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            function()
              client:close()
            end
          )
        end)
      end)
      return server:getsockname().port, server, got
    end

    local secret_file = H.tmpfile()
    vim.fn.writefile({ "must-not-be-sent" }, secret_file)

    local cases = {
      { "a NUL byte", "ab\0cd", {} },
      { "a leading @", "@" .. secret_file, {} },
      { "100000 bytes", ("x"):rep(100000), {} },
      { "100000 bytes, all of them escaped", ('"\n'):rep(50000), {} },
    }
    -- The same next to a credential header: there curl's config on stdin carries the body, and a temporary
    -- file does for what the config cannot hold. `file` is the way it must take.
    local secret = { Authorization = "Bearer t" }
    local every_byte = {}
    for b = 1, 255 do
      every_byte[b] = string.char(b)
    end
    vim.list_extend(cases, {
      { "text and a secret header", "password=hunter2", secret, file = false },
      { "nothing in it and a secret header", "", secret, file = false },
      { "a leading @ and a secret header", "@" .. secret_file, secret, file = false },
      {
        "quotes, backslashes, tabs and line breaks and a secret header",
        '"a\\"\r\n\tb\\n\v\n# c\nurl = "x"\n',
        secret,
        file = false,
      },
      {
        "every byte but NUL and a secret header",
        table.concat(every_byte),
        secret,
        file = vim.fn.has("win32") == 1, -- (Ctrl-Z)
      },
      { "48 KiB, all escaped, and a secret header", ('"\n'):rep(24 * 1024), secret, file = false },
      { "one byte more and a secret header", ('"\n'):rep(24 * 1024) .. "x", secret, file = true },
      { "11 MiB and a secret header", ("0123456789\n"):rep(1024 * 1024), secret, file = true },
      { "a NUL byte and a secret header", "ab\0cd", secret, file = true },
      { "a Ctrl-Z and a secret header on Windows", "ab\26cd", secret, file = true, windows = true },
    })

    for _, case in ipairs(cases) do
      local label, body, headers = case[1], case[2], case[3]
      local port, server, got = start_capture()
      local use, net = runner, require("lib.nvim.net.curl")
      if case.windows then
        use, net = on_windows()
      end
      local real_fetch, opts = net.fetch_raw, nil
      net.fetch_raw = function(url, o, cb)
        opts = o
        return real_fetch(url, o, cb)
      end
      local _, err = run_sync({
        method = "POST",
        url = "http://127.0.0.1:" .. port .. "/",
        headers = headers,
        body = body,
      }, use)
      net.fetch_raw = real_fetch
      server:close()
      eq(err, nil, "body with " .. label .. ": sent without an error")
      eq(got.body and #got.body, #body, "body with " .. label .. ": every byte arrives")
      ok(got.body == body, "body with " .. label .. ": the bytes are the request's own")
      if headers.Authorization then
        ok(
          got.head and got.head:find("Authorization: Bearer t\r\n", 1, true),
          "body with " .. label .. ": the header arrives"
        )
      end
      if case.file ~= nil then
        eq(opts.body_file ~= nil, case.file, "body with " .. label .. ": through a file?")
        eq(
          vim.fn.filereadable(opts.body_file or ""),
          0,
          "body with " .. label .. ": no file is left"
        )
      end
    end
    vim.fn.delete(secret_file)
  end

  -- A HEAD answer announces the length of a body it does not send; `-X HEAD` alone made curl wait
  -- for those bytes and report a transport error.
  do
    local server = assert(uv.new_tcp())
    assert(server:bind("127.0.0.1", 0))
    server:listen(16, function(listen_err)
      assert(not listen_err, listen_err)
      local client = assert(uv.new_tcp())
      server:accept(client)
      client:read_start(function(_, chunk)
        if chunk then
          client:write(
            "HTTP/1.1 200 OK\r\nContent-Length: 35\r\nConnection: close\r\n\r\n",
            function()
              client:close()
            end
          )
        end
      end)
    end)
    local url = "http://127.0.0.1:" .. server:getsockname().port .. "/"
    local lines, err, meta = run_sync({ method = "HEAD", url = url, headers = {} })
    server:close()
    eq(err, nil, "HEAD: an answer, not a transport error")
    eq(meta and meta.status, 200, "HEAD: the status arrives")
    ok(
      lines and table.concat(lines, "\n"):find("content-length: 35", 1, true),
      "HEAD: and the headers"
    )
  end

  -- A `null` anywhere in the answer must not switch the pretty view (or the recorded shape) off.
  do
    local port, server = start_server(table.concat({
      "HTTP/1.1 200 OK",
      "Content-Type: application/json",
      "",
      '{"a":null,"list":[null,{}],"o":{},"e":[]}',
    }, "\r\n"))
    local lines, _, meta = run_sync({
      method = "GET",
      url = "http://127.0.0.1:" .. port .. "/",
      headers = {},
    })
    server:close()
    local shown = table.concat(vim.list_slice(lines, meta.body_start), "\n")
    eq(meta.is_json, true, "null in the body: still shown as JSON")
    ok(shown:find('"a": null', 1, true), "null in the body: printed as null")
    ok(shown:find('"o": {}', 1, true), "null in the body: an empty object stays one")
    ok(shown:find('"e": []', 1, true), "null in the body: an empty array stays one")
    eq(meta.shape.keys.a, "null", "null in the body: the shape says null")
    eq(meta.shape.keys.o, "object", "null in the body: and object for {}")
  end

  -- A number the printer cannot write back digit for digit is never shown reformatted: a 64-bit id
  -- came out as 1.2345678901235e+18.
  do
    local function show(json)
      local port, server =
        start_server("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n" .. json)
      local lines, _, meta = run_sync({
        method = "GET",
        url = "http://127.0.0.1:" .. port .. "/",
        headers = {},
      })
      server:close()
      return table.concat(vim.list_slice(lines, meta.body_start), "\n"), meta
    end
    for _, json in ipairs({
      '{"id":1234567890123456789}',
      '{"id":9007199254740993}',
      '{"pi":3.141592653589793}',
      '{"big":[1.000000000000001e3]}',
    }) do
      local shown, meta = show(json)
      eq(shown, json, "long number: the answer is shown as it came")
      eq(meta.shape.type, "object", "long number: the shape is still recorded")
    end
    -- Positive control: ordinary numbers, and digits inside a string, keep the pretty view.
    local shown, meta = show('{"a":1754000000000,"b":-0.125,"s":"id 1234567890123456789 \\" 1"}')
    eq(meta.is_json, true, "ordinary numbers: still pretty-printed")
    ok(shown:find('"a": 1754000000000', 1, true), "ordinary numbers: unchanged")
  end

  -- A body the config cannot carry takes a temporary file, never the command line, which every process on the
  -- machine can read; and the file is gone on every way out.
  do
    local net = require("lib.nvim.net.curl")
    local real_fetch = net.fetch_raw
    local seen, contents
    local function read_bytes(path)
      local file = assert(io.open(path, "rb"))
      local bytes = file:read("*a")
      file:close()
      return bytes
    end
    local function stub(finish)
      net.fetch_raw = function(_, opts, cb)
        seen = opts
        contents = opts.body_file and read_bytes(opts.body_file)
        return finish(cb)
      end
    end
    local answer = { status = 200, status_text = "OK", headers = {}, body = "" }
    local ways = {
      success = function(cb)
        cb(true, answer)
      end,
      ["a failed or killed curl"] = function(cb)
        cb(false, "curl was killed (signal 15)")
      end,
      ["a curl that does not start"] = function()
        error("ENOENT")
      end,
    }
    for way, finish in pairs(ways) do
      stub(finish)
      run_sync({
        method = "POST",
        url = "http://127.0.0.1/",
        headers = { Authorization = "Bearer t" },
        body = "password=\0hunter2",
      })
      eq(seen.body, nil, way .. ": a body next to a secret header is no argument")
      eq(contents, "password=\0hunter2", way .. ": it is in the file curl reads")
      eq(vim.fn.filereadable(seen.body_file or ""), 0, way .. ": and the file is deleted")
    end

    -- A lib.nvim that cannot carry a body next to a credential refuses it: the reader is told what to do, and
    -- sees neither the credential nor the body.
    net.fetch_raw = function()
      error(
        "lib.nvim.net.curl: body_stdin cannot be combined with bearer_token/secret_headers/auth; use body_file"
      )
    end
    local no_lines, refused = run_sync({
      method = "POST",
      url = "http://127.0.0.1/",
      headers = { Authorization = "Bearer t0ken" },
      body = "password=hunter2",
    })
    eq(no_lines, nil, "an old lib.nvim: no answer")
    eq(
      refused,
      "this lib.nvim is too old to send a body next to a credential header: update lib.nvim",
      "an old lib.nvim: the reader is told"
    )

    -- A url that starts with "-" is an option to curl: `-K<file>` loads a whole config.
    seen = nil
    stub(ways.success)
    local lines, err = run_sync({ method = "GET", url = "-Kevil.cfg", headers = {} })
    net.fetch_raw = real_fetch
    eq(seen, nil, "an option as url: curl is not started")
    eq(lines, nil, "an option as url: no answer")
    ok(err and err:find("not a URL", 1, true), "an option as url: the reader is told")
  end

  -- On Windows curl gets its command line in the ANSI code page: a URL or a header with other characters went out
  -- changed ("ü" as one byte, "日" as "?"), without a word.
  do
    local received = ""
    local server = assert(uv.new_tcp())
    assert(server:bind("127.0.0.1", 0))
    server:listen(8, function()
      local client = assert(uv.new_tcp())
      server:accept(client)
      client:read_start(function(_, chunk)
        received = received .. (chunk or "")
        local head, body = received:match("^(.-\r\n\r\n)(.*)$")
        local length = head and tonumber(head:lower():match("content%-length: (%d+)")) or 0
        if head and #body >= length and not client:is_closing() then
          client:write(
            "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            function()
              if not client:is_closing() then
                client:close()
              end
            end
          )
        end
      end)
    end)

    local base = ("127.0.0.1:%d"):format(server:getsockname().port)
    local windows_runner = on_windows()
    local request = {
      method = "POST",
      url = "http://jürgen:pw@" .. base .. "/ü?q=ä€日",
      headers = { ["X-Name"] = "Müller 日", ["X-Plain"] = "abc" },
      body = "@ü\r\n日",
    }
    local before = vim.deepcopy(request)
    for _, size in ipairs({ 1, 20000 }) do -- a body in curl's config, and one too long for it
      received = ""
      request.body = before.body:rep(size)
      local _, err = run_sync(request, windows_runner)
      eq(err, nil, "non-ASCII request: no error")
      ok(
        received:find("^POST /%%C3%%BC%?q=%%C3%%A4%%E2%%82%%AC%%E6%%97%%A5 HTTP"),
        "non-ASCII request: the URL is percent-encoded UTF-8: " .. received:sub(1, 80)
      )
      ok(received:find("\r\nX-Name: Müller 日\r\n", 1, true), "non-ASCII request: header bytes")
      ok(received:find("\r\nX-Plain: abc\r\n", 1, true), "non-ASCII request: the plain header")
      ok(
        received:find("Basic " .. vim.base64.encode("jürgen:pw"), 1, true),
        "non-ASCII request: the user of the URL"
      )
      eq(received:match("\r\n\r\n(.*)$"), request.body, "non-ASCII request: the body")
    end
    request.body = before.body
    same(request, before, "non-ASCII request: the request itself is not changed")
    server:close()

    -- The host is left to curl, which makes it ASCII itself.
    local given
    local names = { "lib.nvim.net.curl", "runtime-analysis.runner" }
    local kept = { package.loaded[names[1]], package.loaded[names[2]] }
    package.loaded[names[1]] = {
      is_secret_header = function()
        return false
      end,
      fetch_raw = function(url)
        given = url
      end,
    }
    package.loaded[names[2]] = nil
    local platform = "lib.nvim.cross.platform.is_windows"
    local real_platform = package.loaded[platform]
    package.loaded[platform] = function()
      return true
    end
    local stubbed = require(names[2])
    package.loaded[names[1]], package.loaded[names[2]] = kept[1], kept[2]
    package.loaded[platform] = real_platform
    for url, expected in pairs({
      ["http://müller.test/ü#ß"] = "http://müller.test/%C3%BC#%C3%9F",
      ["müller.test:80/ü"] = "müller.test:80/%C3%BC",
      ["http://x.test/a%20b?c=[1]"] = "http://x.test/a%20b?c=[1]",
    }) do
      stubbed.run_async({ method = "GET", url = url, headers = {} }, function() end)
      eq(given, expected, "non-ASCII URL: only what is not the host is encoded")
    end
  end
end
