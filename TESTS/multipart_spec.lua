-- TESTS/multipart_spec.lua — runtime-analysis.multipart
--
-- Real files on disk for the file-reference cases, not stubs: the whole
-- point of `M.resolve` is reading real bytes, so a fake read would only
-- prove the fake worked.

return function(H)
  local eq, ok = H.eq, H.ok
  local multipart = require("runtime-analysis.multipart")

  local BOUNDARY = "----WebKitFormBoundary7MA4YWxkTrZu0gW"
  local CONTENT_TYPE = "multipart/form-data; boundary=" .. BOUNDARY

  ---@return string
  local function body_with(text_part, file_ref)
    return table.concat({
      "--" .. BOUNDARY,
      'Content-Disposition: form-data; name="text"',
      "",
      text_part,
      "--" .. BOUNDARY,
      'Content-Disposition: form-data; name="image"; filename="1.png"',
      "Content-Type: image/png",
      "",
      "< " .. file_ref,
      "--" .. BOUNDARY .. "--",
    }, "\n")
  end

  -- is_multipart: real Content-Type matching, case-insensitive, a
  -- substring match against the value (real headers carry `boundary=`
  -- after it) rather than an exact one.
  do
    ok(
      multipart.is_multipart({ ["Content-Type"] = CONTENT_TYPE }),
      "is_multipart: a real multipart/form-data header matches"
    )
    ok(
      multipart.is_multipart({ ["content-type"] = "MULTIPART/FORM-DATA; boundary=x" }),
      "is_multipart: case-insensitive on both name and value"
    )
    ok(
      not multipart.is_multipart({ ["Content-Type"] = "application/json" }),
      "is_multipart: an ordinary JSON request is not multipart"
    )
  end

  -- _extract_boundary: quoted and bare forms, real Content-Type shapes.
  do
    eq(
      multipart._extract_boundary("multipart/form-data; boundary=abc123"),
      "abc123",
      "_extract_boundary: bare form"
    )
    eq(
      multipart._extract_boundary('multipart/form-data; boundary="abc 123"'),
      "abc 123",
      "_extract_boundary: quoted form, spaces included"
    )
    eq(
      multipart._extract_boundary("multipart/form-data"),
      nil,
      "_extract_boundary: nil when there is no boundary= at all"
    )
  end

  -- resolve: a real file on disk, read and substituted in place of the
  -- `< path` line -- the boundary structure around it untouched.
  do
    local path = H.tmpfile(".png")
    local f = assert(io.open(path, "wb"))
    f:write("\137PNG\r\n\026\n" .. ("x"):rep(20)) -- real bytes, including a null-free binary-ish prefix
    f:close()

    local dir = vim.fn.fnamemodify(path, ":h")
    local filename = vim.fn.fnamemodify(path, ":t")
    local body = body_with("hello", "./" .. filename)

    local resolved, err = multipart.resolve(body, CONTENT_TYPE, dir)
    eq(err, nil, "resolve: no error when the referenced file really exists")
    assert(resolved, "resolve: succeeds when the referenced file really exists")
    ok(
      resolved:find("hello", 1, true) ~= nil,
      "resolve: the literal text part is carried through unchanged"
    )
    ok(
      resolved:find("\137PNG", 1, true) ~= nil,
      "resolve: the real file bytes replaced the < path line"
    )
    ok(
      resolved:find("< ./", 1, true) == nil,
      "resolve: the < path marker itself is gone, not left alongside the bytes"
    )
    ok(
      resolved:find('Content-Disposition: form-data; name="image"', 1, true) ~= nil,
      "resolve: the surrounding part headers/boundaries are untouched"
    )

    os.remove(path)
  end

  -- resolve: an absolute path (POSIX or a Windows drive letter) is used
  -- as-is, never joined onto base_dir -- the same "already absolute,
  -- don't double it" rule paths get everywhere else in this ecosystem.
  do
    local path = H.tmpfile(".txt")
    local f = assert(io.open(path, "wb"))
    f:write("absolute-file-content")
    f:close()

    local body = body_with("hello", path)
    local resolved = assert(multipart.resolve(body, CONTENT_TYPE, "/some/unrelated/dir"))
    ok(
      resolved:find("absolute%-file%-content") ~= nil,
      "resolve: an absolute path resolves regardless of base_dir"
    )

    os.remove(path)
  end

  -- resolve: a missing file is a real, named error -- not a silently
  -- empty part and not a Lua error propagating out of this module.
  do
    local body = body_with("hello", "./this-file-does-not-exist-at-all.png")
    local resolved, err = multipart.resolve(body, CONTENT_TYPE, vim.fn.getcwd())
    eq(resolved, nil, "resolve: fails when the referenced file does not exist")
    ok(
      err and err:find("this%-file%-does%-not%-exist%-at%-all%.png") ~= nil,
      "resolve: the error names the missing file"
    )
  end

  -- resolve: no boundary= in Content-Type at all -- a real, named error,
  -- not a crash trying to split on an empty delimiter.
  do
    local resolved, err = multipart.resolve("whatever", "multipart/form-data", "/tmp")
    eq(resolved, nil, "resolve: fails with no boundary= in Content-Type")
    ok(err and err:find("boundary", 1, true) ~= nil, "resolve: the error names what is missing")
  end

  -- resolve: a file that opens but whose read fails (`read("*a")` returns
  -- nil -- e.g. a POSIX `< ./path` pointing at a directory, which io.open
  -- itself accepts) must be a real, named error too, not a silently
  -- dropped part. Stubbed rather than a real directory: this needs to hold
  -- on every platform CI runs on, not only the ones where opening a
  -- directory for reading happens to succeed.
  do
    local body = body_with("hello", "./unreadable-reference.png")
    local real_open = io.open
    -- A scoped, immediately-restored stub over the stdlib global -- the
    -- only way to force a read failure deterministically on every platform
    -- CI runs on, not only the ones where opening a directory for reading
    -- happens to succeed.
    io.open = function(path, mode) -- luacheck: ignore 122
      if path:find("unreadable%-reference%.png", 1, false) then
        return {
          read = function()
            return nil
          end,
          close = function() end,
        }
      end
      return real_open(path, mode)
    end
    local resolved, err = multipart.resolve(body, CONTENT_TYPE, vim.fn.getcwd())
    io.open = real_open -- luacheck: ignore 122

    eq(resolved, nil, "resolve: fails when a referenced file opens but cannot be read")
    ok(
      err and err:find("unreadable-reference.png", 1, true) ~= nil,
      "resolve: the error names the file that failed to read"
    )
  end

  -- to_curl_flags: a literal field becomes "name=value"; a file
  -- reference becomes "name=@path;filename=...;type=..." -- paths kept
  -- exactly as written, never resolved against any directory, since an
  -- exported command is meant to run somewhere else entirely.
  do
    local body = body_with("title text", "./1.png")
    local flags, err = multipart.to_curl_flags(body, CONTENT_TYPE)
    eq(err, nil, "to_curl_flags: no error for a real multipart body")
    assert(flags, "to_curl_flags: succeeds for a real multipart body")
    eq(#flags, 2, "to_curl_flags: one flag per real part")
    eq(flags[1], "text=title text", "to_curl_flags: a literal field, verbatim")
    eq(
      flags[2],
      "image=@./1.png;filename=1.png;type=image/png",
      "to_curl_flags: a file reference, path kept exactly as written"
    )
  end

  -- to_curl_flags: no boundary= -- same real, named error as resolve.
  do
    local flags, err = multipart.to_curl_flags("whatever", "multipart/form-data")
    eq(flags, nil, "to_curl_flags: fails with no boundary=")
    ok(err and err:find("boundary", 1, true) ~= nil, "to_curl_flags: names what is missing")
  end

  -- _parse_parts: a part with no Content-Disposition name at all is
  -- still parsed (its headers/content are real), just never turned into
  -- a flag by to_curl_flags -- silently dropping an unnamed part beats
  -- guessing a name for it.
  do
    local body = table.concat({
      "--" .. BOUNDARY,
      "X-Something: whatever", -- no Content-Disposition at all
      "",
      "orphan content",
      "--" .. BOUNDARY .. "--",
    }, "\n")
    local parts = multipart._parse_parts(body, BOUNDARY)
    eq(#parts, 1, "_parse_parts: the part itself is still found")
    eq(parts[1].content_lines[1], "orphan content", "_parse_parts: its content is real")

    local flags = assert(multipart.to_curl_flags(body, CONTENT_TYPE))
    eq(#flags, 0, "to_curl_flags: a nameless part contributes no flag, not a guessed one")
  end

  -- A `< path` line is a file reference only when it is a part's whole content; inside a longer
  -- text it is text, and no local file is read for it.
  do
    local dir = H.tmpfile("")
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ "local-file-bytes" }, dir .. "/quoted.txt")
    local body = table.concat({
      "--B",
      'Content-Disposition: form-data; name="mail"',
      "",
      "You wrote:",
      "< quoted.txt",
      "< not-a-file-at-all",
      "--B",
      'Content-Disposition: form-data; name="f"',
      "",
      "< quoted.txt",
      "--B--",
    }, "\n")
    local resolved, err = multipart.resolve(body, "multipart/form-data; boundary=B", dir)
    eq(err, nil, "multipart: quoted lines are not looked up as files")
    ok(
      resolved and resolved:find("You wrote:\n< quoted.txt\n< not-a-file-at-all\n", 1, true),
      "multipart: they are sent as written"
    )
    ok(
      resolved and resolved:find("\n\nlocal-file-bytes", 1, true),
      "multipart: a whole-content reference is still read"
    )
    vim.fn.delete(dir, "rf")
  end

  -- Blank lines before the next delimiter do not turn a file reference into text.
  do
    local dir = H.tmpfile("")
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ "local-file-bytes" }, dir .. "/f.txt")
    local body = table.concat({
      "--B",
      'Content-Disposition: form-data; name="f"',
      "",
      "< f.txt",
      "",
      "--B--",
    }, "\n")
    local multipart_type = "multipart/form-data; boundary=B"
    local resolved = require("runtime-analysis.multipart").resolve(body, multipart_type, dir)
    ok(resolved and resolved:find("local-file-bytes", 1, true), "multipart: still read")
    local flags = require("runtime-analysis.multipart").to_curl_flags(body, multipart_type)
    eq(flags and flags[1], "f=@f.txt", "multipart: and exported as a file")
    vim.fn.delete(dir, "rf")
  end

  -- `-F` reads files by its own syntax: a part that could use it is exported as the body text, not as a flag
  do
    local curl = require("runtime-analysis.curl")
    local function export(name, ctype)
      return curl.format({
        method = "POST",
        url = "https://example.test",
        headers = { ["Content-Type"] = "multipart/form-data; boundary=B" },
        body = table.concat({
          "--B",
          'Content-Disposition: form-data; name="' .. name .. '"',
          ctype and ("Content-Type: " .. ctype) or "X-None: 1",
          "",
          "hello",
          "--B--",
        }, "\n"),
      })
    end
    for _, case in ipairs({
      { "note=@/secret.txt" },
      { "note", "text/plain;headers=@/secret.txt" },
      { "note", "text/plain; filename=x" },
      { "note", "text/plain,@/secret.txt" },
    }) do
      local cmd = export(case[1], case[2])
      eq(cmd:find("-F ", 1, true), nil, "export: no -F for " .. case[1] .. " " .. tostring(case[2]))
      eq(cmd:find("--data-raw", 1, true) ~= nil, true, "export: the body as text")
    end
    local plain = export("note", "text/plain; charset=utf-8")
    eq(
      plain:find("-F 'note=\"hello\";type=text/plain; charset=utf-8'", 1, true) ~= nil,
      true,
      plain
    )
  end

  -- A buffer with mixed line endings keeps the "\r" of its lines: it is no part of the path, and stays behind the
  -- bytes, where it belongs to the line break before the delimiter.
  do
    local path = H.tmpfile(".txt")
    local f = assert(io.open(path, "wb"))
    f:write("BYTES")
    f:close()
    local body = body_with("hello", path):gsub("\n", "\r\n")
    local resolved, err = multipart.resolve(body, CONTENT_TYPE, "/unrelated")
    ok(
      resolved and resolved:find("\r\n\r\nBYTES\r\n--" .. BOUNDARY, 1, true),
      "resolve: a file line with a carriage return: " .. tostring(err)
    )
    local flags = assert(multipart.to_curl_flags(body, CONTENT_TYPE))
    ok(not flags[2]:find("\r", 1, true), "to_curl_flags: no carriage return in the path")
    os.remove(path)
  end

  -- On Windows a path that starts with a backslash is absolute as well: a share, a `\\?\` path, the root of the drive.
  do
    if require("lib.nvim.cross.platform.is_windows")() then
      local path = H.tmpfile(".txt")
      local f = assert(io.open(path, "wb"))
      f:write("BYTES")
      f:close()
      local full = vim.fn.fnamemodify(path, ":p"):gsub("/", "\\")
      local resolved, err =
        multipart.resolve(body_with("hello", "\\\\?\\" .. full), CONTENT_TYPE, "C:/unrelated")
      ok(resolved and resolved:find("BYTES", 1, true), "resolve: a UNC path: " .. tostring(err))
      os.remove(path)
    else
      print("n/a  paths with a leading backslash are absolute on Windows only")
    end
  end
end
