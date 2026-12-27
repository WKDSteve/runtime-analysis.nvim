# `runtime-analysis.telemetry`

Opt-in call counting and usage statistics. Answers *"how often was
`lib.strings.trim` called in the last 7 days, and with what arguments?"* — and,
when one argument dominates, says so and points at `lib.lua.memo`.

Counts survive restarts (`lib.nvim.cache.disk`, namespaced per plugin), which is
what it is for: the interesting question is asked days after collection
started.

```lua
local telemetry = require("runtime-analysis.telemetry")

local t = telemetry.new({ namespace = "lib.nvim" })
t.wrap(require("my.module"), "module")   -- or: t.wrap_loaded("my.plugin")
t.start()         -- counting only: the leave-it-on-for-a-week mode

-- days later
vim.print(t.report({ since = "7d", top = 20 }))
```

## Off costs nothing — literally

Instrumentation is **installed**, not compiled in. Until `start()` runs, the
shipped functions *are* the original functions — the same objects, not a
"nearly-free branch" — and `stop()` puts them back. That is why there is no
`if enabled then count() end` scattered through ~250 files, and why
`debug.sethook` (which fires on every Lua call in the process) was never an
option. Same pattern [`lib.nvim.system.proc_trace`](https://github.com/WKDSteve/lib.nvim/blob/main/lua/lib/nvim/system/README.md)
already uses for `vim.fn.system`.

When it *is* on:

| Mode | Per-call cost | Measured (200k calls, 2 scalar args) |
| --- | --- | ---: |
| Counting | one table index + one integer add | **~0.01 µs** |
| + timing | two `vim.uv.hrtime()` reads and one `pcall` (a call that raises is counted too; the error is raised again, without its original traceback) | ~0.2–0.4 µs |
| + argument profiling | one fingerprint computation | ~0.8–0.9 µs |
| + `call_tree` | one `debug.getinfo(2, "Sl")` call | ~0.3–0.5 µs (counting + this) |
| `errors` / `outermost_only` | one `pcall` (the call must return through us even when it raises) | ~0.3 µs (the unconditional `pcall` tax alone, not counting a raise) |
| `errors`, on an actual raise | + one fingerprint of the error value | — (only paid on the already-rare, already-`pcall`'d failure path; the success path above is unaffected) |
| `sample = N` | the branches above run on only 1 in `N` calls; every other call takes the counting-only path | — (a caller controls the trade-off directly via `N`) |

**Ranges, not single numbers, and reproducible rather than quoted from
memory** — `scripts/bench_overhead.lua` (the answer;
decision record in `docs/FEATURE_LOG.md`) is what actually measures this
table, run fresh for it rather than hand-typed. It is a plain repo script,
not a dev-only tool: **run it yourself** —
`nvim --headless -l scripts/bench_overhead.lua` — to get numbers for your
own machine instead of trusting either this table's or any other run's.
The table above is one real run's output, kept as a range because a second
run on the same machine already lands a little differently; treat any
single decimal here as false precision.

Counting is genuinely free at editor scale. Argument profiling is **~40–60×
counting** in every run measured so far — still nothing on a surface driven
by keypresses and autocmds (well under a microsecond × a few thousand calls
a day), and a real cost on helpers that run in inner loops. That asymmetry
is why it is opt-in per function rather than a global switch, and why
`profile_args` accepts a predicate:

```lua
t.start({ profile_args = function(key) return key:match("^bindings%.") ~= nil end })
```

**If you are turning on more than counting, know what it costs on your own
setup before leaving it on.** Counting alone is safe to leave running
indefinitely — that is this module's whole premise (see "Zero-cost when
stopped" above). Argument profiling, `call_tree`
and `errors` are each real, measured multiples of that floor, not
rounding error — on a function called heavily enough, stacking several of
them is the kind of cost you want a number for, not an assurance, before
deciding whether to leave it enabled between sessions or turn it on only
while you are actually looking at something. `scripts/bench_overhead.lua`
exists so that number is a five-second measurement on your machine, not a
guess from this table.

### Call trees — "who called this"

A flat count answers "`fs.read` was called 4 812 times"; it cannot answer
the question that usually follows, "by whom". `call_tree` records the
immediate caller — one frame of `debug.getinfo(2, "Sl")`, source file +
line — as a bounded-cardinality bucket, the identical shape and identical
`max_arg_values` bound `profile_args` already uses for arguments:

```lua
t.wrap(mod, "fs", { call_tree = true })
-- or, opt-in per key at start() time, same predicate/list/true shapes
-- profile_args already accepts:
t.start({ call_tree = function(key) return key == "fs.read" end })
```

```
fs.read  —  4 812 calls
    ← 61 %  lua/lib/nvim/fs/init.lua:42
    ← 23 %  lua/docmap/core/scan.lua:118
    ← 16 %  <other: 9 distinct>
```

**Source + line, not a resolved caller name.** `debug.getinfo(2, "Sln")`
(name resolution added) measured ~0.51 µs against `"Sl"`'s ~0.32 µs —
`~60 %` more expensive for information a call site's own source location
already narrows down unambiguously, and it is the identical join key
`docmap.nvim`'s own static `calls` extraction already uses (a call
edge's line number, not a resolved caller name) — see `docmap.nvim/docs/ECOSYSTEM.md`
step 8 for that join in practice. `sample = N` applies to `call_tree`
exactly as it already does to `profile_args`/`time`/`errors`: only every
Nth call pays for the `debug.getinfo` lookup, `calls` itself stays exact
regardless.

## API

### `telemetry.new(opts)` → instance

Instance-based, not a singleton — same shape as `logger.new()`, and for the same
reason: any plugin must be able to point one at its own surface with its own
persisted counts.

| Option | Default | Meaning |
| --- | --- | --- |
| `namespace` | `"unnamed"` | required in practice; also the on-disk cache key |
| `dir` | `stdpath("state")/runtime-analysis.nvim` | store directory override (see [Where the data lives](#where-the-data-lives)) |
| `retention_days` | `30` | day buckets older than this are pruned on flush; `telemetry.set_retention_days(n)` (or `telemetry.retention_days` in the setup options) changes the default for every instance created afterwards |
| `flush_interval_ms` | `60000` | debounced periodic flush; `0` disables |
| `remind_after` | `{ days = 7, calls = 50000 }` | lifecycle reminder; `false` opts out |
| `persist` | `true` | `false` keeps everything in memory |

### Where the data lives

Counters are stored in `stdpath("state")/runtime-analysis.nvim/telemetry/<namespace>.json`
(snapshots in `<namespace>/snapshots/`, the disable list in `_control.json`, default backups
in `Backups/`). On Windows that is `%LOCALAPPDATA%\nvim-data\runtime-analysis.nvim`.

Not `stdpath("cache")`: on Windows that is `%TEMP%\nvim`, which Windows and temp cleaners empty,
and the counters are a history that cannot be rebuilt, so a before/after comparison over a few
days would lose its "before". Rendered reports (`.md`/`.html`) and default exports stay in the
cache; they can be regenerated at any time.

Older versions wrote to `stdpath("cache")/runtime-analysis.nvim/cache/telemetry` (and, before
that, `stdpath("cache")/lib.nvim/cache/telemetry`). The first use in a session moves everything
from there into the store; nothing already in the store is overwritten, and whatever could not
be moved for that reason stays where it was and is named by `:checkhealth runtime-analysis`.
| `max_arg_values` | `32` | distinct fingerprints kept per function |
| `report_file` | `false` | keep this namespace's Markdown report on disk, rewritten at every flush — see "Browser report" |
| `info` | `{}` | free-form metadata bundled with the report (branch, version, …) — see "Report metadata" below |

A second `new()` with a namespace that already has a *running* instance
**warns** — two plugins sharing a namespace would silently merge into one
cache file and produce wrong numbers, and that failure is otherwise
invisible. A namespace whose existing instance has already been `stop()`'d
is a different case — the usual way one arises is a restart cycle (stop the
old instance, `new()` a fresh one for the same namespace) — and is handled
silently: the dead instance is dropped from the registry rather than left
to shadow the new one in `M.get()`/`M.instances()` forever.

### Several Neovims at once

A flush reads the file of a namespace, adds the session's counts and writes it whole, under one lock for
the store (`.flush.lock`), so sessions that flush at the same time add up. A session that finds the file held
keeps its counts for the next flush. At exit it waits 100 ms at most and then puts them into
`<namespace>.json.delta.<pid>.<time>`, which the next flush of any session takes in. A file that exists but cannot be
read is never overwritten.

### A daily copy in a folder of your own

`export = { drop = ... }` in the lazy setup (a path, or a function returning one; off by default) puts the state of this
machine once a day into `<folder>/<host>/current/`: the JSON files of `export-all` (no Markdown), with the same excluded
namespaces. A folder shared by several machines works: each writes into its own subfolder. `export.drop_name` sets the
name of that subfolder and of the `host` in the files; without it both are the host name.

- It runs about a minute after the start, one namespace per turn of the event loop and only while nothing was typed for
  two seconds. Nothing happens on exit.
- With an empty or unreadable store nothing is written or removed.
- A folder that does not exist is not created; `:checkhealth runtime-analysis` says so.
- Two Neovims do not write at the same time: the run holds a lock under `stdpath("state")`, and a session that finds it
  held skips.
- Files of a namespace that is gone or excluded by now are removed, and temp files of a write that never finished; only
  files the last `manifest.json` there names.
- A session that knows less (`wrapped`, `gaps`, `startup` come from running instances) keeps what was there and names it
  in `carried`.
- It carries less than `export-all`: numbers of six or more digits only as their length, of `info` only `commit` and
  `version`, no callers, and of the excluded namespaces only their number (`skipped_count`).
- It only writes files. Committing them is up to you.

### Scope — whole table, some functions, or one function

Instrumenting everything is rarely what you want and is the version with the
highest on-cost. Scope narrows at four granularities:

```lua
t.wrap(require("lsp.servers"), "servers")                                  -- a whole module
t.wrap(require("lsp.servers"), "servers", { only = { "attach", "detach" } })
t.wrap(require("lsp.handlers"), "handlers", { except = { "on_publish" } })
t.wrap(require("lsp.util"), "util", {                                      -- a predicate
  filter = function(name) return not name:match("^_") end,
})

local traced = t.wrap_fn(factory().find, "find_root.find")                 -- a bare function
```

`only` / `except` take **exact names**, never patterns; `filter` is the single
escape hatch, rather than two overlapping mechanisms each needing their own
edge cases explained.

`wrap_fn` exists because some interesting functions are not reachable as a named
table field (a closure returned by a factory, a callback held in a local). It
returns a stable dispatcher you must store and call in place of the original —
that indirection is what lets `start()`/`stop()` toggle instrumentation without
your saved reference going stale.

Instrumenting lib.nvim's own `require("lib")` aggregate specifically is not
this module's job — that aggregate's key set is metatable-hidden and only
resolvable via lib.nvim's own `lib.strategies.control` strategy, so lib.nvim
ships a thin caller, `lib.strategies.telemetry_wrap`, built entirely on the
public `wrap()` above (materialize the hidden keys via `rawset`, then
`inst.wrap(lib)`). Anything else — a plain table, a plugin's own modules —
wraps directly with `wrap()`/`wrap_loaded()`.

### `wrap_loaded` — a whole plugin, not just its façade

Wrapping one module usually measures the wrong thing. A plugin's `init.lua`
is typically a thin façade over the modules that hold the real code —
`require("markdown")` exposes **11** one-line delegators while the 35 loaded
`markdown.*` modules hold **125** functions, and the ones its keymaps actually
call live only in the latter.

```lua
t.wrap_loaded("markdown")                       -- the whole loaded subtree
t.wrap_loaded("markdown", {
  module_only   = { "markdown.bindings.actions" },   -- exact module names
  module_except = { "markdown.config" },
  module_filter = function(name)                     -- predicate over the path
    return not name:find("@types", 1, true)
  end,
  only = { "attach" },                               -- per-function scoping
})                                                   -- still applies underneath
```

Module-level scoping uses the same `only`/`except`/`filter` vocabulary as the
per-function scoping, one level up, so there is one thing to learn rather than
two. Both apply: modules are selected first, then functions within them.

Keys are the module path minus the prefix, plus the function name —
`markdown.bindings.actions.next_heading` → `bindings.actions.next_heading`.
The namespace already says which plugin this is.

**Why "loaded" and not "every module on disk":** discovering submodules by
scanning `lua/` would mean `require`-ing every file to see what is in it,
forcing eager loading of modules the plugin deliberately deferred and running
their top-level code as a side effect of counting. Reading `package.loaded`
costs nothing and cannot break a lazy-loading plugin. The trade-off is that
coverage is *"what is loaded at this moment"* — call it after the plugin has
initialized, and call it again later to pick up modules required since
(re-registering an existing target is a no-op, so nothing double-counts).

### `telemetry.auto(opts)` — instrument a plugin on load, any plugin manager

`new()` + `wrap()`/`wrap_loaded()` + `start()` in one call — the shape every
"auto-instrument each plugin as it loads" caller needs, regardless of which
plugin manager drives it:

```lua
-- from inside a lazy.nvim `User LazyLoad` callback, packer's `config`, or
-- anywhere else that knows a plugin just finished loading:
local inst = telemetry.auto({
  namespace = "markdown.nvim",
  main = "markdown",          -- the plugin's root Lua module
  deep = true,                -- wrap_loaded(main) instead of just its façade
  profile_args = true,
  timing = false,
  -- persist / dir forward straight to new() -- real callers rarely need
  -- either (persist defaults to true), but a test suite calling auto()
  -- repeatedly against the real stdpath("cache") does: pass persist = false
  -- or an isolated dir, the same as any other instance.
})
-- inst is nil if nothing of `main` is loaded yet -- no empty namespace left
-- behind, and safe to call on every load event without your own dedup guard
-- around the *creation*, though you still want one around firing this call
-- itself: calling it twice for an already-instrumented plugin creates a
-- SECOND live instance for the same namespace (see "Persistence is
-- namespaced" below) -- exactly the kind of dedup a `User LazyLoad` handler
-- already needs on its own for other reasons.
```

What this deliberately does **not** do: hook a load event, or resolve `main`
from a plugin spec. Both are plugin-manager-specific (lazy.nvim's own
`lazy.core.loader.get_main`, for one) — a generic library has no business
assuming which one you use. Deciding *which* of your plugins get *which*
settings is your own policy too; `auto()` only takes the settings already
resolved for one plugin, not a list to resolve them from.

By default, `deep = true`'s `module_filter` excludes `@types` modules —
pure LuaCATS annotation scaffolding, noise in every report — overridable by
passing your own `module_filter`.

### `telemetry.lazy` — the lazy.nvim adapter

`auto()` still leaves hooking a load event and resolving a plugin's Lua
module to you. If lazy.nvim is your plugin manager, this module does both:

```lua
require("runtime-analysis.telemetry.lazy").setup({
  plugins = {
    -- keyed by repo, as declared in the lazy.nvim spec's first element
    ["WKDSteve/markdown.nvim"] = { namespace = "markdown.nvim", deep = true, profile_args = true },
    ["WKDSteve/lib.nvim"] = nil, -- see lib_nvim below instead
  },
  lib_nvim = { profile_args = false }, -- false/omit to skip entirely
})
```

Every instance this module creates records the code it measures in `info`:
`{ branch, commit }` of the plugin's checkout (an `extra` target: of the
repository its first loaded prefix comes from), read from the `.git` files
without a `git` process (`telemetry.code_info(dir)`). A later comparison can
then tell which numbers came from which code. `retention_days = 60` next to
`plugins` keeps per-day timing for 60 days instead of 30, for every instance
(plugins, `extra`, lib.nvim) — needed when a measurement period runs longer
than a month.

Wire it from `runtime-analysis.nvim`'s own plugin spec, not a separate
config file or a call before `lazy.setup()`:

```lua
{
  "WKDSteve/runtime-analysis.nvim",
  lazy = false,
  dependencies = { "WKDSteve/lib.nvim" },
  opts = { telemetry = { plugins = {...}, lib_nvim = {...} } },
  config = function(_, opts) require("runtime-analysis").setup(opts) end,
},
```

**Catch-up, not just the event.** `User LazyLoad` fires the moment a
plugin's own `config()` finishes — for a `lazy=false` *dependency* of this
plugin (`lib.nvim`, typically), that happens **during** `lazy.setup()`,
quite possibly before this plugin's own `config()` (the only place `setup()`
above could realistically run from) ever executes. Registering only the
autocmd would silently miss it. `setup()` instead scans everything already
loaded the moment it runs, wraps what's already there, then registers the
autocmd for everything after — no "must run before `lazy.setup()`" ordering
requirement, unlike hooking `User LazyLoad` directly yourself.

**`lib_nvim` is separate from `plugins`** because instrumenting
`require("lib")`'s own aggregate goes through lib.nvim's own
`lib.strategies.telemetry_wrap` (metatable-hidden keys; `wrap_loaded("lib")`
would also reach every internal helper in a large library, when the
interesting question is which of its *public* keys get used), not
`auto()`. Soft dependency either way: if lazy.nvim is not your plugin
manager, or lib.nvim's `telemetry_wrap` is not reachable, `setup()` and the
`lib_nvim` option are simply no-ops, not errors.

**No other plugin manager is supported.** packer.nvim has no per-plugin
load event to hook (and is no longer actively maintained); vim-plug has no
lazy-loading concept at all. Detecting which manager is active is easy;
writing and maintaining an adapter for ones nobody here uses is not worth
the surface. Use `auto()` directly if you need this on something else.

### `extra` — your own config, or anything else a manager cannot resolve

`plugins` above can only describe what lazy.nvim resolves. Your own Neovim
config is not one of those things: no repo, no spec, and usually several
unrelated root prefixes rather than one `main`. It is also, often, the most
interesting Lua tree in the session — and the only one whose dead code
nobody else will ever report on. `extra` is that target, stated outright:

```lua
require("runtime-analysis").setup({
  telemetry = {
    extra = {
      {
        namespace = "nvim-config",
        mains = { "config", "bindings", "plugins", "autocmds", "lsp" },
        profile_args = true,
      },
    },
  },
})
```

`nvim-config` is then an ordinary namespace everywhere: `:RATelemetry
nvim-config`, `coverage`, `compare`, `snapshot`, `export`, the HTML
dashboard, and `:RATelemetry setup|full nvim-config`.

**Not lazy.nvim-dependent.** `extra` resolves through `package.loaded`
alone; the lazy.nvim guard covers `plugins` only. It works under any plugin
manager, or none.

**Wrapped at VimEnter by default, and that default matters.**
When `runtime-analysis.setup()` runs it is normally still *inside*
`lazy.setup()` — before your config's later phases (options, autocmds, LSP,
keymaps) have required anything. Since `wrap_loaded()` only ever sees what
is already in `package.loaded`, wrapping then would yield a nearly empty
namespace. Override per target with `wrap_at`:

| `wrap_at`    | when                                                       |
| ------------ | ---------------------------------------------------------- |
| `"VimEnter"` | default — VimEnter + `vim.schedule`, once the UI is up     |
| `"setup"`    | immediately; only right for an already-loaded target       |
| `"manual"`   | never automatically; `:RATelemetry setup\|full <ns>` only  |

One instance per target, not per prefix — several `mains` share one
namespace and therefore one cache file, so counts add up instead of
colliding.

`deep` defaults to **true** here (a config prefix has no façade worth
wrapping instead, unlike a plugin's `init.lua`). Everything else matches
`plugins`: `profile_args`, `timing`, `persist`, `dir`.

A namespace is only created once at least one of its `mains` is actually
loaded — a target whose prefixes are all absent leaves nothing behind
rather than an empty namespace.

### `telemetry.setup_all` — bulk backup + reset + re-wrap + restart

`M.setup()`'s catch-up scan wraps a plugin's loaded modules right away (already
loaded when `setup()` ran) or on its own `User LazyLoad`. The event only says
that the plugin's `config()` ended, so a `deep` plugin is looked at again: once
after `VimEnter`, and in an idle moment (`CursorHold`, at most every 30 seconds)
when `package.loaded` has grown. `lazy.rescan()` looks at once. A namespace that
was stopped or disabled stays that way, and only new modules are wrapped.
A plugin without `deep` stays at its façade, and an `extra` target is not looked
at again: there `:RATelemetrySetupAll` / `:RATelemetrySetupAllFull` or
`:RATelemetry setup <ns>` re-scan, so a function that has been invisible joins
the wrap the next time one of them runs.

**Reading a low number.** A namespace with functions but 0 calls does not say the
wrap failed. A command or autocmd that reaches its function through the module
(`log.show_ring()`) is counted however early it was bound; only a function saved
in a local or passed as a callback before the wrap is out of sight. So check one
call you know you made before calling a plugin unused.

**One module tree, one namespace.** Two targets that wrap the same tree both count
every call. An `extra` prefix that is also the `main` of a plugin (`lsp`, when
`lsp.nvim` is installed and the config has no `lua/lsp`) takes that plugin's calls
into the config's namespace. Name only prefixes the config really owns.

```lua
local lazy = require("runtime-analysis.telemetry.lazy")
lazy.candidates()
-- {
--   { repo = "WKDSteve/markdown.nvim", namespace = "markdown.nvim",
--     main = "markdown", settings = { namespace = "markdown.nvim", deep = true, profile_args = true } },
--   ...
-- }

require("runtime-analysis.telemetry.setup_all").run({
  full = false,            -- true forces profile_args + timing for every candidate
  backup_dir = nil,        -- set to write a pre-reset JSON backup per namespace that has data
  on_done = function(results) ... end,
})
```

`lazy.candidates()` resolves every `opts.telemetry.plugins` entry that
lazy.nvim can currently point at a *loaded* root module, plus every
`opts.telemetry.extra` target with at least one loaded prefix (the same
policy tables `M.setup()` above received — stored, not re-derived, so a
caller of `setup_all` never has to pass the list a second time). That is
everything `setup_all.run()` needs to act on without re-deriving lazy.nvim's
own plugin table itself. `lib_nvim` is never a candidate: it wraps through
`lib.strategies.telemetry_wrap`, not `wrap_loaded()`, so the generic re-scan
step here does not apply to it.

A candidate carries `main` (one root module) and, when it has more than one,
`mains` — read it as `mains or { main }`. `main` deliberately stayed a
plain `string` rather than becoming `string|string[]`, so every existing
reader of the published type keeps working unchanged.

For each candidate, `setup_all.run()`: flushes a live instance if one
exists (so a backup reflects calls not yet on disk), backs it up to
`backup_dir` when given and there is anything to back up, `reset()`s it,
re-wraps every one of its roots (`wrap_loaded()` if `settings.deep` or
`run_opts.full`, else the façade-only `wrap()` — same rule `auto()` itself
uses), then `start()`s it with either the target's own configured
`profile_args`/`timing` (`run_opts.full = false`) or both forced on
(`run_opts.full = true`).

`run_opts.namespace` narrows the whole run to a single candidate — what
`:RATelemetry setup|full <ns>` passes, and the only way to select an
`extra` target, which has no repo to name it by.

`:RATelemetrySetupAll`/`:RATelemetrySetupAllFull` (`docs/commands.md`) are
the UI over this: one `vim.ui.input()` prompt for the whole run — never one
per plugin — asks where to back up, and only appears when at least one
candidate actually has data to lose.

### Lifecycle

```lua
t.start()                                  -- counting only
t.start({ profile_args = { "fs.find_root" },  -- a key list,
          time = true,                        -- `true` for everything,
          errors = function(key)              -- or a predicate over the key
            return key:match("^io%.") ~= nil
          end })
t.stop()                                   -- restores originals, keeps the data
t.is_running()
t.unwrap()                                 -- also forget the registered targets
```

`stop()` is idempotent — a second `stop()`, or one on an instance that never
started, is a no-op rather than an error, because hot-reloaded configs call
setup paths repeatedly.

### Persistent enable/disable

`stop()` only affects the current process — tomorrow's session calls
`t.start()` again and it's back. For "I looked at `markdown.nvim`'s numbers,
I'm done, stop wrapping it, and don't start it again next time either" without
editing whoever calls `t.start()` at startup:

```lua
telemetry.disable("markdown.nvim")   -- persists; stops a live instance right now
telemetry.enable("markdown.nvim")    -- clears it; resumes a live instance right now
telemetry.is_disabled("markdown.nvim")
telemetry.disabled()                 -- every namespace currently disabled
```

Or from the command line: `:RATelemetry disable markdown.nvim` /
`:RATelemetry enable markdown.nvim` / `:RATelemetry disabled`. Works even
before that namespace's instance has ever been created (disable a plugin
before it loads this session) — `inst.start()` checks the flag and is a
no-op while it's set, so the caller that wires `t.start()` up once at startup
never has to change. The flag lives in its own cache entry, separate from a
namespace's collected data, so `t.reset()` clears counts without silently
re-enabling anything.

One documented edge: the flag is persisted under the instance's own
`opts.dir` once that instance exists (so it's checked consistently), but
falls back to the default cache dir when disabling a namespace that has no
live instance yet. If that instance later shows up with a **custom** `dir`,
disable it again after it's created rather than before.

### Reading the data

```lua
t.report({ sort = "calls", top = 30, since = "7d" })  -- table
t.lines({ top = 20 })                                 -- rendered strings
t.coverage()                                          -- { called, uncalled }
t.resolved_modules()                                  -- { [key] = real Lua module path }
t.reset()                                             -- clear memory + disk
t.flush()                                             -- persist now, keep recording
```

`sort` is `"calls"` (default), `"name"` or `"time"`. `since` accepts `"7d"`,
`"24h"`, `"2w"` or a bare day count and is answered from the per-day buckets: a window
of N days is N calendar days with today as the last one, so `"1d"` and `"24h"` are today
since midnight, not the last 24 hours.

`coverage()` is the inverse question: which registered functions were called
**zero** times. An exported, documented, never-used function is a maintenance
cost.

Module level:

```lua
telemetry.instances()        -- every live instance
telemetry.get("lsp.nvim")
telemetry.report_all(opts)
telemetry.start_all()        -- also `:RATelemetry start` (bare)
telemetry.flush_all()
telemetry.stop_all()         -- also `:RATelemetry stop` (bare)
```

### What is NOT measured

A number only speaks about the code that was wrapped. `t.gaps()` and `:RATelemetry gaps [namespace]` say how much of
what is loaded that is, so "not measured" is never read as "never called".

Counted, for an instance that used `wrap_loaded()` (every module of `package.loaded` under its prefixes): modules and
functions loaded, measured and not, with the reason per name: `module-filtered`, `filtered`, `loaded-later` (loaded or
added after the last look; `:RATelemetry rescan`), `not-a-table` (a module that is a function has no field to wrap).
An instance that wraps one by one (`wrap()`) reports only what it measures: how much is loaded is unknown, not zero.

Not countable, true for every measured function (`limits`): a copy of the function taken into a `local` before it was
wrapped is called past the wrapper; calls before the first wrap are missing; functions local to their module are not
reachable; methods of objects a function returns are not wrapped.

`export-all` carries this as well, in added fields only: `gaps` in `<ns>.json` and `coverage` per namespace in
`manifest.json` (both only for a namespace with a running instance), and `data.since`, key to the first day it was
measured (absent in data written before; a key with older day records starts at the oldest of them).

### lib.nvim, the modules behind the aggregate

`lib_nvim = {}` measures what is called through `require("lib")`. A consumer that requires `lib.lua.patterns.throttle`
directly is not in there. `lib_nvim = { deep = true }` adds a second namespace, **lib.nvim.modules**: every loaded
`lib.*` module (the loading strategies excepted), followed by the same rescan as other deep targets.

- **No double counting.** A function the aggregate already measures is left to it (`gaps` reports it as "measured by
  another namespace"), so the two namespaces add up.
- **Inner calls.** Calls from one lib module into another are counted like any call: the question is whether a
  function is used. With `inner = true` they are also counted per function as `inner` (the caller is lib itself; a tail
  call has no caller to ask and counts as from outside), so `calls - inner` is what consumers called. That needs the
  caller of every call, about 1 µs instead of some 30 ns, which is why it is off by default.
- **Cost** at startup: about 5 ms to wrap some 400 functions beside the aggregate (measured on the author's machine).
- **Keys** are the module path without `lib.` (`lua.patterns.throttle.new`), not the facade name the aggregate uses.
- A module that is a function has no field to wrap (`not-a-table` in the gaps).

Off by default.

### Wrapping at load (`at_load`)

Wrapping after a plugin's `config()` misses a consumer that already copied a function into a `local`, and every call
made before. `lazy.setup({ at_load = true, ... })` puts a searcher right behind `package.preload`: a module of a deep
target (and of `lib.nvim.modules` with `deep`) is wrapped before `require` hands it to anybody, and a module that is a
function is measured too. It loads nothing on its own, a failing wrap never fails the `require`, and a module's own
error arrives unchanged (one stack frame more).

Not covered: modules loaded before `setup()` ran (those are wrapped as before), a module's references to its own
functions, modules first required in a fast event (the next rescan takes them), and a loader that somebody puts in
front of the searcher afterwards (`vim.loader.enable()` after `setup()`). Off by default.

Meant for a measurement over a few days, not for permanent use: with a whole configuration (headless start, one
Windows desktop under high load, 5 runs each, alternating) wrapping took a median of 68 ms with `at_load` against
37 ms without (with `lib_nvim.deep` in both), about 30 ms more; 60 ms of it were spent in the hook itself, for some
380 modules. In return the hook wrapped more (about 750 instead of 560 to 660 functions of lib.nvim's modules).

### Methods of objects (`factories`)

A class table is usually local to its module, so the only way to it is an object. Name the factory functions per
module, and what they return is measured **per class, never per instance**:

```lua
lazy.setup({
  lib_nvim = {
    deep = true,
    factories = {
      ["lib.lua.memo.lru"] = { "new" },
      ["lib.nvim.patterns.throttle"] = { "new" },
    },
  },
})
-- or per plugin: wrap_opts = { factories = { ["my.plugin.queue"] = { "new" } } }
```

- An object whose metatable has an `__index` table: the methods there are wrapped once, `lua.memo.lru:Lru.get`.
- A table of fresh closures: counted under one key per class (calls only, no time),
  `nvim.patterns.throttle:Lib.Patterns.Throttle.Handle.call`. A returned function is `<module>.<factory>()`.
- Names are docmap.nvim's, so `<module>#<class>` of the export is the id in its map: a prototype is `---@class Name`
  above its table, else the variable; an object is the factory's `---@return Name`, else the factory as declared
  (`M.new`). docmap's `-- docmap: class|table` comment is not read. docmap lists an object only when the returned table's functions are
  written out in it or added to a local table; one that returns named locals (throttle) is measured here but has no
  entry in its map.
- The export adds, per function, `class`, `module` (full `require` name) and `role` (`constructor`, `method`, `static`); a constructor also has
  `instances`, the number of objects it built.
- An object with a locked metatable (`__metatable`) is left alone, and no key is added to any object. Objects built
  before the wrapping, and factories nobody named, are not measured.
- After `unwrap()` the factory is the original again, but objects built meanwhile keep the counting layer around their
  closures (it counts nothing any more). The same layer is what a caller sees who compares such a function by
  identity (`off(handle.cb)`): it is not the function the object was built with.
- A factory that builds new closures around another factory's object (lib.nvim's `debounce.new_with_counter` around
  `debounce.new`) counts one call twice under one key. Name only the inner one.
- Cost, measured once on one Windows desktop: a method call some 100 ns instead of next to nothing; building an
  instance about 0.2 µs more for a prototype class and 3 µs more for a handle of three closures. Nothing at all
  without `factories`.

### Timing by day and outliers

With `timing` on, every function keeps, beside its lifetime `n`/`total_ms`/`min_ms`/`max_ms`:

- `timing.buckets` / `timing.bucket_ms`: calls and summed time per duration bucket
  (`< 1 ms`, `< 10 ms`, `< 100 ms`, `< 1 s`, `≥ 1 s`).
- `timing.days["YYYY-MM-DD"] = { n, total_ms, max_ms }`: the timed calls of each day, pruned
  with the call-count days (`retention_days`).

Both are additive: an older file loads unchanged, and its numbers keep their meaning. The
per-bucket and per-day sums are rounded to a microsecond. Measured on 45 real namespaces
(1332 timed functions, ~11 000 function-days): the files grow by about a third (1.41 MB →
1.87 MB, estimated from the data's own per-day counts).

`report()` entries carry `buckets`, `median_bucket`, `outliers` (calls `≥ 1 s`),
`outlier_share` (their share of the bucketed time), `mean_ms_without_outliers` and `days`
(per-day rows, oldest first). The Markdown export adds the columns `Max ms`, `Median` and
`≥ 1 s`, and one "timing distribution" section per function with outliers: the bucket counts,
the mean without the outliers, and the days. A re-measurement after a fix can then tell a
shifted mean from a few slow calls on one day.

The terminal view (`:RATelemetry`) and the HTML dashboard show the same: `MEDIAN` and `≥ 1 S`
columns, in the dashboard also `Max` and, in a row's detail, the mean without the outliers. With
`since = "7d"` the mean and max come from the `timing.days` rows inside the window; the buckets
are lifetime-only and are left out of a windowed report. A function with no per-day timing (older
file) keeps its lifetime mean and max.

### Report metadata — which branch/version this data came from

A count on its own does not say *when* it is from — 12,000 calls to a
function that no longer exists by that name a week later is a stale number
wearing a fresh-looking one's clothes. `Options.info` bundles whatever the
caller considers the important context alongside the counts:

```lua
telemetry.new({
  namespace = "lsp.nvim",
  info = { branch = "main", version = "v1.2.3" },  -- any string keys, any string values
})
```

This module never inspects a repo to guess at that — the caller almost
always already knows which directory its own plugin lives in, and guessing
wrong silently is worse than not having the field. `lib.nvim.git.info(dir)`
is a ready-made source for the common case:

```lua
local info = require("lib.nvim.git").info(plugin_dir)
-- { branch = "main", version = "v1.2.3" or a short hash if untagged, commit = "abc1234" }
telemetry.new({ namespace = "lsp.nvim", info = info })
```

Shows up in `t.report().info`, and as a line in both `t.lines()` and
`t.markdown()` (sorted by key, so rendering is deterministic) — absent
entirely when empty, rather than an empty line nobody asked for.

**Last-write-wins, not merged field-by-field.** A branch switch between
sessions replaces the whole `info` table on the next flush; the previous
session's fields do not linger alongside the new ones the way `wrap_loaded()`
keys or counts accumulate. `Options.info` is set once at construction
(`telemetry.new`) — there is no `t.set_info(...)` to change it mid-process,
the same way `dir`/`persist` are construction-time only.

### Reading without an instance — and resolving keys to real modules

A fresh Neovim process with no live instance for a namespace (a `:DocMap
check` run, a CLI tool, a health check) can still read what an *earlier*
session collected:

```lua
local data = telemetry.load("lsp.nvim")   -- RA.Telemetry.Data|nil
if data then
  vim.print(data.functions)   -- same shape as t.report() works from
end
```

`nil` means *nothing was ever persisted for this namespace* — deliberately
distinct from a well-formed empty table. A caller has to be able to tell
"telemetry was never enabled here" from "enabled, and zero calls happened",
or an unanalyzed tree renders as a graveyard instead of "no data".

The other half of "read this from outside the process that collected it" is
matching a telemetry key back to the real Lua module it came from — the key
alone (`"bindings.actions.next_heading"`) does not say that. `wrap_loaded()`
knows the answer at wrap time (its keys ARE derived from a real
`package.loaded` path) and records it automatically:

```lua
t.wrap_loaded("markdown")
t.resolved_modules()   -- { ["bindings.actions.next_heading"] = "markdown.bindings.actions", ... }
```

The same map is in `data.modules` from `telemetry.load()`, keyed the same
way — no live instance required to read it either. A plain `t.wrap(container,
prefix)` resolves nothing on its own (`prefix` is a caller-chosen label, not
necessarily a real module path — `t.wrap(require("lsp.servers"), "servers")`
does not make `"servers"` mean `"lsp.servers"`), unless the caller vouches
for it explicitly:

```lua
t.wrap(require("lsp.servers"), "servers", { module_id = "lsp.servers" })
```

A key with no entry in `resolved_modules()` / `data.modules` is **unmatched**,
not "zero calls" — a consumer joining telemetry against a static key set (the
motivating case: docmap.nvim.s `dead-function` check)
must keep those two claims distinguishable, or the join produces false
positives it can't tell apart from real ones. That design document stayed in
lib.nvim when this module moved out of it — it is about the *consumer* of
this data, not about the collection this module does, so it was never
telemetry's own file to take along.

### Named snapshots.5

`telemetry.load()`/`t.report()` above are always the *current* aggregate —
one continuously-overwritten slot per namespace. There is no way to ask
"what did this look like last Tuesday" once today's counts have merged in.
A snapshot is a second, independent capture, saved under a name and never
merged into again:

```lua
telemetry.snapshot("lsp.nvim")              -- name defaults to a timestamp
telemetry.snapshot("lsp.nvim", "pre-refactor")

telemetry.list_snapshots("lsp.nvim")
-- { { name = "pre-refactor", saved_at = 1723300000 }, { name = "2026-08-10T14-02-11", saved_at = 1723299000 } }

local before = telemetry.load_snapshot("lsp.nvim", "pre-refactor")
-- RA.Telemetry.Data|nil, same shape telemetry.load() returns
```

If a live instance exists for the namespace, `telemetry.snapshot()` flushes
it first — the capture has to reflect calls already collected but not yet
on disk, or "snapshot now" would sometimes mean "as of the last periodic
flush" depending on timing. With no live instance, whatever is already on
disk (the aggregate from the last flush, by any process sharing the
namespace) is captured as is — reading, not requiring, a live instance,
the same posture `telemetry.load()` itself takes.

**Always explicit, on purpose.** Nothing in this module ever calls
`telemetry.snapshot()` on its own — no auto-snapshot on `disable()`, on a
flush, on an interval. An unexpected snapshot silently evicting a
namespace's older, possibly still-wanted ones was judged a worse failure
mode than a missed one. The only call site is `:RATelemetry snapshot`:

```
:RATelemetry snapshot lsp.nvim              " auto-named (a timestamp)
:RATelemetry snapshot lsp.nvim pre-refactor
:RATelemetry snapshots lsp.nvim             " list, newest first
```

**Which machine took a snapshot.** `telemetry.snapshot()`'s third argument
tags the capture with a device — the case this exists for: read data,
change something, read data again — possibly on a different machine —
compare. Defaults to `vim.uv.os_gethostname()`, shown wherever `Data.info`
already renders (no new rendering code):

```lua
telemetry.snapshot("lsp.nvim", "pre-refactor")                       -- device: this machine's hostname
telemetry.snapshot("lsp.nvim", "pre-refactor", { device = "laptop" }) -- explicit override
telemetry.snapshot("lsp.nvim", "pre-refactor", { device = false })    -- no device tag at all
```

**Comparing two snapshots.** `telemetry.compare()` (above) reads one
continuously-accumulating dataset's own day buckets — "this week vs last
week." Two named snapshots are a different question: independent captures,
arbitrarily far apart, `Data.functions[key].calls` a lifetime total in
each. `telemetry.compare_snapshots()` diffs them directly, classifying by
the A→B *delta* rather than raw totals (a lifetime counter only grows, so
"silent since the beginning" can never fire between two ordered snapshots —
"no new calls in this period" is the question that actually has an answer):

```lua
local cmp = telemetry.compare_snapshots("lsp.nvim", "pre-refactor", "post-refactor")
-- RA.Telemetry.SnapshotComparison|nil -- nil when either name was never saved
vim.print(require("runtime-analysis.telemetry.report").compare_snapshots_lines(cmp))
```

```
:RATelemetry snapshot-compare lsp.nvim pre-refactor post-refactor
```

**Retention** is LRU — `telemetry.SNAPSHOT_RETENTION` (default `20`), an
oldest-evicted cap applied after every `telemetry.snapshot()` call, so a
namespace snapshotted often never accumulates an unbounded set. `keep <= 0`
means "do not evict," never "delete everything," so an unset or zero
config value can't wipe a namespace's history by accident. Override it
per namespace with `opts.snapshot_retention` on `telemetry.new()`:

```lua
local t = telemetry.new({ namespace = "lsp.nvim", snapshot_retention = 50 })
```

— which wins over the global default for that namespace specifically;
`telemetry.SNAPSHOT_RETENTION` itself still applies to a namespace read via
`telemetry.snapshot()`/`load_snapshot()` with no live instance (a fresh
process, a CI run), which has no per-instance override to carry.

## `:RATelemetry`

Opt-in, like `:LibLogger` — requiring the module registers nothing:

```lua
require("runtime-analysis.telemetry.command").setup()
```

```vim
:RATelemetry                 " report across every live instance, in a kit float
:RATelemetry lsp.nvim        " report for one namespace
:RATelemetry status          " the fleet board: one aligned row per namespace this plugin
                              " knows about -- live this session or only ever persisted --
                              " state, mode, counts, size on disk. <CR> opens its full report
:RATelemetry start [ns]      " every instance, or just one
:RATelemetry stop [ns]       " every instance, or just one
:RATelemetry flush [ns]      " write what is collected so far, WITHOUT stopping -- every instance, or just one
:RATelemetry reset [ns]      " back up (prompted once, only if anything would be lost), then drop -- every instance, or just one
:RATelemetry coverage
:RATelemetry gaps [ns]       " what is loaded and not measured, see "What is NOT measured"
:RATelemetry export [path]   " JSON; Markdown if .md; PDF if .pdf (needs pdfport.nvim)
:RATelemetry rescan          " wrap what followed targets required since their last look, no reset
:RATelemetry export-all <dir> [--only=a,b]  " <ns>.md + <ns>.json per namespace found ON DISK into <dir>
:RATelemetry open [ns]       " render + open externally — see "Browser report" below
:RATelemetry compare [ns] [days]   " "this week vs last week" — see below
:RATelemetry startup [top]   " which module a plugin's startup cost sits in
:RATelemetry cost            " startup cost vs. call count, worst first

:RATelemetryStartAll         " same as :RATelemetry start (bare) -- a standalone alias
:RATelemetryStopAll          " same as :RATelemetry stop (bare) -- reached for often enough to earn its own name
```

`start`/`stop`/`reset`/`open`/`compare` take an optional namespace —
`:RATelemetry stop markdown.nvim` steers just that instance, leaving every
other one running. Omit it to act on every instance at once. `compare`'s
own third, purely positional token overrides the default 7-day window —
`:RATelemetry compare markdown.nvim 14`.

**What `<Tab>` offers, and where.** A bare `:RATelemetry <Tab>` completes
**subcommands only** — with a few dozen plugins instrumented, appending
every namespace to a twenty-entry vocabulary buries it, and returning them
in a second block does not help, since a completion front-end is free to
re-sort what it is handed (a fuzzy cmdline engine does — which is exactly
how plugin names end up sitting between `snapshot` and `startup`).
Namespaces join in as soon as a prefix narrows the list, which is when a
bare `:RATelemetry <namespace>` is actually being typed, and both are
offered then, since a namespace may share a prefix with a subcommand
(`open` / `open.nvim`).

In the namespace slot, each subcommand completes from the list it can
actually act on: `start`/`stop`/`flush`/`reset` from live instances (they
warn when there is none), `setup`/`full` from the configured, currently
loaded targets, and `report`/`open`/`compare`/`disable`/`enable`/
`snapshot*` from every namespace known — including ones with data on disk
but nothing live this session, which is precisely the case those read from.
A subcommand that takes no namespace (`status`, `disabled`, `coverage`,
`cost`) or takes a path (`export`, `export-all`, `flamegraph`) completes
nothing there rather than offering namespaces where none is read.

### When is my data actually on disk?

The question this subsystem is asked most, so: **continuously, not only at
the end.** Three separate moments write the cache file, and every one of them
*merges* into what is already there rather than replacing it:

| When | What triggers it |
| --- | --- |
| every 60 s while running | the periodic flush (`flush_interval_ms`; `0` disables it) |
| on `stop` | `inst.stop()` flushes before it restores the wrappers |
| on quitting Neovim | a `VimLeavePre` autocmd, per instance |
| whenever you say so | `:RATelemetry flush [ns]`, or `inst.flush()` |

`:RATelemetry flush` exists for one case only, and it is worth naming
precisely: you want the file to be current **now** rather than within the
minute — before copying it, before comparing two machines, before closing the
laptop — and you do not want to end the run to get it. Without it the command
people reach for is `stop`, which costs them the wrappers and the session's
continuity to buy a write that was already coming.

**Across restarts, counts add up.** Quit Neovim in the middle of a recording
and nothing is lost: the exit flush writes, and the next session's first
flush merges on top of it — same namespace, same file, `sessions` counts up.
Two Neovim processes running at once merge the same way, which is what the
merge-on-write in `store` is for.

What does *not* survive a restart is the **running** state itself. There is
no persisted "on": whether telemetry is recording again after a restart
depends on whatever wired it up — `telemetry.lazy` (wraps at `VimEnter`),
`:RATelemetry setup|full`, or your own `t.start()` in a config. There *is* a
persisted **off** (`:RATelemetry disable <ns>`), deliberately asymmetric:
switching something off is a decision worth remembering, and switching it on
is what your config already says every time it loads. So after a restart you
may have to start the recording again — but you never have to start the
*data* again.

`export`'s format is inferred from the target path's own extension rather
than a separate flag — this command's argument parsing stays positional
throughout. `:RATelemetry export report.md` writes the same document
`telemetry.markdown_all()` would; `:RATelemetry export report.pdf` hands
that exact document to [pdfport.nvim](https://github.com/WKDSteve/pdfport.nvim)
(optional dependency, `pcall`-guarded — needs pandoc + a PDF engine,
`pdfport.can_create("markdown")`) as text instead of writing a `.md` file
first; anything else (including the default auto-named path) writes the
existing JSON snapshot.

`scripts/telemetry.lua export <namespace> <path>` (the headless/CI entry
point) follows the identical extension rule, and finds pdfport.nvim on the
runtimepath the same way it finds lib.nvim — `PDFPORT_DIR`, a
`.deps/pdfport.nvim` checkout, or a sibling checkout beside this repo — but
best-effort: only `export ... .pdf` needs it, everything else works without.

`export-all` is the one command in this list that is not scoped to
`instances` (this process's live ones). `export`/`report_all`/`markdown_all`
all read only what THIS Neovim process has instrumented THIS session — a
plugin nothing has loaded yet, or one instrumented in a process that has
since exited, is invisible to them. `export-all` instead scans
`stdpath("state")/runtime-analysis.nvim/telemetry/*.json` directly
(`store.namespaces()`) and builds each namespace's report straight from
what is on disk (`telemetry.load()` + `report.build()`, no live instance
required), one `<namespace>.md` file per namespace (plus `manifest.json`: host, export time, retention, code state, per namespace collection start, sessions, function count and day range, and the namespaces left out with the reason) into the given
directory — the way to get every instrumented plugin's report in one
command without first loading all of them in the same session.
A namespace whose file cannot be read is named in the manifest and reported as failed; one whose file is removed
while the export runs is named in the manifest only.

Beside each report goes `<namespace>.json`: the raw aggregate exactly as the
store holds it (per-day timing, buckets, argument fingerprints — everything the
Markdown rounds or leaves out), wrapped as `{ schema, namespace, exported_at,
host, wrapped, startup, data }`. A later comparison reads these rather than parsing Markdown tables, and
`host` keeps two machines that export into one archive apart. Live instances of
the running process are flushed first, so the export is not up to a flush
interval behind.

The envelope:

| Field | Content |
| --- | --- |
| `schema` | `runtime-telemetry-export/1`, the name and version of the envelope (`data.version` is the store's own) |
| `wrapped` | every function key the running instances of the exporting process wrap for this namespace, called or not. Absent (not `[]`) without a running instance, so a reader can tell "unknown" from "none" |
| `startup` | `[{ root, self_ms }]` for the module roots this namespace's keys resolve to. Absent when startup attribution did not run in this session or knows none of them |

Two limits of `wrapped`: an export from a session in which a plugin never loaded does not know that plugin's
keys, and a submodule first required after wrapping is not wrapped yet. A key that is missing here is therefore
never proof that the function does not exist. `startup` covers only modules required after
`telemetry.startup.autostart()` ran.

`telemetry.export.exclude` (a list of namespaces) keeps a namespace out of every
`export-all` — one that belongs in a different archive, say a work vault. Naming
it with `--only=<ns>` exports it anyway, and only it, which is how it gets into
that other archive:

```lua
local written, failed, json = telemetry.export_all("~/telemetry-export")
telemetry.export_all("~/work-vault/telemetry", { only = { "work-notes" } })
```

```lua
require("runtime-analysis").setup({
  telemetry = { export = { dir = "~/archive/telemetry", exclude = { "work-notes" } } },
})
```

## Browser report

Two separable things: rendering a report as **Markdown** (useful on its own —
paste into an issue, commit a snapshot, diff two weeks), and handing that
Markdown to a **browser** via [mdview.nvim](https://github.com/WKDSteve/mdview.nvim)'s
own `:MDView standalone`, which already does exactly the right thing for
this: it hands a file path to the relay binary's own `--watch` mode and steps
out of the chain entirely — the relay watches the file on disk and
broadcasts changes to the browser itself. mdview.nvim is a soft dependency
throughout, `pcall`-guarded.

```lua
t.markdown({ since = "7d", top = 30 })   -- -> string[], the same shape as t.lines() but GFM
telemetry.markdown_all(opts)             -- every instance, one combined document
```

**Self-updating, opt-in:** `report_file = true` keeps a namespace's Markdown
report on disk (`stdpath("cache")/runtime-analysis.nvim/telemetry/<namespace>.md`),
rewritten at every flush. Point `:MDView standalone` at that same path (or
just use `:RATelemetry open <ns>`) and the browser tab becomes a live
dashboard with no new machinery on either side — telemetry already flushes
periodically, mdview's relay already watches a file. Writing a Markdown file
every 60 s for someone who never opened a browser is waste, so this is opt-in
per instance:

```lua
telemetry.new({ namespace = "lib.nvim", report_file = true })
```

**`:RATelemetry open [ns]`** renders + opens externally, forcing a flush
first so the render is current. Which renderer it uses is configuration, not
a subcommand — the same shape `lib.nvim.progress` already uses for its
`progress_style`:

```lua
require("runtime-analysis.telemetry").setup({
  report_style = "auto",   -- "auto" | "kit" | "preview-tab" | "mdview" | "file" | "html"
})
```

| Style | Effect |
| --- | --- |
| `"auto"` (default) | mdview if loadable, else the kit float |
| `"kit"` | the same in-editor float `:RATelemetry <ns>` already renders |
| `"mdview"` | write the report + `:MDView standalone` it; falls back to `"kit"` if mdview is not loadable |
| `"file"` | just write the report to disk, no window opened |
| `"html"` | render the sortable/filterable HTML dashboard (below) and open it in the system browser |

This is module-level, not per-instance (`telemetry.setup`, not
`telemetry.new({...})`) — `:RATelemetry open` with no namespace spans every
live instance at once, so there is one resolved answer to "how should `open`
render", not one per instance.

Limits:

- **The browser shows the last flush, not this instant.** `open` forces one,
  so the initial render is current; after that it is as live as
  `flush_interval_ms`.
- **A bare `:RATelemetry open` (no namespace) is a snapshot, not
  self-updating.** Only a per-namespace file has one flush cycle that owns
  it; the combined `report.md` has no single instance to keep rewriting it,
  so it is rendered fresh at invocation time and left there.
- **HTML exists now, but as its own explicit style, not folded into
  `"auto"`.** §4.4 shipped a small, purpose-built dashboard
  (`renderers/html.lua`) rather than duplicating mdview's Markdown
  rendering — see "HTML dashboard" below for what it is and, just as
  importantly, what it deliberately is not. `"auto"` still means
  mdview-or-kit, unchanged: opening a whole browser tab is a bigger
  action than a config default should take silently.
- **mdview.nvim self-installs its relay binary from GitHub Releases on first
  use** (checksum-verified, no Go/Rust toolchain needed) — for *either* of
  its modes, not just standalone. The first `:RATelemetry open` with
  `report_style = "mdview"` may pause briefly for that download; failures
  (no network, no `curl`) are mdview's own to report, and this bridge just
  degrades to `"kit"`.

## `report_style = "preview-tab"` — the browser-free tier

The same plugin, its **in-editor** half: a real buffer in its own tab, no
relay, no browser, nothing downloaded. It sits between the two styles it was
built from:

| | `"kit"` | `"preview-tab"` | `"mdview"` |
|---|---|---|---|
| Needs mdview.nvim | no | yes | yes |
| Downloads a relay binary | no | **no** | on first use |
| Scrolls, searches, yanks | poorly (a float) | yes | yes (the browser's) |
| Live-updates on flush | no | no | yes |

**What mdview adds here, measured rather than assumed.** Its preview opens
the mirror with `conceallevel = 2`, so the markdown Treesitter parser hides
the `**`, the backticks and the link brackets — the report *reads as prose*
rather than as its own source. The read-only scratch buffer and the tab are
things this bridge could have done itself; the conceal is the part worth
depending on another plugin for.

**A snapshot, not a dashboard.** `"mdview"` is live because the relay watches
a file on disk and telemetry rewrites that file on every flush. This mirrors
a *buffer* and nothing re-reads it afterwards, so you get the report as of
the moment you opened it — the same promise `"kit"` already makes. Run
`:RATelemetry open` again for a newer one.

**It writes nothing**, which is the whole difference from `"file"`. `"file"`
is for keeping a report; this is for reading one.

**An unavailable `"preview-tab"` degrades to `"kit"`, never to `"mdview"`.**
Both tiers come from the same plugin, so degrading sideways would answer "no
browser, no binary" with a browser tab and a binary download.

**`"auto"` is unchanged and still means mdview-or-kit.** The case for making
the cheaper tier the default is real — but `"auto"` is what every existing
configuration already resolves to, and quietly moving those readers from a
browser tab to an editor tab is a changed answer to a question they settled
once.

## HTML dashboard

`report_style = "html"` renders a self-contained HTML page — one flat
table, one row per (namespace, function): calls, errors, mean timing
(when `timing` is on), the single most-called argument fingerprint and
its share, the single most-common immediate caller and its share.
Click a row for the full breakdown — every kept fingerprint, the
memoization hint, error fingerprints, callers — the same `└`/`✗`/`←`/`ⓘ`
symbols the terminal report already uses. Sortable by clicking a column
header; filterable by a plain substring over namespace + function key.

```vim
:RATelemetry open           " combined dashboard, every live instance
:RATelemetry open lib.nvim  " one namespace's own dashboard
```

or via config:

```lua
require("runtime-analysis.telemetry").setup({ report_style = "html" })
```

Written to `stdpath("cache")/runtime-analysis.nvim/telemetry/<namespace>.html`
(or `report.html` for the combined, no-namespace case) and opened with
`lib.nvim.cross.open_default` — the same cross-platform "hand this
to the OS" mechanism `:DocMap open` already uses.

**Deliberately not docmap.nvim's own renderer, reused wholesale.**
That module's `core/render/html.lua` is roughly 4,500 lines, of which
roughly 3,850 are one embedded JavaScript single-page application
tightly coupled to its own IR (module nodes, require/call edges,
findings) — genuinely reusing it for telemetry's own, completely
different data shape would mean either a real extraction project in that
repository first, or bolting foreign data onto machinery built for a
tree, neither of which is "worth doing only if the Markdown report is
actually being read often enough to feel limiting" (§4.4's own stated
precondition) actually asks for. Decided 2026-08-04: reuse the *design*
— the same CSS custom properties (colors, spacing, light/dark via
`prefers-color-scheme` and `data-theme`), the same visual language
(badges, section labels, the toolbar search input) — in a new, small,
self-contained page written for this data, not that one.
[`renderers/html.lua`](renderers/html.lua)'s own doc-comment has the full
reasoning.

**Client-side data handling, stated plainly because it matters:** every
row's data is embedded as a JSON blob in a `<script>` tag and rendered
by a small (~250-line) vanilla-JS table — no framework, no CDN, nothing
fetched over the network. Two escaping passes exist for two different
reasons: the JSON blob itself has any literal `</script` sequence
escaped to `<\/script` (invisible to JSON parsing, but not to the HTML
parser, which would otherwise treat it as this very page's own closing
tag) — this guards the page's own structure. Separately, the JS that
renders each row HTML-escapes every field that is real text from the
analyzed code (a function name, an argument fingerprint — which is
built from a real argument *value*, so a string argument containing
`<`/`>`/`&` is entirely plausible) before it reaches `innerHTML` — this
guards against that text being interpreted as markup. Fingerprint lists
(`args`/`error_fp`/`callers`) are HTML-escaped once, server-side in Lua,
since they are rendered as pre-built HTML fragments rather than
assembled client-side.

## Use from another plugin

A core use case, not an afterthought — `lib.nvim.docmap` set the
precedent (see `lib.strategies.telemetry_wrap` for how lib.nvim itself
consumes this module from outside): every layout assumption below is an
option, not a lib.nvim-specific requirement.

```lua
local t = require("runtime-analysis.telemetry").new({ namespace = "lsp.nvim" })

t.wrap(require("lsp.servers"), "servers")
t.wrap(require("lsp.handlers"), "handlers", { only = { "definition", "hover" } })
t.start()

-- days later, from inside lsp.nvim:
local report = t.report({ since = "7d", top = 20 })
```

Four things make this work:

- **Persistence is namespaced.** `lsp.nvim`'s counts and `lib.nvim`'s counts are
  separate files with no merge logic. The namespace is **sanitized** before it
  reaches `cache.disk`, which builds its path as `dir .. "/" .. namespace ..
  ".json"` with no escaping — a namespace containing `/` or `..` would otherwise
  write outside the cache directory.
- **Reports are per-instance by default.** The cross-instance view is opt-in via
  `telemetry.instances()`, so a plugin never accidentally reports on another
  plugin's numbers.
- **Teardown is per-instance and idempotent.** Each instance restores only what
  it wrapped.
- **Two instances can share a function safely.** A function is wrapped at most
  once, globally; instances subscribe to the one wrapper
  ([`registry.lua`](registry.lua)). Nesting wrappers would double-count and, if
  the *inner* instance stopped first, leave the outer one holding a wrapper it
  would later reinstall as "the original" — instrumentation permanently on with
  nothing to notice it. Restore happens when the last subscriber detaches.

## Argument profiling

What is stored is a **fingerprint**, never the arguments:

| Value | Stored as |
| --- | --- |
| `nil` / boolean / number | the value itself |
| string, any length | `<string:12:050c5d1f>` — byte length plus an 8-hex FNV-1a digest of its first 64 bytes, never the text (a token that fits a size cap is still a token) |
| table | `<table:#3>` / `<table:map>` — shape, not contents |
| function / userdata / thread | `<function>` / `<userdata>` / `<thread>` |

Storing real argument values would mean writing file paths, buffer contents and
possibly tokens into `stdpath("cache")`. A profiler that quietly does that is a
security bug, not a feature.

**Cardinality is bounded.** The top `max_arg_values` (32) distinct fingerprints
are kept per function, plus an "other" bucket with a count and an exact
`distinct` total. A function called with 10 000 distinct paths costs 33 entries,
not 10 000 — otherwise the memory profile is a function of user data, which is
the most likely way this module becomes the performance problem it was built to
find.

The output names the pattern rather than leaving you to spot it:

```
fs.find_root                12 480 calls
    └  91 %  <string:14:050c5d1f>
    └   6 %  <string:17:9a2e41bc>
    └   3 %  <other: 47 distinct>
    ⓘ 91 % of calls share one argument — candidate for memoization (lib.lua.memo.memo / .lru)
```

The hint is suppressed below 20 calls and for zero-argument calls (`()` is
always 100 % dominant and never actionable). It is also suppressed when the
dominant fingerprint is only a *shape*: a table (`<table:map>`, `<table:#3>`),
a function or userdata is fingerprinted by shape or type, so two different ones
look alike and "100 % share one argument" would be wrong. The same holds for a
list with such a part (`(<string:..>, <table:map>)`) and for calls with more
than four arguments (the tail is not looked at). Strings of up to 64 bytes (length plus
digest), numbers of fewer than 14 significant digits, booleans and `nil` are compared by
value and keep the hint; a longer string is told apart by its first 64 bytes only and a
larger number is written with 14 digits, so those do not get it either. The argument
profile itself still shows the shapes; only the advice goes.

## Sampling

`sample = N` makes the expensive modes above —
timing, argument profiling, error fingerprinting — affordable on a hot
surface: only every `N`th call pays for them, every other call takes the
same counting-only path a plain `t.start()` already uses.

```lua
t.wrap(mod, "hot", { time = true, sample = 20 })   -- 1 in 20 calls timed
```

**`calls` is always exact, regardless of sampling.** It was already free
(0.014 µs, the row above) — sampling exists specifically to make the
*other* modes cheap, not to touch the one that already was. What sampling
actually estimates: `timing`'s mean/min/max are computed from the sampled
subset, and an argument or error fingerprint's own share (`91 % of ...`
above) is computed against that same subset's own total, not the true call
count — otherwise a real dominant pattern would look artificially rare
just because most calls were never examined. This is why the memoization
hint still fires correctly under sampling: the threshold and the share it
compares against are both measured in the sample's own terms.

**Structural, like `outermost_only`** — set at `wrap()`/`wrap_loaded()`
time, not toggleable later via `start()`'s own per-key selectors. If two
different telemetry instances both wrap the identical function with
different rates, the site uses the more eager (smaller) of the two, so
neither subscriber ever sees less than it asked for.

## Startup attribution

`:RATelemetry startup` answers which *module* a
plugin's startup cost actually sits in — lazy.nvim already reports
per-plugin totals, so the value here is specifically the level below that.

```lua
-- In this plugin's own lazy.nvim spec. `init` is the right hook, not a
-- line in init.lua — see "Why `init`, and not init.lua" below.
{
  "WKDSteve/runtime-analysis.nvim",
  init = function()
    require("runtime-analysis.telemetry.startup").autostart()
  end,
}
```

Without lazy.nvim, the equivalent is a call as early in your config as you
can put it — the constraint is only ever "before the modules you want to
see are loaded".

```
startup attribution  —  stopped
  147 module(s) loaded · 82.3 ms total

  by plugin (module root), self time:
    telescope                        21.40 ms
    nvim-treesitter                  18.02 ms
    lib                               6.11 ms

  by module, self time (total in parentheses):
    telescope.builtin                 9.80 ms  (14.20)
    nvim-treesitter.configs           7.44 ms  (18.02)
```

**How it actually works, since the roadmap entry's own premise was half
wrong and worth correcting here.** That entry said "the lazy adapter
already knows exactly when each plugin loads, which is half the mechanism."
lazy.nvim does time each *plugin* — but checked directly against its own
source, it does **not** time individual `require`s: its module loader
resolves and `loadfile`s a module with no timing around it. And the `User
LazyLoad` autocmd the existing `telemetry.lazy` adapter hooks is the wrong
instrument twice over — it fires *after* `config()` has already run, and it
is per-plugin, not per-module. So this wraps the global `require` and times
every **cache miss** instead. Nesting falls out of a stack: a module's
*self* time is its total minus everything it required in turn, which is
what makes the output a waterfall rather than a list where every parent
double-counts its children.

### Why `init`, and not a line in init.lua

lazy.nvim's startup sequence runs **every** plugin's `init` function first,
in one pass, *before* it loads a single plugin (`loader.M.startup`: step 1
is init, step 2 is start plugins, step 3 is rtp plugins). So `init` is
already the earliest per-plugin hook that exists, and it captures
essentially every plugin module load without touching your config's entry
point at all.

That matters beyond convenience. This feature could have been shipped as
"paste this into the top of your `init.lua`" — or worse, as something the
plugin writes there for you on install. The second is the one to name
explicitly, because it sounds helpful and is not: **an uninstalled plugin
runs no code**, so it could never remove that line again. It would outlive
the plugin in a version-controlled file, and `init.lua` is frequently not
even the real entry point (a `lua/config/` tree, `init.vim`, or a
Nix-managed read-only file). A spec-level `init` has none of that: it lives
in the same block that declares the plugin, so removing the plugin removes
it, and there is nothing left to error or to clean up.

**Limits, all of them:**

- **Only modules required *after* `autostart()` runs are ever seen.**
  Anything already in `package.loaded` by then is invisible, not free.
  With the `init` hook above, that means lazy.nvim itself and whatever your
  config does before `lazy.setup()` — a small, fixed set, not your plugins.
- A `package.loaded` cache hit is not a load and is never recorded. It
  costs one table index; recording it would bury the real loads.
- Only the *global* `require` is wrapped. Code that captured a local
  reference to `require` beforehand, or that goes through `loadfile` /
  `package.loaded` directly, bypasses this entirely.
- A module that raises during load is still recorded and flagged
  (`errored`), and the error propagates verbatim.

`autostart()` stops itself at `UIEnter` — startup is over by then, and
leaving the wrapper installed would keep paying for something with nothing
left to measure. `start()`/`stop()`/`reset()`/`report()` are all available
directly if you want a different window.

## Plugin cost vs. use

`:RATelemetry cost` — startup attribution above
answers "what did loading cost"; a telemetry report answers "how much is it
actually used." Combined: **the report that gets plugins deleted.**

```
cost vs. use — worst (expensive, underused) first

  legacy-widget.nvim              41.20 ms startup           3 calls  (0.1 calls/ms)
      matched module root(s): legacy_widget
  markdown.nvim                    9.80 ms startup       8 200 calls  (836.7 calls/ms)
      matched module root(s): markdown
```

**The join the roadmap entry treated as free is the reason this shipped
after §3.3 rather than alongside it.** Startup attribution groups by module
*root* — a plugin's own Lua namespace, `"markdown"` for
`require("markdown.buffer")`. Telemetry groups by *namespace* — a
caller-chosen label, usually the repo name, `"markdown.nvim"`. The two are
only sometimes the same string, and guessing when they match (stripping
`".nvim"`, fuzzy comparison) would silently attribute one plugin's startup
cost to a different plugin on a name collision — worse than reporting
nothing.

The actual join needs no guessing: `inst.resolved_modules()` already knows,
for every function that resolves to a real module path
(`wrap_loaded()`/explicit `module_id` only — a plain `wrap(tbl, "label")`
does not resolve, by the identical limits rule that function's own
doc-comment already states), which real modules a namespace's own calls
live in. Reading the module root off those real paths and matching it
against startup's own per-root totals joins on the one thing both features
already track exactly — a real Lua module path, never a name that merely
looks similar.

**`startup_ms` is `nil`, never `0`, whenever cost genuinely cannot be
determined** — "unknown" and "measured at zero" are different claims, and
`:RATelemetry cost` names which of two reasons applies: no real module path
resolves for this namespace at all, or one does but it never appears in the
startup report (`autostart()` was not running, or it loaded too early to be
seen). New module:
[`lua/runtime-analysis/telemetry/cost_vs_use.lua`](cost_vs_use.lua) — a
pure join over already-collected data from both features, requiring
neither `telemetry.startup` nor a live instance to test in isolation.

## Error fingerprinting

`errors` already counted how *often* a wrapped function
raised; it now also fingerprints *what* it raised — reusing the identical
bounded-cardinality machinery argument profiling uses above, literally the
same code, pointed at the error value instead of the call's arguments. "This
function fails 3 % of the time, always with the same message" becomes a
readable fact instead of a count with no shape:

```
net.fetch                    4 200 calls
      3 error(s)
      ✗  67 %  <string:20:9f3a1e02>
      ✗  33 %  <string:22:4b7c6d15>
```

Fingerprinted the same way an argument is (see the table above — every
string is length plus digest, never the text; tables by shape only), so a
real token or path accidentally embedded in an error message is never
stored any more than a real one would be as an argument. Shares are
computed against the function's own `errors` count, not its total calls —
"67 % of *errors* were this one" is the readable claim; against total calls
it would usually round to a number too small to read anything into.

No new opt-in: it rides entirely on `errors`, the same flag that already
turns on counting-only error tracking. Nothing changes for a caller who only
ever reads `entry.errors` — `entry.error_fp` is additive, `nil` whenever no
error has actually been fingerprinted yet (including every function that
never opted into `errors` at all).

## Table tracking

Everything above counts *calls*. `inst.track_table(t, key, opts)` counts
per-key **reads and writes on a table** instead — not part of the original
roadmap, added after a user asked "how often was table X accessed with which
key, reading, writing":

```lua
local get, set = t.track_table(config, "config")

local host = get("host")          -- counted as "config[host] read"
set("host", "example.com")        -- counted as "config[host] write"
```

**Explicit accessor functions, not a transparent proxy — the design was
revised once, for a real reason worth stating.** A `__index`/`__newindex`
metatable proxy was the first shape this was built as. It has a severe,
easy-to-hit footgun: those metamethods only fire for keys the proxy's own
raw storage does not have, which means the proxy must *never* accumulate a
single real key of its own to keep counting working — which means
`pairs()`/`ipairs()`/`#`/every `vim.tbl_*` helper sees the proxy as
permanently, silently empty. A config table that looks completely normal
the moment before it is wrapped, and reports zero keys to any code that
enumerates it afterward, is a worse failure than this feature not existing
at all. So `t` itself is **never replaced or touched** — `track_table`
returns two functions, and a caller opts a specific call site into counting
by writing `get("field")`/`set("field", value)` there instead of
`t.field`/`t.field = value`. An explicit, visible change per call site, not
a silent global one; `t` stays a completely ordinary, fully enumerable table
throughout.

Mechanically, each distinct field wraps a trivial no-op through `wrap_fn`
exactly once — the identical "wrap once per distinct key, call many times"
discipline `runtime-analysis.usage`'s own command counting already relies
on — so repeated access to the same field accumulates on one registry site,
not a new one leaked per call.

**Values are never inspected, stored, or reported — only how often each
field was read/written.** The same "count, do not capture" posture argument
fingerprinting already takes, for the same reason: a config table is exactly
the kind of place a real token ends up, and this module has no business
knowing what one looked like, only that it was read.

```lua
local get, set = t.track_table(cfg, "cfg", { writes = false })  -- reads only
```

`opts.reads`/`opts.writes` (both default `true`) turn off a whole side
independently — a read-only table (most config) never needs write counting
at all, and there's no reason to pay for a registry site that would never
receive a call.

## Comparison across time windows

`report({ since = "7d" })` answers "how much, in the last week"; `compare()`
answers "what changed since the week before that" —
day buckets were already stored for the first, so the second is a report
mode over the same data, not a new collection mechanism:

```lua
local cmp = t.compare({ days = 7 })   -- default 7
vim.print(t.compare_lines({ days = 14 }))
```

```
last 7d vs the 7d before that  —  4 200 calls vs 3 100 calls

  newly hot:
    + parse.block_at                           340 calls (silent before)

  went cold:
    - legacy.migrate                           was 90 calls, silent now

  changed:
    ↑ net.fetch                                800 -> 1 200 calls (+50 %)
    ↓ cache.lookup                              600 -> 400 calls (-33 %)
```

Every key seen in either window lands in exactly one bucket: **newly hot**
(silent before, called now), **went cold** (the reverse), or **changed**
(called in both — sorted by the size of the change, not alphabetically,
since that is the actual point of asking). A changed entry's percentage is
relative to its own previous count; a newly-hot or gone-cold entry gets no
percentage at all, since dividing by zero previous calls is not one.

**Limit, surfaced rather than silently wrong.** The previous window
is exactly as complete as `retention_days` allows — comparing two 7-day
windows needs 14 days of history, comparing two 20-day windows needs 40.
When `2 × days` exceeds `retention_days` (30 by default), older buckets in
the previous window may already be pruned, and both `compare_lines` and
`compare_markdown` render a visible warning line rather than a comparison
that quietly under-reports what the previous window actually held.

## Lifecycle reminder

Telemetry that gets switched on and forgotten is the failure mode this feature
invites. Once enough data exists the module says so — **once** — and says it
actionably:

```
[runtime-analysis.telemetry] lsp.nvim has been collecting for 7 day(s)
(48210 calls, 63 functions). Review with :RATelemetry lsp.nvim —
stop with :RATelemetry stop.
```

- Checked at flush time and once on `VimEnter`, **never on the hot path**. A
  reminder a few minutes late costs nothing; a clock read per wrapped call costs
  exactly what this design avoids.
- Fires once and persists that it fired, in the same cache entry as the counts.
  A reminder that reappears every session is a nag, and a nag gets muted.
- Both a time and a volume trigger, whichever comes first — 7 days of a
  barely-used function is not enough data; 50 000 calls in one afternoon is.
- Escalates once at 4× the configured duration, then stops for good.
- **Batched, not one popup per namespace.** `VimEnter` checks every live
  instance's own reminder back to back, synchronously — with several
  namespaces wired up (`opts.telemetry.plugins`, most configs) more than one
  can cross its threshold in the same session. Those collapse into a single
  `vim.notify` call naming every namespace due at once, plus a pointer at
  `:RATelemetry status` for the overview; a reminder that fires alone still
  gets its own, unbatched message, unchanged from before.

## What to instrument, and what not to

**Deliberately not instrumented:**

- Functions called in a **fast event context** (libuv callbacks). The hot path
  here stays at "increment an integer, maybe compute a fingerprint" precisely so
  a wrapper is safe there — but `lib.nvim.fs.mkdirp` exists because that context
  is hostile, and telemetry must not reintroduce the problem it solved.
- **Hot inner helpers** where the wrapper dominates the callee
  (`lib.lua.tables.core` primitives). Wrapping a three-line function to measure a
  three-line function measures the wrapper. Instrument the *public* surface.
- **Recursive functions**, unless you decide what you want: every entry is
  counted by default (documented, not accidental); `{ outermost_only = true }`
  collapses a recursive chain to one count, at the cost of a `pcall` per call.

## Limits

- Only calls that go **through the wrapped table** are seen. A consumer that did
  `local trim = lib.strings.trim` before `start()` holds the raw function and is
  invisible. Start as early as possible. (Same blind spot `proc_trace` documents
  for `local system = vim.fn.system`.)
- Counts are per-process, but every flush **re-reads and merges** what is on
  disk, so two Neovim instances sharing a namespace add up rather than clobber
  each other.
- Wrapping changes identity: after `start()`, a reference saved earlier is no
  longer `==` the table's current value. `stop()` restores exactly.
- Day bucketing reads the clock once per flush, not per call, so calls in the
  last flush interval before midnight land in the previous day.
- Timing reports `min`/`mean`/`max` plus a coarse histogram (see "Timing by
  day and outliers"). No `p95`: five buckets name the bucket the median call
  falls in, not a percentile.
- Buckets and per-day timing exist only for calls recorded since they were
  introduced. On older data the lifetime `n` covers more calls than the
  buckets; the Markdown report says so instead of mixing the two.
- A replacement that merely **keeps our wrapper for a later restore** is not
  counted. `attach` leaves a field alone when the function now in it reaches the
  wrapper through its upvalues (or one level into a captured table), because
  overwriting such a re-wrap would loop forever. A static scan cannot tell
  "calls it" from "holds it", so `P._orig = C.f; function P.f() return P.render() end;
  C.f = P.f` looks like a re-wrap: the call still reaches `P.f`, but `P.f` shows
  no calls and `is_wrapped` is false. Deliberate: a wrong count beats 100 % CPU.

## Not implemented

`wrap_tree(prefix)` — hooking `require` so lazily-loaded submodules are caught
automatically. Deliberately last: strictly more powerful and strictly more
ways to surprise, notably around `package.loaded` identity. Use explicit
`wrap()` calls per module.

**Manual mitigation, not the same feature:** `:RATelemetrySetupAll`/`Full`
re-runs `wrap_loaded()` on demand (`telemetry.setup_all`, above) — it picks
up whatever is loaded *at the moment it runs*, once, not automatically as
`require` happens. Good enough for "I just used a feature of this plugin
for the first time this session, now go make sure its module is wrapped";
not a substitute for genuinely automatic tree-wide catching.

## Files

| File | Role |
| --- | --- |
| `init.lua` | instance factory, scoping, lifecycle, module-level registry |
| `registry.lua` | the one shared wrap layer; instances subscribe to a site |
| `store.lua` | persistence, namespace sanitization, merge-on-write, day buckets, pruning, module-id map, read-without-an-instance |
| `fingerprint.lua` | argument → bounded, non-secret string key |
| `startup.lua` | startup attribution: wraps `require`, times each cache miss, self-vs-total waterfall (standalone — no instance, no namespace, no persistence) |
| `cost_vs_use.lua` | joins `startup.lua`'s per-root cost against a namespace's own `resolved_modules()`, on real module paths only — never a name guess |
| `report.lua` | report building + rendering (terminal lines and Markdown), incl. the memoization hint |
| `report_file.lua` | where a rendered Markdown *or* HTML report lives on disk, and writing one there |
| `report_style.lua` | resolve `report_style` ("auto"/"kit"/"preview-tab"/"mdview"/"file"/"html") to a concrete destination |
| `renderers/preview_tab.lua` | the in-editor tier of mdview: a real buffer in its own tab, no relay, no binary |
| `renderers/mdview.lua` | bridges a report to a browser tab via mdview.nvim's `:MDView standalone` |
| `renderers/html.lua` | the sortable/filterable HTML dashboard (§4.4) — a small, self-contained page, not docmap.nvim's own renderer reused |
| `config.lua` | module-level defaults (`report_style`) via `telemetry.setup()` |
| `reminder.lua` | the time/volume lifecycle trigger |
| `toggle.lua` | persistent per-namespace enable/disable, independent of an instance's own data |
| `lazy.lua` | the lazy.nvim adapter: catch-up scan + `User LazyLoad` autocmd, plus `configured()`/`candidates()` for `setup_all.lua` |
| `setup_all.lua` | `:RATelemetrySetupAll`/`Full`'s mechanism: backup + reset + re-wrap + restart across every configured, loaded plugin; its `write_backup` is also what `:RATelemetry reset`/`ResetAll` reuses for their own, simpler backup-then-reset |
| `command.lua` | `:RATelemetry`, `:RATelemetryStartAll`/`StopAll`/`ResetAll`/`SetupAll`/`SetupAllFull` (opt-in `setup()`) |
