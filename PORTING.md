# Implementing the specifications in another language

The specifications describe behaviour in domain terms. They assume **two
roles** and, in places, name the technology chosen for each. Implementing them
in Rust, Go, Java or Kotlin means filling the same two roles; the names below
are a mechanical rename, not a change of design.

## The two roles

| Role in the specs | Named in the specs as | What it owns |
|---|---|---|
| Control plane (Veridian Fabric) | Elixir (BEAM) | the calculation graph and calculation store, scheduling, bitemporal resolution of inputs, supervision of workers, release control, audit, web front end |
| Compute plane (Veridian Core) | Julia | pricing and risk models, calendars and date conventions, planning of a calculation's steps, schemas of inputs |

Where the specs say "Julia" or "Elixir", read "compute plane" or "control
plane". The compute plane is a black box that takes inputs and returns a
result and a result hash; the control plane never interprets a calendar or a
model. A payload carries a schema reference, and the control plane hashes it
together with the content (spec 07, `content_hash_of(content, schema_ref)`).

Structure (entities, their fields, status values and relations) is defined in
the Allium specs. The Quint types in `models/entities.qnt` are hand-written
today and are to be generated from the specs (policy section 11). A port takes
field names and status values from the Allium spec, not from that file.

## Where specs name technology

| Spec | Names | Meaning for a port |
|---|---|---|
| many specs | Julia or Elixir in scope notes and comments | the two roles above |
| 02e, 07b | import `07-julia-workers.allium` by file name | the file name is historical; read it as "compute workers" |
| 07 workers | Julia worker processes and Slurm allocations (spec 07 notes that Slurm is assumed) | a **reference deployment**: the protocol (work items, bundles, heartbeat, drain, commit) is what `models/compute/bundled_dispatch.qnt` models; the scheduler and transport can differ |
| 12 front end | Phoenix LiveView (decision D-038) | any server-rendered or single-page front end that meets the same surfaces |

## What an implementation must guarantee

These are requirements the models fix; each is stated in `models/README.md` and
the spec it names.

1. **One transaction per calculation store step.** In the calculation graph the unique
   `calc_id` and the conditional state change happen in one transaction (spec 02,
   `calc_graph.qnt`). A bundle of results is committed in one transaction, and
   a reported result is not final until that commit (spec 07,
   `bundled_dispatch.qnt`).
2. **Check and activate a release atomically.** Evaluation of a release (the
   gate check and the activation, which replaces the previous active release)
   is one atomic step (specs 05 and 21, `release_gate.qnt`).
3. **Liveness is decided by the control plane's own heartbeat**, not by the
   scheduler. A host silent past the timeout is declared lost, every job it held
   is treated as crashed and retried, and a late report from it is ignored.
4. **Results are deterministic and content-addressed.** The same inputs, model
   version and as-of times give the same result hash, across restarts and thread
   counts. A purged result that is recomputed must reproduce its hash, otherwise
   a reproducibility breach is raised.
5. **One recomputation per purged result**, however many steps wait for it
   (spec 02, decision D-062, found by `calc_graph.qnt`). A recomputation that is
   lost is retried with its own attempt count, and when the attempts run out the
   waiting steps are abandoned (spec 02, decision D-063).
6. **Release author and approver are different people** (four-eyes release gate,
   specs 05 and 21; approval of a scenario version by someone other than its
   author, spec 25).

## Conformance evidence a port must provide

A port claims conformance to a model only with the evidence below. The method is
the one in `docs/design/spec-and-model-policy.md`, section 7; the file names are
those of the reference control plane in this repository.

1. **Trace replay for each modelled protocol.** For every protocol in the
   policy's table of models that the port implements, an adapter maps each model
   action to a call on the real components, with fakes only for the outside world
   (workers, clock, calculation store). A test replays every step of the model's
   traces through the adapter and, after each step, compares the model's state
   with a projection of the port's state. The traces are written by
   `quint run --mbt`, which records the action and the picked values in each
   state. The reference replays five protocols: `bundled_dispatch`
   (`dispatch_replay_test.exs`), `calc_graph` (`graph_replay_test.exs`),
   `dispatch_calc_store` (`dispatch_calc_store_replay_test.exs`),
   `calc_store_fence` (`calc_store_fence_replay_test.exs`) and `host_supply`
   (`host_supply_replay_test.exs`). Replaying the fixture traces under
   `control_plane/fixtures/traces/` is the minimum.
2. **Negative controls that must diverge.** Each mutant trace (a model instance
   that violates a stated property) must diverge from the port. The reference
   keeps six `dispatch_calc_store` mutants (the test asserts the count), nine
   `host_supply` mutants and the `calc_store_fence` no-fence mutant. A mutant
   trace the port cannot schedule is not evidence: the reference test fails when
   no mutant trace is schedulable (`calc_store_fence_replay_test.exs`).
3. **The model is authoritative where it covers.** When the port and a model
   disagree on a behaviour the model covers, that disagreement is a finding, not
   a choice for the port. It is handled as in policy section 2: the user decides,
   and the loser is changed with a decision entry.
4. **Rules no model covers** are checked by the obligations of the Allium spec
   (policy section 10: weed and propagate). Their output is a list of leads and
   tests, not evidence of behaviour.
5. **Limits stated with the evidence.** The evidence shows that the port can follow
   the traces that were replayed. It does not cover behaviour the traces did not
   reach, and it does not cover the port's own concurrency (real scheduling and
   timeouts), which needs its own tests.

## What a port must not claim

- **No proof of the code.** The evidence is conformance evidence: the traces
  replayed and the mutants tried. It is never a proof that the port is correct.
- **No exhaustive result for the port.** The exhaustive checks in this repository
  (Veil, opt-in, for three models) and the Apalache runs check the models on
  small instances. They say nothing about the port's code or about larger
  instances (policy section 5).
- **No trace validation and no runtime monitors yet.** Both are planned
  (`docs/design/structure-and-behaviour-single-sourcing.md`, part 6): trace
  validation would check the events of real runs against the model's steps, and
  runtime monitors would assert model invariants over the real state in tests.
  Neither is built, so a port must not report either.
- **No statement about calendars, pricing or numerics.** Those are the compute
  plane's and are checked by golden vectors, not by these models.
