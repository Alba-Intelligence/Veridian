# Contributing

This is a specification repository. Useful contributions:

- **Findings.** A sequence of events the specs or models handle badly, ideally
  as a Quint trace or a numbered list of steps.
- **Open questions.** Each spec lists its open questions; an argued answer is
  welcome as an issue.
- **Ports and conformance.** Notes on implementing the specs in another
  language, or an adapter that replays the model traces. See `PORTING.md` for
  the evidence a port must provide (`docs/design/spec-and-model-policy.md`,
  section 7, is the replay method).

## Where does my change go

The specs hold two kinds of fact, and each kind has one home. Where a copy of
a fact exists in another language today, the two must be kept in step.

- **Structure** (entities, their fields, status values, relations between
  entities, and the vocabulary that names them) goes in the Allium spec under
  `specs/`. The Quint types in `models/entities.qnt` are still written by hand
  today, so a structure change that touches a modelled protocol also changes
  those types in the same change. A generator that would write them from the
  spec is a spike; it is not yet run by the gate, and review checks that the
  two agree.
- **Protocol behaviour** (actions, their interleaving, failures, and the safety
  and progress properties) goes in the Quint model under `models/`, with its
  `// spec:` tag and the matching `-- model:` tag in the spec. For the behaviour
  a model covers, the model is authoritative (policy section 2).
- **A rule no model covers** goes in the Allium spec, and it needs tests. The
  spec's obligations (from `allium plan`) are checked against the tests with
  the weed and propagate tools (policy section 10). A spec rule with no model
  and no test is covered by review only.

Names follow the reviewer's vocabulary, not the modeller's (policy section 0.1).
Where a term crosses two concepts, the spec's `Vocabulary:` block gives both.

## Before you propose a change

Before proposing a change to `specs/` or `models/`, run

```
devenv shell -- veridian-spec-check
```

It must pass. The check runs `allium check` on every spec, the traceability
check between specs and models, the regulation-tag check, and the model checks.
A model check that is expected to be violated (a recorded finding or a negative
control) and stops being violated also fails the gate, so close the finding in
the spec, the model and `models/README.md` together.

Tag rules and who is authoritative when a spec and a model disagree are in
`docs/design/spec-and-model-policy.md`.
