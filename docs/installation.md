# Installation

Requirements, one spec per plugin manager, and what each dependency is
actually for. The README carries the lazy.nvim spec only — everything else
lives here.

## Requirements

| | |
| --- | --- |
| Neovim | **0.11+** — `vim.system` for the request runner, `vim.uv.hrtime` for telemetry timing |
| [lib.nvim](https://github.com/WKDSteve/lib.nvim) | required, hard dependency |
| `curl` on `PATH` | required for `:RA send` only — every other feature works without it |
| [mdview.nvim](https://github.com/WKDSteve/mdview.nvim) | optional, soft: renders a telemetry report as a live browser tab |
| [pdfport.nvim](https://github.com/WKDSteve/pdfport.nvim) | optional, soft: `.pdf` export of a telemetry report |
| [ui.nvim](https://github.com/WKDSteve/ui.nvim) | optional, soft: `ui.kit`'s `viewer`/`input`/`select` back every report float, a prompt and the history/environment pickers, falling back to `:messages`/`vim.ui.input`/`vim.ui.select` when absent |

`:checkhealth runtime-analysis` verifies all of it on your own system.

## Package managers

### lazy.nvim

```lua
{
  "WKDSteve/runtime-analysis.nvim",
  lazy = false,  -- telemetry auto-instrumentation (opts.telemetry) needs to
                 -- be live before sibling plugins load, to catch their own
                 -- lazy-load moment. Request-runner-only usage works just as
                 -- well cmd-lazy-loaded instead:
                 -- cmd = {
                 --   "RA", "RARequest", "RASend", "RATelemetry",
                 --   "RATelemetryStartAll", "RATelemetryStopAll", "RATelemetryResetAll",
                 --   "RATelemetrySetupAll", "RATelemetrySetupAllFull",
                 -- },
  dependencies = { "WKDSteve/lib.nvim" },
  opts = {},
}
```

`lazy = false` is not a default carried over from a template. `opts.telemetry`
instruments a plugin at the moment it loads, through lazy.nvim's own
`User LazyLoad` event — a plugin that has already loaded before this one is
alive is only ever picked up by the slower catch-up scan. If you only want
the request runner, a `cmd` trigger costs nothing.

### vim.pack (Neovim 0.12+, built in)

```lua
vim.pack.add({
  { src = "https://github.com/WKDSteve/lib.nvim" },
  { src = "https://github.com/WKDSteve/runtime-analysis.nvim" },
})

require("runtime-analysis").setup({})
```

### mini.deps

```lua
local add, now = MiniDeps.add, MiniDeps.now
add({
  source = "WKDSteve/runtime-analysis.nvim",
  depends = { "WKDSteve/lib.nvim" },
})
-- `now`, not `later`: telemetry auto-instrumentation needs to be live
-- before sibling plugins load, the same reason the lazy.nvim block above
-- uses `lazy = false` rather than a lazy trigger.
now(function()
  require("runtime-analysis").setup({})
end)
```

### packer.nvim

```lua
use({
  "WKDSteve/runtime-analysis.nvim",
  requires = { "WKDSteve/lib.nvim" },
  config = function()
    require("runtime-analysis").setup({})
  end,
})
```

### paq-nvim / manual `rtp`

```lua
require("paq")({
  "WKDSteve/lib.nvim",
  "WKDSteve/runtime-analysis.nvim",
})

-- paq does no lazy-loading and runs no config hooks:
require("runtime-analysis").setup({})
```

## What lib.nvim is used for

Not a convenience import — this plugin is the reason several of these exist:

| Module | Used for |
| --- | --- |
| `net.curl` (`fetch_raw`) | the request runner. This plugin is the reason it exists: the HTTP status code and the response headers were not exposed by that module at all before |
| `bindings.usercmd.composer` | `:RA` as one compound, `<Tab>`-completed verb |
| `progress` | the sending/cancel indicator, and the run counter of `:RA startup profile` |
| `fs.project_key` + `cache.disk` | per-project request history, and telemetry persistence |
| `fs.find_root` + `fs.json` | the environment files behind `:RA env` |
| `git`, `usercmd`, `notify`, `autocmd` | the ordinary plumbing |

`ui.kit` moved out of `lib.nvim` into the separate
[ui.nvim](https://github.com/WKDSteve/ui.nvim) in 2026-09 — see the
Requirements table above; it backs every report float but is optional,
degrading to `:messages`/`vim.ui.input`/`vim.ui.select`.

## The `curl` dependency popup

`curl` is declared machine-readably in [`install.json`](install.json), parsed
by lib.nvim's
[`deps` module](https://github.com/WKDSteve/lib.nvim/blob/main/lua/lib/nvim/deps/README.md).
The popup is opt-in (off by default). With `deps_popup = true` the first
`setup()` after installing this plugin shows a one-time popup if it is
missing — and says that only `:RA send` needs it. `:Lib deps show
runtime-analysis.nvim` shows it any time.

lib.nvim's own switches still apply on top, narrowest first:

```lua
require("runtime-analysis").setup({ deps_popup = true })    -- on, this plugin only (default: off)
vim.g.lib_nvim_deps_disabled_plugins = { "runtime-analysis.nvim" }
vim.g.lib_nvim_deps_disable_first_run = true                -- every plugin
```

## Dev-only: the module map

[docmap.nvim](https://github.com/WKDSteve/docmap.nvim)
generates [`map/`](map/overview.md), this repository's own module map, adopted
per that project's
[`docs/REUSE.md`](https://github.com/WKDSteve/docmap.nvim/blob/main/docs/REUSE.md).
**It is not a runtime dependency** — nothing here needs it installed as a
plugin.

```sh
nvim --headless -l scripts/gen_map.lua           # regenerate
nvim --headless -l scripts/gen_map.lua --check   # verify, write nothing
nvim --headless -l scripts/gen_map.lua --siblings # citations into sibling repos, write nothing
```

`--check` is the CI gate (the `map` step of the pipeline): it fails
loudly on a stale map rather than letting one rot on `main`. The map is the
same bytes on every machine: it does not depend on which sibling repositories
are checked out beside this one. Checking the citations into those siblings
(`docmap.nvim/docs/...`) is `--siblings`, against `../<name>` or `<NAME>_DIR`.
`git config core.hooksPath scripts/hooks` installs the same check as a local
pre-commit hook.

This repository's map is published at
<https://wkdsteve.github.io/runtime-analysis.nvim/>;
[`map/overview.md`](map/overview.md) is the same tree as Markdown, rendered on
GitHub. History, Telemetry and Loaded need a local server and say so on the
published copy — every other tab works there in full.
