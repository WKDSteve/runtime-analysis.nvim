-- .testing.lua -- configuration of testing.nvim for this project.
-- Written by `testing migrate`; edit freely (it is never overwritten). Every key is optional; the
-- keys are documented in testing.nvim's docs/CONFIG.md. Loading this file executes it (same trust
-- as running the specs).
return {
  -- Lua module root of the project.
  plugin = "runtime-analysis",
  -- How the spec files are run: "auto" = sniffed per file, "h" = on the project's own TESTS/harness.lua,
  -- "script" = a self-running script in its own process.
  dialect = { ["TESTS/sheets_spec.lua"] = "busted", ["*"] = "h" },
  -- Dependencies (directory names) put on the runtimepath: $<NAME>_DIR, .deps/<name>, ../<name>,
  -- stdpath('data')/lazy/<name>.
  deps = { "lib.nvim", "testing.nvim" },
  -- "none" = all specs in one nvim, "file" = one nvim per spec file
  -- (nothing leaks from one file into the next).
  -- Here "file": the :RA* commands, autocmds, buffers and highlight groups that setup() and the
  -- views leave behind must not leak into the next file (this keeps the state guard clean without
  -- an allowlist), and the plugin's cache writes land in the child's own sandbox.
  timeouts = { case_ms = 90000, file_ms = 300000 },
  isolated = "file",
  -- Environment variables the specs read; a child editor inherits an allowlist only (never secrets).
  -- The *_DIR names are where the sheets that open other plugins (TESTS/sheets/_pickers.lua) look for them.
  env_allow = { "MAGICK_*", "REPOS_DIR", "UI_NVIM_DIR", "DOCMAP_NVIM_DIR" },
  -- Guards (safety nets, see testing.nvim docs/GUARDS.md): the suite passes all of them cleanly.
  guards = {
    fs = "error",
    state = "error",
    scheduled_error = "error",
    prompt = "error",
    deprecation = "error",
    process_net = "error",
  },
  -- What the specs start on purpose.
  guard_allow = {
    spawn = {
      -- The plugin's own HTTP runner shells out to curl; the specs aim it at 127.0.0.1 servers they start.
      "curl",
      -- startup_profile_spec measures `nvim --clean --startuptime` of a real child editor.
      "nvim",
      -- the page sheets (TESTS/sheets/*-page.sheet.lua) start their browser driver with node
      "node",
      -- setup_all_spec removes its own temp directory via os.execute("rm -rf ...").
      "rm",
    },
    -- The `shot` steps of the page sheets write their pictures there (gitignored).
    fs = { "TESTS/sheets/out" },
  },
  -- The runner counts which commands, keymaps and autocommands the specs exercise (docs/SURFACE.md of testing.nvim);
  -- `scripts/test.sh surface` compares that with surface.baseline.json (a regression gate, not a percentage).
  surface = { track = true },
  -- gated: a failed conformance check makes `scripts/test.sh conformance` exit 1 (docs/CONFORMANCE.md of testing.nvim)
  conformance = {
    gate = true,
    waivers = {
      {
        check = "K15",
        rule = "NEW-08",
        file = "lua/runtime-analysis/bindings",
        level = "warn",
        reason = "the plugin registers no keymaps or autocmds (:RA* user commands only); the files would be empty",
        expires = "2027-04-14",
      },
    },
  },
  -- The pipeline is derived (stylua, luacheck, suite, conformance, surface); the steps below join the default profile.
  ci = {
    -- The GitHub workflow, generated: `testing init --workflow=public --force` writes .github/workflows/ci.yml from
    -- this (testing.nvim docs/WORKFLOW-CI.md); the step workflow-in-sync keeps the two together.
    workflow = {
      name = "runtime-analysis.nvim",
      layout = "hosted",
      -- the steps that depend on the platform: the windows and macOS legs run only these
      platform = { "suite", "conformance" },
      -- `testing ci land`: a check branch ci/** runs the hosted legs, main moves to a commit only once it is green there
      land = true,
      publish = {
        why = "docmap.nvim, lib.nvim and testing.nvim check out runtime-analysis.nvim at ci-verified",
      },
      checkouts = {
        {
          repo = "WKDSteve/docmap.nvim",
          ref = "ci-verified",
          why = "the step map runs docmap's generator (scripts/gen_map.lua finds it in .deps/)",
        },
      },
    },
    steps = {
      ["workflow-in-sync"] = { preset = "workflow-in-sync" },
      -- docs/map/ is committed and the same bytes on every machine (no sibling checkout changes it, see
      -- scripts/gen_map.lua), so --check is the gate. The worktree of `ci commit` has neither .deps/ nor siblings:
      -- env names the two checkouts the generator probes for.
      map = {
        run = { "nvim", "-n", "-i", "NONE", "--headless", "-l", "scripts/gen_map.lua", "--check" },
        env = { LIB_NVIM_DIR = "${deps.lib.nvim}", DOCMAP_NVIM_DIR = "${deps.docmap.nvim}" },
        before_land = true,
      },
    },
  },
}
