#!/usr/bin/env bash
# Installs the Quint tool chain into the home directory, outside the Nix store.
#
#   quint          the release binary (no Node, no Nix, no Rust needed)
#   choreo         Quint source files (informalsystems/choreo), cloned at a pin
#   quint-connect  a Rust library crate, not a program: nothing to install; the
#                  Cargo.toml line to use it is printed at the end
#
# Why not `cargo install`: crates.io "quint" and "choreo" are unrelated
# projects (cargo install would install the wrong tools). Checked 2026-11-17.
#
# Environment (all optional):
#   VERIDIAN_TOOLS_PREFIX   install prefix, default $HOME/.local
#   VERIDIAN_QUINT_VERSION  default 0.33.1 (the version nixpkgs pins for the gate)
#   VERIDIAN_QUINT_SHA256   expected sha256 of the binary; the built-in value is
#                           used for the default version and Linux x86_64 only
#   VERIDIAN_CHOREO_REV     default pinned commit of informalsystems/choreo
#
# Usage: tools/install-quint-tools.sh
set -euo pipefail

prefix="${VERIDIAN_TOOLS_PREFIX:-$HOME/.local}"
version="${VERIDIAN_QUINT_VERSION:-0.33.1}"
choreo_rev="${VERIDIAN_CHOREO_REV:-000cf4eed315187dc6f216a148781cff7dde6521}"
# sha256 of quint-linux-amd64 v0.33.1, as reported by the GitHub release API.
default_sha="acd153075b7edc6fc8f889930c5ff3ebdf94ada381a45a26a2d41b18b9f10db7"

for tool in curl sha256sum git uname; do
  command -v "$tool" > /dev/null || { echo "missing: $tool" >&2; exit 1; }
done

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  asset="quint-linux-amd64" ;;
  Linux-aarch64) asset="quint-linux-arm64" ;;
  *) echo "unsupported platform $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac

expected="${VERIDIAN_QUINT_SHA256:-}"
if [ -z "$expected" ] && [ "$version" = "0.33.1" ] && [ "$asset" = "quint-linux-amd64" ]; then
  expected="$default_sha"
fi

mkdir -p "$prefix/bin" "$prefix/share"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# --- quint ------------------------------------------------------------
url="https://github.com/informalsystems/quint/releases/download/v${version}/${asset}"
echo "quint ${version}: downloading ${url}"
curl -fsSL --retry 3 -o "$work/quint" "$url"
actual="$(sha256sum "$work/quint" | cut -d' ' -f1)"
if [ -n "$expected" ]; then
  [ "$actual" = "$expected" ] || { echo "sha256 mismatch: got $actual, want $expected" >&2; exit 1; }
  echo "quint: sha256 verified"
else
  echo "quint: no expected sha256 for this platform/version; got $actual (not verified)"
fi
install -m 0755 "$work/quint" "$prefix/bin/quint"

# --- choreo (Quint source files) --------------------------------------
dest="$prefix/share/choreo"
if [ -d "$dest/.git" ]; then
  git -C "$dest" fetch --quiet origin
else
  git clone --quiet https://github.com/informalsystems/choreo "$dest"
fi
git -C "$dest" checkout --quiet "$choreo_rev"
echo "choreo: $dest at $choreo_rev"

# --- report -----------------------------------------------------------
echo
"$prefix/bin/quint" --version || true
cat <<EOF

Installed. Make sure $prefix/bin is on PATH (the devenv shell's quint, if
active, comes first; it is the same version).

quint-connect is a library: add it to the Rust project that replays traces,
not here:
    [dev-dependencies]
    quint-connect = "0.1"        # 0.1.2 on crates.io, checked 2026-11-17
It needs 'quint' on PATH when the tests run.

Choreo: Quint does not load an absolute import path (checked). Copy
choreo.qnt, template.qnt and spells/ from $dest next to the model, then
    import choreo(processes = NODES) as choreo from "./choreo"

'quint verify' downloads Apalache itself into \$QUINT_HOME (default ~/.quint).
EOF
