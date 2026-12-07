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
`$QUINT_HOME` (default `~/.quint`) without checking a hash. See
`models/README.md`.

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
