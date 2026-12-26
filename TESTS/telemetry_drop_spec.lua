-- TESTS/telemetry_drop_spec.lua -- export.drop: the state of the machine goes into its own subfolder of a folder of
-- the user's, once a day, and a missing folder is left alone.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop
  local drop = require("runtime-analysis.telemetry.drop")
  local telemetry = require("runtime-analysis.telemetry")

  local root = vim.fn.tempname():gsub("\\", "/")
  local store = root .. "/store"
  local vault = root .. "/vault"
  vim.fn.mkdir(vault, "p")
  -- invented folders only: the store of this machine is not read
  local paths = require("runtime-analysis.telemetry.paths")
  local had_state, had_dir = drop.state_dir, paths.dir
  drop.state_dir = root .. "/state"
  paths.dir = function()
    return store
  end

  local mod = {
    work = function(a)
      return a
    end,
  }
  local t = telemetry.new({ namespace = "dropspec", dir = store, flush_interval_ms = 0 })
  t.wrap(mod)
  t.start({ profile_args = true })
  mod.work("invented")
  t.flush()

  local function run()
    local outcome
    drop.run(function(o)
      outcome = o
    end)
    vim.wait(10000, function()
      return outcome ~= nil
    end, 10)
    return outcome
  end

  eq(run(), "off", "no folder configured: nothing")
  drop.setup(root .. "/nowhere")
  eq(run(), "missing", "a folder that is not there")
  eq(uv.fs_stat(root .. "/nowhere"), nil, "and it is not made")

  drop.setup(function()
    return vault
  end)
  eq(run(), "written", "the first run of the day")
  local target = drop.target(vault)
  ok(target:match("/vault/[^/]+/current$") ~= nil, "a subfolder per machine: " .. target)
  ok(uv.fs_stat(target .. "/manifest.json") ~= nil, "the manifest of export-all")
  local json = table.concat(vim.fn.readfile(target .. "/dropspec.json"), "\n")
  ok(json:find("runtime-telemetry-export/1", 1, true) ~= nil, "the format of export-all")
  ok(json:find("<string:8:", 1, true) ~= nil, "the argument is there as a fingerprint")
  ok(json:find("invented", 1, true) == nil, "no argument in clear text")
  eq(uv.fs_stat(target .. "/.lock"), nil, "no lock or note in the folder")
  eq(run(), "done", "once a day")

  -- another session holds the lock
  local function mark_of(folder)
    return drop.state_dir .. "/" .. vim.fn.sha256(drop.target(folder)):sub(1, 16)
  end
  local other = root .. "/other"
  vim.fn.mkdir(other, "p")
  drop.setup(other)
  local lock = drop.state_dir .. "/." .. vim.fs.basename(mark_of(other)) .. ".lock"
  vim.fn.writefile({ "1", "x" }, lock)
  eq(run(), "busy", "a lock of another session is not waited for")
  assert(uv.fs_utime(lock, 1, 1))
  eq(run(), "written", "a stale lock does not stop the day")

  -- what goes out: long numbers as their length, no branch, no caller, excluded ones only counted
  eq(
    drop.mask("(123456, 12345, <string:8:12345678>, -9876543.5, 1e+20)"),
    "(<number:6 digits>, 12345, <string:8:12345678>, <number:8 digits>, <number:21 digits>)",
    "mask"
  )
  eq(drop.mask("(<string:3:00000000>)"), "(<string:3:00000000>)", "mask: a digest stays")
  local shared = drop.share_data({
    info = { branch = "case-1", commit = "abc", version = "1.0", note = "x", inner = {} },
    functions = {
      f = {
        calls = 2,
        callers = { values = { ["C:/Users/x/a.lua:1"] = 2 } },
        args = { values = { ["(1234567)"] = 1, ["(7654321)"] = 2 }, n = 2 },
      },
    },
  })
  eq(
    vim.inspect(shared.info),
    vim.inspect({ commit = "abc", version = "1.0" }),
    "info: only the commit and the version"
  )
  eq(shared.functions.f.callers, nil, "no callers")
  eq(
    vim.inspect(shared.functions.f.args.values),
    vim.inspect({ ["(<number:7 digits>)"] = 3 }),
    "alike after masking: added up"
  )
  eq(shared.functions.f.args.n, 1, "and counted once")

  local function again(folder)
    vim.fn.delete(mark_of(folder))
    return run()
  end
  local function manifest()
    return vim.json.decode(
      table.concat(vim.fn.readfile(drop.target(vault) .. "/manifest.json"), "\n")
    )
  end
  drop.setup(vault, "box")
  target = drop.target(vault)
  ok(target:match("/vault/box/current$") ~= nil, "a name of its own: " .. target)
  local gone = telemetry.new({ namespace = "dropgone", dir = store, flush_interval_ms = 0 })
  local other_mod = { go = function() end }
  gone.wrap(other_mod)
  gone.start()
  other_mod.go()
  gone.flush()
  gone.stop()
  gone.unwrap()
  local had_exclude = telemetry.export_exclude()
  telemetry.set_export_exclude({ "secretspace" })
  vim.fn.writefile({ "{}" }, store .. "/telemetry/secretspace.json")
  eq(again(vault), "written", "with a second namespace")
  ok(uv.fs_stat(target .. "/dropgone.json") ~= nil, "both are there")
  eq(vim.fn.glob(target .. "/*.md"), "", "no Markdown in the copy")
  eq(manifest().host, "box", "the name, not the host name")
  eq(manifest().skipped, nil, "no names of excluded namespaces")
  eq(manifest().skipped_count, 1, "only their number")
  local whole = table.concat(vim.fn.readfile(target .. "/manifest.json"), "\n")
  ok(whole:find("secretspace", 1, true) == nil, "nowhere")

  -- a session without the instance keeps what it knows less about
  t.stop()
  t.unwrap()
  eq(again(vault), "written", "a poorer session")
  local record = vim.json.decode(table.concat(vim.fn.readfile(target .. "/dropspec.json"), "\n"))
  ok(record.wrapped ~= nil and #record.wrapped > 0, "wrapped is kept")
  ok(vim.tbl_contains(record.carried or {}, "wrapped"), "and said to be carried")

  -- what is gone leaves; a file of somebody else stays
  assert(uv.fs_unlink(store .. "/telemetry/dropgone.json"))
  local function old(name)
    vim.fn.writefile({ "x" }, target .. "/" .. name)
    assert(uv.fs_utime(target .. "/" .. name, 1, 1))
    return target .. "/" .. name
  end
  local left = old("dropspec.json.write-tmp.1.2")
  local mine = old("notes.md")
  local foreign = old("notes.md.write-tmp.1.2")
  eq(again(vault), "written", "after a namespace went away")
  eq(uv.fs_stat(target .. "/dropgone.json"), nil, "its data is removed")
  eq(uv.fs_stat(left), nil, "a left-over temp file of ours is removed")
  ok(uv.fs_stat(mine) ~= nil and uv.fs_stat(foreign) ~= nil, "foreign files stay")
  -- a Markdown file an earlier manifest listed goes, one it does not name stays
  local listed = old("dropspec.md")
  eq(again(vault), "written", "over an older copy")
  eq(uv.fs_stat(listed), nil, "Markdown of a listed namespace is removed")

  -- an empty or unreadable store: nothing is written, removed or marked
  local function snapshot()
    local out = {}
    for name in vim.fs.dir(target) do
      out[#out + 1] = name .. ":" .. table.concat(vim.fn.readfile(target .. "/" .. name), "\n")
    end
    table.sort(out)
    return table.concat(out, "\n")
  end
  local kept = snapshot()
  paths.dir = function()
    return root .. "/no-store"
  end
  vim.fn.delete(mark_of(vault))
  eq(run(), "empty", "an empty store")
  ok(snapshot() == kept, "the copy is as it was")
  eq(uv.fs_stat(mark_of(vault)), nil, "and the day is not marked")
  paths.dir = function()
    return store
  end
  telemetry.set_export_exclude(had_exclude)

  -- typing holds the next step back
  local idle = drop.idle
  local asked = 0
  drop.idle = function()
    asked = asked + 1
    return asked > 1
  end
  eq(again(vault), "written", "it goes on once nothing is typed")
  ok(asked > 1, "and it asked")
  drop.idle = idle

  drop.setup(nil, "")
  drop.state_dir, paths.dir = had_state, had_dir
  vim.fn.delete(root, "rf")
end
