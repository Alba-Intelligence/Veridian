# Nix as formal control of the infrastructure

The rest of the platform tries to make *what is computed* reproducible and
checkable. The environment it is computed in needs the same treatment, or the
claim has a hole: identical inputs and code, run with a different Julia, a
different PostgreSQL or a different Allium checker, may give a different
answer or a different verdict.

## What the project does

The development and check environment is declared as code with Nix, through
devenv: `devenv.nix` imports `spec-check.nix` (Allium CLI, Quint,
`veridian-spec-check`, `veridian-quint-check`) and `code-check.nix` (Elixir,
Julia, PostgreSQL, `veridian-test`, `veridian-julia-test`, `veridian-dialyzer`,
`veridian-traces`). `devenv.nix` also imports `nix/veil.nix` (the opt-in Veil
exhaustive check) and installs the Apalache package from `nix/apalache.nix`
(D-125). Neither is part of the default gate, which is defined by the two gate
files alone (D-083).
Nothing is installed by hand: a gate is "run this script in this shell", and
the shell is defined, not remembered. The same mechanism built the spike's
simulated cluster (Postgres, an S3-compatible store, a three-node Slurm) so a
measurement could be repeated on another machine.

## Why it fits this platform

Nix names a build output by a hash of everything that went into it: the
sources, the dependencies, the build recipe. The same idea runs through the
calculation graph, where a `calc_id` is a hash of model version, as-of date,
input hashes and prerequisite results (D-041). The parallel is useful and
should be stated exactly: ordinary Nix store paths are *input-addressed* (the
hash covers the recipe and its inputs, not the output bytes), which is the
same as `calc_id`; Nix's content-addressed derivations, which add the
early-cutoff property the graph gets from result hashes, are a newer option the
project does not rely on. So one mental model covers both the computation and
the machinery that runs it.

That feeds provenance. D-064 records, for every computation attempt, a
`RunEnvironment`: worker build hash, Julia version, release, threads,
reduction-order version. The platform's answer to "where did this figure come
from" (the provenance that the BCBS 239 mapping cites for principle 7) includes
what the code ran on. If the worker build is itself defined in Nix, as intended,
its hash names something a third party can rebuild; today the specs define the
record, and the Nix definition of the worker build is future work.

## What Nix does and does not give

Nix gives a **declarative, pinned, rebuildable** environment. It is a form of
formal control in the sense that the environment is a precise, machine-read
definition and a change to it is a reviewable change. It is **not a proof**:
it says nothing about whether the software in it is correct. The formal parts
of the project are the specifications and models. Nix makes it possible to say
*which* checker, at *which* version, produced a given "green".

## Known holes, stated plainly

- **The lock file is not published.** `devenv.lock` pins every input to an
  exact revision, and without it a fresh clone resolves inputs again and may
  get different versions. The root `.gitignore` ignores it by a deliberate
  decision (D-059), and the public tree builds without it. Until a lock is
  committed for the release, "the same checks" is true of the definitions and
  not provably of the versions. Committing it is a decision for the owner; this
  guide recommends it before the first external reader depends on it.
- **Exhaustive model checking is not in the default gate.** The gate simulates
  the models (policy section 5). Apalache 0.63.0 is packaged in
  `nix/apalache.nix` (D-125), but `quint verify` is run by hand. Veil checks
  three models exhaustively, only with `VERIDIAN_VEIL=1`.
- **Two Apalache versions are recorded.** `nix/apalache.nix` pins 0.63.0.
  `models/README.md` (2026-11-17) says Quint 0.33.1 wants 0.62.4. The repository
  does not settle which one `quint verify` uses on the models; the 2026-12-10
  run in `docs/design/open-tasks.md` used 0.63.0.
- **Nix pins the environment, not the data.** Inputs are pinned by content hash
  in the graph (D-041, D-082), not by Nix.
