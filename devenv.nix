{
  pkgs,
  inputs,
  ...
}:
let
  llms = inputs.llmpkgs.packages.${pkgs.stdenv.hostPlatform.system};
  apalache = pkgs.callPackage ./apalache.nix { };
in
{
  # Shared with the release tree, so both run the same checks:
  # spec-check.nix: the specification gate (Allium CLI, Quint,
  #   veridian-spec-check, veridian-quint-check);
  # code-check.nix: the code gate (Elixir, Julia, PostgreSQL, veridian-test,
  #   veridian-julia-test, veridian-dialyzer, veridian-traces, ledger benches).
  imports = [
    ./spec-check.nix
    ./code-check.nix
  ];

  # Authorises the use of `.env` !!!
  dotenv.enable = true;

  # https://devenv.sh/packages/
  packages =
    (with pkgs; [
      gh
      git

      # Reference implementation for golden vectors (D-049): the C++ library
      # (nixpkgs has no Python bindings). Used once, outside the platform
      # runtime, never a runtime dependency.
      quantlib
      boost
      gcc
      pkg-config

      alloy6
      quint
    ])
    ++ [ apalache ]
    ++ (with llms; [
      claude-code
      icm
    ]);

  # Builds and runs the QuantLib golden-vector generator (D-049). Output goes
  # to VERIDIAN_GOLDEN_OUT (default golden/quantlib/golden_vectors.json).
  scripts.veridian-golden-quantlib.exec = ''
    set -eu
    src=golden/quantlib/golden_vectors.cpp
    out="''${VERIDIAN_GOLDEN_OUT:-golden/quantlib/golden_vectors.json}"
    bin="$(mktemp -d)/golden_vectors"
    g++ -std=c++17 -O1 "$src" -o "$bin" $(pkg-config --cflags --libs quantlib)
    "$bin" > "$out"
    echo "wrote $out"
  '';

  enterShell = ''
    git --version # Use packages
    julia --version
    elixir --version
    echo ""
  '';

  # https://devenv.sh/tests/
  enterTest = ''
    echo "Running tests"
    git --version | grep --color=auto "${pkgs.git.version}"
  '';

  # See full reference at https://devenv.sh/reference/options/
}
