# The specification gate (D-055): Allium CLI, Quint, and the two check scripts.
# Imported by devenv.nix in this repository and by the release tree, so both
# run the same checks.
{
  pkgs,
  inputs,
  ...
}: let
  naerskLib = pkgs.callPackage inputs.naersk {};

  # Allium CLI, built from the crates.io release.
  alliumCli = let
    version = "3.7.2";
    crate = pkgs.fetchurl {
      url = "https://static.crates.io/crates/allium-cli/allium-cli-${version}.crate";
      hash = "sha256-zNmulhUcNcattLs02pxQY91GKHNKReJd7XgnQniGLG8=";
    };
  in
    naerskLib.buildPackage {
      pname = "allium-cli";
      inherit version;
      src = pkgs.runCommand "allium-cli-${version}-src" {} ''
        mkdir -p "$out"
        tar -xzf ${crate} -C "$out" --strip-components=1
      '';
      singleStep = true;
    };
in {
  packages = [
    alliumCli

    # Executable protocol models (Quint, TLA+ semantics): `quint run`
    # simulates offline; `quint verify` also needs Apalache, which nixpkgs
    # does not package (it is fetched on first use).
    pkgs.quint
  ];

  # Typechecks the Quint models under models/ and simulates their invariants.
  # VERIDIAN_QUINT_RUNS (default 20000) is the number of random runs per check.
  scripts.veridian-quint-check.exec = ''
    set -eu
    runs="''${VERIDIAN_QUINT_RUNS:-20000}"
    # model_path <stem>: the model file for a stem, in its group directory
    # (models/<group>/<stem>.qnt, D-120); entities lives at the models root.
    model_path() {
      if [ "$1" = entities ]; then echo models/entities.qnt; return 0; fi
      set -- models/*/"$1".qnt
      if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
        echo "no unique model file for $1" >&2; return 1
      fi
      echo "$1"
    }
    # run <model stem> <instance> <property> [quint flags]: succeeds when no
    # violation is found.
    run() {
      model="$1" instance="$2" property="$3"; shift 3
      file="$(model_path "$model")"
      t0=$SECONDS rc=0
      if veil_covers "$model" "$@"; then
        veil_verify "$file" "$instance" "$property" || rc=$?
        timing veil "$model $instance $property" "$t0"
      else
        quint run "$file" --main="$instance" --invariant="$property" \
          --max-samples="$runs" --max-steps=60 --verbosity=1 "$@" || rc=$?
        timing run "$model $instance $property" "$t0"
      fi
      return "$rc"
    }
    # Veil (D-125), opt-in with VERIDIAN_VEIL=1: an exhaustive check by Veil
    # replaces the random simulation of the properties of the models that Veil
    # translates and checks fast (docs/design/veil-spike.md). Needs
    # veridian-lean-build (nix/veil.nix). No silent fallback: when Veil is asked
    # for and fails to give a verdict, the gate fails. Runs with extra quint flags
    # (--step, --seed) stay on the simulator.
    veil_models="shared_inputs release_impact scenario_register"
    veil_covers() {
      [ "''${VERIDIAN_VEIL:-}" = 1 ] || return 1
      m="$1"; shift
      [ "$#" -eq 0 ] || return 1
      case " $veil_models " in *" $m "*) return 0 ;; esac
      return 1
    }
    # veil_verify <file> <instance> <property>: prints [violation] when Veil
    # finds a counterexample (same marker as quint run), fails on any other error.
    veil_verify() {
      cli="''${DEVENV_STATE:?VERIDIAN_VEIL needs devenv}/quint-lean/quint/dist/src/cli.js"
      [ -f "$cli" ] || { echo "VERIDIAN_VEIL=1: run veridian-lean-build first"; return 2; }
      timeout 1800 veridian-lean-shell node "$cli" verify "$1" --main="$2" \
        --invariant="$3" --backend veil
    }
    # timing <kind> <label> <start seconds>: with VERIDIAN_GATE_TIMING set to a
    # file, appends "kind seconds label" (profiling only, no effect otherwise).
    timing() {
      [ -z "''${VERIDIAN_GATE_TIMING:-}" ] ||
        echo "$1 $((SECONDS - $3)) $2" >> "$VERIDIAN_GATE_TIMING"
    }
    # must_hold / must_fail: the second is a negative control or a witness.
    must_hold_raw() { run "$@"; }
    # A control passes only when Quint reports the violation or the failed
    # scenario itself: any other error (unknown instance or property, a crash)
    # fails the gate. Expected violations print one line, so that "violated" in
    # the log always means a real problem.
    must_fail_raw() {
      if log="$(run "$@" 2>&1)"; then
        echo "UNEXPECTED: no violation of $3 in $2"; exit 1
      fi
      case "$log" in
        *"[violation]"*) echo "expected violation: $3 in $2" ;;
        *) echo "$log"; echo "FAILED: no verdict on $3 in $2"; exit 1 ;;
      esac
    }
    # must_pass_tests <model file> <instance> [quint test options]: at least one
    # scenario runs and none fails. quint test exits 0 when --match selects
    # nothing, so a renamed scenario must not read as a pass.
    must_pass_tests_raw() {
      file="$(model_path "$1")" main="$2"; shift 2
      status=0 t0=$SECONDS
      log="$(quint test "$file" --main="$main" "$@" 2>&1)" || status=$?
      timing test "$file $main $*" "$t0"
      echo "$log"
      if [ "$status" -ne 0 ] || ! echo "$log" | grep -qE '[1-9][0-9]* passing'; then
        echo "FAILED: scenarios must run and pass in $main $*"; exit 1
      fi
    }
    # must_fail_test <model file> <instance> <scenario>: the scenario must run
    # and fail on an assertion (QNT508), not for any other reason.
    must_fail_test_raw() {
      if log="$(quint test "$(model_path "$1")" --main="$2" --match="$3" 2>&1)"; then
        echo "UNEXPECTED: scenario $3 passes in $2"; exit 1
      fi
      if echo "$log" | grep -q "::$3 failed" && echo "$log" | grep -q QNT508; then
        echo "expected failure: scenario $3 in $2"
      else
        echo "$log"; echo "FAILED: no verdict on scenario $3 in $2"; exit 1
      fi
    }
    # Cache of passed checks, opt-in: VERIDIAN_CHECK_CACHE=<directory>. A check
    # that passed is skipped while nothing it depends on has changed. The key is
    # the hash of the check (kind, model, instance, property, flags), the run
    # budget, the Veil switch, the Quint version, and the text of every model it
    # can read: the .qnt files of its group directory (instances, scenarios and
    # the model import only each other) and models/entities.qnt. Only a pass is
    # stored; a failure always reruns. Any other change (the gate's own logic,
    # a tool other than Quint) is not in the key: clear the directory then.
    cache_dir="''${VERIDIAN_CHECK_CACHE:-}"
    [ -z "$cache_dir" ] || mkdir -p "$cache_dir"
    quint_version="$(quint --version 2>&1 | head -1)"
    # cache_key <kind> <model stem> <args...>
    cache_key() {
      kind="$1" stem="$2"; shift 2
      dir="$(dirname "$(model_path "$stem")")"
      {
        cat "$dir"/*.qnt models/entities.qnt
        echo "$kind $stem $* runs=$runs veil=''${VERIDIAN_VEIL:-} $quint_version"
      } | sha256sum | cut -c1-40
    }
    # cached <kind> <check function> <model stem> <args...>
    cached() {
      kind="$1" fn="$2"; shift 2
      if [ -z "$cache_dir" ]; then "$fn" "$@"; return; fi
      key="$(cache_key "$kind" "$@")"
      if [ -f "$cache_dir/$key" ]; then
        echo "cached: $kind $*"; timing cached "$kind $*" "$SECONDS"; return 0
      fi
      "$fn" "$@" && : > "$cache_dir/$key"
    }
    must_hold() { cached must_hold must_hold_raw "$@"; }
    must_fail() { cached must_fail must_fail_raw "$@"; }
    must_pass_tests() { cached must_pass_tests must_pass_tests_raw "$@"; }
    must_fail_test() { cached must_fail_test must_fail_test_raw "$@"; }
    # Shared entities (D-117): models/entities.qnt holds the entity types and the
    # universes. No other model redefines one of its types or declares a const
    # there; each model in entities_migrated imports it and declares each
    # registered universe it has as NAME: Set[Type]. Every model file is listed;
    # the instance, scenario and timing files import entities through their model.
    entities_migrated="host_supply dispatch_calc_store calc_store_fence bundled_dispatch calc_graph ephemeral_tier shared_inputs pnl_explain release_gate release_impact scenario_register collateral_call"
    ent=models/entities.qnt
    if grep -Eq '^[[:space:]]*const ' "$ent"; then
      echo "entities: a const in $ent (QNT404 when re-exported)"; exit 1
    fi
    ent_types="$(sed -n 's/^  type \([A-Za-z]*\) =.*/\1/p' "$ent")"
    uni="$(mktemp)"
    sed -n 's%^// universe: \([A-Z_]*\) \([A-Za-z]*\)$%\1 \2%p' "$ent" > "$uni"
    if [ ! -s "$uni" ]; then echo "entities: no universe registry in $ent"; exit 1; fi
    for m in models/*/*.qnt; do
      for t in $ent_types; do
        if grep -Eq "^[[:space:]]*type $t([[:space:]=]|\$)" "$m"; then
          echo "entities: $m redefines the entity type $t"; exit 1
        fi
      done
    done
    for name in $entities_migrated; do
      m="$(model_path "$name")"
      if ! grep -Eq '^[[:space:]]*import entities\.\* from "\.\./entities"' "$m"; then
        echo "entities: $m does not import entities"; exit 1
      fi
      while read -r u t; do
        decl="$(grep -E "^[[:space:]]*(pure )?(val|const) $u\b" "$m" || true)"
        bad="$(echo "$decl" | grep -Ev "(val|const) $u: Set\[$t\]" || true)"
        if [ -n "$bad" ]; then
          echo "entities: $m declares $u other than as $u: Set[$t]:"; echo "$bad"; exit 1
        fi
      done < "$uni"
    done
    rm -f "$uni"
    echo "entities: clean"

    # Ordinal lint (D-121, amended): ids are 0-based. A line is a violation unless
    # it carries `// ordinal-ok: <reason>` (read from the original line). Rules:
    # dotto: `.to(` outside entities (use idsOf); universe: a literal int Set for a
    # registered universe, typed or not (use a builder); get0: `.get(0)`; tuple0:
    # a tuple key `((0, ...))`, as in get((0, n)); map0: a Map key `Map(0 -> ...)`,
    # `, 0 ->` or a line starting `0 ->`; field0:
    # a record field `t: 0`; eqfirst: `id == 0|1` (and != >= <= < >) on an id-like
    # name; mirror: `0 == id`, `1 <= id` and the other comparators. Id-like names:
    # n h w calcNode host alloc workItem wi t req r release version id key rel tid rid, and
    # any camelCase name ending in Id or Key (calcNodeId, nextKey). Comments are stripped
    # before matching. grep status 2 (error) fails the gate; status 1 (no match) is fine.
    # Not seen: literal non-first ids (`== Set(1)`), other bare names (k, d, time),
    # aliases (`val x = 0` then `x == id`), and ids built by arithmetic.
    ordinal_lint() {
      ol_bad=0
      ol_wd="$(mktemp -d)" || return 2
      ol_names='n|h|w|calcNode|host|alloc|workItem|wi|t|req|r|release|version|id|key|rel|tid|rid'
      ol_id="(($ol_names)|[a-z][A-Za-z0-9]*(Id|Key))"
      ol_b='(^|[^A-Za-z0-9_])'
      ol_e='([^A-Za-z0-9_]|$)'
      ol_n='([^0-9]|$)'
      ol_cmp='(==|!=|>=|<=|<|>)'
      ol_check() { # ol_check <rule> <ERE>: untagged matches in the comment-free $ol_f
        ol_rc=0
        grep -nE "$2" "$ol_wd/code" > "$ol_wd/hit" || ol_rc=$?
        if [ "$ol_rc" -gt 1 ]; then echo "ordinal lint: grep failed (status $ol_rc) on $ol_f, rule $1"; return 2; fi
        # FILENAME, not NR==FNR: with an empty tag file NR==FNR stays true for the
        # hit file and every hit would be taken for a tag (no violation ever shown).
        awk -F: 'FILENAME == ARGV[1] { tagged[$1] = 1; next } !($1 in tagged)' "$ol_wd/tag" "$ol_wd/hit" > "$ol_wd/viol"
        if [ -s "$ol_wd/viol" ]; then sed "s|^|$ol_f:$1:|" "$ol_wd/viol"; ol_bad=1; fi
        return 0
      }
      for ol_f in "$@"; do
        sed 's://.*$::' "$ol_f" > "$ol_wd/code" || return 2
        ol_rc=0
        grep -nE 'ordinal-ok:' "$ol_f" > "$ol_wd/tag" || ol_rc=$?
        if [ "$ol_rc" -gt 1 ]; then echo "ordinal lint: grep failed (status $ol_rc) on $ol_f"; return 2; fi
        ol_check dotto '\.to\(' || return 2
        ol_check universe '\b(HOSTS|ALLOCS|WORK_ITEMS|CALC_NODES|REQS|RELEASES|VERSIONS|SHARED_INPUTS|POSITIONS|COLLATERAL_CALLS|SETTLEMENTS)\b[^=]*=[[:space:]]*Set\([[:space:]]*-?[0-9]' || return 2
        ol_check get0 '\.get\([[:space:]]*0[[:space:]]*\)' || return 2
        ol_check tuple0 '\(\([[:space:]]*0[[:space:]]*,' || return 2
        ol_check map0 '(Map\(|,|^)[[:space:]]*0[[:space:]]*->' || return 2
        ol_check field0 "$ol_b$ol_id[[:space:]]*:[[:space:]]*[01]$ol_n" || return 2
        ol_check eqfirst "$ol_b$ol_id[[:space:]]*$ol_cmp[[:space:]]*[01]$ol_n" || return 2
        ol_check mirror "$ol_b[01][[:space:]]*$ol_cmp[[:space:]]*$ol_id$ol_e" || return 2
      done
      rm -rf "$ol_wd"
      return "$ol_bad"
    }
    # The gate: every model but entities (status 1 = violations, 2 = lint error).
    # ol_status, not ol_rc: the function uses ol_rc inside and leaves it at 1.
    ol_status=0
    ordinal_lint $(ls models/*/*.qnt) || ol_status=$?
    if [ "$ol_status" -ne 0 ]; then
      echo "ordinal lint: failed (status $ol_status): violations above, or a lint error (0-based ids: idsOf, firstId, isFirst, NO_*)"; exit 1
    fi
    # Self-test: every rule class has a negative control that must be rejected
    # with status 1 exactly (a lint error, status 2, must not count as a rejection),
    # and a clean file with a comment and a tagged line must pass.
    ol_tmp="$(mktemp -d)"
    printf '%s\n' 'module dotto {' '  val U = 1.to(3)' '}' > "$ol_tmp/dotto.qnt"
    printf '%s\n' 'module universe_typed {' '  pure val HOSTS: Set[HostId] = Set(1, 2)' '}' > "$ol_tmp/universe_typed.qnt"
    printf '%s\n' 'module universe_plain {' '  const REQS = Set(1, 2, 3)' '}' > "$ol_tmp/universe_plain.qnt"
    printf '%s\n' 'module get0 {' '  val g = st.get(0) > 0' '}' > "$ol_tmp/get0.qnt"
    printf '%s\n' 'module tuple0 {' '  val s = stepSt.get((0, 1))' '}' > "$ol_tmp/tuple0.qnt"
    printf '%s\n' 'module map0 {' '  val m = Map(0 -> 1)' '}' > "$ol_tmp/map0.qnt"
    printf '%s\n' 'module field0 {' '  val x = { t: 0, h: NO_HOST }' '}' > "$ol_tmp/field0.qnt"
    printf '%s\n' 'module eqfirst {' '  val isFirst = host == 1' '}' > "$ol_tmp/eqfirst.qnt"
    printf '%s\n' 'module eqfirst_camel {' '  val f = calcNodeId == 1' '}' > "$ol_tmp/eqfirst_camel.qnt"
    printf '%s\n' 'module eqfirst_calc_node {' '  val f = calcNode == 1' '}' > "$ol_tmp/eqfirst_calc_node.qnt"
    printf '%s\n' 'module mirror {' '  val f = 1 <= hostId' '}' > "$ol_tmp/mirror.qnt"
    printf '%s\n' 'module clean {' '  val U = idsOf(3)' '  // a comment: calcNodeId == 1 and 1.to(3) are not code' '  val c = n == 0  // ordinal-ok: n is a count here, not an id' '}' > "$ol_tmp/clean.qnt"
    ol_self() { # ol_self <file> <reject|pass>
      ol_status=0; ordinal_lint "$1" > /dev/null || ol_status=$?
      if [ "$2" = reject ] && [ "$ol_status" -ne 1 ]; then echo "ordinal lint self-test: $1 not rejected (status $ol_status)"; rm -rf "$ol_tmp"; exit 1; fi
      if [ "$2" = pass ] && [ "$ol_status" -ne 0 ]; then echo "ordinal lint self-test: $1 not accepted (status $ol_status)"; rm -rf "$ol_tmp"; exit 1; fi
    }
    ol_self "$ol_tmp/dotto.qnt" reject
    ol_self "$ol_tmp/universe_typed.qnt" reject
    ol_self "$ol_tmp/universe_plain.qnt" reject
    ol_self "$ol_tmp/get0.qnt" reject
    ol_self "$ol_tmp/tuple0.qnt" reject
    ol_self "$ol_tmp/map0.qnt" reject
    ol_self "$ol_tmp/field0.qnt" reject
    ol_self "$ol_tmp/eqfirst.qnt" reject
    ol_self "$ol_tmp/eqfirst_camel.qnt" reject
    ol_self "$ol_tmp/eqfirst_calc_node.qnt" reject
    ol_self "$ol_tmp/mirror.qnt" reject
    ol_self "$ol_tmp/clean.qnt" pass
    rm -rf "$ol_tmp"
    echo "ordinal lint: clean; 12 self-test controls behaved (11 rejected, 1 accepted)"

    for m in models/entities.qnt models/*/*.qnt; do
      quint typecheck "$m"
    done

    # Bundled dispatch (spec 07). Without the reap the stranded report appears
    # again, so the property has teeth; some run settles every calculation node.
    must_hold bundled_dispatch dispatch safety
    must_hold bundled_dispatch dispatch noOrphanedReport

    # Frequent faults end most runs early: deepStep makes them rarer. The fixed
    # seed keeps the control's verdict and duration the same from run to run.
    must_fail bundled_dispatch dispatch_mutant_no_reap noOrphanedReport \
      --step=deepStep --seed=6
    (runs=$((runs / 4)); must_hold bundled_dispatch dispatch safety --step=deepStep)
    must_fail bundled_dispatch dispatch notAllSettled

    # Random runs rarely lose a worker that holds a report: a stated scenario.
    must_pass_tests bundled_dispatch dispatch --match=lossWithReportTest
    must_fail_test bundled_dispatch dispatch_mutant_no_reap lossWithReportTest

    # Timeouts (D-094): only the work item that timed out is counted.
    must_hold bundled_dispatch dispatch unattributedUncounted
    must_fail bundled_dispatch dispatch_mutant_count_all unattributedUncounted
    must_pass_tests bundled_dispatch dispatch --match=timeoutWithReportTest
    must_pass_tests bundled_dispatch dispatch --match=startTimeoutTest
    must_fail_test bundled_dispatch dispatch_mutant_count_all timeoutWithReportTest
    must_fail_test bundled_dispatch dispatch_mutant_count_all startTimeoutTest

    # Worker exit and host loss (D-094 for exits and losses): the running work item
    # is the only one counted; with nothing started, a loss counts no attempt and an
    # exit counts an attempt against the work item due next. The count-all mutant must fail each.
    must_pass_tests bundled_dispatch dispatch --match=exitRunningTest
    must_pass_tests bundled_dispatch dispatch --match=exitNothingStartedTest
    must_pass_tests bundled_dispatch dispatch --match=lossRunningTest
    must_pass_tests bundled_dispatch dispatch --match=lossNothingStartedTest
    must_fail_test bundled_dispatch dispatch_mutant_count_all exitRunningTest
    must_fail_test bundled_dispatch dispatch_mutant_count_all exitNothingStartedTest
    must_fail_test bundled_dispatch dispatch_mutant_count_all lossRunningTest
    must_fail_test bundled_dispatch dispatch_mutant_count_all lossNothingStartedTest

    # Release gate (specs 05, 21). Each mutant removes one control or reverts a
    # decision and must break the property that guards it (all_models: D-058,
    # a release that changes no model is never refused by the model gate).
    # The last two are witnesses: a release can be activated, and a release
    # that changes a model can be refused by the model gate alone.
    must_hold release_gate gate safety
    must_fail release_gate gate_mutant_no_gate gateHeldAtActivation
    must_fail release_gate gate_mutant_no_supersede oneActive
    must_fail release_gate gate_mutant_no_review reviewedProduction
    must_fail release_gate gate_mutant_all_models noGateRefusalWithoutChange
    must_fail release_gate gate notActivated
    must_fail release_gate gate notRefusedByGateAlone

    # Calculation graph (spec 02, D-061, D-062). The fixed instance is the
    # behaviour. Each mutant removes one control: no_stampede is caught by a
    # property in random runs; dup_remat and remat_broken (spec 02 as written
    # before D-062) need about 20 steps, so each must fail its own scenario.
    # Witnesses must be violated.
    must_hold calc_graph_instances calc_graph_fixed safety
    must_fail calc_graph_instances calc_graph_mutant_no_stampede oneInFlight
    must_fail calc_graph_instances calc_graph_fixed notUnfulfilled
    must_fail calc_graph_instances calc_graph_fixed notMemoHit
    must_fail calc_graph_instances calc_graph_fixed notAttached
    must_fail calc_graph_instances calc_graph_fixed notRematerialised
    must_fail calc_graph_instances calc_graph_fixed notRetried
    must_fail calc_graph_instances calc_graph_fixed notFailedCalcNode
    must_pass_tests calc_graph_scenarios calc_graph_fixed
    must_fail_test calc_graph_scenarios calc_graph_mutant_dup_remat purgedTwiceTest
    must_fail_test calc_graph_scenarios calc_graph_mutant_remat_broken brokenCalcNodeTest

    # D-063: a lost recomputation is retried, then ends its waiting steps.
    must_fail_test calc_graph_scenarios calc_graph_mutant_remat_lost lostRematWaiterTest

    # Ephemeral tier (spec 23, D-066). Each mutant removes one control and
    # must break the property that guards it; the witness must be violated.
    must_hold ephemeral_tier tier safety
    must_fail ephemeral_tier tier_mutant_no_cascade durablePrereqsDurable
    must_fail ephemeral_tier tier_mutant_no_promote durableUsesDurable
    must_fail ephemeral_tier tier_mutant_no_running_guard runningCalcNodePresent
    must_fail ephemeral_tier tier_mutant_no_dep_guard noDangling
    must_fail ephemeral_tier tier_mutant_no_evict capHolds
    must_fail ephemeral_tier tier notPromoted

    # Release impact gate (specs 24 and 05, D-067). Each mutant removes one
    # control and must break the property that guards it.
    must_hold release_impact impact safety
    must_fail release_impact impact_mutant_no_base_stale gateHeldAtActivation
    must_fail release_impact impact_mutant_no_gate gateHeldAtActivation
    must_fail release_impact impact_mutant_no_signer_check signerIndependent
    must_fail release_impact impact_mutant_no_open_check noOpenAtSignOff
    must_fail release_impact impact notActivatedAfterImpact

    # Scenario register (spec 25, D-068). Each mutant removes one control.
    must_hold scenario_register register safety
    must_fail scenario_register register_mutant_no_signer_check approverIndependent
    must_fail scenario_register register_mutant_edit_after_submit contentFrozen
    must_fail scenario_register register_mutant_run_any_status runsOnlyApproved
    must_fail scenario_register register_mutant_no_retire_clear scheduledApproved
    must_fail scenario_register register_mutant_no_replace oneScheduled
    must_fail scenario_register register notScheduled

    # P&L runs and residual review (spec 26, D-069). Each mutant removes one control.
    must_hold pnl_explain pnl safety
    must_fail pnl_explain pnl_mutant_no_prior_check computedHasPrior
    must_fail pnl_explain pnl_mutant_bad_residual residualConsistent
    must_fail pnl_explain pnl_mutant_no_independence acceptorIndependent
    must_fail pnl_explain pnl_mutant_no_alert overdueAlerted
    must_fail pnl_explain pnl_mutant_no_supersede oneCurrent
    must_fail pnl_explain pnl notAccepted

    # Shared layers of the plan (spec 02e, D-077). Each mutant removes one
    # control and must break the property that guards it; the witness must be
    # violated.
    must_hold shared_inputs inputs safety
    must_fail shared_inputs inputs_mutant_no_stages sharedInputAfterPrerequisites
    must_fail shared_inputs inputs_mutant_every_host_computes oneComputationPerSharedInput
    must_fail shared_inputs inputs_mutant_cold_hosts dependentsRunOnWarmHosts
    must_fail shared_inputs inputs_mutant_mixed_bundles bundleSharesSharedInputs
    must_fail shared_inputs inputs_mutant_no_cache payloadFetchedOncePerHost
    must_fail shared_inputs inputs notAllDone

    # Dispatch with the calculation store and the dispatcher split (spec 07d, 02b; D-095
    # backpressure). Witnesses and the held-back control use deepStep, which
    # makes faults rarer (see the model). Each mutant removes one control.
    (runs=5000; must_hold dispatch_calc_store dispatch_calc_store safety)
    (runs=5000; must_hold dispatch_calc_store dispatch_calc_store safety --step=deepStep)
    (runs=5000; must_fail dispatch_calc_store dispatch_calc_store notAllSettled --step=deepStep)
    (runs=5000; must_fail dispatch_calc_store dispatch_calc_store notRefusedSettled --step=deepStep)
    (runs=5000; must_fail dispatch_calc_store dispatch_calc_store_mutant_no_room computingHasWorkItem)
    # Unseeded, 5000 runs sometimes miss this one.
    (runs=5000; must_fail dispatch_calc_store dispatch_calc_store_mutant_no_guard noStaleCount --seed=222)
    (runs=5000; must_fail dispatch_calc_store dispatch_calc_store_mutant_send_counts attemptsMatchCounts)
    (runs=5000; must_fail dispatch_calc_store dispatch_calc_store_mutant_count_all countsOnlyAttributed)
    (runs=5000; must_fail dispatch_calc_store dispatch_calc_store_mutant_no_recover computingHasWorkItem)

    # Without dispatchHeldBack a refused calculation node never settles: the witness holds.
    (runs=5000; must_hold dispatch_calc_store dispatch_calc_store_mutant_no_held_back notRefusedSettled --step=deepStep)
    must_pass_tests dispatch_calc_store dispatch_calc_store --match=heldBackTest
    must_pass_tests dispatch_calc_store dispatch_calc_store --match=exitThenRequeueTest
    must_pass_tests dispatch_calc_store dispatch_calc_store --match=hostLostNothingStartedTest
    must_pass_tests dispatch_calc_store dispatch_calc_store --match=crashThenRestartTest

    # Idempotent calculation store writes (spec 07d, 02b; D-104): a write may commit while
    # its reply is lost; its retry, fenced by the work item key, counts no attempt.
    # The mutant without the fence counts a work item twice. Witnesses: a replayed
    # answer, a discarded late success, every calculation node settles.
    must_hold calc_store_fence calc_store_fence safety
    must_fail calc_store_fence calc_store_fence_mutant_no_fence countedOncePerKey
    must_fail calc_store_fence calc_store_fence notAllSettled
    must_fail calc_store_fence calc_store_fence notReplayed
    must_fail calc_store_fence calc_store_fence notStaleDiscarded
    must_pass_tests calc_store_fence calc_store_fence
    must_fail_test calc_store_fence calc_store_fence_mutant_no_fence lostCrashReplyTest
    must_fail_test calc_store_fence calc_store_fence_mutant_no_fence lateSuccessTest

    # Compute hosts (specs 07b, 07c, 07d; D-111 (4), D-112, D-113): a fenced, lost
    # or previous-run host never serves again; the self-fence comes before the CP
    # declares silence; a lost host frees its place, a retired one does not; a job
    # is released only when it ends; a computing calculation node has one open work item after a
    # restart (D-115: a previous-run host is declared gone lazily, at first contact).
    # Witnesses: an id rejoins, an array serves, an allocation is released, a host of
    # the new run serves, a host is fenced by an order, and (a finding, D-115) a
    # previous-run host that fenced itself keeps its place. Each must_fail has a
    # fixed seed, verified to reproduce with the rust backend.
    must_hold host_supply host_supply safety
    must_hold host_supply host_supply selfFenceFirst
    must_hold host_supply host_supply noExecOnGoneAfterDue
    must_fail host_supply host_supply notRejoined --seed=0xe2eafcee5447eacf --backend=rust
    must_fail host_supply host_supply notArrayServing --seed=0xe593433520d2331a --backend=rust
    must_fail host_supply host_supply notReleased --seed=0xec79fa9892adfd5f --backend=rust
    must_fail host_supply host_supply notRestartedAndServing --seed=0xb16a91e9050f197d --backend=rust
    must_fail host_supply host_supply notFencedByOrder --seed=0xa2f46ef82312251f --backend=rust
    must_hold host_supply host_supply unheardFreedAfterGrace
    must_fail host_supply host_supply notStaleFencedPlaceFreed --seed=0x348798df4ae6bb44 --backend=rust
    must_fail host_supply host_supply notRefilledAfterGrace --seed=0x31f4d45e505588f1 --backend=rust
    must_fail host_supply host_supply_mutant_no_grace_release unheardFreedAfterGrace --seed=0x479c67c23d4f164c --backend=rust
    must_fail host_supply host_supply_mutant_accept_gone_heartbeat goneNeverServes --seed=0x933d95533207fb51 --backend=rust
    must_fail host_supply host_supply_mutant_accept_gone_heartbeat oldRunNeverServes --seed=4 --backend=rust
    must_fail host_supply host_supply_mutant_no_self_fence selfFenceFirst --seed=0x7aa3639857cb2f37 --backend=rust
    must_fail host_supply host_supply_mutant_timeout_equal_cp selfFenceFirst --seed=0x9ff3300f8398f119 --backend=rust
    must_fail host_supply host_supply_mutant_release_on_zero_live releasedOnlyWhenJobEnded --seed=0xe201b61a1480adf3 --backend=rust
    must_fail host_supply host_supply_mutant_duplicate_restart_work_item oneOpenWorkItem --seed=0x3932bdd24453dda9 --backend=rust
    must_fail host_supply host_supply_mutant_restart_keeps_assign noWorkItemOnDeadId --seed=4 --backend=rust
    must_fail host_supply host_supply_mutant_room_ignores_retired withinArray --seed=0x667617c125628021 --backend=rust
    must_fail host_supply host_supply_mutant_thaw_no_fence noExecOnGoneAfterDue --seed=1 --backend=rust
    must_pass_tests host_supply_scenarios host_supply_tests
    must_fail_test host_supply_scenarios host_supply_tests_count_gone_in_array rejoinAfterFenceTest
    must_fail_test host_supply_scenarios host_supply_tests_no_grace_release graceFreesPlaceTest
    must_fail_test host_supply_scenarios host_supply_tests_presence_gated_fence restartFencesHostTest
    must_fail_test host_supply_scenarios host_supply_tests_lost_frees_retiring retiringLostStaysDownTest
    must_fail_test host_supply_scenarios host_supply_tests_thaw_no_fence resumedDueStopsFirstTest
    must_fail_test host_supply_scenarios host_supply_tests_thaw_no_fence resumedLostStopsFirstTest
    must_fail_test host_supply_scenarios host_supply_tests_retired_guard resumedRetiredStopsFirstTest
    must_fail_test host_supply_timing host_supply_timing_mutant_reply_at_arrival replyArrivalTest

    # Collateral call lifecycle (spec 32c, D-144). Each mutant removes one control; there are ten.
    # Four mutants (no_supersede, drop_early_confirmation, arrival_order, over_instruct) and the
    # three witnesses are checked by random runs at the gate's sample count. Six mutants
    # (count_duplicate, supersede_pending, fail_reverses, stale_break, undisputed_held,
    # settle_early) are caught by a scenario (QNT508): random runs do not reach them reliably
    # (settle_early was caught in two of three runs at 20000 samples).
    must_hold collateral_call collateral_call safety
    must_fail collateral_call collateral_call_mutant_no_supersede oneOpenCollateralCallPerKey
    must_fail collateral_call collateral_call_mutant_drop_early_confirmation confirmationNeverLost
    must_fail collateral_call collateral_call_mutant_arrival_order balanceBreakIffMismatch
    must_fail collateral_call collateral_call_mutant_over_instruct settledWithinAgreed
    must_fail collateral_call collateral_call notSuperseded
    must_fail collateral_call collateral_call notBothPayersOneDay
    # Random runs at 20000 samples reach notCollateralSettled only with this fixed seed.
    must_fail collateral_call collateral_call notCollateralSettled --seed=1
    # Witnesses reached by scenarios (each asserts its witness in an expect): notParkedApplied,
    # notSettledAfterFail, notBreakCleared; the scenario set passes.
    must_pass_tests collateral_call_scenarios collateral_call_tests
    must_fail_test collateral_call_scenarios collateral_call_tests_count_duplicate duplicateConfirmationTest
    must_fail_test collateral_call_scenarios collateral_call_tests_supersede_pending supersedeRefusedWhenPendingTest
    must_fail_test collateral_call_scenarios collateral_call_tests_fail_reverses lateFailAfterSettledTest
    must_fail_test collateral_call_scenarios collateral_call_tests_stale_break breakClearedAfterConfirmationTest
    must_fail_test collateral_call_scenarios collateral_call_tests_drop_early_confirmation confirmationBeforeInstructionTest
    must_fail_test collateral_call_scenarios collateral_call_tests_arrival_order balanceOutOfOrderTest
    must_fail_test collateral_call_scenarios collateral_call_tests_undisputed_held undisputedMovesTest
    must_fail_test collateral_call_scenarios collateral_call_tests_settle_early partialSettleStaysAgreedTest

    echo "models: all checks as expected"
  '';

  # The check required before every commit that touches a spec or a model
  # (D-055): Allium check, traceability both ways, regulation tags (D-084), then
  # the model checks.
  scripts.veridian-spec-check.exec = ''
    set -eu
    # Layout (D-120): specs and models sit in group directories, and each
    # stem (file name without directory) is used once.
    loose="$(ls specs/*.allium models/*.qnt 2>/dev/null | grep -v '^models/entities\.qnt$' || true)"
    if [ -n "$loose" ]; then
      echo "layout: spec or model outside its group directory:"; echo "$loose"; exit 1
    fi
    dupes="$(ls specs/*/*.allium models/*/*.qnt models/entities.qnt | sed 's#.*/##; s#\.[a-z]*$##' | sort | uniq -d)"
    if [ -n "$dupes" ]; then echo "layout: stem used twice: $dupes"; exit 1; fi
    out="$(mktemp)"
    # All specs in one call: a use across groups resolves only within it.
    allium check specs/*/*.allium > "$out" || true
    # The exit code is also non-zero for warnings, so require one result per
    # spec file: a crash must not read as "no errors".
    set -- specs/*/*.allium
    if [ "$(grep -c '"spec_file"' "$out")" -ne "$#" ]; then
      echo "allium check: not every spec was checked, see $out"; exit 1
    fi
    # Completely clean (user requirement, D-109): no diagnostic of any severity.
    if grep -q '"severity"' "$out"; then
      echo "allium check: diagnostics, see $out"; exit 1
    fi
    if [ "$(grep -c '"findings": \[\]' "$out")" -ne "$#" ]; then
      echo "allium check: findings, see $out"; exit 1
    fi
    echo "allium check: clean"
    models/trace_check.sh
    models/generated_check.sh
    veridian-instrument-check
    veridian-frtb-check
    tools/reg-trace.sh --check
    tools/spec-index.sh --check
    veridian-diagram-check
    veridian-quint-check
  '';

  # Stale-diagram gate (docs/design/mermaid-plan.md, WP5): regenerates every
  # diagram into a temporary directory and compares it with docs/diagrams.
  # A stale file, an orphan (no source) and a missing file all show as diff
  # lines and fail the check.
  scripts.veridian-diagram-check.exec = ''
    set -eu
    tmp="$(mktemp -d)"
    report="$(mktemp)"
    trap 'rm -rf "$tmp" "$report"' EXIT
    elixir tools/spec_diagrams.exs --out "$tmp"
    if ! diff -r "$tmp" docs/diagrams > "$report" 2>&1; then
      cat "$report"
      echo "diagram check: FAILED (stale, orphan or missing diagram); regenerate with: elixir tools/spec_diagrams.exs"
      exit 1
    fi
    echo "diagram check: clean"
  '';
}
