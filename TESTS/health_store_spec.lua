-- TESTS/health_store_spec.lua -- :checkhealth reports undecodable store files and each namespace's collection start.
--
-- A built store in a temp dir: a real namespace file, plus a `*.json.corrupt` of null bytes like the ones
-- the 2026-10-30 incident left behind.

return function(H)
  local eq, ok = H.eq, H.ok
  local store = require("runtime-analysis.telemetry.store")

  local function tmpdir()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir .. "/telemetry", "p")
    return dir
  end

  local function write(path, body)
    local f = assert(io.open(path, "wb"))
    f:write(body)
    f:close()
  end

  --- health.lua binds vim.health's functions when it loads, so stub them first and load it fresh.
  local function run_check(dir)
    local seen = { warn = {}, info = {}, ok = {} }
    local real = {}
    for kind in pairs(seen) do
      real[kind] = vim.health[kind]
      vim.health[kind] = function(msg)
        seen[kind][#seen[kind] + 1] = msg
      end
    end
    package.loaded["runtime-analysis.health"] = nil
    local health = require("runtime-analysis.health")
    local okc, err = pcall(health.check_store, dir)
    for kind, fn in pairs(real) do
      vim.health[kind] = fn
    end
    package.loaded["runtime-analysis.health"] = nil
    assert(okc, err)
    return seen
  end

  do
    local dir = tmpdir()
    write(dir .. "/telemetry/zeros.json.corrupt", string.rep("\0", 12))
    write(dir .. "/telemetry/text.json.corrupt", '{"half":')
    write(dir .. "/telemetry/fine.json", "{}")
    local files = store.corrupt_files({ dir = dir })
    eq(#files, 2, "only the .corrupt files")
    eq(files[1].name, "text.json.corrupt")
    eq(files[1].zeros_only, false, "text is not null bytes")
    eq(files[2].name, "zeros.json.corrupt")
    eq(files[2].size, 12)
    eq(files[2].zeros_only, true)
    ok(files[2].mtime > 0, "mtime read")
  end

  do
    eq(#store.corrupt_files({ dir = vim.fn.tempname() }), 0)
  end

  do
    local dir = tmpdir()
    local data = store.empty()
    data.started_at = os.time({ year = 2026, month = 8, day = 30, hour = 12 })
    data.sessions = 7
    ok(store.save("spec.ns", data, { dir = dir }), "namespace saved")
    write(dir .. "/telemetry/old.json.corrupt", string.rep("\0", 4))
    local seen = run_check(dir)
    eq(#seen.warn, 1, "one warning for the one corrupt file")
    ok(seen.warn[1]:find("old.json.corrupt", 1, true), "names the file")
    ok(seen.warn[1]:find("only null bytes", 1, true), "says null bytes")
    eq(#seen.info, 1)
    ok(
      seen.info[1]:find("spec.ns: collecting since 2026-08-30, 7 session(s)", 1, true),
      seen.info[1]
    )
  end

  do
    local seen = run_check(tmpdir())
    eq(#seen.warn, 0)
    eq(#seen.ok, 1)
  end
end
