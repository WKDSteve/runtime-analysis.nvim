# Workflow — getting real use out of runtime-analysis.nvim day to day

Every command here is documented on its own elsewhere
([`docs/commands.md`](commands.md), [`docs/BINDINGS.md`](BINDINGS.md),
[`lua/runtime-analysis/telemetry/README.md`](../lua/runtime-analysis/telemetry/README.md)).
This page shows how the request runner, the telemetry and the introspection
commands are used together.

## Start from `:RA request`, not from a browser tab

The request runner exists because none of the reasons to reach for a
browser or Postman actually apply to a request Neovim itself can send:
no CORS, no separate process, no context switch. `:RA request` opens a
buffer, write the request in the same shape VS Code's REST Client uses,
`:RA send` from inside it. The response lands in a reused split beside the
request — never a new one, never stealing focus — so the loop is
edit → send → glance → edit again, not edit → alt-tab → read → alt-tab
back.

Add `# @expect status 200` once a request has to keep working, not just
once. It turns an ordinary `:RA send` into a smoke test — silent on a
match, a quickfix entry on a mismatch — cheap enough to leave in a
committed `.http` file permanently rather than writing a separate test for
"does the health endpoint still return 200."

The response split shows the body as the server sent it — often one long,
unindented line for a JSON API. If you have
[`data.nvim`](https://github.com/WKDSteve/data.nvim) installed, `:JSON
pretty` in that split reformats it in place, and `:JSON lines`/`:JSON
filter` flatten a large payload down to the one or two fields you're
actually checking.

## `.http` files are the collection; `:RA history` is the recall

Two different things worth not confusing. A `.http`/`.rest` file,
`###`-separated, `git`-committed, is the *deliberate* collection — the
requests this project's API actually has, written once, reused by anyone
who opens the file with `:e`. `:RA history` is the *incidental* record —
every send, across every ad-hoc `:RA request` scratch buffer too, request
only (method/url/status/timestamp, never headers or body — a header is
very often where the real secret lives). Reach for the `.http` file when
you know which request you want; reach for history when you remember
sending something like this recently but did not think to save it.
`:RA env dev`/`:RA env prod` switches which `{{baseUrl}}`-shaped
placeholders resolve to, read from `http-client.env.json`
(commit-safe) and `http-client.private.env.json` (gitignored — where a
real token belongs) — set this once per session, not per request.

## Copy as cURL in, `:RA export` out

`:RA import` turns whatever curl command is on the clipboard right now —
every API's own docs, every browser devtools "copy as cURL," produce
exactly this shape — into a real request buffer, editable and sendable
like any other. The reverse, `:RA export`, yanks the `###` block under the
cursor as a shareable curl command. Neither resolves `{{var}}`
placeholders, on purpose — the same reason `:RA env` keeps a literal
`{{token}}` in history rather than the value: a shared curl command with a
real secret baked in is a leak waiting to happen, and the placeholder
staying literal is what makes sharing it safe by default rather than safe
only if you remember to scrub it.

## Point telemetry at your own plugin before trusting a claim about it

```lua
local t = telemetry.new({ namespace = "my-plugin" })
t.wrap_loaded("my-plugin")   -- every already-loaded module, resolved automatically
t.start()
```

`wrap_loaded` over a manual `wrap()` per module whenever the target is a
real plugin already on `package.loaded` — it resolves `Data.modules`
automatically (the dotted `@module` path), which is what lets a consumer
like docmap.nvim's own `telemetry_join.lua` match a call count back
to a real function later, cold, in a different process. **Off costs
nothing, literally** — instrumentation is installed, not compiled in, so
"just leave it running" is a real option for a plugin you maintain, not
only a debugging session.

The one honest limit worth internalizing before reading any report this
produces: only calls that go *through* the wrapped table are seen. A
consumer that captured a bare function reference before `start()` ran
holds the original, invisible function — this is why `wrap_loaded`/`auto()`
belong as early in a plugin's own `setup()` as they can go, not bolted on
after the fact once something already looks slow.

## Snapshot before you start, not only after

`telemetry.snapshot(namespace, name?)`/`:RATelemetry snapshot <ns> [name]`
captures the current aggregate under a name, independent of the
continuously-overwritten live one. The habit worth building is naming one
*before* a change, not comparing two after-the-fact captures once you
remember to:

```
:RATelemetry snapshot my-plugin pre-refactor
```

Do the work, let real usage accumulate, then snapshot again and diff the
two directly — `telemetry.compare_snapshots(ns, "pre-refactor",
"post-refactor")` / `:RATelemetry snapshot-compare ns pre-refactor
post-refactor` — rather than hand-diffing `telemetry.load_snapshot()`
calls yourself (or, from docmap.nvim's side, its own Telemetry
Analysis panel's "Compare vs:" picker, if you'd rather stay in the
browser). The diff is the actual answer to "did this change what gets
called," not a guess read off two snapshots that both postdate the
change.

Read `changed`/`new_functions`/`cold_functions` by what they actually
measure, not by the day-window intuition `telemetry.compare()` (a
different function — "this week vs last week," over one dataset's own
rolling buckets) trains: `Data.functions[key].calls` is a lifetime
counter that only ever grows, so `cold_functions` here cannot mean
"never called" — it means "had calls before `pre-refactor`, zero *new*
ones since," which is the question two ordered snapshots can actually
answer.

Retention is LRU (`telemetry.SNAPSHOT_RETENTION`, default 20,
overridable per namespace via `opts.snapshot_retention` on `telemetry.new`)
— a snapshot worth keeping past that window needs a name that will still
mean something a dozen snapshots later, since eviction has no way to know
which ones you actually meant to keep.

Snapshots are device-tagged by default (`vim.uv.os_gethostname()`,
overridable via a third `telemetry.snapshot(ns, name, {device=...})`
argument, or `{device=false}` for none) — worth setting explicitly when
`pre-refactor` and `post-refactor` are captured on different machines,
since the names alone will not say which ran where later.

## The static × runtime join: read *this* side's data, not a guess from the other

docmap.nvim's own static scan can prove a function is *never
called from anywhere it can see* — never that it is dead. A function only
ever invoked through a `vim.keymap.set` callback value, or from a sibling
repo entirely, looks identical to genuinely dead code from a pure static
read. That is the entire reason this plugin exists next to it: telemetry
answers "was it *actually* called," the one question a static scan
structurally cannot. Read docmap.nvim's own
[`docs/WORKFLOW.md`](https://github.com/WKDSteve/docmap.nvim/blob/main/docs/WORKFLOW.md)
("If runtime-analysis.nvim is installed…") for the full badge vocabulary
(`✕`/`!`/`○`/blank) that join renders with — not repeated here, since it
is that plugin's own rendering, not this one's data.

## Pausing everything to isolate a performance question

`:RATelemetryStartAll`/`:RATelemetryStopAll` — standalone aliases for
bare `:RATelemetry start`/`stop` (no namespace), which already mean
"every live instance in this process." Reach for these when the question
is about the *editor*, not one plugin: stop everything, reproduce the
slowdown you are chasing, and instrumentation overhead is ruled out as a
cause for the whole session at once, rather than one `stop <ns>` per
plugin. `start` again afterward re-attaches every wrapper — cheap, since
nothing was ever recompiled, only swapped back out.

## "This function never shows argument data" — usually a late `require`, not a setting

`profile_args` is almost never the actual problem once it is already on for
a plugin (this config's own `lua/config/telemetry.lua` defaults it to `true`
for every personal plugin) — a function that still shows no `args` bucket
was very likely never wrapped in the first place, not profiled-without-args.
`wrap_loaded()` walks `package.loaded` exactly once, at catch-up-scan or
`User LazyLoad` time; a submodule the plugin `require`s *afterward* — a
command handler pulled in on first use, a UI module loaded on first
keypress — is invisible from that point on, permanently, until something
re-scans. Zero calls, no argument fingerprint, and nothing about it looks
like an error.

```
:RATelemetrySetupAll
```

re-wraps every configured, currently-loaded plugin (backing up and
resetting its data first — see below), which is exactly the fix: use the
feature whose module loaded late at least once, then rerun
`:RATelemetrySetupAll`(`Full`) and the newly-loaded functions join the wrap.

## Bulk backup + reset + restart, across every plugin at once

```
:RATelemetrySetupAll
:RATelemetrySetupAllFull
```

For every plugin `opts.telemetry.plugins` configures that is loaded right
now: if it already has data, back it up (one `vim.ui.input()` prompt for a
directory, for the whole run — not one per plugin; declining leaves
everything untouched rather than resetting some plugins without a backup),
`reset()`, re-wrap (see above), and restart. Plain `SetupAll` uses each
plugin's own configured `profile_args`/`timing`; `SetupAllFull` forces both
on for everyone regardless of individual policy — the bulk equivalent of
`:DocMap full`'s LuaLS enrichment one repo over: more expensive, invoked
on request, not left on by default. Reach for this at the start of a
deliberate measurement period ("I want a clean week of full-detail data
across everything"), not as a routine habit — `:RATelemetry snapshot`
(above) is the lighter-weight tool for "capture a point in time without
touching what's currently running."

## Two live instances, one namespace — a warning, not a crash

`telemetry.new({ namespace = "x" })` twice in the same process (a plugin
`require`d from two different places, a config that calls `setup()`
twice) warns rather than erroring — both instances write the same cache
file, silently double-counting anything both happen to wrap. The warning
names the namespace precisely so this is easy to grep for; the fix is
almost always "only one of these call sites should exist," not a
namespace rename.

## A freeze is a `:RA startup` question, and neither `--startuptime` nor `:profile` will answer it

Reach for `:RA startup` when Neovim blocks — during startup or long after it.
The two obvious tools each have a blind spot exactly where the interesting
stalls live: `--startuptime` stops at the first screen redraw, and `:profile`
instruments Vimscript and Lua calls while being blind to libuv callbacks, which
is to say the filesystem, subprocesses and LSP handling. Here a libuv timer
measures its own lateness, so a block registers wherever it came from.

`:RA startup start` watches for twelve seconds and reports; `watch`/`report` is
the same measurement kept open when you do not know how long you will need.
The report is a notification and a `ra-startup.log` in the working directory.

**The load reason is what cracks cases.** The timeline puts plugin loads,
`VimEnter`, `VeryLazy`, `LspAttach` and LSP progress on one clock, and each
load carries why it happened: `<- VeryLazy` means the spec asked for it,
`<- require '<mod>' from <file>` means another file defeated the lazy loading.
Only the second is a bug — and it is invisible in `:Lazy`, which reports the
cost without the cause.

**Measuring the startup itself needs the probe**, because the timer has to tick
before your config is sourced and a lazily loaded plugin cannot arrange that
for itself. `:RA startup probe` prints and yanks the `--cmd` line; it sets its
own `package.path` and needs neither runtimepath nor plugin manager.

**"Which file costs what" is a different question, and `:RA startup profile`
is the one that answers it.** The timeline names a suspect; the profiler
prices every file that was sourced, over five runs, with the spread next to
the median so a noisy row cannot pass for a finding. It is the only
measurement here that sees a file loaded before any plugin could have armed
anything — which on a real config is most of them.

**Two ways to misread the output.** Startup timing scatters by hundreds of
milliseconds — filesystem cache, and on Windows the AV filter driver — so
compare medians of three runs, never single numbers; `:RA startup profile`
exists so that is one command rather than an exercise. And the plugin named
above a stall is the leading suspect, not the verdict: a 40ms load under a
300ms block means something else contributed too.

## `flush` when you want the numbers now, `stop` when you are done

Telemetry writes **continuously**, not at the end — measured rather than
asserted: a 60-second timer, `stop`, and a `VimLeavePre` autocommand each write,
and every one of them *merges* into what is already on disk. Counters therefore
survive a restart and keep accumulating across sessions.

`:RATelemetry flush` is the fourth moment: write now, and keep recording. Reach
for it before reading a report mid-session, or before doing anything that might
end the process the hard way. `stop` is the one that also stops counting, which
is a different intent and worth keeping distinct.

## `reset` asks before it drops anything

`:RATelemetry reset` and `:RATelemetryResetAll` prompt for a backup first —
once for the whole run, shown only when at least one instance actually has data
to lose, and declining aborts the entire reset rather than half of it. Same
flow `:RATelemetrySetupAll` already used.

So a reset is recoverable by default. That is worth knowing in the other
direction too: if the prompt does *not* appear, nothing had data, and the reset
is not the reason a report came back empty.

## A misspelled option gets one warning instead of silence

`setup()` validates its keys before merging and names the closest real one —
`deps_popups` comes back as *unknown, did you mean "deps_popup"?* The same check
runs on `telemetry.new()` and on the lazy.nvim adapter's own options, per plugin
and per extra target, which is where it matters most because those tables are
deeper.

Fail-open by design: it warns once and continues, never blocking `setup()`.
Before it, a typo'd key vanished into whatever the default already was, with no
error and no warning ever — so if you have been carrying a config for a while,
the first startup after upgrading is worth reading.

## `:RA provenance` completes now — walk down through the tables

The `<path>` argument used to be a bare string. It completes: type `vim.`, Tab,
pick a table, `.`, Tab again. Table fields are offered alongside functions
because a table is the way down to a function.

It mirrors resolution with one deliberate exception: **it never calls
`require`.** Completing `lib.nvim.` by requiring every candidate would load
modules — running their top-level code, registering their autocommands — as a
side effect of a keypress. So completion reads only the global-table walk and
`package.loaded`: an unloaded module does not complete, and typing it out by
hand still works, because `inspect` does require.

## Argument profiling costs more than counting — sample if it matters

`t.wrap(mod, "name", { profile_args = true })` fingerprints every call's
arguments (bounded cardinality, so a function called with 10,000 distinct
paths does not become 10,000 stored entries) — genuinely useful for "what
does this actually get called *with*," genuinely more expensive than a
bare call count. `{ sample = N }` on the same `wrap()` call (1-in-N calls
pay for the expensive modes, every other call takes the same
counting-only path plain `t.start()` already uses) exists for exactly the
case where profiling on a hot path is worth the insight but not worth the
per-call cost at full resolution — `calls` itself stays exact regardless,
only the sampled modes (timing, argument/error fingerprints) estimate from
the subset. Reach for `sample` before turning `profile_args` off entirely
on a function that turns out to be hot.

## Instrumenting your own config, and why it needs one extra decision

Everything above points telemetry at *plugins*. Your own Neovim config is
usually the tree you change most and understand least — which of those 40
keymap helpers do you actually press, which of those modules still runs at
all — and it is the one tree no plugin manager can resolve for you.

Declare it directly, once:

```lua
telemetry = {
  extra = {
    { namespace = "nvim-config",
      mains = { "config", "bindings", "plugins", "autocmds", "lsp" },
      profile_args = true },
  },
}
```

`mains` are your own top-level `lua/` directory names, so this list is
yours and nobody else's. Everything after that is the normal workflow:
leave it on for a week, then `:RATelemetry nvim-config` and
`:RATelemetry coverage`.

**The one thing worth understanding before trusting the numbers** is *when*
the wrap happens. `runtime-analysis.setup()` normally runs inside
`lazy.setup()`, at which point almost nothing of your config is in
`package.loaded` yet — and `wrap_loaded()` only ever sees what is already
there. So `extra` targets are wrapped at **VimEnter** by default, after
your config has finished loading. If you have moved instrumentation to a
deliberately late phase of your own, `wrap_at = "manual"` plus an explicit
`:RATelemetry setup nvim-config` from that phase is the honest version;
`wrap_at = "setup"` is right only for something already fully loaded.

**A config's blind spot is bigger than a plugin's**, for a structural
reason: configs lazy-require far more (a `bindings/mappings/*` submodule
pulled in on first keypress). Anything first required after the wrap stays
unwrapped and reads as zero calls — indistinguishable at a glance from
"never used", which is exactly the wrong conclusion. So for a config, make
the re-wrap a habit rather than an exception:

```
:RATelemetry setup nvim-config     " re-wrap, keep this target's own policy
:RATelemetry full nvim-config      " same, forcing arguments + timing on
```

Use the features you suspect load late at least once in the session first,
*then* re-wrap. Both commands back up existing data (one prompt) and reset
before re-wrapping, so treat them as "start a fresh measurement window",
not as a free refresh — `:RATelemetry snapshot nvim-config` first if the
old window is worth keeping.
