{
  pkgs,
  lib,
  config,
  inputs,
  ...
}:

# Quint in Lean, through Veil (D-125). Follows Quint's own flake (`devShells.lean`
# in quint-co/quint) instead of repackaging it: nixpkgs' `elan` (which patches each
# Lean toolchain it installs to run on NixOS), `libcxxClang` (lean-cvc5 builds its
# FFI with the `clang` on PATH), node, make, git, curl, unzip. Lake then fetches
# Veil, its 11 dependencies and cvc5's release archive on first use (network,
# approved 2026-12-12; sources and hashes recorded in docs/design/veil-spike.md).
#
# The Quint source is a devenv input pinned by revision (devenv.yaml: quint-src),
# so the Lean library, the `quint` CLI that compiles the specs and `quint verify
# --backend veil` all come from one revision. The tools are on PATH only inside the
# scripts below, so the core gate's environment is unchanged.
let
  leanTools = with pkgs; [
    elan
    llvmPackages.libcxxClang
    nodejs # Quint's flake names nodejs_20, removed from nixpkgs (end of life 2026-04-30)
    gnumake
    git
    curl
    unzip
  ];
  work = "${config.devenv.state}/quint-lean";
in
{
  # veridian-lean-build: copies the pinned Quint source to .devenv/state (the source
  # in the Nix store is read-only), installs the npm dependencies and builds the
  # Quint library with Lake (`make -C lean build`). Repeatable: a second run only
  # rebuilds what changed.
  scripts.veridian-lean-build.exec = ''
    set -eu
    export PATH="${lib.makeBinPath leanTools}:$PATH"
    work="${work}"
    if [ ! -f "$work/lean/Makefile" ]; then
      mkdir -p "$work"
      cp -r --no-preserve=mode "${inputs.quint-src}/." "$work/"
    fi
    (cd "$work/quint" && npm ci)
    make -C "$work/lean" build
  '';

  # veridian-lean-shell <command ...>: runs a command with the Lean tools and the
  # built `quint` of the pinned revision (QUINT_BIN) in the environment.
  scripts.veridian-lean-shell.exec = ''
    set -eu
    export PATH="${lib.makeBinPath leanTools}:$PATH"
    export QUINT_BIN="${work}/quint/dist/src/cli.js"
    exec "$@"
  '';
}
