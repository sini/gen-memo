# THE PROCESS PLANE: how long a dependency chain the reference scheduler serves, one evaluator process
# per chain (`tests-process-cells.nix`), under the `nix-instantiate` on PATH:
#   nix develop ./ci --command ci --tests-process
#
# Every link of a chain holds call frames until the evaluator's `max-call-depth`, so one frame more
# per link shortens the longest chain, and the program that loses it ends in a stack overflow nothing
# catches. Each length runs twice: the reference scheduler has to serve it, and the control, the same
# scheduler written with `genAttrs`, has to overflow there. Without the control a length too short to
# tell the two apart would read as a pass. Determinate holds one frame more per link than upstream Nix
# and Lix, so its lengths are its own.
{ inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      apps.tests-process.meta.description = "the longest dependency chains the reference scheduler serves, one evaluator process each";
      apps.tests-process.program = pkgs.writeShellScriptBin "tests-process" ''
        set -eu
        export PATH=${
          pkgs.lib.makeBinPath [
            pkgs.coreutils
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
        case "$version" in
          *Determinate*) cold=2400 warm=600 ;;
          *) cold=3200 warm=700 ;;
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
        # <pass> <links> <value>
        pair() {
          chain reference "$1" "$2"
          [ "$rc" -eq 0 ] || die "$1 chain of $2" "expected exit 0, got $rc: $(grep -m1 'error: ' "$TMPDIR/err" || true)"
          [ "$val" = "$3" ] || die "$1 chain of $2" "expected $3, got '$val'"
          chain genAttrs "$1" "$2"
          [ "$rc" -ne 0 ] || die "$1 chain of $2" "CONTROL: the genAttrs scheduler serves it too, so this length shows nothing"
          grep -q 'stack overflow' "$TMPDIR/err" || die "$1 chain of $2" "CONTROL: expected a stack overflow, got: $(grep -m1 'error: ' "$TMPDIR/err" || true)"
          echo "$1 chain of $2 links: served; overflows with one frame more per link"
        }
        pair cold "$cold" "$cold"
        pair warm "$warm" "$((warm + 4))"
        [ "$ran" -eq 4 ] || die "count" "expected 4 processes, ran $ran"
        echo "tests-process: 4 processes, 2 chains, all as stated"
      '';
    };
}
