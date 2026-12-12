# Veil and Lean for the Quint models: spike notes (2026-12-12)

Status: facts gathered, nothing built. Decision pending the gate profile
(`open-tasks.md`, "Quint backends study"). Downloads approved by the user on
2026-12-12 for the sources below.

## What the gate does today

`veridian-spec-check` runs `quint run` (random simulator, `VERIDIAN_QUINT_RUNS`,
default 20000 runs of up to 60 steps, per property) and `quint test`; it does not
call `quint verify`, so neither Apalache nor Veil is in the loop. A proof of a
property makes the simulation of that property redundant; it does not replace
trace generation (ITF replay into Elixir), the negative controls and mutants
(each would become a `verify` that must find a counterexample), or the `run`
scenarios (Quint `run` definitions are not translated to Lean).

## Gate profile (2026-12-12, `veridian-spec-check`, nice 10, one run)

Wall time 1083 s (18 min). Timing is recorded per call when `VERIDIAN_GATE_TIMING`
names a file (see `spec-check.nix`). 106 timed calls, 880 s:

- `quint run` (random simulation): 92 calls, **840 s, 78% of the wall time**;
- `quint test` (scenarios): 14 calls, 40 s;
- the remaining ~200 s is Allium, typechecking, the ordinal lint, tag and trace checks.

By model: `host_supply` 360 s, `bundled_dispatch` 147 s, `shared_inputs` 75 s,
`calc_graph_instances` 64 s, `dispatch_calc_store` 54 s, then 26 s or less each. The
longest single calls (41 to 61 s) are `shared_inputs` safety and mutant controls of
`host_supply` and `bundled_dispatch`: a negative control that must find a
violation spends the whole run budget when the violation is rare.

Reading: the cost is the simulator, so a backend swap would not reduce it by
itself. Cheaper levers first: a smaller `--max-samples` or a fixed seed for negative
controls (they stop at the first violation, so a seed that finds it early costs
seconds), a fast tier before commits, a content-hash cache. A proof (Veil) removes
the invariant simulation of the properties it covers.

## What the Quint post says (quint.sh/posts/quint-and-lean, 2026-11-27)

- Quint is embedded in Lean through Veil (no transpilation): a Lean file says
  `quint_module "spec.qnt"`; `quint verify spec.qnt --backend veil` is opt-in,
  "early", and being considered as the default backend of `quint verify`.
- Models are read as they are: no rewrite. The SMT encoding "doesn't cover all of
  Quint yet": no sets of sets or maps, no maps keyed by sums with payloads, no
  general list folds; Apalache's encoding covers more.
- `quint verify --backend veil` installs Lean, Veil and the library on first use
  through `elan` (needs git, curl, npm, unzip on PATH and a network). Inside Nix
  the library has to be built by us.

## Versions

- Lean: nixpkgs (locked `93a9ed0a`, and current `nixpkgs-unstable`) has
  **4.35.0**, which is what `languages.lean4.enable = true` gives. Veil tag
  `v4.35.0` pins `leanprover/lean4:v4.35.0`; Quint's `lean/lean-toolchain` is
  also `v4.35.0`. No custom Lean build is needed.
- Quint: nixpkgs has **0.33.1**. The Lean library reads Quint's JSON IR
  (`quint compile --target json`) from Quint `main`; a compatible Quint may have to
  be built from the pinned source below.
- Veil: Quint's `lean/lakefile.lean` pins Veil at commit `57447722e7f2…` (not a
  tag), and its `lake-manifest.json` pins the same revisions as Veil `v4.35.0`
  for the 11 dependencies below.

## Sources to pin (Nix SRI hashes from `nix flake prefetch`; to be confirmed against `fetchgit`)

| Name | URL | Revision | Hash |
|---|---|---|---|
| quint | github.com/quint-co/quint | `18a709556058137f54f94033e0580757aa9138a8` | `sha256-04cKz9q86de6jf8pyUdyaJVk4DxO0eZuYYpZRcB7DSY=` |
| veil | github.com/verse-lab/veil | `57447722e7f25f06c75cff8735d10d41697afc14` | `sha256-quBPWeyMDqDTzAYw5/TX2sAd78+8nON2ktC94PHSLn0=` |
| proofwidgets | leanprover-community/ProofWidgets4 | `df72b022e558978a1c50264cfc4d7fec86fa8e04` | `sha256-gh6xMZ/JmTmg4ARfWRaEY7QbJ//a7YZ1AN0D/AT3dUM=` |
| aesop | leanprover-community/aesop | `4a174c490d8707121c4a9290800489f105d85e07` | `sha256-ZKoq/n59JAt7TJgb4yVFsiMdIvqTlGuuz/TnU95NMdA=` |
| batteries | leanprover-community/batteries | `66e469188fe07963e5cf666c7d4433f45b8131c5` | `sha256-NwqmoIl8Ph79liBor3ZaIgJYtA4tXZI0KWMLsd433UE=` |
| lentil | verse-lab/Lentil | `1ddf1fc16138371cae6687db2698770533c4058a` | `sha256-tm1PiZZcdoyR52YEUPblryHz/2h5uKETmVxYfSewBeU=` |
| Lasso | verse-lab/Lasso | `342cf40c1934ada5a6eec3a0163a8a16fe0ac7d6` | `sha256-QIBV1NVR2j3RVfsHWSU38Qgs+4QRfjZ1/XnGYpACdE4=` |
| VerifiedHAMT | verse-lab/VerifiedHAMT | `244601f8deb02c0d6d8f855bebc4bbe368ad0c98` | `sha256-s8Jwik4oAEaDLkIao4KEdKP/YC5pBdWG4Pc9o0oZ70E=` |
| Loom | verse-lab/loom | `f0ea9100bec2e48afad7193053d6a89db3d57335` | `sha256-74zdjPgAbGN7jy/NqI93PH/cHgmr7PdCENaPghvVYBo=` |
| smt (lean-smt) | verse-lab/lean-smt | `293dab6cf91febf02d952a37b8268ea9953bb07c` | `sha256-gA7AriELeBCBFJ0e1p4efizBBtYaPFSu1re88MHbgCo=` |
| Qq | leanprover-community/quote4 | `dce0ad79c486cb1fb504af04f953c3466b0c6db8` | `sha256-mcSBP2pqVRdoPc2fVN45xxw7e13L5tuRf+v0j01Co8I=` |
| cvc5 (lean-cvc5) | abdoo8080/lean-cvc5 | `d19a134c237ec7f0cb86c2027062eedeb577a9a9` | `sha256-iFiU2BOVIY3O+jBiRz+UOecxIo47wbU1Sxf9UOBtes0=` |
| auto (lean-auto) | leanprover-community/lean-auto | `30f46ddb9a68d6878f5a1337eb2565ba4e70126b` | `sha256-EgC4P3jtxy2F+0yW6Kwn3ail7PcQgjpKPSq8TsTDgdA=` |

## Pilot result (2026-12-12): `shared_inputs`, instance `inputs`, property `safety`

`veridian-lean-build` (Lake, 1293 jobs) took 1293 s; Quint's `make -C lean test` 224 s
(passes, including its two-phase-commit proof). `quint verify models/calculation/
shared_inputs.qnt --main=inputs --invariant=safety --backend veil`: the model was
translated unchanged; Veil explored 87,657 states, no violation. First run 475 s
(the checker is compiled at the first check of a spec; Quint also set up its own
workspace under `~/.quint/veil`, about 12 minutes, once); second run **13.4 s**
(76 s wall with start-up). The simulator needs 61 s for the same property and covers
only random runs. Cost model: recompile (about 8 minutes) whenever the spec text
changes, then seconds per check. The 13.4 s needs confirming on a second model
(`host_supply`, 360 s in the simulator, is the worthwhile target).

## Survey of the models (2026-12-12): one of five usable as is

`quint verify --backend veil` on the main safety invariant of five models:

| Model (instance, property) | Result |
|---|---|
| `shared_inputs` (`inputs`, `safety`) | translated; 87,657 states, no violation; 13 s once compiled |
| `host_supply` (`host_supply`, `safety`) | refused: "assignments that read each other through a definition that reads [tix] (the variable is now `workItems`) is not supported" |
| `bundled_dispatch` (`dispatch`, `safety`) | refused: same message, for `calcNodeSt` |
| `calc_graph_instances` (`calc_graph_fixed`, `safety`) | translated, but the exhaustive search ran 29 min at 7 of 8 cores and 9.8 GB without finishing; stopped by hand. The instance is too large for an exhaustive search; a smaller instance would be needed |
| `pnl_explain` (`pnl_explain`, `safety`) | Lean elaboration error ("Function expected at", "overloaded, errors"); not investigated |

Reading: the restriction on assignments that read other state through a helper
definition is how most of our protocol models are written (an action computes the
next value of one variable from definitions that read others), so the largest simulation
costs (`host_supply` 360 s, `bundled_dispatch` 147 s) cannot be proven without
restructuring those models, which would also change what the Allium specs and the
ITF traces describe. Exhaustive search needs small instances and is memory hungry.
So Veil is a targeted addition for models that fit (small, with plain assignments),
not a replacement for the simulator. The cheaper levers on the simulator come first.

## Plan (changed 2026-12-12: follow Quint's own flake, do not repackage)

Quint's `flake.nix` has no package output, only dev shells; `devShells.lean` is the
supported route: nixpkgs `elan` (patches toolchains to run on NixOS), `libcxxClang`,
node 20, make, git, curl, unzip; Lake fetches Veil, its dependencies and cvc5's
release archive on first use, and `make -C lean build|test` builds the `quint` CLI it
needs from the same checkout. So `nix/veil.nix` is a devenv module (scripts
`veridian-lean-build`, `veridian-lean-shell`) over a `quint-src` input pinned in
`devenv.yaml`; no `quint.nix`, no pure-Nix Lake build. The table above stays as
the record of what Lake will fetch (pins come from Quint's `lake-manifest.json`).

1. `veridian-lean-build` (done when it builds `Quint` and `make -C lean test` passes).
2. A pilot: `quint verify --backend veil` on one small model, compared with the
   simulator on the same property and with the time of the current gate.
4. Decide which properties are proven (skip their simulation), keeping trace
   generation, controls and `run` scenarios on the simulator.

Open: whether `fetchgit` yields the same hash as the flake prefetch; Quint's
`veilDir` workspace layout; whether Quint accepts a pre-built Lean workspace.

## Mix plan (user, 2026-12-12): Veil where it translates and is fast, simulator otherwise

Second survey (`quint verify --backend veil`, safety): `release_impact` 3,145 states, no
violation (381 s first run); `scenario_register` 14,553 states, no violation (54 s);
`release_gate`, `ephemeral_tier`, `calc_store_fence` stopped at the 20-minute cap.
Mutants of `shared_inputs` (`inputs_mutant_no_stages`, `inputs_mutant_no_cache`):
counterexample found in 46 s each (exit 1), so Veil also serves the negative controls.
Veil set (candidates for a gate stage): `shared_inputs`, `release_impact`,
`scenario_register`. Simulator set: all others, plus trace generation and `run`/`test`
scenarios. Next: a `veil_hold` / `veil_fail` pair in `spec-check.nix` for the Veil set,
opt-in by `VERIDIAN_VEIL=1` (first compile per changed spec is minutes), simulator
skipped for the properties Veil covers only when that flag is on.

## Gate with `VERIDIAN_VEIL=1` (2026-12-13): correct, but slower

`spec-check.nix` routes the properties of `shared_inputs`, `release_impact` and
`scenario_register` (no extra quint flags) to `quint verify --backend veil` when
`VERIDIAN_VEIL=1`; any failure to give a verdict fails the gate (no fallback).
Both runs passed. First run 2778 s (20 Veil calls 1551 s, compiles included);
second run 2188 s (20 Veil calls 1281 s, about 64 s each; the rest 740 s of
simulation). Baseline without the flag: 1083 s. So the flag costs about 1100 s more:
the 13 s figure holds for a repeated identical check only; each mutant instance
and property is a separate call with its own start-up and compile. Decision: the
flag stays opt-in and off by default. Use it for exhaustive evidence on those three
models before a release, not for speed. A speed gain would need one Veil call per
model checking several properties, or a cache of compiled checkers; not built.

## Simulator levers (2026-12-13)

A quick first pass of 1000 runs for negative controls did not help (1078 s wall): the
slow controls need a rare violation, so the quick pass finds nothing and the full
budget still runs. Reverted. What worked: a seed that finds the violation early.
Seeds 1 to 6 were tried for the three slowest controls (3000 runs each) and the
fastest that found the violation pinned: `host_supply_mutant_restart_keeps_assign`
`noWorkItemOnDeadId` seed 4 (3.6 s instead of 57 s), `host_supply_mutant_accept_gone_heartbeat`
`oldRunNeverServes` seed 4 (12 s instead of 55 s), `dispatch_mutant_no_reap`
`noOrphanedReport` seed 6 (3.4 s instead of 34 s). Gate wall time **1083 s to 751 s**
(simulation 840 s to 594 s), all checks passing. A pinned seed is tied to the model
text: when a control stops finding its violation, search seeds again (the gate then
fails with UNEXPECTED, never silently). Left: the properties that must hold
(`host_supply` safety 40 to 50 s, `bundled_dispatch` safety 41 s, `shared_inputs`
safety 54 s) cannot be shortened by a seed; a content-hash cache of passed checks is
the remaining lever.

## Cache of passed checks (2026-12-13)

`VERIDIAN_CHECK_CACHE=<directory>` (opt-in, off by default) makes `veridian-spec-check`
skip a `must_hold`, `must_fail`, `must_pass_tests` or `must_fail_test` that already
passed. Key: hash of the check (kind, model, instance, property, flags), the run
budget, the Veil switch, the Quint version, and the text of the group .qnt files
plus `models/entities.qnt` (imports reach only those). Only passes are stored. Not
in the key: the gate own logic and tools other than Quint; clear the directory
after changing either. Measured: first run 880 s (fills the cache); second run with
nothing changed **50 s** (126 checks cached); after a comment added to one `risk`
model **93 s** (112 cached; the 14 checks of that group rerun, the negative control
that a change invalidates). The remaining time is Allium, typechecking and the
lints, which are not cached.
