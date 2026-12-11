# From regulation to test

Goal: point at a part of a regulation and see how it flows through the system.

```
regulation  ->  spec (Allium)  ->  model (Quint)  ->  replay tests  ->  code
                      \________________ direct tests ______________/
```

The chain is **derived from tags in the sources**, not kept in a separate table
that could drift (D-084). Three kinds of tag exist:

| Tag | Where | Says | Checked by |
|---|---|---|---|
| `-- reg: <id>` | in a spec rule, invariant or `@invariant` | this construct is what the cited part of the regulation becomes | `tools/reg-trace.sh --check` |
| `-- model:` / `// spec:` | spec and model, both sides | this construct is modelled by that action or value | `models/trace_check.sh` (D-055) |
| `-- test: <path>` | in a spec construct no model covers | this test file checks it directly | `tools/reg-trace.sh --check` |

A replay test is linked to its model by naming it (`graph_replay_test.exs`
names `calc_graph`; `calc_store_replay_test.exs` carries a `# model: calc_graph`
comment). The tool lists the test, and the Elixir modules it names, as the
route from model to code.

## Identifiers

`BCBS239.P3` (principle 3), `MAR21.8` (paragraph), `MAR21.19-24` (a range; a
query for `MAR21.20` finds it), `CRR.Art325(2)`. The prefix must be listed in
`docs/trace/reg-sources.tsv`, which gives the regulation's title and its
official link. The link is to the whole text; the identifier names the part.
Nothing quotes the regulation. Paragraph numbers repeat across chapters of the
Basel Framework (`CRE21.16` is not `MAR21.16`), so the chapter is part of the
prefix.

**Checked against the source.** The `MAR21` tags were read against the Basel
Framework as published on 21 November 2026 (the single document of 1,429
pages that the BIS site serves for all chapters; the copy used is in
`docs/regulatory/`, not published). MAR21.19 to 21.24 define the delta
sensitivities (GIRR, CSR, equity, commodity, FX) by their prescribed shift, and
MAR21.25 the vega sensitivity, as `PrescribedShifts` says. MAR21.17 requires
sensitivities from the independent risk control unit's pricing models, and the
FAQ printed under MAR21.16 answers that alternative formulations are acceptable
if shown to the supervisor to be very close, which is what the invariant
states. That reading is the one a reviewer should repeat; the tool cannot.

## Worked example: a principle, with its chain and its gap

The output below is pasted from the tool, not abbreviated.

```
$ tools/reg-trace.sh BCBS239.P3
REGULATION  BCBS239.P3
  BCBS 239, Principles for effective risk data aggregation and risk reporting (2013); IDs are principle numbers, P1 to P14
  https://www.bis.org/publ/bcbs239.htm
  (the link is to the whole text; the id names the part)
SPEC        specs/calculation/02b-calculation-node-execution.allium:228  OneCalcNodePerCalcId   [stated in Allium; reviewed by people]
MODEL       models/calculation/calc_graph.qnt  oneCalcNodePerCalcId   [random simulation, small instance; not a proof]
TEST        control_plane/test/veridian/graph_replay_test.exs   [replays model traces; modules named: Veridian.Graph ; shows the code can follow the sampled traces]
TEST        control_plane/test/veridian/calc_store_replay_test.exs   [replays model traces; modules named: Veridian.DataCase Veridian.Graph Veridian.CalcStore ; shows the code can follow the sampled traces]
TEST        control_plane/test/veridian/schema_model_trace_test.exs   [ties code to this model element by name; modules named: Veridian.DataCase Veridian.Id Veridian.Repo Veridian.Store ]
SPEC        specs/calculation/02-calculation-graph.allium:61  CanonicalInputOrdering   [stated in Allium; reviewed by people]
TEST        control_plane/test/veridian/calc_id_test.exs   [direct test, no model]
TEST        julia/VeridianCanonical/test/runtests.jl   [direct test, no model]
SPEC        specs/calculation/02-calculation-graph.allium:67  CanonicalRounding   [stated in Allium; reviewed by people]
TEST        julia/VeridianCanonical/test/runtests.jl   [direct test, no model]
SPEC        specs/calculation/02-calculation-graph.allium:56  Determinism   [stated in Allium; reviewed by people]
            gap: no model and no test tag on this construct
```

Principle 3 asks for accuracy and integrity of aggregated risk data. The specs
offer three pieces of evidence for it, and the output shows how far each is
followed:

- **One node per calculation identity (`OneCalcNodePerCalcId`)** is the best
  followed: stated in a spec, modelled, replayed against the Elixir graph and
  the PostgreSQL calculation store, and tied to the database's primary key on `calc_id`
  (`schema_model_trace_test.exs` names the model element, D-080).
- **Canonical input ordering and canonical rounding** are specified and checked
  by direct tests (frozen vectors from an independent generator, order
  independence, rounding properties), in Elixir and Julia for the first and
  Julia only for the second. There is no model, which is right: neither is a
  protocol.
- **`Determinism` (identical arguments, byte-identical result, on any worker)
  shows a gap.** The hashing and canonical-form tests do not exercise it, and
  no compute code exists yet that could be run twice and compared. It will be
  tied when the first pricing node exists. The tool shows this plainly instead
  of borrowing a nearby test.

Read all of it as the *evidence the platform offers for the principle*, not as
a claim that the principle is met. The mapping of all 14 principles, with what
is missing, is `docs/design/bcbs239-mapping.md`.

## Worked example: where a chain stops

```
$ tools/reg-trace.sh MAR21.20
REGULATION  MAR21.20
  Basel Framework, chapter MAR21 (sensitivities-based method); IDs are MAR21 paragraph numbers. The Framework is one document for all chapters
  https://www.bis.org/committees/bcbs/basel-framework/standard/mar
  (the link is to the whole text; the id names the part)
SPEC        specs/regulatory/11-frtb-sa.allium:54  PrescribedShifts   [stated in Allium; reviewed by people]
            gap: no model and no test tag on this construct

$ tools/reg-trace.sh MAR21.30
REGULATION  MAR21.30
  Basel Framework, chapter MAR21 (sensitivities-based method); IDs are MAR21 paragraph numbers. The Framework is one document for all chapters
  https://www.bis.org/committees/bcbs/basel-framework/standard/mar
  (the link is to the whole text; the id names the part)
SPEC        none: no spec construct cites MAR21.30
```

The shifts for delta sensitivities exist as a specification and nothing below
it: no model (not a protocol that fails by interleaving, so none is planned,
policy section 1), and no code or test yet, because the FRTB calculations are
not implemented. A reader sees that at once. The second query shows the other
kind of gap: the paragraph is tied to no spec construct, which may mean it is
out of scope (D-002) or simply not yet traced. The tool cannot tell which; a
person decides.

## What the chain does not show

- **Whether the spec says what the regulation says.** The `reg` tag is a claim
  by whoever wrote it. Reading the regulation against the spec is a review
  step, and the one that has caught real content errors in this project.
- **Whether the test checks the property.** A test is listed because a tag or a
  name says so. Whether its assertions bear on the rule is again a review item.
  Today the link is to a file, not to a test case or assertion.
- **Name joins miss things.** A replay test that does not name its model is
  invisible to the join until it carries a `# model:` comment (this happened
  with `calc_store_replay_test.exs`). `--check` verifies that what is tagged
  exists; it does not find what should have been tagged.
- **Coverage is thin.** Seven tags exist: principle 3 on
  three constructs, and paragraphs 16 and 19 to 25 of MAR21. Every other part of every regulation answers "no spec construct cites
  it", which is not the same as "not covered".

## Using it

```
tools/reg-trace.sh <id>       follow one identifier
tools/reg-trace.sh --list     every identifier some spec cites, with its construct
tools/reg-trace.sh --check    fail if a tag names a missing source, test or model element
```

`--check` runs in the gate (`veridian-spec-check`), so a tag that names a
missing source, test or model element fails the commit. It cannot flag a
construct that should have a tag and has none.

To trace a new rule: add `-- reg: <id>` inside the construct (and a
`-- test:` line if no model covers it), add the prefix to
`docs/trace/reg-sources.tsv` if it is new, and run `--check` and
`devenv shell -- veridian-spec-check`.

## What "any part of the regulations" still needs

1. Tags across every spec construct that implements a regulatory paragraph,
   starting with specs 11, 19, 19c, 22 and the BCBS 239 mapping, and a count per
   regulation of paragraphs traced and not traced.
2. Test granularity: link to a named test case, not a file.
3. A web front end (next section) instead of a command line, with
   paragraph-level links into the official text.
4. Where the platform has code for a regulatory formula, golden vectors
   from the regulation, so the last link is a number a reader can recompute.
5. Rights: which regulators' texts may be reproduced beside the trace is a
   separate decision (the licence of `docs/regulatory`), and the current design
   avoids needing it.

## Toward a web front end

The aim is a place where anyone can open a regulation, see which parts are
traced and which are not, and follow any part to its specification, model, code
and tests, and the other way round: from a test or a spec rule, up to the
paragraphs it answers for. The platform's own stack suits it (Phoenix
LiveView on the control plane, Ash resources; spec 12 already places front ends
there, D-038).

What the command-line spike fixes for that design:

- **The relations are the data.** A regulation *part* (source, id), a spec
  *construct*, a model *element*, a *test*, and links between them each carry a
  strength (reviewed, simulated, replayed, direct, none). That maps directly to
  Ash resources and relationships; `--list` and the join are the first import.
- **The web app is a read model (decided 2026-11-21).** The tags live in
  specs, models and tests, are reviewed with the code and checked by the gate,
  and stay authoritative. An importer rebuilds the app's data from the
  repository; the app shows coverage and gap views and is not editable. A link
  changes only by a reviewed change to the source.
- **Coverage needs a list of the regulation's parts.** To say "N of M
  paragraphs of MAR21 are traced" the app needs the paragraph list of each
  source, not only the ones that are cited. That list can be extracted from the
  published document and kept as data (ids and titles, not text, so nothing
  copyrighted is republished).
- **It must show what each link is worth,** with the same labels as the tool.
