# Installing the Quint tools without Nix

**The supported environment is Nix.** Quint comes from `devenv.nix` (through
`spec-check.nix`), and the checks run inside the devenv shell:

    devenv shell -- veridian-spec-check

The steps below are for reading or experimenting with the models on a machine
without Nix. They are manual, are not tested by the project, and do not
reproduce the check environment (the Allium CLI, for one, is not covered).

They assume Linux, with `curl`, `sha256sum` and `git`, and install under
`$HOME/.local`.

## Quint

Use version 0.33.1, the one the Nix environment had when this was written
(`quint --version` inside the devenv shell shows the current one). Do not use
`cargo install`: the `quint` and `choreo` crates on crates.io are unrelated
projects (checked 2026-11-17).

1. Download the release binary. On ARM, replace `amd64` with `arm64`.

       curl -fsSL -o quint https://github.com/informalsystems/quint/releases/download/v0.33.1/quint-linux-amd64

2. Check it. For `quint-linux-amd64` 0.33.1 the command must print `quint: OK`.

       echo "acd153075b7edc6fc8f889930c5ff3ebdf94ada381a45a26a2d41b18b9f10db7  quint" | sha256sum -c

   For ARM or another version, compare `sha256sum quint` with the digest on the
   GitHub release page.

3. Install it, and make sure `$HOME/.local/bin` is on your `PATH`.

       install -D -m 0755 quint "$HOME/.local/bin/quint"
       quint --version

`quint run`, `quint test` and `quint typecheck` need nothing else.
`quint verify` also needs a JDK (17 or later); it downloads Apalache itself into
`$QUINT_HOME` (default `~/.quint`) without checking a hash. The Nix environment
packages Apalache 0.63.0 (`nix/apalache.nix`, D-125); this manual route does not
use that package. Which Apalache `quint verify` picks inside the devenv shell is
not checked. See `models/README.md`.

## Choreo (optional)

[Choreo](https://github.com/informalsystems/choreo) is a set of Quint source
files. No model in this repository uses it.

    git clone https://github.com/informalsystems/choreo "$HOME/.local/share/choreo"
    git -C "$HOME/.local/share/choreo" checkout 000cf4eed315187dc6f216a148781cff7dde6521

Quint does not load an absolute import path, so copy `choreo.qnt`,
`template.qnt` and `spells/` next to your model, then:

    import choreo(processes = NODES) as choreo from "./choreo"

## quint-connect (optional)

`quint-connect` is a Rust library for replaying traces, not a program. Add it to
the Rust project that needs it; `quint` must be on `PATH` when its tests run.

    [dev-dependencies]
    quint-connect = "0.1"

## Entity generator (spike, not in the gate)

**Status: spike.** This is the generator of D-127
(`docs/design/structure-and-behaviour-single-sourcing.md`). `veridian-spec-check`
does not run it, and nothing checks that its output is current. It needs
`elixir`, `allium` and `quint` (0.33.1) on `PATH`.

Purpose: print the Quint type module of one Allium spec's entities, their fields,
relationships and inline enums (types only, no behaviour). A mapping file says,
for each entity and field, whether it is kept (with its Quint type) or dropped
(with a reason).

Files:

- `tools/entity_gen/entity_gen.exs`: the generator.
- `tools/entity_gen/mappings/02-calculation-graph.json`: the mapping for spec 02.
- `tools/test/entity_gen_test.exs` and `tools/test/fixtures/entity_gen/`: the tests
  and their small spec and mapping.
- `models/generated/calculation_graph_types.qnt`: the output for spec 02, written
  by the last test case (see below).

Command (from the script header; run from the repository root):

    elixir tools/entity_gen/entity_gen.exs --spec SPEC.allium --mapping MAP.json [--out FILE.qnt] [--allium CMD]

Without `--out` the Quint text goes to stdout. A one-line summary goes to stderr
(`entities: N projected, M excluded; fields: ...; enums: ...`). `--allium` names
the Allium CLI (default `allium`); the generator runs `allium model SPEC` and
reads its JSON.

Tests (from the test file header; run from the repository root):

    elixir tools/test/entity_gen_test.exs

The tests set `ENTITY_GEN_LIB=1`, which loads the module without running the
script. The last case runs the script on spec 02 with `--out
models/generated/calculation_graph_types.qnt`, so running the tests rewrites that
file on every run, and it then typechecks it with `quint typecheck` together with
`models/entities.qnt`.

Exit codes (from the script):

- 0: the text was generated.
- 1: refused. Each message is printed to stderr as `entity_gen: <message>`. Causes
  include a mapping that does not match the spec, an `allium` not on `PATH`, and a
  failed `allium model`. An unwritable `--out` raises an Elixir error instead.
- 2: usage error (`--spec` or `--mapping` missing).

The mapping file (JSON; shape from the fixture and the spec 02 mapping; this
excerpt omits the other spec 02 entities, which a real mapping must list):

    {
      "module": "calculation_graph_types",
      "import": "../entities",
      "entities": {
        "CalculationNode": {
          "quint": "CalculationNode",
          "fields": {
            "attempts": {"keep": "int"},
            "payload": {"drop": "payload retention is not modelled"}
          }
        }
      },
      "entities_not_projected": {"ModelVersion": "reason"},
      "enums": {
        "NodeStatus": {
          "from": "CalculationNode.status",
          "variants": {"pending": "Pending"},
          "added": {"NoCalcNode": "none: no calculation node (named negative constant)"}
        }
      }
    }

- `module` is the Quint module name; `import` is optional and adds
  `import entities.* from "<import>"`.
- Every spec entity must be listed under `entities` or `entities_not_projected`
  (with a reason). Every field of a projected entity must be kept or dropped, and
  each drop needs a non-empty reason.
- `keep` gives the Quint type text, copied into the output as written. An enum
  field keeps the enum name declared under `enums`.
- `enums[...].from` names the spec field (`Entity.field`) whose inline values
  are the enum. `variants` maps each spec value to a Quint constructor; `added`
  lists constructors the spec does not have, each with a reason.
- The generator refuses names the spec does not declare, a missing or empty
  reason, an enum value without a variant, an enum kept by no projected field,
  and a constructor used by two enums.

Limits:

- It reads entities, their fields and relationships, and inline enums only. Derived
  values are ignored, and other Allium constructs are not read.
- One spec per run.
- Quint type strings from `keep` are copied, not checked against the Allium field
  types. Id types (bounded ints in the design) are chosen by hand in the mapping.
  Only the tests' `quint typecheck` checks the output, and it covers the fixture and
  spec 02 only.
- Output is types only: no behaviour and no traces. The gate checks that the generated file is fresh (`models/generated_check.sh`); no model imports the types yet.

## Contract check (S2 spike)

`tools/contract_check/contract_check.exs` checks that every status change a Quint model
makes is allowed by the Allium transition graphs (`transitions status { ... }`) of a
spec: ladder step 2 of D-127, plan `docs/design/contract-compiler-spikes.md` section 2.
Spike code: the gate checks only that the generated files are fresh (`models/generated_check.sh`); the checks themselves are run by hand. Run from the repository root, at `nice -n 10`:

    elixir tools/contract_check/contract_check.exs generate --mapping tools/contract_check/mappings/calc_graph.json
    elixir tools/contract_check/contract_check.exs simulate --mapping tools/contract_check/mappings/calc_store_fence.json --runs 2000 --steps 60
    elixir tools/contract_check/contract_check.exs coverage --mapping tools/contract_check/mappings/calc_graph.json --mapping tools/contract_check/mappings/calc_store_fence.json --runs 20000 --steps 60
    elixir tools/contract_check/contract_check.exs itf --mapping tools/contract_check/mappings/calc_store_fence.json control_plane/test/fixtures/traces/calc_store_fence/*.itf.json
    elixir tools/test/contract_check_test.exs

- `generate` writes the observer module named in the mapping (`models/generated/*_transitions.qnt`,
  marked GENERATED). It imports the model instance unchanged, adds the ghosts `observed` and
  `prev<Var>`, the actions `obsInit` and `obsStep`, and the vals `transitionsAllowed`,
  `terminalStays`, and `reached_<Entity>_<from>_<to>` and `notReached_<Entity>_<from>_<to>` per edge.
- `simulate` runs `quint run --init obsInit --step obsStep --invariants transitionsAllowed
  terminalStays --witnesses reached_... --mbt`. On a violation it reads the counterexample
  (ITF) and names the entity, the edge and the action.
- `coverage` simulates every mapping and fails on an edge that no model reaches unless a
  mapping declares it under `edges_not_reached` with a reason.
- `itf` gives the same verdict on ITF traces outside Quint (action from `mbt::actionTaken`).
- Exit codes: 0 conforms; 1 rejected or refused (`contract_check: <message>` on stderr); 2 usage.

Mapping (one per model, paths relative to `--root`): `spec`, `model`, `instance` (the file and
module whose imports the observer copies), `observer` (`module`, `out`), `statuses` (per
transition graph `Entity.field`: `var`, `var_type`, `variant_type`, `variants` from spec value to
Quint variant, `none` per "none" variant with `creation` statuses and a `reason`),
`graphs_not_observed` (graph to reason), `edges_not_reached` (`"Entity.field: from -> to"` to
reason). A graph, spec value or Quint variant the mapping does not name is refused (no silent
drop). The mapping is trusted: a consistent swap of two statuses with the same incoming edges
passes every check (test NC-S2-4c).

Limits: simulation and committed traces only, nothing exhaustive; rare edges need large runs
(`open -> fulfilled` of calc_graph was first reached after about 19600 runs); Quint variants are
read from the model text by a regular expression, not from the Quint IR; only `init` and `step`
are wrapped; the initial state is not checked against the creation statuses.

Layout (S2, S4, S3a): the command scripts `contract_check.exs`, `invariants.exs` and
`contracts.exs` are thin CLIs over a library in `tools/contract_check/lib/`, one responsibility per
file, loaded in dependency order by `lib/load.exs` (paths relative to the file, so any working
directory or a copy of the tree works). Shared: `text.ex`, `inputs.ex` (JSON, `allium model`),
`instance_imports.ex`, `quint_run.ex`. Per spike: `transitions/` (S2: mapping, observer,
trace_check, simulation), `invariants/` (S4: loader and symbol table, compiler, emitter
(simplifier and Quint text), dispositions, observer, check), `contracts/` (S3a: model_source,
bindings, loader, states, ensures, compiler, report, observer, check, replay). The modules
`ContractCheck`, `ContractCheck.Invariants` and `ContractCheck.Contracts` (`lib/contract_check.ex`,
`lib/invariants.ex`, `lib/contracts.ex`) are the public API the tests and the other scripts call.
`contracts_elixir.exs` (S3b) is still a single script.

## Contract check (S4 spike)

`tools/contract_check/invariants.exs` compiles the Allium invariants of a spec into Quint `val`s
and checks them on a model: ladder step 4 of D-127, plan `docs/design/contract-compiler-spikes.md`
section 4. It extends the S2 library (same mapping conventions, same loaders; see Layout above). Spike code:
Spike code: the gate checks only that the generated files are fresh (`models/generated_check.sh`); the checks themselves are run by hand. Run from the repository root, at `nice -n 10`:

    elixir tools/contract_check/invariants.exs compile  --mapping tools/contract_check/mappings/calc_graph_invariants.json
    elixir tools/contract_check/invariants.exs generate --mapping tools/contract_check/mappings/calc_graph_invariants.json
    elixir tools/contract_check/invariants.exs check    --mapping tools/contract_check/mappings/calc_graph_invariants.json --runs 2000 --steps 60
    elixir tools/test/contract_check_s4_test.exs

- Front end: `allium parse` of the spec, its `use` aliases, `allium model` of each used file. A
  lowercase cross-spec call (`disp/work_queue_has_room()`), which `allium parse` returns as a
  division of the alias by a call, is rewritten into a qualified call (a black box).
- Fragment: `for` (with `where`), `.all`/`.any` with a lambda, `and`, `or`, `implies`, `not`,
  comparisons, `in`/`not in` a set literal of enum values, field paths, config, `null` through the
  field's named none constant, integer literals. Anything else is reported as unsupported with the
  clause text and fails unless the mapping waives the invariant.
- Each invariant gets one disposition: compiled; vacuous (simplifies to true after the mapping,
  must be waived under `vacuous` with a reason, never a pass); skipped (reads a dropped field, a
  black box or `now`; reasons listed); waived; unsupported.
- `generate` writes `models/generated/<module>.qnt` (GENERATED): it imports the model instance
  unchanged and adds, per compiled invariant, the val (named as the Allium invariant),
  `noCompiledOnlyFailure_<I>` and `noHandOnlyFailure_<I>` (agreement with the hand-written val the
  `-- model:` / `// spec:` tags name) and the witnesses `violated_<I>`, `violatedHand_<I>`.
- `check` runs `quint run` with the agreement vals as invariants and the violation witnesses, then,
  per compiled invariant, the mapping's planted mutant (a find/replace in a copy of the model),
  which must violate it while the agreement holds.

Mapping (`calc_graph_invariants.json`): `spec`, `model`, `model_module`, `statuses_from` (the S2
mapping, for status values), `instance`, `observer` (`module`, `out`), `collections`
(`alias/Plural` to entity and Quint set), `fields` (`alias/Entity.field` to `var` [with
`status_graph` or `none`], `identity` with a reason, or `dropped` with a reason), `config`
(`alias/config.name` to `const`), `waivers`, `vacuous` (`reason`, `abstraction`), `mutants`
(`file`, `edits` as a list of `find`/`replace`, each found exactly once, and `reason`). A field read by an invariant that the mapping neither binds
nor drops is refused, as is a waiver, vacuity entry or mutant naming no invariant of the spec.

Limits: simulation only, nothing exhaustive; vacuity is detected by syntactic simplification
(a tautology after the mapping), not by a solver; the trusted base includes the mapping (notably
`identity` and the collection's set expression); one state only (no `ensures`, no `becomes`).

## Contract check (S3a spike)

`tools/contract_check/contracts.exs` compiles the `requires` and `ensures` of the Allium rules
bound to Quint actions into pre-checks and post-checks run on every bound action: the Quint back
end of ladder step 3 of D-127, plan `docs/design/contract-compiler-spikes.md` section 3 (the
Elixir back end is S3b). It reuses the S2 instance-import rewriting and the S4 front end and
compiler (`lib/invariants/`). Spike code: the gate checks only that the generated files are fresh (`models/generated_check.sh`); the checks themselves are run by hand. Run from the repository root,
at `nice -n 10`:

    elixir tools/contract_check/contracts.exs compile  --mapping tools/contract_check/mappings/calc_store_fence_contracts_02b.json
    elixir tools/contract_check/contracts.exs generate --mapping tools/contract_check/mappings/calc_graph_contracts_02b.json
    elixir tools/contract_check/contracts.exs check    --mapping tools/contract_check/mappings/calc_graph_contracts_02.json --runs 2000 --steps 60
    elixir tools/contract_check/contracts.exs replay   --mapping tools/contract_check/mappings/calc_store_fence_contracts_02b.json control_plane/test/fixtures/traces/calc_store_fence/*.itf.json
    elixir tools/test/contract_check_s3_test.exs

- Semantics (Allium language reference, "Postconditions (ensures)"): a `requires` and a `let`
  read the state before the rule; in an `ensures` an assignment `x.f = e` is `new.f == e(old)`
  and an `if` guard reads the state before the rule, so `if c: s` is `c(old) implies s`; `for` is
  `forall`. Only fields an `ensures` names are checked (no frame). Creations and trigger emissions
  are skipped with the mapping's reason (`creations`, `emissions`).
- Deviation (owner's decision, 2026-12-13): the Allium language reference reads an `if` guard in an
  `ensures` in the resulting state, which makes a guard that tests a field its own statement sets
  self-contradictory (DispatchCalculationNode `if dispatch_key = null: dispatch_key = new_key()`).
  The owner decided the guards read the pre-state, as the spec authors meant. A mapping key
  `"guard_state"` selects the reading: `"pre"` (default) or `"resulting"` (the reference reading);
  any other value is refused. `compile` prints the choice (`guard_state: pre ...`). The guard
  state applies to the rule's own assignments and to the guards of later rules of a sequence.
  Test: tools/test/contract_check_s3_guard_test.exs (fixture: tools/test/fixtures/contract_check_s3_guard/).
- Rule bindings (mapping `bindings`): per action, `let` values and `cases` (or a shared
  `case_sets` entry, filtered by `only`), each with a `guard` over the state before the action
  and its parameters, the `rules` it implements (one rule, a sequence such as
  `ComputationCrashes then DispatchCalculationNode`, or none with a `reason`) and `args` for the
  rule parameters (`params`, recorded in ghosts `p_<name>`). The first case whose guard holds is
  taken; none is the violation `bindingTotal`. In a sequence each rule reads the state the earlier
  rules' assignments define; an assignment made again later is reported `superseded`.
- No silent drop: an action tagged `// spec: <spec>#Rule` that no case binds and no
  `unbound_tags` entry excuses is refused, as are an unknown trigger parameter (neither `params`
  nor `unmodelled_params`), a field read that is neither bound nor dropped, an unlisted creation
  or emission.
- Each requires and each ensures statement gets a disposition per binding context: compiled,
  skipped (dropped field DP3, black box or `now` DP4, unmodelled parameter, creation, emission),
  refused (outside the fragment, with the clause text) or superseded.
- `generate` writes `models/generated/<module>.qnt` (GENERATED): it imports the instance
  unchanged, wraps every action of the model's `step` (`obs_<action>`) and records `lastAction`,
  `lastCase`, `old_<var>` for every mapped variable and the parameters, and defines one val per
  compiled clause (`req_...`, `ens_...`), `contractHolds` and the witnesses
  `fired_<action>__<case>`. `check` runs `quint run --init obsInit --step obsStep` with the clause
  vals as invariants; a violation names the rule, the clause, the action and the binding case.
  `replay` drives the wrapped actions with the `mbt::nondetPicks` of ITF traces in one quint run.

Mappings: `calc_graph_contracts_02b.json`, `calc_graph_contracts_02.json` (with `self_alias`
`graph`: the spec's own entities and derived values), `calc_store_fence_contracts_02b.json`. Besides
the S4 keys: `params`, `unmodelled_params`, `defs` (Quint definitions emitted into the observer),
`case_sets`, `bindings`, `unbound_tags`, `creations`, `emissions`; a field may be a `quint` template
over `{o}` (`{o}._1`) and carry an `entity`; a config parameter may be `dropped`.

Limits: simulation and committed traces only, nothing exhaustive; the bindings (guards, `let`s,
`defs`, `args`) are trusted base and partly restate the model (calc_store_fence's `answerOf` is
called, `workerExits`'s write is restated in `s3ExitWrite`); `when` triggers are not checked;
`allium parse` attaches `else`/`else if` to the innermost `if` whatever the indentation (the
statements under such a Conditional are refused, StepBindsToCalculationNode).

## Contract check (S3b spike)

The Elixir back end of the rule contracts and a differential check against the Quint back end
(D-127 ladder step 3; plan: `docs/design/contract-compiler-spikes.md` section 3, step 4, NC-S3-4).

```sh
elixir tools/contract_check/contracts_elixir.exs generate --mapping tools/contract_check/mappings/calc_store_fence_contracts_02b.json
elixir tools/contract_check/contracts_elixir.exs differential --mapping tools/contract_check/mappings/calc_store_fence_contracts_02b.json \
  [--root DIR] --traces control_plane/test/fixtures/traces/calc_store_fence \
  --mutant-traces control_plane/test/fixtures/traces/calc_store_fence_mutants --mutant-instance calc_store_fence_mutant_no_fence
nice -n 10 elixir tools/test/contract_check_s3b_test.exs
```

- `generate` emits the clause IR that `contracts.exs` compiles (the same IR its Quint back end
  emits) as one Elixir module of predicates `val(old, new, p)`, written to the mapping's
  `elixir.out`: `tools/contract_check/generated/calc_store_fence_contracts_02b.ex` (GENERATED).
  `old` and `new` are states in the replay adapter's projection
  (`Veridian.Test.CalcStoreFenceProjection.model_view/1` of a state decoded by
  `Veridian.Test.Itf.decode/1`), `p` the rule parameters. The file is plain Elixir with no
  dependency (loadable with `Code.require_file`, no Mix project); it lives under `tools/`, not
  `models/generated/`, since it is not a Quint model.
- `differential` replays the traces through the Quint observer with every clause verdict recorded
  at every state (`Contracts.replay_verdicts/3`: a ghost `s3v` filled by the next step, no
  invariant, so no stop at the first violation), evaluates the Elixir predicates on the same
  state pairs, and reports each pair and clause where the verdicts differ, the `inCtx_` gates
  included, and any state where the observer and the trace differ. Exit 1 on any. The run writes
  a temporary `<observer>_verdicts.qnt` next to the observer; pass `--root` with a copy of the tree
  to keep `models/` untouched.
- The binding (rule sequence, case, parameters) comes from the Quint observer's ghosts: the check
  covers the clause translation, not the binding.
- `--mutate lt_le|eq_ne|swap|const` is a test-only emitter switch for the negative controls
  (NC-S3-4 `<` as `<=`; `==` as `!=`; old and new state swapped; `MAX_ATTEMPTS` 3).

Limits: the predicates run over the adapter's projection of the model's trace states, not over the
code's state; applying them to the implementation needs the runtime monitor or property tests
(projection of the real dispatcher and calculation store, and a binding from code events to rules).

## Instrument definitions: `tools/instrument_gen`

`tools/instrument_gen/instrument_gen.exs` generates the Julia types and validation of an
instrument from its Allium definitions (D-132): every `specs/instruments/*.allium` (and the files
they `use`) becomes `julia/VeridianInstruments/src/generated/instruments.jl` (line 1 says GENERATED;
never edit it).

The default invocation, with no `--spec`, is the regeneration command written in the file's header:

    elixir tools/instrument_gen/instrument_gen.exs                 regenerate the committed file
    elixir tools/instrument_gen/instrument_gen.exs --check         fail if it differs
    elixir tools/instrument_gen/instrument_gen.exs --spec P [--out P]   other specs, one `--spec` each
    elixir tools/test/instrument_gen_test.exs
    elixir tools/test/instrument_use_test.exs

- It reads `allium parse`, because `allium model` drops variants and contracts. `--check`
  regenerates in memory and fails if the file differs or is missing.
- `allium check` accepts misspelt functions, fields, contracts and signature types, so the
  generator checks every name and type itself and refuses any construct it does not handle
  (never skips it). Each refusal has a test on a mutated copy of the spec.
- Types: a type with subtypes becomes an abstract type, a leaf a struct with the inherited fields
  copied in; Decimal fields of value types are type parameters (autodiff needs them).
- Rules become `validate(x)`, which returns the names of the violated invariants.
- A contract function whose first parameter is an instrument type is required for every concrete
  type below the surface's `context` type: `missing_implementations()` lists the ones without a
  Julia method. A contract function without such a parameter (calendar rules) must exist once.
- Gate: `veridian-instrument-check` (run by `veridian-spec-check` and `veridian-julia-test`)
  checks the generated file, the generator tests and the Julia tests of the package.
- A field typed by an abstract instrument type (`underlying: RatesInstrument`) becomes a type
  parameter bounded by that type (`struct Swaption{U<:RatesInstrument}`; several such fields give
  `U1`, `U2`, ...). A list of abstract parts is refused. A parametric leaf's requirements name each
  concrete type under its bound (`Swaption{OisSwap}`), see `docs/design/composed-instruments.md`.
- Capabilities: `capabilities(x)` returns the contract names of the surfaces covering the type, in
  spec order (`capabilities(::Type{OisSwap})`). A parametric type returns its type parameters'
  capabilities plus its own surface's contracts (`unique((capabilities(U)..., ...))`). There is no
  fallback method: an unknown type raises a MethodError.
- A function name may be declared by two contracts only when their first parameters are instrument
  types with no concrete type in common; a call to such a name is refused as ambiguous.
- Limits: invariants cannot sit inside a variant (Allium 3.7.2), so rules of a subtype are
  top-level.

## Obligation coverage: `tools/obligation_coverage.exs`

`elixir tools/obligation_coverage.exs <spec> <test_dir> <waiver_file>` takes the test
obligations of a spec from `allium plan --format tsv` and checks that each has a test tag
(a comment line `# obligation: <id>` in a `.exs` under the test dir) or a waiver line
(`<id> | <class> | <reason>` in the waiver file; classes NOT IMPLEMENTED, UNREACHABLE,
NOT TESTED). It fails, naming each id, on an obligation with neither, a tag or waiver naming
an unknown id, and a waiver on an id that is also tagged. Gate: `veridian-test` runs it on
spec 02b with `tools/obligation-waivers.txt`; `tools/test/obligation_coverage_test.exs`
(run by `veridian-instrument-check`) checks each failure on a fixture spec.

## Spec index: `tools/spec-index.sh`

`tools/spec-index.sh` writes `docs/spec-index.md`, a generated index of every spec under `specs/`:
its path, its Scope header, the models that mention it or carry its `-- model:` tags, and its
`-- reg:` ids. The output is deterministic (no dates), so a stale index is a diff.

    tools/spec-index.sh            write docs/spec-index.md
    tools/spec-index.sh --check    exit 1 if docs/spec-index.md differs from the generated text

- Gate: `veridian-spec-check` runs `tools/spec-index.sh --check`. Never edit the index by hand.
- Test: `tools/test/spec_index_test.sh` (negative controls run on a copy of the tree).
