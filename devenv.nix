{
  pkgs,
  inputs,
  ...
}: let
  llms = inputs.llmpkgs.packages.${pkgs.stdenv.hostPlatform.system};
  # Formal-methods tools live in nix/ (D-125): apalache.nix (a package) and veil.nix
  # (a devenv module following Quint's own lean dev shell; no separate Quint package:
  # Quint's flake has no package output and its Makefile builds the CLI it needs).
  apalache = pkgs.callPackage ./nix/apalache.nix {};
in {
  # Shared with the release tree, so both run the same checks:
  # spec-check.nix: the specification gate (Allium CLI, Quint,
  #   veridian-spec-check, veridian-quint-check);
  # code-check.nix: the code gate (Elixir, Julia, PostgreSQL, veridian-test,
  #   veridian-julia-test, veridian-dialyzer, veridian-traces, calculation store benches).
  imports = [
    ./spec-check.nix
    ./code-check.nix
    ./nix/veil.nix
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
      tlaplus
    ])
    ++ [apalache]
    ++ (with llms; [
      claude-code
      icm
    ]);

  # The calculation store's database (D-014), as a devenv service. It listens on a unix
  # socket only and its data is in .devenv/state/postgres, one cluster per
  # checkout (keep .devenv out of any file-sync tool). It is for tests and
  # benchmarks: durability is traded for speed (they check behaviour, not crash
  # safety) and memory is kept small.
  services.postgres = {
    enable = true;
    listen_addresses = "";
    createDatabase = false; # Ash creates the databases (D-080)
    settings = {
      fsync = false;
      synchronous_commit = false;
      full_page_writes = false;
      shared_buffers = "128MB";
      max_connections = 60;
    };
  };

  languages = {
    elixir = {
      enable = true;
      directory = "./control_plane";
    };
    julia.enable = true;
  };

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
