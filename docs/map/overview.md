# runtime-analysis.nvim — module map

> **Generated** by `docmap`. Do not edit by hand — run `:DocMap`
> (or `nvim --headless -l scripts/gen_map.lua`) to regenerate.

**4 modules** · 3 namespaces · 49 helper files

The [interactive map](index.html) has filtering, full descriptions and
source links; this page is the version the code host renders directly.


## Namespaces

```mermaid
flowchart LR
  nlua_runtime_analysis["runtime-analysis.nvim"]
  nlua_runtime_analysis_bindings["bindings"]
  nlua_runtime_analysis_config["configbr/smallConfiguration entry point — re-exports…/small"]
  nlua_runtime_analysis_startup["startupbr/smallMain-loop stall detection, on one clock…/small"]
  nlua_runtime_analysis_telemetry["telemetrybr/smallOpt-in call counting and usage statistics…/small"]
  nlua_runtime_analysis_telemetry_renderers["renderers"]
  nlua_runtime_analysis_ui["ui"]
  nlua_runtime_analysis --> nlua_runtime_analysis_bindings
  nlua_runtime_analysis --> nlua_runtime_analysis_config
  nlua_runtime_analysis --> nlua_runtime_analysis_startup
  nlua_runtime_analysis --> nlua_runtime_analysis_telemetry
  nlua_runtime_analysis_telemetry --> nlua_runtime_analysis_telemetry_renderers
  nlua_runtime_analysis --> nlua_runtime_analysis_ui
```


## Dependencies

Which parts of the tree require which, rolled up to the second level.
The [interactive map](index.html)'s **Deps** view has this per module,
in both directions, with load-time and lazy requires told apart.

```mermaid
flowchart LR
  nlua_runtime_analysis_bindings_usrcmds_lua["runtime-analysis.bindings.usrcmds"]
  nlua_runtime_analysis_config_validate_lua["runtime-analysis.config.validate"]
  nlua_runtime_analysis_startup_profile_lua["runtime-analysis.startup.profile"]
  nlua_runtime_analysis_telemetry_command_lua["runtime-analysis.telemetry.command"]
  nlua_runtime_analysis_telemetry_config_lua["runtime-analysis.telemetry.config"]
  nlua_runtime_analysis_telemetry_cost_vs_use_lua["runtime-analysis.telemetry.cost_vs_use"]
  nlua_runtime_analysis_telemetry_drop_lua["runtime-analysis.telemetry.drop"]
  nlua_runtime_analysis_telemetry_fingerprint_lua["runtime-analysis.telemetry.fingerprint"]
  nlua_runtime_analysis_telemetry_gaps_lua["runtime-analysis.telemetry.gaps"]
  nlua_runtime_analysis_telemetry_lazy_lua["runtime-analysis.telemetry.lazy"]
  nlua_runtime_analysis_telemetry_loadhook_lua["runtime-analysis.telemetry.loadhook"]
  nlua_runtime_analysis_telemetry_paths_lua["runtime-analysis.telemetry.paths"]
  nlua_runtime_analysis_telemetry_registry_lua["runtime-analysis.telemetry.registry"]
  nlua_runtime_analysis_telemetry_renderers["renderers"]
  nlua_runtime_analysis_telemetry_report_lua["runtime-analysis.telemetry.report"]
  nlua_runtime_analysis_telemetry_report_file_lua["runtime-analysis.telemetry.report_file"]
  nlua_runtime_analysis_telemetry_report_style_lua["runtime-analysis.telemetry.report_style"]
  nlua_runtime_analysis_telemetry_setup_all_lua["runtime-analysis.telemetry.setup_all"]
  nlua_runtime_analysis_telemetry_startup_lua["runtime-analysis.telemetry.startup"]
  nlua_runtime_analysis_telemetry_store_lua["runtime-analysis.telemetry.store"]
  nlua_runtime_analysis_telemetry_toggle_lua["runtime-analysis.telemetry.toggle"]
  nlua_runtime_analysis_ui_columns_lua["runtime-analysis.ui.columns"]
  nlua_runtime_analysis_ui_float_lua["runtime-analysis.ui.float"]
  nlua_runtime_analysis_bindings_usrcmds_lua --> nlua_runtime_analysis_startup_profile_lua
  nlua_runtime_analysis_bindings_usrcmds_lua --> nlua_runtime_analysis_ui_float_lua
  nlua_runtime_analysis_startup_profile_lua --> nlua_runtime_analysis_ui_columns_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_config_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_cost_vs_use_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_gaps_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_lazy_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_paths_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_renderers
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_report_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_report_file_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_report_style_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_setup_all_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_telemetry_startup_lua
  nlua_runtime_analysis_telemetry_command_lua --> nlua_runtime_analysis_ui_float_lua
  nlua_runtime_analysis_telemetry_drop_lua --> nlua_runtime_analysis_telemetry_paths_lua
  nlua_runtime_analysis_telemetry_drop_lua --> nlua_runtime_analysis_telemetry_store_lua
  nlua_runtime_analysis_telemetry_lazy_lua --> nlua_runtime_analysis_config_validate_lua
  nlua_runtime_analysis_telemetry_lazy_lua --> nlua_runtime_analysis_telemetry_drop_lua
  nlua_runtime_analysis_telemetry_lazy_lua --> nlua_runtime_analysis_telemetry_loadhook_lua
  nlua_runtime_analysis_telemetry_lazy_lua --> nlua_runtime_analysis_telemetry_registry_lua
  nlua_runtime_analysis_telemetry_registry_lua --> nlua_runtime_analysis_telemetry_fingerprint_lua
  nlua_runtime_analysis_telemetry_renderers --> nlua_runtime_analysis_telemetry_report_lua
  nlua_runtime_analysis_telemetry_renderers --> nlua_runtime_analysis_telemetry_report_file_lua
  nlua_runtime_analysis_telemetry_report_lua --> nlua_runtime_analysis_telemetry_fingerprint_lua
  nlua_runtime_analysis_telemetry_report_lua --> nlua_runtime_analysis_telemetry_store_lua
  nlua_runtime_analysis_telemetry_report_lua --> nlua_runtime_analysis_ui_columns_lua
  nlua_runtime_analysis_telemetry_report_file_lua --> nlua_runtime_analysis_telemetry_store_lua
  nlua_runtime_analysis_telemetry_report_style_lua --> nlua_runtime_analysis_telemetry_renderers
  nlua_runtime_analysis_telemetry_setup_all_lua --> nlua_runtime_analysis_telemetry_lazy_lua
  nlua_runtime_analysis_telemetry_setup_all_lua --> nlua_runtime_analysis_telemetry_report_file_lua
  nlua_runtime_analysis_telemetry_setup_all_lua --> nlua_runtime_analysis_telemetry_store_lua
  nlua_runtime_analysis_telemetry_store_lua --> nlua_runtime_analysis_telemetry_paths_lua
  nlua_runtime_analysis_telemetry_toggle_lua --> nlua_runtime_analysis_telemetry_paths_lua
```


## Modules

| Module | Description | Fns | Docs |
|---|---|---|---|
| `bindings` |  |  |  |
| `runtime-analysis.config` | Configuration entry point — re-exports the defaults in [`DEFAULTS.lua`](../../lua/runtime-analysis/config/DEFAULTS.lua). |  | [src](../../lua/runtime-analysis/config/init.lua) |
| `runtime-analysis.startup` | Main-loop stall detection, on one clock with a timeline of what ran. | 14 | [src](../../lua/runtime-analysis/startup/init.lua) |
| `runtime-analysis.telemetry` | Opt-in call counting and usage statistics for any Lua/Neovim plugin that points an instance at its own modules. | 48 | [README](../../lua/runtime-analysis/telemetry/README.md) · [src](../../lua/runtime-analysis/telemetry/init.lua) |
| &nbsp;&nbsp;`renderers` |  |  |  |
| `ui` |  |  |  |

## Drift

0 errors · 0 warnings · 8 info

No errors or warnings.


<details>
<summary>8 informational findings</summary>


| Check | Message |
|---|---|
| `missing-readme` | lua/runtime-analysis has no README.md |
| `undocumented-param` | drop_branches: parameters declared 1, with an @param line 0 |
| `undocumented-param` | keep_richer: parameters declared 2, with an @param line 0 |
| `undocumented-param` | export_into: parameters declared 1, with an @param line 0 |
| `undocumented-param` | mask_bucket: parameters declared 1, with an @param line 0 |
| `undocumented-param` | searcher: parameters declared 1, with an @param line 0 |
| `unreferenced-module` | runtime-analysis.bench is required by no other file in the tree |
| `unreferenced-module` | runtime-analysis.statusline is required by no other file in the tree |

</details>
