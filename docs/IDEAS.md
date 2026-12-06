# runtime-analysis.nvim — cross-plugin feature ideas

> **A reasoning document, not a queue.** What gets built next has lived, since
> 2026-08-20, in **one** plan covering all three repositories, kept in the
> author's working notes outside the repositories.
> What lives here is *why* an idea is cut the way it is, what it costs and what
> argues against it — §7 ("Deliberately not") is the most valuable part of that
> and still holds unchanged.

## Table of content

  - [Intro](#intro)
  - [0. The map — who owns what](#0-the-map--who-owns-what)
  - [1. runtime-analysis × docmap.nvim — beyond the join already planned](#1-runtime-analysis--documentationnvim--beyond-the-join-already-planned)
    - [1.1 Churn × call count — **built 2026-08-20**](#11-churn--call-count--built-2026-08-20-documentationnvim-103ceb7)
    - [1.2 Auto-coverage × telemetry — **built 2026-08-20**](#12-auto-coverage--telemetry--built-2026-08-20-documentationnvim-103ceb7)
    - [1.3 `:DocMap impact` weighted by runtime reach](#13-docmap-impact-weighted-by-runtime-reach)
    - [1.4 `:DocMap why` × call trees — the require chain vs the call chain](#14-docmap-why--call-trees--the-require-chain-vs-the-call-chain)
    - [1.5 Runtime evidence as a *check input*, not just a view](#15-runtime-evidence-as-a-check-input-not-just-a-view)
    - [1.6 `doc-references-missing`, in the other direction](#16-doc-references-missing-in-the-other-direction)
    - [1.7 Endpoint inventory × request history × response shape](#17-endpoint-inventory--request-history--response-shape)
    - [1.7b API traffic as a measurement — both directions](#17b-api-traffic-as-a-measurement--both-directions)
    - [1.8 ~~A live badge in the annotation popup~~ — built 2026-08-20](#18-a-live-badge-in-the-annotation-popup--built-2026-08-20)
    - [1.9 Multi-language telemetry — importing profiles, not instrumenting them](#19-multi-language-telemetry--importing-profiles-not-instrumenting-them)
  - [2. runtime-analysis × mdview.nvim — mdview as more than a renderer](#2-runtime-analysis--mdviewnvim--mdview-as-more-than-a-renderer)
    - [2.1 Theme parity, and who owns the report's look](#21-theme-parity-and-who-owns-the-reports-look)
    - [2.2 ~~`:MDView preview-tab` — the browser-free tier~~ — built 2026-08-20](#22-mdview-preview-tab--the-browser-free-tier--built-2026-08-20)
    - [2.3 The request runner's response pane, rendered](#23-the-request-runners-response-pane-rendered)
    - [2.4 mdview's relay as the token-gated server, if a browser tier ever happens](#24-mdviews-relay-as-the-token-gated-server-if-a-browser-tier-ever-happens)
    - [2.5 Instrument mdview with mdview's own bridge](#25-instrument-mdview-with-mdviews-own-bridge)
    - [2.6 Borrow `:MDView diagnose`, do not build a second one](#26-borrow-mdview-diagnose-do-not-build-a-second-one)
  - [3. Three-way — where all of them meet](#3-three-way--where-all-of-them-meet)
    - [3.1 Two browser tiers already exist — decided, 2026-08-04](#31-two-browser-tiers-already-exist--decided-2026-08-04)
    - [3.2 A Runtime tab in the served artifact](#32-a-runtime-tab-in-the-served-artifact)
    - [3.3 One `ECOSYSTEM.md`, four repositories reading it](#33-one-ecosystemmd-four-repositories-reading-it)
    - [3.4 A shared project key, so the three plugins agree what "this project" is](#34-a-shared-project-key--decided-2026-08-20-and-the-decision-is-libnvimfsproject_key)
  - [4. runtime-analysis × lib.nvim — the floor](#4-runtime-analysis--libnvim--the-floor)
    - [4.1 ~~`proc_trace` and `:RAInspect` are the same technique twice~~ — decided 2026-08-20](#41-proc_trace-and-rainspect-are-the-same-technique-twice--decided-2026-08-20-no-shared-registry)
    - [4.2 Push work down only when a second consumer exists](#42-push-work-down-only-when-a-second-consumer-exists)
  - [5. The rest of the ecosystem](#5-the-rest-of-the-ecosystem)
  - [6. If only five things are ever built from this document](#6-if-only-five-things-are-ever-built-from-this-document)
  - [7. Deliberately not](#7-deliberately-not)
  - [Epistemic note](#epistemic-note)

---

## Intro

**Nothing here is scheduled, and nothing here is costed.** This is the layer
*before* a roadmap: ideas worth writing down so they are not re-derived, with
enough reasoning attached to judge them later. It borrows docmap.nvim's
own three-file split, which is worth keeping apart on purpose:

| Document | Holds |
|---|---|
| [`../README.md`](../README.md) + [`telemetry/README.md`](../lua/runtime-analysis/telemetry/README.md) | What shipped, and the trade-off behind it. |
| **this file** | Ideas that only exist **between** plugins: runtime-analysis × docmap.nvim × mdview.nvim × lib.nvim. |

The plugin backlog already names three items of the static × runtime join. Those
are **not repeated here**, only cross-referenced — this document is the wider
sweep across all four repositories, including the seams that backlog does not
look at (mdview as more than a renderer, lib.nvim as the shared floor, and the
three-way cases where a feature needs all of them).

**The filter every idea below is judged against, and it is stricter than the
single-plugin one:** *neither plugin can produce this answer alone.* An idea
that one repository could ship by itself belongs in that repository's backlog,
not here — the crossing has to be load-bearing, not decorative. Several
otherwise-attractive ideas are ranked low below on exactly that ground.

---

## 0. The map — who owns what

Four repositories, one sentence of job each
([`docmap.nvim/docs/ECOSYSTEM.md`](https://github.com/WKDSteve/docmap.nvim/blob/main/docs/ECOSYSTEM.md)
§4 argued this boundary; nothing since has revised it):

| Repository | Owns | Cannot see |
|---|---|---|
| **lib.nvim** | shared primitives: `net.curl`, `cache.disk`, `git`, `ui.kit`, `usercmd`, `progress`, `notify`, `autocmd`, `fs`, `token`, `store` | anything about a *specific* plugin's semantics |
| **docmap.nvim** | static analysis — what exists, what is documented, how it connects; 14 drift checks; `:DocMap`, `:DocBrowse`, the committed HTML artifact | whether any of it ever ran |
| **runtime-analysis.nvim** | runtime data — what actually ran (telemetry), what an endpoint actually returns (the request runner) | what the source *declares* but never loaded |
| **mdview.nvim** | presentation — Markdown to a browser, sanitized, over a token-gated loopback relay | what the Markdown means |

Three of the four seams already carry traffic:

- docmap.nvim → runtime-analysis: `:DocBrowse` Endpoints mode, `gs` →
  `require("runtime-analysis").open_request(lines)` (soft, `pcall`-guarded).
- runtime-analysis → mdview: `report_style = "mdview"` → `:MDView standalone`
  against a self-rewriting report file.
- lib.nvim → runtime-analysis: `lib.strategies.telemetry_wrap`, a thin caller
  of this plugin's own public `wrap()`.

The seam with **no traffic at all** is docmap.nvim ↔ mdview.nvim, and
§3 below is about whether that is a gap or a correct absence.

---

## 1. runtime-analysis × docmap.nvim — beyond the join already planned

The backlog has Mode 8 (telemetry in `:DocBrowse`), endpoint coverage, and
documentation-priority-by-usage. Everything below is a *different* crossing,
found by walking docmap.nvim's actual command surface and asking what
each one would answer differently with runtime evidence attached.

---

### 1.1 Churn × call count — **built 2026-08-20**, `docmap.nvim` `103ceb7`

`core/churn.lua` ranks modules by **change frequency × complexity**, Tornhill's
signal, and its own header states the weakness: it is a scalarization,
so a large value on one axis outranks a moderate value on both. Telemetry
supplies the third axis nothing static can: **is anyone actually running it.**

A module that is complex, churning, and cold is a *deletion* candidate. A
module that is complex, churning and hot is a *refactoring* candidate. Today
both render identically, and they call for opposite actions. That distinction
is the single most valuable thing this crossing produces, and it needs no new
collection on either side — churn already ships, counts already persist,
`Data.modules` already maps a telemetry key back to a real module path.

**The limit up front:** telemetry only sees *your* usage. A module cold
on this machine may be the hot path for every other user of the plugin. The
render has to say "not called in **your** sessions", never "unused".

**Shipped as a column on `:DocMap churn`, and the ranking does not move.**
That was the one design question this entry did not raise and it turned out
to be the important one: folding calls into the score would make a ranking
that reads as a property of the code into one that is partly a property of
whoever last ran it — two developers, two orders for one repository, neither
wrong. So the column separates the rows and the sort stays put, which is
§1.5's rule one step weaker. The wording requirement above is asserted by a
spec that was checked to go red when "unused" is substituted.

Measured against `docmap.nvim`'s own 41 recorded sessions:
`editor.browse.view`, complexity 383, top of the ranking, *47 calls, none in
the last week*; `core.check` one row below it, *37 722 calls, 4 839 this
week*. Two rows that rendered identically the day before.

---

### 1.2 Auto-coverage × telemetry — **built 2026-08-20**, `docmap.nvim` `103ceb7`

`core/coverage.lua` derives whether a function is *tested* by counting bare-name
mentions in the test tree, and documents its blind spot: a function exercised
only indirectly never lights up. Crossing it with call counts gives four cells,
each a different, actionable claim:

| | called at runtime | never called |
|---|---|---|
| **named in a spec** | fine | a test for something you never run — is the test the only caller? |
| **not named in a spec** | **hot and untested — the queue that matters** | dead, or lazy, or platform-specific (§1.5) |

The bottom-left cell is the sharpest output of this entire document: *"this ran
4 000 times last week and no spec mentions it"* is a test backlog sorted by
evidence, exactly the way `dead-function` suppression is a false-positive list
sorted by evidence. It also **repairs coverage.lua's own stated blind spot** in
one direction: an indirectly-exercised function that telemetry saw being called
is no longer invisible.

**Shipped as `:DocMap untested`** — only the bottom-left cell, since the other
three either need no list or belong to `dead-function`, which already has
suppression rules a second verdict would eventually disagree with.

**And the first real run corrected how the cell reads.** Against
`docmap.nvim` it returns fifteen functions led by
`check.declared_param_names` at 33 843 calls — internal helpers reached
through public entry points that specs *do* call. The list is documented as
"no spec names it" rather than "untested", because that is what it measures
and it is still worth acting on: a name in a spec is what makes a failure
localise to the function that caused it. Filtering those out would have
thrown away the true reading to protect a slogan.

---

### 1.3 `:DocMap impact` weighted by runtime reach

`impact` answers "which functions do my changed lines touch, and who calls
those" — everything between a ref and the working tree, `HEAD` by default, i.e.
the pre-commit question. Every entry in that quickfix list currently weighs the
same. Weighting each by its call count turns a flat blast radius into a ranked
one: *the seventh entry in this list is the one that runs ten thousand times a
day.*

Cheap (a lookup per quickfix entry), and it lands on the one command where a
reader is already about to make a decision.

---

### 1.4 `:DocMap why` × call trees — the require chain vs the call chain

`why <a> <b>` walks the **static require graph** and puts each hop in the
quickfix list at the line the `require` is written on. Recording the immediate
caller per call gives a *runtime* call graph instead.
These are two different graphs over the same tree, and the interesting output
is where they **disagree**:

- a require edge that carries no calls at all → an import kept alive by habit;
- a runtime caller pair with no static edge between them → dynamic dispatch,
  a callback, or a table the static pass cannot follow — precisely the class
  `calls.lua`'s `confidence` field exists to admit uncertainty about.

**Was strictly gated on `call_tree` shipping — it now has, 2026-08-04**
(see `docs/FEATURE_LOG.md`, `call_tree` opt-in via `debug.getinfo(2, "Sl")`).
Written down here because it was the payoff that justified paying that
cost, not because it is ready to build on its own: this idea is still the
cross-repo join itself (docmap.nvim's static require graph against
this module's now-real runtime caller data), unbuilt, and belongs in
whichever repo's roadmap picks it up next — most naturally docmap.nvim's,
since `:DocMap why` is its command.

---

### 1.5 Runtime evidence as a *check input*, not just a view

**Both instances shipped** — `dead-function` on 2026-08-30, `unreferenced-module`
on 2026-08-31 (`docmap.nvim` `b632673`). The rule below held in both,
and the second one is where it earned its keep.

The two differ in *which* runtime fact settles the question, and that is worth
recording because the second one is not the obvious choice:

- `dead-function` reads **telemetry** — did this function ever run — through
  `docmap.core.telemetry_join`.
- `unreferenced-module` reads a **`loaded` snapshot** — was this module ever
  `require()`d — through `docmap.core.loaded_diff.loaded_modules`. It
  deliberately does **not** read the live `package.loaded` of the process
  running the check: `docmap.core.scan` requires the scanned tree's own
  modules in order to read them, so a self-scan would find nearly everything
  loaded and suppress every finding. Evidence produced by the observation is
  not evidence. A snapshot is taken on purpose, in a session someone was
  working in.

What the second one is *for*: `unreferenced-module` has always carried its own
counter-argument in a comment — a module may be reached only through an
aggregator's string map, with no literal `require` anywhere for a static scan
to find. That describes `lib.nvim` exactly. Measured there with ten modules
loaded to stand in for a session: 71 findings before, 68 after, **0
manufactured**, and one of the three suppressed was `lib.strategies.metatable`
— the aggregator itself.

Every crossing above is a view. The stronger form is feeding runtime evidence
back into docmap.nvim's **check** pipeline, where it changes a severity
rather than a rendering. The general shape was worth naming because it comes
with a rule that must not be broken:

> Runtime data may **downgrade** a check (this looks dead, but it ran — so
> `info`, not `warn`). It must never **upgrade** one, and it must never enter
> the committed artifact.

Both halves have already-written reasons. The upgrade direction would make a
check's output depend on whose machine ran it — a warning that appears for one
developer and not another is worse than no warning. The artifact half is
`ECOSYSTEM.md` §7's byte-determinism gate, which CI enforces by regenerating
and byte-comparing.

`--full`/`opts.luals` is the exact precedent for how this is allowed to work:
an explicit flag, an IR that distinguishes "did not run" (`nil`) from "ran,
found nothing" (`{}`), and a committed artifact generated **without** it.
`telemetry.load()` already returns `nil` for "never persisted" versus a
well-formed empty table, which is the same distinction one layer down — that
was not an accident, and this is the consumer it was built for.

---

### 1.6 `doc-references-missing`, in the other direction

**Both halves shipped 2026-08-04** — see [`docs/FEATURE_LOG.md`](FEATURE_LOG.md)'s
§6.1 entry. docmap.nvim reads prose and asks whether the entity it
names still exists; the mirror question needed runtime: is anything
documented that is never used, and is anything used constantly that no doc
mentions? Both are now the two aggregate lines `docmap.core.
telemetry_join.doc_usage_summary` prints alongside `:DocMap`'s own doc-
coverage line.

---

### 1.7 Endpoint inventory × request history × response shape

§6.2 (see `docs/FEATURE_LOG.md`, shipped 2026-08-04) covers "which declared
routes were never sent". The extension worth recording: the request
runner sees **what the endpoint actually returned**. Crossing a real response against the handler's documented
`@return` — or against a route whose handler carries no doc block at all
(`core/endpoints.lua` already records that) — is drift detection over an API
contract, which is this ecosystem's whole thesis applied one layer out from
where docmap.nvim can reach.

Deliberately *not* a schema validator. The useful, cheap version is "this route
is documented as returning an object and returned an array", not JSON Schema.

---

### 1.7b API traffic as a measurement — both directions

**Requested 2026-08-20, and it is the largest single idea in this document**
— large enough that recording it as an extension of §1.7 understates it.
§1.7 asks what an endpoint *returned* and compares it against the doc block.
This asks what the traffic *cost*, and it applies to two directions that are
usually treated as unrelated:

**Outbound — the project calls somebody else's API, or downloads a file.**
Response size, content type, how long it took, the resulting rate, how many
redirects were followed, whether compression was in play, and whether the
declared `Content-Type` matched what actually arrived.

**Inbound — the project's own endpoints answer a request.** Bytes returned,
status, duration, and **how many attempts it took before the thing
succeeded** — which is the number in this whole idea that nothing else
anywhere reports and that everybody has wanted at least once.

#### Why the two belong in one feature

They are the same measurement pointed in opposite directions, and the
existing seam already separates them the right way: docmap.nvim's
`core/endpoints.lua` knows the routes this project *declares*, and
`deps.lua`'s `requires_external`/`calls_external` know the services it
*reaches for*. One collector, keyed by which side of that line a call sits
on, fills both.

#### What it must not record, decided before anything is built

**Metadata and shapes, never payloads.** A request body carries credentials,
tokens and personal data; a response body carries whatever the service
returned about somebody. Recording sizes, durations, status codes, content
types and *the shape of a JSON response* (its keys and their types, which is
what §1.7 already wants) gives every question below an answer while storing
nothing that would be a disclosure if the file were committed — and this
plugin's captures **are** committed, in `telemetry/<ns>/snapshots/`.

That is not a caveat to add later. It is the difference between a feature
somebody can turn on and one their security review turns off.

#### What it answers that nothing else does

- **Retries to success.** "This endpoint needed 3 attempts in 40% of
  sessions" is a reliability fact no test suite reports, because a test that
  eventually passes reports one pass.
- **Percentiles, not averages.** p50/p95/max per endpoint. An average hides
  precisely the case anybody cares about, which is the same reason the
  Analysis tab ranks rather than aggregates.
- **A size budget.** "This endpoint returned 40 MB across 12 calls" is
  actionable in a way "12 calls" is not.
- **The error taxonomy.** Status classes, plus which errors were transient
  (a later attempt succeeded) and which were terminal. Those are different
  problems and today they look alike.
- **Content-type accuracy.** Declared versus actual, on both sides. Cheap to
  record and surprisingly often wrong.

#### The Quicks that fall out of it

Quicks is the tab that states the tree in sentences, and this data produces
its kind of verdict directly — negatives first, each carrying what was
measured:

- *"3 of your 14 endpoints were never called in any recorded session."*
  (Which is §6.2's finding, now with a denominator.)
- *"Your slowest endpoint is 40× the median."*
- *"1 endpoint needed more than one attempt in most sessions."*
- *"2 endpoints returned a different shape than their `@return` says."*

Each is checkable, each names its blind spot the way every other Quicks
verdict does — "recorded sessions" is not "all traffic", and the sentence has
to say so.

#### Where it is shown

The API area of the generated page and of `docmap-desktop`, beside the
endpoint inventory that is already there. **The static artifact cannot hold
it** — traffic changes between runs, exactly as call counts do — so it
arrives the way telemetry already does: `/api/*` on demand, never baked in.
That constraint is settled, and this feature inherits it rather than
reopening it.

#### Why this is the path to a profiler, not a detour

The reason to write this down as one idea rather than three: **an HTTP call
is just an instrumented call with a size attached.** The collector shape it
needs — count, duration distribution, bytes, outcome, keyed by an identity —
is the same shape a function profiler needs. Building it for HTTP first gives
the harder half (a distribution rather than a counter; an outcome rather than
a hit) a small, well-bounded first consumer, and what comes out is a
benchmark/profiler tool that happened to start with the API panel.

The existing telemetry is a *counter* per function. This is the step from
counting to measuring, and it is the step that changes what this plugin is.

#### It is also where the test harness plugs in

A future test-harness plugin runs the code; this records what the code did
while running. Crossing the two gives **HTTP coverage** — which endpoints a
test run actually exercised — the exact parallel of `fn.tested` for
functions, and a number nobody currently has. Worth naming now so the
collector is not built in a way that assumes a human triggered the traffic.

### 1.8 ~~A live badge in the annotation popup~~ — built 2026-08-20

> **Shipped**, in `docmap.nvim`'s LSP hover rather than in a popup of
> its own — `K` on a function now reads
> `**3** incoming calls · **1** outgoing call · called **412**× in the last 7
> days`. Nearly free, as this entry predicted, and it found two real defects
> on the way that were worth more than the feature:
>
> - **The join matched almost nothing.** `telemetry_join.rows` built its IR
>   key from a telemetry key's last segment (`scan_full`) while the IR names
>   functions as written (`M.scan_full`) — so every exported function in
>   every Lua module came back as "no telemetry data". The *module* half of
>   this exact bug had been found and fixed before; the *function* half
>   survived that fix. `:DocBrowse telemetry`, `doc_usage_summary` and
>   `dead-function`'s telemetry suppression were all affected.
> - **A second repository in one session got no call hierarchy at all.** The
>   client's `reuse_client` predicate matched on name alone, so the second
>   root attached to the first one's client and every request silently
>   resolved against the wrong tree.
>
> One correction to this entry: `(7d)` is not in `Data.functions`, which
> counts all-time. It is derivable from `Data.days`' calendar buckets, which
> is where `Row.calls_recent` now comes from — and the seven-day figure is
> what makes the *cold path* readable, a state the total alone cannot show.


The smallest possible item in this section, listed because it is nearly free
and would be felt daily: docmap.nvim's annotation popup already renders
params, returns, prose and a bounded snippet per function. One more line —
`called 4 812× (7d)` when a namespace has data, absent entirely when it does
not — puts runtime data exactly where a reader is already looking, with no new
mode, no new panel and no new key binding.

The popup is in-editor, so `ECOSYSTEM.md` §7's artifact constraint does not
apply. This is surface 1 in that document's own ranking, at its cheapest.

---

### 1.9 Multi-language telemetry — importing profiles, not instrumenting them

docmap.nvim costs out language backends beyond Lua (JS/TS shipped 2026-08-03; C/Python/Rust/Go planned).
The question this section answers: if that side gains a language, can this
plugin's telemetry follow it? The answer splits the plugin in two,
and only one half survives the question.

**The request runner (`curl`/`graphql`/`multipart`/`parse`/`runner`/
`history`/`env`/`assertions`, ~1 700 lines) already does not care.** It
fires HTTP at whatever is listening. A Go, Rust or Node server behind the
same endpoint is invisible to it. Zero cost, because there was never a
Lua-specific assumption in this half to begin with.

**Telemetry (`telemetry/`, ~5 600 lines) cannot port, on the mechanism
itself, not the amount of work.** `wrap()`/`wrap_loaded()` work by
*replacing function references inside `package.loaded` in the running
Neovim process* — real monkey-patching, "OFF COSTS NOTHING" specifically
because the shipped functions stay the original objects until `start()`
swaps them (`telemetry/init.lua`'s own header). That requires being inside
the instrumented process, tables as namespaces, functions as replaceable
first-class values, and `package.loaded` as the module registry. None of
that exists for a Go binary, a Python process or a Node server this plugin
does not run inside. This is not "harder in another language" the way a
language backend's extractor is — there is no position in those runtimes
for a Neovim plugin to occupy the way it occupies this one.

**But the persisted shape is already language-neutral.** `RA.Telemetry.Data`
(`telemetry/@types/init.lua`) is `functions: table<string, FnStats>`,
`days: table<string, table<string, integer>>`, `modules: table<string,
string>` — a plain `key → call count` store with day-bucketing and a
resolved-module-path map. Nothing in `store.lua`, `report.lua`,
`cost_vs_use.lua`, or the static × runtime join this section's sibling
ideas (§1.1–§1.3) build on reads *how* a `Data` table was produced. They
only read the table.

**The buildable version, if this is ever worth doing: an importer, not an
instrumenter.** Parse an external profiler's own output into
`RA.Telemetry.Data` shape, offline, after the fact — not live, not
in-process:

| Language | Source | Rough cost |
|---|---|---|
| Go | `pprof` (stdlib, already structured) | ~1 day — best-shaped source of the four |
| Python | `cProfile`/`pstats` | ~1 day |
| JS/Node | `--cpu-prof` (`.cpuprofile`, V8/JSON) | 1–2 days |
| C/C++/Rust | `perf script`, `callgrind` | 2–3 days — most of the cost is symbol demangling, not the format |

Plus roughly 1–2 days to put an import entry point behind the same
`registry.lua` the live collectors already go through, so `store.lua`/
`report.lua`/the join do not need to know which path produced a given
`Data` table.

**The real risk is not parsing, it is key alignment**, and this ecosystem
has already been bitten by exactly this shape once:
`core/telemetry_join.lua`'s `M.rows` looked up `ir.nodes[module_id]` with a
dotted module id against a table keyed by file path, silently empty for
every `wrap_loaded()` user, for as long as that feature existed before
being caught (see this repository's own history / docmap.nvim's
paired note). An importer has the same failure mode one level worse:
docmap.nvim's static function names have to line up with whatever
identifier the *foreign* profiler chose to emit (a mangled C++ symbol, a
Python qualified name with or without the module prefix, a V8 function
name that may or may not match the source), with no shared convention
enforcing it the way `package.loaded` keys at least loosely track Lua
module paths today. Worth a real profile from a real project checked
against a real docmap.nvim scan before committing to any of the
four importers above, not assumed to just line up.

**And it is a different product, not a smaller version of this
one.** No live "still counting" statusline, no in-editor start/stop — the
target process runs external to Neovim, under a profiler, and the result
gets imported after the fact. The value (`static × runtime` still joins,
`cost_vs_use` still works, `bench.lua`-style comparisons stay possible) is
real; the workflow that makes it visible is not the one this plugin's own
Lua-in-Neovim telemetry has.

---

## 2. runtime-analysis × mdview.nvim — mdview as more than a renderer

Today mdview is one thing to this plugin: a `report_style`. The plugin ships
four capabilities beyond rendering, and each suggests a different crossing.

---

### 2.1 Theme parity, and who owns the report's look

`:MDView theme` switches the preview theme at runtime across five themes with
light/dark variants. The telemetry report currently inherits whatever the
browser tab already had. Reports rendered from the editor could pass the
editor's own background — a one-argument crossing, and the alternative
(rendering our own HTML) is explicitly rejected in the telemetry README for the
right reason: it would duplicate mdview's themes and immediately drift.

---

### 2.2 ~~`:MDView preview-tab` — the browser-free tier~~ — built 2026-08-20

> **Shipped** as `report_style = "preview-tab"`. It was the cheapest idea in
> this section and it stayed cheap. Three things the build decided that this
> entry did not say:
>
> - **The win is `conceallevel`, not the buffer.** Measured against
>   `mdview.adapter.preview_tab` rather than assumed: it opens the mirror
>   with conceal on, so the markdown parser hides the `**` and the backticks
>   and the report reads as prose. A read-only scratch buffer in a tab is
>   something this repo could have written itself in twenty lines; the
>   conceal is what made depending on another plugin worth it.
> - **The adapter, not `:MDView preview-tab`.** The command toggles the
>   *current* buffer, which makes it unusable for a report style twice over:
>   it would depend on which buffer the reader happened to be in, and
>   getting there means displacing what they were looking at.
> - **`"auto"` was left alone.** Making the cheaper tier the default is a
>   real argument and it lost to a better one: `"auto"` is what every
>   existing configuration already resolves to.
>
> See `lua/runtime-analysis/telemetry/README.md` § *`report_style =
> "preview-tab"`* for the table of what each tier costs.


`preview-tab` renders Markdown **inside Neovim**, no relay, no browser, no
binary download. That is a fifth `report_style` sitting there unused, and it is
strictly better than the `"kit"` float for a long report: a real buffer scrolls,
searches and yanks. It also removes the one wart in the current `"auto"`
resolution — that the first `:RATelemetry open` may pause while mdview
self-installs its relay from GitHub Releases.

Cheapest idea in this section by a wide margin.

---

### 2.3 The request runner's response pane, rendered

A JSON or HTML response body in a plain split is the runner's weakest surface.
Markdown is not the right target for a JSON body — but a
**session log** is: a request/response transcript written as Markdown, watched
by the relay, is a browser tab that updates itself as you send. mdview's
`standalone --watch` already does exactly this for the telemetry report; the
second consumer costs almost nothing because the first one already built the
bridge (`renderers/mdview.lua`).

Where this stops being right: anything interactive. A transcript is a document;
a request *builder* in the browser is §3.2's problem and much more expensive.

---

### 2.4 mdview's relay as the token-gated server, if a browser tier ever happens

`ECOSYSTEM.md` §6 and §9 both land here already: if a browser-side request
runner is ever built, the options are docmap.nvim's
self-contained page or **mdview's relay** — a Go binary that already serves a
web client behind a per-session token with Origin checks, i.e. the exact
security posture `serve.lua` would have to grow from scratch. Recorded here so
the option is not re-derived; genuinely far off, and correctly last in that
document's sequencing.

---

### 2.5 Instrument mdview with mdview's own bridge

Slightly circular and entirely practical: mdview is a plugin with a relay
process, a WebSocket, a WASM renderer and a self-installing binary — the most
moving parts in the ecosystem, so the most worth measuring. The lazy.nvim
adapter already makes this one line of config. The specific question worth
answering: **which of its adapter modules actually run in a normal session**,
against the ones that only exist for one platform or one failure path.

---

### 2.6 Borrow `:MDView diagnose`, do not build a second one

mdview writes a full component-state diagnostics report to a file and opens it.
The housekeeping section wants `:checkhealth runtime-analysis`;
`diagnose` is the same idea one step further — resolved config, live instances,
which namespaces are persistently disabled, where the cache actually is, in a
file that can be attached to an issue. Worth copying the *shape*, not the code.

---

## 3. Three-way — where all of them meet

---

### 3.1 Two browser tiers already exist — decided, 2026-08-04

docmap.nvim emits a self-contained interactive HTML page (no CDN, no
build step). mdview ships a Go relay plus a prebuilt web client. Both are
"Markdown/code → browser" pipelines, built independently, and **nothing
crosses between them** — the one empty seam noted in §0.

The question this document posed but did not answer itself: when
runtime-analysis wanted a real dashboard (shipped), would it (a) steal docmap.nvim's renderer,
(b) ride mdview's relay, or (c) stay in Markdown? Asked directly, decided
**(a)** — but not a literal code dependency on docmap.nvim's own
4,500-line renderer, which is tightly coupled to its own IR: the *design*
(CSS custom properties, visual language) reused in a new, small,
self-contained page written for telemetry's own data. No third pipeline
resulted — `renderers/html.lua` is telemetry's own report renderer, the
same category `report.lua`'s Markdown output and `renderers/mdview.lua`'s
browser bridge already occupy, not a new independent HTML generator
competing with docmap.nvim's or mdview's own.

---

### 3.2 A Runtime tab in the served artifact

`ECOSYSTEM.md` §7 surface 2, unchanged and still correct: a Runtime tab always
present in the artifact (so the page stays byte-identical) that populates from
an endpoint when served, and shows an explicit empty state under `file://`.
Requires the serve tier on docmap.nvim's side and a read endpoint over
telemetry data on this side. Explicitly later than the in-editor mode — the
in-editor version has to prove the join is worth looking at often before the
expensive surface is worth building.

**A concrete candidate for what else the Runtime tab could show, moved
here from docmap.nvim's own personal notes (2026-08-10):**
persistent data a plugin writes at runtime — normally scattered across
`stdpath("data")`/`stdpath("cache")`, opaque without opening the raw
files by hand — surfaced nicely formatted. This is a runtime question,
not a static one (`ECOSYSTEM.md`'s own split), so it belongs here rather
than in docmap.nvim's own backlog; a first cut could ride
`runtime-analysis.telemetry`'s existing `stdpath("cache")` namespace
convention (`store.lua`) as the obvious starting example, generalizing
outward to other plugins' own data once the shape of "nicely formatted
persistent data" is clearer from that one real case. Even once built
here, a dedicated panel in the Runtime tab above (rather than only
`:RATelemetry`'s own surfaces) stays a reasonable, separate follow-up.

---

### 3.3 One `ECOSYSTEM.md`, four repositories reading it

A soft, real problem visible while writing this document: the architecture doc
lives in docmap.nvim, the bridge design lives in **lib.nvim**, and this
plugin's README links to both. Two consequences already observable:

- `lua/runtime-analysis/telemetry/README.md` linked the
  telemetry-documentation bridge note as a path in *this* repository. The file did not move with telemetry; it is still in
  lib.nvim, correctly so (it describes the *consumer* of telemetry's data, not
  the collection). Found dead while writing this document and fixed in the same
  commit — but it was dead from the moment telemetry moved, and nothing would
  ever have reported it.
- `ECOSYSTEM.md`'s step numbering already carries one correction note (its
  "Mode 7" is Mode 8 in the real `MODES` array, which has seven entries today:
  `structure, deps, calls, types, history, trail, endpoints` — verified).

Neither is a feature. Both argue for the same small thing: cross-repository
links checked by CI, in the one ecosystem that ships a plugin whose entire
purpose is detecting where documentation and code stop agreeing. Turning
`doc-references-missing` on the docs *of its own siblings* is the most
on-thesis housekeeping idea available.

---

### 3.4 ~~A shared project key~~ — decided 2026-08-20, and the decision is `lib.nvim.fs.project_key`

> **Decided, and the first divergence closed.** There was never a real
> competition: this entry already named `lib.nvim.fs.project_key`, it lives
> in the dependency all three share, and request history keys on it today.
> What was missing was the sentence and one plugin actually agreeing.
>
> `docmap.nvim` now normalises `opts.root` through
> `lib.nvim.fs.normkey` — `project_key`'s own normalisation — instead of an
> inline forward-slash-and-trim (engine commit on 2026-08-20). Its registry
> keys live handles on the same function, so the plugin also agrees with
> *itself*.
>
> **The divergence was measured, not suspected.** With an explicitly passed
> root — every headless run, every CI job, every project `docmap-desktop`
> hands over — `e:/repo` and `E:/repo` were two different repositories: two
> registry entries, two scans, two watchers, and nothing joinable against a
> sibling plugin keyed the other way.
>
> **Two things checked before changing it**, because a key change is the
> expensive kind: no absolute path is serialized into `module_map.json`
> (`ir.root` is the *repository-relative* source directory), so no committed
> artifact anywhere goes stale; and `normkey` degrades correctly under
> `standalone/vim_shim.lua`, which has no `fs_realpath` — exercised against
> the shim's actual `uv` surface rather than argued about, which is how the
> one real gap turned up: `normkey` does not trim a trailing separator, and
> under Neovim `fs_realpath` had been hiding that.
>
> Still open, and cheap now rather than expensive later: telemetry
> namespaces are *plugin names*, not project keys, and mdview scopes a
> session by `cwd`. Both are deliberate today; neither has to change until
> something wants the combined per-project view this entry was protecting.


Request history wants per-project scoping. docmap.nvim
scopes an artifact per repository. mdview scopes a session per `cwd`. lib.nvim
already has `fs.project_key` and a `store/project` module. If history, telemetry
namespaces and docmap.nvim's artifact all resolved "which project is
this" the same way, a per-project *combined* view becomes possible later at
zero cost. If they do not, it never does. **The cheapest decision in this
document to make early and the most expensive to retrofit.**

---

## 4. runtime-analysis × lib.nvim — the floor

Not a feature seam so much as a discipline one, but two items are real.

---

### 4.1 ~~`proc_trace` and `:RAInspect` are the same technique twice~~ — decided 2026-08-20: **no shared registry**

> **The proposal was a shared wrapper-registry convention in `lib.nvim`** — an
> identifiable marker on every installed wrapper — so provenance could answer
> for all three instances of this technique instead of one. Decided against,
> and the reasons are recorded because they are what would have to stop being
> true for it to be worth revisiting.
>
> **There is one consumer, and §4.2 next door is explicit that pushing work
> down waits for a second.** `proc_trace` never asks who wrapped anything; it
> wraps and restores. It would be a *producer* of registry entries, and
> `runtime-analysis.provenance` would still be the only thing reading them.
>
> **The case that would justify it is the one a convention cannot reach.**
> The genuinely hard question is a third-party plugin monkey-patching
> `vim.notify` — and a convention in `lib.nvim` does not reach a plugin that
> has never heard of `lib.nvim`. The registry would have made the two
> wrappers this ecosystem already controls exact, and left the hard case
> exactly where it is.
>
> **And those two did not need it.** The telemetry registry already answers
> precisely. `proc_trace` already publishes `is_active()` and wraps four
> *known* paths — so `:RA provenance vim.fn.system` now names it exactly,
> with no new convention, no change in `lib.nvim`, and about thirty lines
> here. That is the whole gap §4.1 was pointing at, closed from the consumer
> side where the knowledge belongs.
>
> One thing the build corrected on the way: the report's closing caveat said
> "this only knows about this plugin's own wraps", which stopped being true
> the moment a second exact source existed — a reader shown *wrapped by
> proc_trace* would have been contradicted by the very next line. It now
> appears only when nothing answered exactly.
>
> **What would reopen this:** a second consumer of "who wrapped this" — a
> health check, or the desktop app asking across a session — or a wrapper in
> this ecosystem that is neither of the two above and cannot publish its own
> state.


`lib.nvim.system.proc_trace` wraps `vim.fn.system`; telemetry's registry wraps
arbitrary table fields; `runtime-analysis.provenance` (
shipped) answers "who wrapped this function" — but only exactly for its own
telemetry wraps; anything else (`proc_trace`, any third-party monkey-patch)
falls back to a `debug.getinfo` source-location guess, stated as best-effort
in its own doc-comment rather than pretended otherwise. Three instances of
one pattern, in two repositories, and only one of them keeps a record of
what it did. A shared, minimal **wrapper registry convention** — an
identifiable marker on an installed wrapper — would make provenance answerable
for all three instead of one. Small, and it has to be lib.nvim's, because the
alternative is this plugin knowing about a module in a library it depends on.

---

### 4.2 Push work down only when a second consumer exists

The counter-pressure worth writing down, since §4.1 invites the opposite:
`net.curl` gained `fetch_raw` because this plugin needed a status code and
headers, and that was correct — it is a generic gap in a generic module.
Request *history*, environments and `###` splitting are not: they are this
plugin's semantics, and pushing them into lib.nvim would repeat the mistake
`ECOSYSTEM.md` §4 argues telemetry-in-lib.nvim was. **Rule: a helper moves down
when a second consumer exists, not when it might.**

---

## 5. The rest of the ecosystem

Named for completeness, ranked low.

- **markdown.nvim** — mdview's documented companion: because it transforms
  buffer *text*, its output shows up in any preview for free. Nothing for this
  plugin to build; the crossing already works and needs no code.
- **A `:checkhealth` that knows about siblings** — each plugin's health check
  currently reports its own state. Reporting *which siblings are present and at
  what version* would make the soft-dependency graph visible from inside the
  editor. Genuinely small; genuinely useful the first time a `gs` binding
  silently does nothing.
- **Editor/session analytics** has no cross-plugin
  dimension worth adding here, and deliberately so: it records what the
  *person* did rather than what the *code* did, and widening its reach is the
  wrong direction for the one feature in this ecosystem that needs narrowing.

---

## 6. If only five things are ever built from this document

Ranked by *value per unit of work*, not by ambition:

1. **§2.2 `preview-tab` as a report style.** Hours, not days. Removes the
   binary-download pause from the default path.
2. **§1.8 the live call-count badge in the annotation popup.** One line of
   render, in the place a reader already looks.
3. ~~**§1.1 churn × call count.**~~ — **built 2026-08-20.** The rating held:
   no new collection on either side, and it separates "refactor this" from
   "delete this", which nothing did before.
4. ~~**§1.2 auto-coverage × telemetry.**~~ — **built 2026-08-20**, same day and
   for the same reason. Both of these were cheap because the join layer they
   needed (`telemetry_join.lua`) had already been paid for by §1.5 and the
   Telemetry browse mode.
5. **§3.4 the shared project key.** Not a feature at all — a decision, cheap
   now and expensive at every later point.

Note what is *absent* from that list: everything requiring a browser tier,
everything requiring `debug.getinfo` on the hot path, and everything requiring
docmap.nvim's committed artifact to change. Those are the three
expensive directions, and none of the five touches any of them.

---

## 7. Deliberately not

| Idea | Why not | Revisit if |
|---|---|---|
| **docmap.nvim hard-depending on this plugin** | `ECOSYSTEM.md` §7 states the rule and the ecosystem already applies it in four places (`progress`→fidget, `telemetry`→mdview, `check.lua`→lua-language-server, `gs`→runtime-analysis). A static analyzer that will not run without a runtime plugin has lost the property that makes it useful in CI | Never |
| **mdview.nvim depending on either analysis plugin** | mdview is presentation and knows nothing about Lua semantics. Every crossing in §2 runs in this direction only, and that asymmetry is what keeps mdview usable by people who have neither of the others | Never |
| **Runtime data in the committed artifact** | Breaks the byte-comparison gate at generation time; personal, high-churn usage data at commit time. §1.5 has the full rule, `ECOSYSTEM.md` §7 has the argument | Never |
| **A third browser pipeline** | Two already exist and neither is finished being used. §3.1 is the decision to make first | A decision from §3.1 says so explicitly |
| **Runtime evidence upgrading a check's severity** | A warning that appears on one developer's machine and not another's is worse than no warning (§1.5) | Never |
| **Sharing telemetry across machines to fix "cold on this machine ≠ unused"** | The correct fix is accurate wording in the render, not an aggregation service. The "telemetry that leaves the machine" row already answers this and this document does not reopen it | Never |

---

## Epistemic note

House convention: state what was verified and what was assumed.

**Verified against real source while writing this (2026-08-03):**

- `MODES` in `documentation/editor/browse/init.lua:61` has **seven** entries;
  a telemetry mode would be the eighth.
- `core/churn.lua` and `core/coverage.lua` exist and document the exact
  weaknesses §1.1 and §1.2 propose crossing away.
- `core/endpoints.lua` records whether a route's handler carries a doc block.
- `lib.nvim.net.curl` exposes a non-blocking `fetch_raw` alongside the
  `fetch_raw_blocking` this plugin uses today.
- mdview ships `standalone` (relay `--watch`), `theme`, `preview-tab`,
  `weblogs` and `diagnose` as documented commands.
- `telemetry-documentation-bridge.md` is in **lib.nvim**, not this repository —
  so the relative link in `telemetry/README.md` was dead (§3.3, fixed in the
  commit that added this file).

**Assumed, not verified:** every claim about the *cost* of an idea above. No
prototype was written for any of them, and this ecosystem has already been
burned once by exactly that gap — `core/plugins.lua` passed nine hand-written
fixtures and then produced 235 false positives against one real config. Treat
every "cheap" here as a hypothesis to test against a real tree, not a result.

---

