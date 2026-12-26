![runtime-analysis-nvim](assets/icons/runtime-analysis-nvim/png/runtime-analysis-nvim-128.png)

> **Beta stage — active development.** This repository is past its first shape and in
> active use, but the surface is not frozen: breaking changes are still possible. Pin a
> commit or tag if you depend on it.

# runtime-analysis.nvim

```
╔═══════════════════════════════════════════════╗
║   r u n t i m e - a n a l y s i s . n v i m   ║
╚═══════════════════════════════════════════════╝
```

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Neovim](https://img.shields.io/badge/Neovim-0.11%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io)
[![Lua](https://img.shields.io/badge/Lua-5.1%2FLuaJIT-2C2D72?logo=lua&logoColor=white)](https://www.lua.org)
![Status](https://img.shields.io/badge/status-beta-orange)
[![CI](https://github.com/WKDSteve/runtime-analysis.nvim/actions/workflows/ci.yml/badge.svg)](https://github.com/WKDSteve/runtime-analysis.nvim/actions/workflows/ci.yml)
[![wkd](https://img.shields.io/badge/wkd-family-c6ff3d)](https://wkdsteve.github.io/wkd/p/runtime-analysis/)

> Part of the [wkd](https://wkdsteve.github.io/wkd/) family — see this plugin's [page](https://wkdsteve.github.io/wkd/p/runtime-analysis/) on the site.

Shows what actually ran in a Neovim project: an HTTP request runner, opt-in call
counting for Lua plugins, a live view of `package.loaded`, stall detection that
finds what blocks the main loop (also during startup), and a startup profiler
that repeats `--startuptime` for stable numbers.

Every `:RA send` is recorded per project with its duration, body size and
response shape (JSON type and key names with types), and `:RA traffic` reads
that as a measurement per endpoint. Metadata and shapes only, never headers,
bodies or values; and it covers the recorded sends, not all traffic — see
[requests](docs/FEATURES/REQUESTS.md#request-history-request-only).

---

## Around it

> **[telemetry.desktop](https://github.com/WKDSteve/telemetry.desktop) / [telemetry.web](https://github.com/WKDSteve/telemetry.web)** —
> show what this plugin measured: several machines and exports side by side,
> from `:RATelemetry export-all <folder>`. The telemetry is written to files on
> your machine; nothing is sent anywhere.
>
> **[docmap.nvim](https://github.com/WKDSteve/docmap.nvim)** —
> it knows what exists and is documented; this plugin knows what actually
> happens when the code runs. The same project, from the two sides that can
> contradict each other — see [the join](docs/FEATURES/README.md#the-static--runtime-join).
>
> **[insights.nvim](https://github.com/WKDSteve/insights.nvim)** — reads the
> source text for what looks unused: imports, symbols, metrics. This measures
> whether it was ever really called. A parser cannot see a callback, and a
> counter cannot see dead text.
>
> **[recommender.nvim](https://github.com/WKDSteve/recommender.nvim)** —
> where a suggestion about performance gets made; the benchmark that decides
> whether it is worth making belongs here.
>
> **[ui.nvim](https://github.com/WKDSteve/ui.nvim)** — reduces this
> plugin's telemetry to a single traffic light in the statusline: whether
> anything instrumented errored or ran slow today.
>
> All of the above are soft: without them everything else works unchanged.
> [lib.nvim](https://github.com/WKDSteve/lib.nvim) is the one real plugin
> dependency — see [Requirements](docs/installation.md#requirements).

---

## Documentation

Start at [docs/README.md](docs/README.md), which says what is where and which
question each page answers.

### The Basics

- [Requirements](docs/installation.md#requirements) — Neovim version, required plugins and CLI tools.
- [Installation](docs/installation.md) — five package managers, what lib.nvim is used for.
- [Quickstart](docs/quickstart.md) — the first thing to run after installing.

### Configuration

- [All options](docs/configuration.md) — all five `setup()` keys and their defaults.
- [Command reference](docs/commands.md) — every command and argument, with the reasoning.
- [Statusline](docs/statusline.md) — the one-glyph health light, for lualine, heirline, the native statusline or ui.nvim.
- [Bindings cheatsheet](docs/BINDINGS.md) — commands and autocommands at a glance. There are no keymaps.

### The Rest

- [Features](docs/FEATURES/README.md) — one page per area: [requests](docs/FEATURES/REQUESTS.md), [telemetry](docs/FEATURES/TELEMETRY.md), [the loaded-module view](docs/FEATURES/LOADED.md), [stall detection](docs/FEATURES/STARTUP.md), [benchmarking](docs/FEATURES/BENCH.md), and [the static × runtime join](docs/FEATURES/README.md#the-static--runtime-join) with docmap.nvim and docmap-desktop.
- [Lua API](docs/api.md) — what another plugin may call, and what is deliberately not API.
- [Workflow](docs/WORKFLOW.md) — not what each command reports, but which one answers which question about a running session.
- [Feature log](docs/FEATURE_LOG.md) — the decision record: what shipped and the trade-off behind it.
- [Ideas](docs/IDEAS.md) — why an idea is cut the way it is, and what argues against it. Explicitly not a queue.
- [Contributing](docs/CONTRIBUTING.md) — ground rules, project layout, and how to add a command or an instrumentation.
- [Feedback](https://github.com/WKDSteve/runtime-analysis.nvim/issues) — bugs, feature requests and usage questions; broader discussion in [Discussions](https://github.com/WKDSteve/runtime-analysis.nvim/discussions).

`:help runtime-analysis` is the same reference inside the editor. There is no
troubleshooting page, on purpose: every symptom already has an address that
answers a different question about it — [docs/WORKFLOW.md](docs/WORKFLOW.md)
reads the common ones back to their cause, and `:checkhealth runtime-analysis`
covers the environment.

---

## License

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

runtime-analysis.nvim is released under the [MIT License](https://opensource.org/licenses/MIT).

<!-- connections:begin (written by the app-icons tool of the workshop; change integrations.json there, not this block) -->
## Connections

![runtime-analysis.nvim: what it uses and what uses it](assets/graphs/runtime-analysis.nvim.png)

**Uses**

- [images.nvim](https://github.com/WKDSteve/images.nvim): runtime-analysis.nvim shows its graphic through images.nvim when it is installed; otherwise the system opener shows it. ([picture](assets/graphs/pair/runtime-analysis.nvim--images.nvim.png))
- [mdview.nvim](https://github.com/WKDSteve/mdview.nvim): The report styles `auto`, `mdview` and `preview-tab` of runtime-analysis.nvim open the report through mdview.nvim. ([picture](assets/graphs/pair/runtime-analysis.nvim--mdview.nvim.png))
- [pdfport.nvim](https://github.com/WKDSteve/pdfport.nvim): `:RATelemetry export report.pdf` of runtime-analysis.nvim is written through pdfport.nvim. ([picture](assets/graphs/pair/runtime-analysis.nvim--pdfport.nvim.png))
- [ui.nvim](https://github.com/WKDSteve/ui.nvim): runtime-analysis.nvim picks one item from a list with the kit of ui.nvim when it is installed. ([picture](assets/graphs/pair/runtime-analysis.nvim--ui.nvim.png))
- [lib.nvim](https://github.com/WKDSteve/lib.nvim): the shared base of the plugins.

**Used by**

- [docmap-desktop](https://github.com/WKDSteve/docmap-desktop): docmap-desktop shows the telemetry runtime-analysis.nvim collects inside Neovim and can switch collection on for a project; it never measures itself. ([picture](assets/graphs/pair/docmap-desktop--runtime-analysis.nvim.png))
- [docmap.nvim](https://github.com/WKDSteve/docmap.nvim): docmap.nvim joins its static map with the counts runtime-analysis.nvim collects: which routes ran, and how often. ([picture](assets/graphs/pair/docmap.nvim--runtime-analysis.nvim.png))
- [ui.nvim](https://github.com/WKDSteve/ui.nvim): The statusline module `runtime_analysis_ampel` of ui.nvim shows the traffic light of runtime-analysis.nvim, once runtime-analysis.nvim is loaded. ([picture](assets/graphs/pair/ui.nvim--runtime-analysis.nvim.png))
<!-- connections:end -->
