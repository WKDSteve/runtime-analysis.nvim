# Configuration

Everything `require("runtime-analysis").setup(opts)` accepts. Each key with its
type, default and meaning is in the reference, generated from the annotations:
**[Options of `setup()`](REFERENCE.md#options-of-setup)**. This page is about how
the options behave.

```lua
require("runtime-analysis").setup({
  split = "split",  -- every key is optional
})
```

## A misspelled key gets one warning, not silence

`setup()` validates its keys *before* merging anything and names the closest
real one — `deps_popups` comes back as *unknown, did you mean "deps_popup"?*
Fail-open by design: it warns and continues, never blocks `setup()`.

The same check runs on `telemetry.new()` and on the lazy.nvim adapter's own
options, which is where it matters most, since those tables are deeper.

Without it a typo'd option vanishes into whatever the default already was,
with nothing anywhere saying the key was never read — which is the failure
this exists for, not tidiness.
[`config/validate.lua`](../lua/runtime-analysis/config/validate.lua) is the
implementation; the threshold below which a guess is withheld rather than
misleading is stated there.

## An invalid `split` value falls back, it does not break every send

Only the *keys* of `opts` are checked above — `split`'s own *value* is an
arbitrary Ex command (`vsplit`, `split`, `botright vsplit`, ...), so it
cannot be checked against a fixed list. Instead, `runtime-analysis.view`
guards the command itself: if it is not a real Ex command (a typo like
`vsplt`), the response pane falls back to `"vsplit"` for that send rather
than breaking the response pane for the rest of the session, and
`:checkhealth runtime-analysis` reports the invalid value once it has
happened.

## `telemetry` — the auto-instrumentation table

The one key with structure of its own; its sub-keys are
[`RA.Telemetry.LazyOpts`](REFERENCE.md#ratelemetrylazyopts). `plugins` covers what
a plugin manager resolves (only the lazy.nvim adapter is shipped), `extra` what it
does not, chiefly your own config, and `lib_nvim` lib.nvim's own aggregate, which
wraps through `lib.strategies.telemetry_wrap` rather than `wrap_loaded()`.

### Instrumenting your own config (`extra`)

Your own config has no repo, no spec, and usually several unrelated root
prefixes rather than one `main` — yet it is often the most interesting Lua
tree in the session, and the only one whose dead code nobody else will ever
report on.

```lua
require("runtime-analysis").setup({
  telemetry = {
    extra = {
      {
        namespace = "nvim-config",
        -- your config's own top-level lua/ directories
        mains = { "config", "bindings", "plugins", "autocmds", "lsp" },
        profile_args = true,
      },
    },
  },
})
```

That is the whole setup. `nvim-config` then behaves as an ordinary namespace
everywhere: `:RATelemetry nvim-config`, `coverage`, `compare`, `snapshot`,
`export`, the HTML dashboard, and `:RATelemetry setup|full nvim-config`.

**It works without lazy.nvim.** `extra` resolves purely through
`package.loaded`; the lazy.nvim adapter covers `plugins` only.

**Wrapping is deferred to `VimEnter` by default, and that default matters.**
When `runtime-analysis.setup()` runs it is usually still *inside*
`lazy.setup()`, before your config's later phases (options, autocmds, LSP,
keymaps) have required anything — and `wrap_loaded()` only ever sees what is
already in `package.loaded`. Wrapping at that moment would produce a nearly
empty namespace. `wrap_at` overrides it per target:

| `wrap_at` | when |
| --- | --- |
| `"VimEnter"` | default — VimEnter + `vim.schedule`, once the UI is up |
| `"setup"` | immediately; only right for an already-loaded target |
| `"manual"` | never automatically; `:RATelemetry setup\|full <ns>` only |

Every per-target option is listed in
[`RA.Telemetry.ExtraTarget`](REFERENCE.md#ratelemetryextratarget).

**The same blind spot every wrap has:** a module first required *after* the
wrap ran (a keymap handler pulled in on first press) stays unwrapped until
something re-wraps. `:RATelemetry setup <ns>` is that something, callable any
time — see [`commands.md`](commands.md).

### Per-instance telemetry options

`retention_days`, `flush_interval_ms`, `max_arg_values`, `persist`, `dir`,
`remind_after`, `report_file`, `report_style`, `info`,
`snapshot_retention` — these belong to a telemetry *instance*, not to
`setup()`, and are documented where they are implemented:
[`lua/runtime-analysis/telemetry/README.md`](../lua/runtime-analysis/telemetry/README.md).
They have no default here on purpose; the absence of the `telemetry` key is
what means "do not instrument".

## `runtime-analysis.startup` options

Stall detection is configured per call, not through `setup()` — it is a
measurement you start, not a mode the plugin runs in. See
[`FEATURES/STARTUP.md`](FEATURES/STARTUP.md#options).
