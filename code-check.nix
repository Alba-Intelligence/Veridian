# The code gate: the Elixir control plane (Ash, PostgreSQL) and the Julia
# canonical-form package, with their tests, Dialyzer, the Quint trace fixtures
# and the calculation store measurements. Imported by devenv.nix in this repository and by
# the release tree, so both run the same checks (D-083).
{pkgs, ...}: let
  # Runs the rest of a script against devenv's postgres service (below): starts
  # it unless it is already up (`devenv up`), and stops it on exit only if this
  # script started it. Server settings changed at run time are undone on exit,
  # and on entry in case an earlier run was killed.
  withPostgres = ''
    pg_started=0
    pg_reset() {
      psql -qX -d postgres -c 'ALTER SYSTEM RESET ALL' -c 'SELECT pg_reload_conf()' > /dev/null
    }
    pg_cleanup() {
      pg_reset || true
      if [ "$pg_started" = 1 ]; then devenv processes down || true; fi
    }
    trap pg_cleanup EXIT
    if ! pg_isready -q; then
      pg_started=1
      devenv processes up --detach postgres
    fi
    devenv processes wait
    pg_reset
  '';

  # devenv gives each checkout its own MIX_HOME. Seed Hex and rebar3 from the
  # user's copies so a fresh checkout does not reinstall them. Dependencies come
  # from the local Hex cache (~/.hex); a package missing from it (or at another
  # version than mix.lock) is fetched once from hex.pm and cached.
  seedMixHome = ''
    if [ ! -d "$MIX_HOME/archives" ] && [ -d "$HOME/.mix/archives" ]; then
      mkdir -p "$MIX_HOME"
      cp -r "$HOME/.mix/archives" "$MIX_HOME/archives"
      [ -d "$HOME/.mix/elixir" ] && cp -r "$HOME/.mix/elixir" "$MIX_HOME/elixir"
    fi
  '';

  # A fresh database every run, so the migrations are always tested from zero.
  freshDb = ''
    mix ash_postgres.drop --quiet
    mix ash_postgres.create --quiet
    mix ash_postgres.migrate --quiet
  '';
in {
  # The local test gate (D-049): run it before every commit that touches
  # control_plane/. Elixir's type checker reports through compiler warnings,
  # which are errors here. Nice 10 so it does not starve a desktop.
  scripts.veridian-test.exec = ''
    set -eu
    cd "$DEVENV_ROOT/control_plane"
    export MIX_ENV=test

    ${withPostgres}
    ${seedMixHome}
    nice -n 10 mix deps.get --check-locked 2>/dev/null || nice -n 10 mix deps.get
    nice -n 10 mix format --check-formatted
    nice -n 10 mix compile --force --warnings-as-errors

    # Ash owns the schema (D-080): the migrations must be what the resources say.
    nice -n 10 mix ash.codegen --check
    ${freshDb}
      
    # The Julia worker the :julia tests launch (same offline instantiation as
    # veridian-julia-test). Offline: a package missing from the depot is an
    # error, never a download (downloads need the user's approval).
    export JULIA_PKG_OFFLINE=true
    julia --project="$DEVENV_ROOT/julia/VeridianWorker" -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'

    # Every test obligation of specs 02b, 32c and 32c-b has a test tag or a waiver
    # (design note collateral-call-records-design.md F-9). The specs share
    # the test dir and the waiver file: each run names the other specs after the waiver
    # file, so their tags and waivers are left to their own run.
    # The gate runs from the repository root, where the paths are relative.
    cd "$DEVENV_ROOT"
    elixir tools/obligation_coverage.exs specs/calculation/02b-calculation-node-execution.allium control_plane/test tools/obligation-waivers.txt specs/collateral/32c-collateral-call-lifecycle.allium specs/collateral/32c-b-collateral-call-settlement.allium
    elixir tools/obligation_coverage.exs specs/collateral/32c-collateral-call-lifecycle.allium control_plane/test tools/obligation-waivers.txt specs/calculation/02b-calculation-node-execution.allium specs/collateral/32c-b-collateral-call-settlement.allium
    elixir tools/obligation_coverage.exs specs/collateral/32c-b-collateral-call-settlement.allium control_plane/test tools/obligation-waivers.txt specs/calculation/02b-calculation-node-execution.allium specs/collateral/32c-collateral-call-lifecycle.allium
    cd "$DEVENV_ROOT/control_plane"

    nice -n 10 mix test
  '';

  # Dialyzer over the control plane (D-076). The first run builds the PLTs (Ash
  # and its dependencies; several minutes), later runs take seconds. Not part of
  # veridian-test because of that first run.
  scripts.veridian-dialyzer.exec = ''
    set -eu
    cd "$DEVENV_ROOT/control_plane"
    export MIX_ENV=test
    ${seedMixHome}
    nice -n 10 mix deps.get
    nice -n 10 mix dialyzer
  '';

  # Instrument definitions (D-132): the generated Julia matches the Allium
  # definition, the generator rejects what `allium check` lets through, and
  # every concrete instrument type has the functions its capabilities require.
  # Called by veridian-spec-check and veridian-julia-test.
  scripts.veridian-instrument-check.exec = ''
    set -eu
    export JULIA_PKG_OFFLINE=true

    cd "$DEVENV_ROOT"
    elixir tools/instrument_gen/instrument_gen.exs --check
    nice -n 10 elixir tools/test/instrument_gen_test.exs
    nice -n 10 elixir tools/test/obligation_coverage_test.exs

    cd "$DEVENV_ROOT/julia/VeridianInstruments"
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    nice -n 10 julia --project=test test/runtests.jl
  '';

  # The FRTB sensitivities-based method (specs 11, 11b): the GIRR delta charge
  # against the formulas of MAR21 and the transcribed Table 2.
  scripts.veridian-frtb-check.exec = ''
    set -eu
    export JULIA_PKG_OFFLINE=true

    cd "$DEVENV_ROOT/julia/VeridianFRTB"
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    nice -n 10 julia --project=test test/runtests.jl

    # The book of swaps netted into the charge (spec 11b, D-129).
    cd "$DEVENV_ROOT/julia/VeridianIRSBook"
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    nice -n 10 julia --project=test test/runtests.jl

    # The report of the demonstration book (golden layout test).
    cd "$DEVENV_ROOT/julia/VeridianReport"
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    nice -n 10 julia --project=test test/runtests.jl
    
    # The committed example deliverables must be what the demonstration produces now.
    cd "$DEVENV_ROOT"
    example_tmp="$(mktemp -d)"
    # Removed on every exit, also when a comparison fails (this script has no other EXIT trap).
    trap 'rm -rf "$example_tmp"' EXIT
    veridian-demo-irs 1000 "$example_tmp/irs-demo-report.md" "$example_tmp/irs-demo-submission.md" "$example_tmp/irs-demo-submission.csv" >&2
    for f in irs-demo-report.md irs-demo-submission.md irs-demo-submission.csv; do
      cmp "$example_tmp/$f" "docs/examples/$f" || {
        echo "docs/examples/$f is stale: run veridian-demo-irs 1000 docs/examples/irs-demo-report.md docs/examples/irs-demo-submission.md docs/examples/irs-demo-submission.csv" >&2
        exit 1
      }
    done
    # The collateral call statements of the demonstration book (TASK J9).
    veridian-demo-vm 1000 "$example_tmp/vm-demo-statement.md" >&2
    cmp "$example_tmp/vm-demo-statement.md" "docs/examples/vm-demo-statement.md" || {
      echo "docs/examples/vm-demo-statement.md is stale: run veridian-demo-vm 1000 docs/examples/vm-demo-statement.md" >&2
      exit 1
    }

    # The batch definition and its backward plan (D-122; docs/design/batch-dsl.md).
    cd "$DEVENV_ROOT/julia/VeridianBatch"
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    nice -n 10 julia --project=test test/runtests.jl

    # The variation margin check (specs 32, 32b, 32d; golden cases G-01 to G-31, whose
    # assumed terms are labelled in the tests).
    cd "$DEVENV_ROOT/julia/VeridianCollateral"
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    nice -n 10 julia --project=test test/runtests.jl
  '';

  # The IRS demonstration (D-129): book, batch definition and plan, GIRR delta
  # charge, report. `veridian-demo-irs [n_positions] [output.md]`; prints the
  # report when no file is given. The distributed run is a control-plane test
  # (control_plane/test/veridian/worker/irs_distributed_test.exs).
  scripts.veridian-demo-irs.exec = ''
    set -eu
    export JULIA_PKG_OFFLINE=true
    cd "$DEVENV_ROOT"
    julia --project=julia/VeridianReport/test -e 'using Pkg; Pkg.instantiate()' >&2
    julia --project=julia/VeridianReport/test julia/VeridianReport/bin/demo.jl "$@"
  '';

  # The collateral call statements of the demonstration book, both sides (TASK J9, S-14 and S-15):
  # `veridian-demo-vm [n_positions] [output.md]`; prints the document when no file is given.
  scripts.veridian-demo-vm.exec = ''
    set -eu
    export JULIA_PKG_OFFLINE=true
    cd "$DEVENV_ROOT"
    nice -n 10 julia --project=julia/VeridianReport/test -e 'using Pkg; Pkg.instantiate()' >&2
    nice -n 10 julia --project=julia/VeridianReport/test julia/VeridianReport/bin/demo_vm.jl "$@"
  '';

  # The canonical-form and hash package (D-075, D-082): frozen vectors from the
  # independent Python generator, property tests, Aqua and JET.
  scripts.veridian-julia-test.exec = ''
    set -eu
    export JULIA_PKG_OFFLINE=true

    cd "$DEVENV_ROOT/julia/VeridianCanonical"
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    julia --project=test test/runtests.jl
    veridian-instrument-check
    veridian-frtb-check

    cd "$DEVENV_ROOT/julia/VeridianWorker"
    julia --project=. -e 'using Pkg; Pkg.instantiate()'
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    julia --project=test test/runtests.jl

    cd "$DEVENV_ROOT/julia/VeridianResults"
    julia --project=. -e 'using Pkg; Pkg.instantiate()'
    julia --project=test -e 'using Pkg; Pkg.instantiate()'
    julia --project=test test/runtests.jl
  '';

  # Regenerates the Quint traces the control plane replays (D-059): random runs
  # with action names (--mbt, fixed seed) and the model's scenarios. Commit the
  # result only when the model changes.
  scripts.veridian-traces.exec = ''
    set -eu

    cd "$DEVENV_ROOT"
    out=control_plane/fixtures/traces
    mkdir -p "$out/calc_graph" "$out/calc_graph_scenarios"
    find "$out/calc_graph" "$out/calc_graph_scenarios" -name '*.itf.json' -delete
    quint run models/calculation/calc_graph_instances.qnt --main=calc_graph_fixed \
      --max-steps=40 --max-samples=200 --n-traces=20 --seed=20261120 \
      --out-itf="$out/calc_graph/trace_{seq}.itf.json" --mbt > /dev/null

    tmp="$(mktemp -d)"
    quint test models/calculation/calc_graph_scenarios.qnt --main=calc_graph_fixed \
      --out-itf="$tmp/{test}.itf.json" > /dev/null
    for f in "$tmp"/*.itf.json; do
      n="''${f##*::}"
      cp "$f" "$out/calc_graph_scenarios/$n"
    done
    rm -r "$tmp"

    # The traces are valid for exactly these model files; a test compares.
    # Bytewise file order, as the test sorts them (the shell glob is locale-sorted).
    ls models/calculation/calc_graph*.qnt models/entities.qnt | LC_ALL=C sort | xargs cat | sha256sum | cut -d' ' -f1 \
      > "$out/calc_graph.models.sha256"

    # Dispatch (D-044, D-056, D-092): random runs of the bundled model, and one
    # violating run of the mutant that drops the reaping of reported work items.
    # Quint exits non-zero on the violation, by design; that exit is tolerated
    # only when the trace file was written.
    dout="$out/bundled_dispatch"
    mout="$out/bundled_dispatch_mutant"
    mkdir -p "$dout" "$mout"
    find "$dout" "$mout" -name '*.itf.json' -delete
    quint run models/compute/bundled_dispatch.qnt --main=dispatch \
      --max-steps=40 --max-samples=200 --n-traces=20 --seed=20261201 \
      --out-itf="$dout/trace_{seq}.itf.json" --mbt > /dev/null

    if log="$(quint run models/compute/bundled_dispatch.qnt --main=dispatch_mutant_no_reap \
      --step=deepStep --invariant=noOrphanedReport --max-steps=40 --max-samples=20000 --seed=222 \
      --out-itf="$mout/trace_{seq}.itf.json" --mbt 2>&1)"; then
      echo "UNEXPECTED: no violation in the dispatch mutant" >&2
      exit 1
    fi

    case "$log" in
      *"[violation]"*) echo "expected violation: noOrphanedReport in dispatch_mutant_no_reap" ;;
      *) echo "$log" >&2; echo "FAILED: the dispatch mutant did not run to a violation" >&2; exit 1 ;;
    esac
    if [ ! -e "$mout/trace_0.itf.json" ]; then
      echo "no mutant trace written" >&2
      exit 1
    fi

    sout="$out/bundled_dispatch_scenarios"
    mkdir -p "$sout"
    find "$sout" -name '*.itf.json' -delete
    for name in lossWithReportTest timeoutWithReportTest startTimeoutTest exitRunningTest exitNothingStartedTest lossRunningTest lossNothingStartedTest; do
      tmp="$(mktemp -d)"
      quint test models/compute/bundled_dispatch.qnt --main=dispatch --match="$name" \
        --out-itf="$tmp/{test}.itf.json" > /dev/null
      for f in "$tmp"/*.itf.json; do
        n="''${f##*::}"
        cp "$f" "$sout/$n"
      done
      rm -r "$tmp"
    done
    ls models/compute/bundled_dispatch.qnt models/entities.qnt | LC_ALL=C sort | xargs cat | sha256sum | cut -d' ' -f1 \
      > "$out/bundled_dispatch.models.sha256"

    # Dispatch with the calculation store split (spec 07d, 02b; D-095): random runs of the
    # behaviour with deepStep, so that runs settle, and one violating run per
    # mutant that removes a control, witnessed by the property that guards it
    # (as in veridian-quint-check). mutant no_held_back has no violated property
    # (its witness holds), so its fixture is the first run of the seed below that
    # refuses a calculation node: the replay must diverge there.
    lout="$out/dispatch_calc_store"
    lmout="$out/dispatch_calc_store_mutants"
    mkdir -p "$lout" "$lmout"
    find "$lout" "$lmout" -name '*.itf.json' -delete
    quint run models/compute/dispatch_calc_store.qnt --main=dispatch_calc_store --step=deepStep \
      --max-steps=40 --max-samples=200 --n-traces=20 --seed=20261203 \
      --out-itf="$lout/trace_{seq}.itf.json" --mbt > /dev/null

    lmut() {
      name="$1" prop="$2" seed="$3"
      if log="$(quint run models/compute/dispatch_calc_store.qnt --main=dispatch_calc_store_mutant_$name \
        --invariant="$prop" --max-samples=5000 --max-steps=60 --seed="$seed" \
        --out-itf="$lmout/''${name}_{seq}.itf.json" --mbt 2>&1)"; then
        echo "UNEXPECTED: no violation of $prop in the $name mutant" >&2; exit 1
      fi
      case "$log" in
        *"[violation]"*) echo "expected violation: $prop in dispatch_calc_store_mutant_$name" ;;
        *) echo "$log" >&2; echo "FAILED: no verdict on $prop in $name" >&2; exit 1 ;;
      esac
    }

    lmut no_room computingHasWorkItem 11
    lmut no_guard noStaleCount 12
    lmut send_counts attemptsMatchCounts 13
    lmut count_all countsOnlyAttributed 14
    lmut no_recover computingHasWorkItem 15
    ntmp="$(mktemp -d)"
    quint run models/compute/dispatch_calc_store.qnt --main=dispatch_calc_store_mutant_no_held_back --step=deepStep \
      --max-steps=40 --max-samples=200 --n-traces=20 --seed=20261202 \
      --out-itf="$ntmp/trace_{seq}.itf.json" --mbt > /dev/null

    # The first run that refuses a calculation node: without the release it never settles, so
    # the replay must diverge there (the trace is not fixed by its index).
    nh=""
    for f in "$ntmp"/trace_*.itf.json; do
      if grep -q '"refuseFresh"' "$f"; then nh="$f"; break; fi
    done
    if [ -z "$nh" ]; then echo "FAILED: no no_held_back trace refuses a calculation node" >&2; exit 1; fi
    cp "$nh" "$lmout/no_held_back.itf.json"
    rm -r "$ntmp"

    # Calculation store fence (D-104, D-106): random runs of the behaviour, and one violating run
    # per seed of the mutant that ignores the keys. Written where the replay test reads
    # them (control_plane/test/veridian/calc_store_fence_replay_test.exs).
    fout="control_plane/test/fixtures/traces/calc_store_fence"
    fmout="control_plane/test/fixtures/traces/calc_store_fence_mutants"
    mkdir -p "$fout" "$fmout"
    find "$fout" "$fmout" -name '*.itf.json' -delete
    quint run models/compute/calc_store_fence.qnt --main=calc_store_fence \
      --max-steps=40 --max-samples=200 --n-traces=20 --seed=20261208 \
      --out-itf="$fout/trace_{seq}.itf.json" --mbt > /dev/null

    for seed in 1 2; do
      if log="$(quint run models/compute/calc_store_fence.qnt --main=calc_store_fence_mutant_no_fence \
        --invariant=countedOncePerKey --max-samples=5000 --max-steps=60 --seed="$seed" \
        --out-itf="$fmout/no_fence_seed$seed.itf.json" --mbt 2>&1)"; then
        echo "UNEXPECTED: no violation of countedOncePerKey in the no_fence mutant" >&2; exit 1
      fi
      case "$log" in
        *"[violation]"*) echo "expected violation: countedOncePerKey in calc_store_fence_mutant_no_fence (seed $seed)" ;;
        *) echo "$log" >&2; echo "FAILED: no verdict on countedOncePerKey (seed $seed)" >&2; exit 1 ;;
      esac
      if [ ! -e "$fmout/no_fence_seed$seed.itf.json" ]; then
        echo "no mutant trace written (seed $seed)" >&2; exit 1
      fi
    done

    # Host supply (increment 6, WP6; D-102 to D-116): random runs of the behaviour
    # by fixed seed, and one violating run per gated mutant (the property that
    # spec-check.nix names for it, seed 1). Replayed by
    # control_plane/test/veridian/host_supply_replay_test.exs. Mutants whose gate
    # is a scenario test (count_gone_in_array, presence_gated_fence, lost_frees_retiring,
    # retired_guard, reply_at_arrival) have no violating run here.
    hout="$out/host_supply"
    hmout="$out/host_supply_mutants"
    mkdir -p "$hout" "$hmout"
    find "$hout" "$hmout" -name '*.itf.json' -delete

    # Seed 3: its 20 runs contain selfFenceNoReply (in trace_15, step 22, a due host
    # with no room) and receiveAck (in 2 runs); the scenario runs below supply the rest.
    quint run models/compute/host_supply.qnt --main=host_supply \
      --max-steps=40 --max-samples=200 --n-traces=20 --seed=3 \
      --out-itf="$hout/trace_{seq}.itf.json" --mbt > /dev/null

    # The seed (default 1) is the first one whose violating run has the property
    # observable before any action the replay cannot perform (jobEnds, hostDown, ...).
    hmut() {
      name="$1" prop="$2" seed="''${3:-1}"
      if log="$(quint run models/compute/host_supply.qnt --main=host_supply_mutant_$name \
        --invariant="$prop" --max-samples=5000 --max-steps=60 --seed="$seed" \
        --out-itf="$hmout/''${name}_{seq}.itf.json" --mbt 2>&1)"; then
        echo "UNEXPECTED: no violation of $prop in the $name mutant" >&2; exit 1
      fi
      case "$log" in
        *"[violation]"*) echo "expected violation: $prop in host_supply_mutant_$name" ;;
        *) echo "$log" >&2; echo "FAILED: no verdict on $prop in $name" >&2; exit 1 ;;
      esac
      if [ ! -e "$hmout/''${name}_0.itf.json" ]; then
        echo "no mutant trace written: $name" >&2; exit 1
      fi
      mv "$hmout/''${name}_0.itf.json" "$hmout/$name.itf.json"
      find "$hmout" -name "''${name}_*.itf.json" -delete
    }

    hmut no_grace_release unheardFreedAfterGrace 2
    hmut accept_gone_heartbeat goneNeverServes
    hmut no_self_fence selfFenceFirst
    hmut timeout_equal_cp selfFenceFirst
    hmut release_on_zero_live releasedOnlyWhenJobEnded
    hmut duplicate_restart_work_item oneOpenWorkItem
    hmut restart_keeps_assign noWorkItemOnDeadId 3
    hmut room_ignores_retired withinArray
    hmut thaw_no_fence noExecOnGoneAfterDue 10

    # Scenario runs (the model's own witnesses): one trace per run of host_supply_tests.
    # The replay takes their actions from the run's .then chain, one per state.
    hsout="$out/host_supply_scenarios"
    mkdir -p "$hsout"
    find "$hsout" -name '*.itf.json' -delete
    tmp="$(mktemp -d)"
    quint test models/compute/host_supply_scenarios.qnt --main=host_supply_tests \
      --out-itf="$tmp/{test}.itf.json" > /dev/null

    for f in "$tmp"/*.itf.json; do
      n="''${f##*::}"
      cp "$f" "$hsout/$n"
    done
    rm -r "$tmp"

    # The traces are valid for exactly these model files; a test compares.
    ls models/compute/host_supply.qnt models/compute/host_supply_scenarios.qnt models/entities.qnt | LC_ALL=C sort | xargs cat | sha256sum | cut -d' ' -f1 \
      > "$out/host_supply.models.sha256"

    # Collateral call lifecycle (spec 32c, 32c-b; D-144). Replayed by collateral_call_replay_test.exs
    # and collateral_call_store_replay_test.exs (control_plane/test/veridian/).
    cout="$out/collateral_call"; csout="$out/collateral_call_scenarios"; cmout="$out/collateral_call_mutants"
    mkdir -p "$cout" "$csout" "$cmout"; find "$cout" "$csout" "$cmout" -name '*.itf.json' -delete
    quint run models/collateral/collateral_call.qnt --main=collateral_call --max-steps=60 --max-samples=200 \
      --n-traces=20 --seed=20261223 --out-itf="$cout/trace_{seq}.itf.json" --mbt > /dev/null
    cmut() {  # a violating random run of a mutant gated by a property
      name="$1" prop="$2" seed="''${3:-1}"
      if log="$(quint run models/collateral/collateral_call.qnt --main=collateral_call_mutant_$name \
        --invariant="$prop" --max-samples=20000 --max-steps=60 --seed="$seed" \
        --out-itf="$cmout/''${name}_{seq}.itf.json" --mbt 2>&1)"; then
        echo "UNEXPECTED: no violation of $prop in the $name mutant" >&2; exit 1; fi
      case "$log" in *"[violation]"*) echo "expected violation: $prop in $name" ;;
        *) echo "$log" >&2; echo "FAILED: no verdict on $prop in $name" >&2; exit 1 ;; esac
      [ -e "$cmout/''${name}_0.itf.json" ] || { echo "no mutant trace written: $name" >&2; exit 1; }
      mv "$cmout/''${name}_0.itf.json" "$cmout/$name.itf.json"; find "$cmout" -name "''${name}_*.itf.json" -delete
    }
    cscen() {  # the failing scenario of a mutant gated by a scenario (QNT508 expected)
      name="$1" test="$2" tmp="$(mktemp -d)"
      quint test models/collateral/collateral_call_scenarios.qnt --main=collateral_call_tests_$name \
        --match="$test" --out-itf="$tmp/{test}.itf.json" > /dev/null 2>&1 || true
      f="$(ls "$tmp"/*.itf.json 2>/dev/null | head -n 1)"
      [ -n "$f" ] || { echo "FAILED: no trace for the $name mutant ($test)" >&2; exit 1; }
      cp "$f" "$cmout/$name.itf.json"; rm -r "$tmp"
    }
    cmut no_supersede oneOpenCollateralCallPerKey; cmut drop_early_confirmation confirmationNeverLost
    cmut arrival_order balanceBreakIffMismatch; cmut over_instruct settledWithinAgreed
    cscen count_duplicate duplicateConfirmationTest; cscen supersede_pending supersedeRefusedWhenPendingTest
    cscen fail_reverses lateFailAfterSettledTest; cscen stale_break breakClearedAfterConfirmationTest
    cscen undisputed_held undisputedMovesTest; cscen settle_early partialSettleStaysAgreedTest
    tmp="$(mktemp -d)"
    quint test models/collateral/collateral_call_scenarios.qnt --main=collateral_call_tests \
      --out-itf="$tmp/{test}.itf.json" > /dev/null
    for f in "$tmp"/*.itf.json; do n="''${f##*/}"; n="''${n##*::}"; cp "$f" "$csout/$n"; done; rm -r "$tmp"
    ls models/collateral/collateral_call*.qnt models/entities.qnt | LC_ALL=C sort | xargs cat | sha256sum \
      | cut -d' ' -f1 > "$out/collateral_call.models.sha256"
  '';

  # Calculation store measurements (D-073, D-078, D-079): not part of any gate. Wall time
  # on a shared machine is not to be trusted; veridian-calc-store-cost reports counts
  # and CPU time instead.
  scripts.veridian-calc-store-bench.exec = ''
    set -eu
    cd "$DEVENV_ROOT/control_plane"
    export MIX_ENV=test
    ${withPostgres}
    ${freshDb}
    mix run bench/calc_store_bench.exs
  '';

  scripts.veridian-calc-store-cost.exec = ''
    set -eu
    cd "$DEVENV_ROOT/control_plane"
    export MIX_ENV=test
    ${withPostgres}
    ${freshDb}
    mix run bench/calc_store_cost.exs
  '';

  # Durable commits (fsync and synchronous commit on): the figure the 1,000
  # calculation nodes/s target is judged on (D-044). Bundle calls only.
  scripts.veridian-calc-store-bench-durable.exec = ''
    set -eu

    cd "$DEVENV_ROOT/control_plane"
    export MIX_ENV=test
    ${withPostgres}

    # Durable commits for this run; withPostgres undoes it on exit.
    for setting in fsync synchronous_commit full_page_writes; do
      psql -qX -d postgres -c "ALTER SYSTEM SET $setting = on"
    done
    
    psql -qX -d postgres -c 'SELECT pg_reload_conf()' > /dev/null
    ${freshDb}
    mix run bench/calc_store_bench_durable.exs
  '';
}
