# THE PROCESS PLANE: how long a dependency chain the reference scheduler serves
# (`tests-process-cells.nix`), and what a round of a loop copies (`tests-process-loop.nix`), one
# evaluator process each, under the `nix-instantiate` on PATH:
#   nix develop ./ci --command ci --tests-process
#
# Every link of a chain holds call frames until the evaluator's `max-call-depth`, so one frame more
# per link shortens the longest chain, and the program that loses it ends in a stack overflow nothing
# catches. Each length runs twice: the reference scheduler has to serve it, and the control, the same
# scheduler written with `genAttrs`, has to overflow there. Without the control a length too short to
# tell the two apart would read as a pass. Determinate holds one frame more per link than upstream Nix
# and Lix, so its lengths are its own.
#
# The guard on `recompute` (`lib/reads.nix`) costs the reference scheduler no chain, and an engine of a
# caller's own one frame per link: what each spelling of such an engine still serves is pinned beside it.
#
# A ROUND OF A LOOP COPIES NOTHING. `lib/restabilize.nix` hands every member the round's one set, so the
# values copied by `//` do not depend on the number of rounds, and grow by the same amount for each
# member added. Both are exact equalities. The control is the library with a merge per member and round
# put back: each round then copies again, on Lix the members times the members.
{ inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      apps.tests-process.meta.description = "the longest dependency chains the reference scheduler serves, and what a loop copies, one evaluator process each";
      apps.tests-process.program = pkgs.writeShellScriptBin "tests-process" ''
        set -eu
        export PATH=${
          pkgs.lib.makeBinPath [
            pkgs.coreutils
            pkgs.diffutils
            pkgs.gnugrep
            pkgs.gnused
          ]
        }:$PATH
        TMPDIR=$(mktemp -d)
        export TMPDIR
        trap 'rm -rf "$TMPDIR"' EXIT
        cd "$TMPDIR"
        export NIX_STATE_DIR=$TMPDIR/nix-state NIX_LOG_DIR=$TMPDIR/nix-log
        version=$(nix-instantiate --version | sed -n 1p)
        [ -n "$version" ] || { echo "tests-process: CONTROL FAILED: nix-instantiate reports no version" >&2; exit 2; }
        echo "evaluator: $version"
        # A count is defined only for a serial run (gen-harness `lib.serialEval`): the loops carry its
        # options, the chains keep the evaluator's own.
        # shellcheck disable=SC1091
        source ${inputs.gen-harness.lib.serialEval { inherit pkgs; }}
        serialEvalOptions "$(command -v nix-instantiate)" || {
          echo "tests-process: CONTROL FAILED: the serial options of $(command -v nix-instantiate) could not be resolved" >&2
          exit 2
        }
        echo "tests-process: serial options of the counted loops: ''${SERIAL_EVAL[*]:-(none)}"
        case "$version" in
          *Determinate*) cold=2400 warm=600 listed=1900 genattrs=1600 ;;
          *) cold=3200 warm=700 listed=2400 genattrs=1950 ;;
        esac
        ran=0
        die() {
          echo "tests-process: FAILED: $1: $2" >&2
          exit 1
        }
        # <scheduler> <pass> <links>: leaves the exit status in rc and the value in val.
        chain() {
          rc=0
          val=$(nix-instantiate --eval --strict --readonly-mode \
            --argstr scheduler "$1" --argstr pass "$2" --argstr links "$3" \
            --argstr preludeSrc ${inputs.gen-prelude} --argstr graphSrc ${inputs.gen-graph} \
            --argstr libSrc ${../lib} --argstr scheduleFile ${../reference/schedule.nix} \
            ${./tests-process-cells.nix} 2> "$TMPDIR/err") || rc=$?
          ran=$((ran + 1))
        }
        # <scheduler> <pass> <links> <value>
        served() {
          chain "$1" "$2" "$3"
          [ "$rc" -eq 0 ] || die "$1, $2 chain of $3" "expected exit 0, got $rc: $(grep -m1 'error: ' "$TMPDIR/err" || true)"
          [ "$val" = "$4" ] || die "$1, $2 chain of $3" "expected $4, got '$val'"
          echo "$1: $2 chain of $3 links served"
        }
        # <pass> <links>: the control, one frame more per link
        overflows() {
          chain genAttrs "$1" "$2"
          [ "$rc" -ne 0 ] || die "$1 chain of $2" "CONTROL: the genAttrs scheduler serves it too, so this length shows nothing"
          grep -q 'stack overflow' "$TMPDIR/err" || die "$1 chain of $2" "CONTROL: expected a stack overflow, got: $(grep -m1 'error: ' "$TMPDIR/err" || true)"
          echo "genAttrs: $1 chain of $2 links overflows"
        }
        # <library> <members> <rounds>: leaves the values copied by merges in copied.
        loop() {
          : > "$TMPDIR/stats"
          rc=0
          val=$(NIX_SHOW_STATS=1 NIX_SHOW_STATS_PATH="$TMPDIR/stats" nix-instantiate "''${SERIAL_EVAL[@]}" --eval --strict --readonly-mode \
            --argstr members "$2" --argstr rounds "$3" \
            --argstr preludeSrc ${inputs.gen-prelude} --argstr graphSrc ${inputs.gen-graph} \
            --argstr libSrc "$1" --argstr scheduleFile ${../reference/schedule.nix} \
            ${./tests-process-loop.nix} 2> "$TMPDIR/err") || rc=$?
          ran=$((ran + 1))
          [ "$rc" -eq 0 ] || die "loop of $2, $3 rounds" "expected exit 0, got $rc: $(grep -m1 'error: ' "$TMPDIR/err" || true)"
          [ "$val" = "$3" ] || die "loop of $2, $3 rounds" "expected $3, got '$val'"
          copied=$(sed -n 's/.*"nrOpUpdateValuesCopied": *\([0-9][0-9]*\).*/\1/p' "$TMPDIR/stats")
          [ -n "$copied" ] || die "loop of $2, $3 rounds" "CONTROL: the evaluator reported no nrOpUpdateValuesCopied"
        }
        served reference cold "$cold" "$cold"
        overflows cold "$cold"
        served reference warm "$warm" "$((warm + 4))"
        overflows warm "$warm"
        served reference cold 1750 1750
        served listed cold "$listed" "$listed"
        overflows cold "$listed"
        served genAttrs cold "$genattrs" "$genattrs"

        loop ${../lib} 40 5; small=$copied
        loop ${../lib} 40 20
        [ "$copied" -eq "$small" ] || die "loop of 40" "15 more rounds copied $((copied - small)) values, expected 0"
        echo "loop of 40: 5 and 20 rounds copy the same $small values"
        loop ${../lib} 80 5; middle=$copied
        loop ${../lib} 160 5
        [ $((copied - middle)) -eq $((2 * (middle - small))) ] || die "loops of 40, 80, 160" "$small, $middle and $copied values copied: not the same for each member added"
        echo "loops of 40, 80, 160: $small, $middle, $copied values copied, the same for each member added"
        # The control: a merge per member and round.
        cp -r ${../lib} mutant
        chmod -R u+w mutant
        sed -i 's|(if outside == { } then round else round // outside)|(round // builtins.intersectAttrs (builtins.groupBy (d: d) (accessor.dependencies m)) round)|' mutant/restabilize.nix
        ! cmp -s ${../lib}/restabilize.nix mutant/restabilize.nix || die "loop control" "CONTROL: the merge was not put back, so the control is the library itself"
        loop "$TMPDIR/mutant" 40 5; small=$copied
        loop "$TMPDIR/mutant" 40 20
        [ "$copied" -gt "$small" ] || die "loop control" "CONTROL: a merge per member and round copies no more, so the count shows nothing"
        echo "control, a merge per member and round: 15 more rounds copy $((copied - small)) values more"

        [ "$ran" -eq 14 ] || die "count" "expected 14 processes, ran $ran"
        echo "tests-process: 14 processes, all as stated"
      '';
    };
}
