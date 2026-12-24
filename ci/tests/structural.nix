# structural — topology-changing deltas: retract + applyEdgeDelta.
#
# The edge-VARYING analogue of override.nix's data-change suite. Locks the two
# structural soundness gates (edge-varying 120-seed, retract 120-seed), the
# located cycle recheck (a new edge that closes a cycle is a catchable thrown
# blame, never Nix infinite recursion), the lib.unique newEdges dedup, the
# new-producer sub-build, the trace.deps rewrite for edge-touched nodes, and
# chaining across structural + data deltas.
{
  lib,
  genMemo,
  graph,
  mkStructuralCase,
  engine,
  fx,
  ...
}:
let
  evaluate = opts: genMemo.evaluate opts engine;
  splice = genMemo.splice engine;
  retract = genMemo.retract engine;
  applyEdgeDelta = genMemo.applyEdgeDelta engine;

  recompute =
    a: s: id:
    (a.nodeData id).weight + lib.foldl' (sum: dep: sum + s.${dep}) 0 (a.dependencies id);
  hashOf = v: builtins.hashString "sha256" (builtins.toJSON v);

  # ----- hand-built chain a -> b -> c (a deps b, b deps c) --------------------
  # ctx.store: c=100, b=10+100=110, a=1+110=111.
  chainAcc = fx.mkPlaneAccessor {
    edges = [
      {
        from = "a";
        to = "b";
      }
      {
        from = "b";
        to = "c";
      }
    ];
    nodeData = {
      a = {
        weight = 1;
      };
      b = {
        weight = 10;
      };
      c = {
        weight = 100;
      };
    };
  };
  chainCtx = evaluate { } {
    accessor = chainAcc;
    inherit recompute hashOf;
  };

  # ===== applyEdgeDelta: repoint a's edges from [b] to [c] =====================
  # a now reads c directly (not b). a = 1 + c(100) = 101. b,c unchanged.
  # cone(a) = {a} (nothing depends on a), so b/c are reused.
  edgeRepointed = applyEdgeDelta chainCtx "a" [ "c" ];

  # ===== dedup newEdges: [b c c] must NOT double-count c ======================
  # a's edges := lib.unique [b c c] = [b c]. a = 1 + b(110) + c(100) = 211.
  # WITHOUT the dedup the recompute fold double-counts c ⇒ a = 311 (the known bug).
  edgeDedup = applyEdgeDelta chainCtx "a" [
    "b"
    "c"
    "c"
  ];

  # ===== new-producer sub-build ===============================================
  # A base accessor whose `nodes` is just [a] but whose nodeData/edges ALSO define
  # z (weight 50, z→w) and w (weight 7, no edges) — z,w are KNOWN but not yet in
  # the node set (no one reads them). applyEdgeDelta a := [z] makes a read z; the
  # new producers {z,w} (forward-reachable from [z], minus prior nodes {a}) must be
  # SUB-BUILT before the reverse-cone fix, else `recompute a` throws "z missing".
  # w=7, z=50+7=57, a=1+57=58.
  npNodeData = {
    a = {
      weight = 1;
    };
    z = {
      weight = 50;
    };
    w = {
      weight = 7;
    };
  };
  npEdgesOf = id: if id == "z" then [ "w" ] else [ ];
  npAccessor = {
    nodes = [ "a" ]; # only a is live initially
    dependencies = npEdgesOf;
    nodeData = id: npNodeData.${id} or { };
    parent = _id: null;
  };
  npCtx = evaluate { } {
    accessor = npAccessor;
    inherit recompute hashOf;
  };
  npDelta = applyEdgeDelta npCtx "a" [ "z" ];
  # a fresh dep target is built, not an "attribute missing" throw:
  npSucceeds = (builtins.tryEval (builtins.deepSeq npDelta.store true)).success;

  # ===== located cycle recheck ================================================
  # applyEdgeDelta c := [a] closes a→b→c→a. reCycleCheck (seeded at touched=[c])
  # must throw a LOCATED, tryEval-catchable blame — never Nix infinite recursion.
  cycleDelta = applyEdgeDelta chainCtx "c" [ "a" ];
  cycleIsCaught = !(builtins.tryEval (builtins.deepSeq cycleDelta true)).success;
  # the blame is LOCATED (carries the offending cycle), not a bare throw: we assert
  # the eval fails (above) — the located record is constructed in lib/structural.nix
  # and is the same shape build.nix throws (why="cycle"; cycle=[…]).

  # a NON-cycle-closing edge delta does NOT trip the recheck (sanity): repoint a to
  # read c — acyclic — succeeds.
  noCycleSucceeds = (builtins.tryEval (builtins.deepSeq edgeRepointed.store true)).success;

  # ===== trace.deps rewritten for edge-touched nodes ==========================
  # a's edge-set moved [b] → [c]; trace.a.deps MUST be the FRESH [c], not stale [b]
  # (else verify/support read stale deps — a soundness bug, §3.2).
  edgeTraceDeps = edgeRepointed.trace.a.deps;

  # ===== retract (recompute-without): delete c, splice out of b ===============
  # deadId=c. c removed from store+trace; b's edge [c] dropped (b→[]); reverse cone
  # {a,b} re-folded sans c. b=10, a=1+10=11. store has no c.
  retractC = retract chainCtx "c" "recompute-without";
  retractStoreA = retractC.store.a;
  retractStoreB = retractC.store.b;
  retractCremoved = !(retractC.store ? c);
  retractTraceCremoved = !(retractC.trace ? c);
  # b's trace.deps no longer names c (edge-touched node rewrite).
  retractTraceDepsB = retractC.trace.b.deps;

  # ===== retract error policy =================================================
  # default "error" (passed as null ⇒ error): c has a declared in-edge (b reads c)
  # ⇒ located blame, caught.
  retractErrorCaught =
    !(builtins.tryEval (builtins.deepSeq (retract chainCtx "c" null) true)).success;
  # retracting a node with NO declared in-edges (a — nothing reads a) under the
  # default error policy SUCCEEDS (and removes a + its now-dangling effects).
  retractRoot = retract chainCtx "a" null; # default error; a has no in-edges
  retractRootSucceeds = (builtins.tryEval (builtins.deepSeq retractRoot.store true)).success;
  retractRootAremoved = !(retractRoot.store ? a);

  # ===== chaining: applyEdgeDelta ∘ retract ∘ override ========================
  # Start chain a→b→c (1/10/100). Three edits, then compare to a from-scratch build
  # of the thrice-edited topology.
  #   (1) override c := 200   (data change)      ⇒ c=200, b=210, a=211
  #   (2) retract a           (node delete, error-ok: nothing reads a)
  #   (3) applyEdgeDelta b := [] (b stops reading c)
  # Final topology: nodes {b,c}, edges b→[] , c→[]; data c=200, b=10.
  #   b=10, c=200.
  chainStep1 = splice chainCtx "c" { weight = 200; };
  chainStep2 = retract chainStep1 "a" null; # default error; a has no in-edges
  chainStep3 = applyEdgeDelta chainStep2 "b" [ ];
  # oracle: the thrice-edited from-scratch build.
  chainOracleAcc = fx.mkPlaneAccessor {
    edges = [ ]; # a deleted, b no longer reads c, c is a leaf ⇒ no edges
    nodeData = {
      b = {
        weight = 10;
      };
      c = {
        weight = 200;
      };
    };
  };
  chainOracle = evaluate { } {
    accessor = chainOracleAcc;
    inherit recompute hashOf;
  };
  chainEquiv = chainStep3.store == chainOracle.store;

  # ===== edge-varying 120-seed soundness ======================================
  # applyEdgeDelta-store == from-scratch build over the NEW topology accessor.
  # (Generator's accEdge keeps newEdges acyclic so the oracle can build.)
  edgeVarying =
    seed:
    let
      c = mkStructuralCase seed;
      ctx = evaluate { } {
        accessor = c.acc;
        inherit (c) recompute hashOf;
      };
      delta = applyEdgeDelta ctx c.changedId c.newEdges;
      oracle = evaluate { } {
        accessor = c.accEdge;
        inherit (c) recompute hashOf;
      };
    in
    delta.store == oracle.store;
  edgeVaryingFailing = builtins.filter (seed: !(edgeVarying seed)) (lib.range 1 120);

  # ===== retract 120-seed soundness (recompute-without) =======================
  # retract-store == build over the node-removed accessor.
  retractSound =
    seed:
    let
      c = mkStructuralCase seed;
      ctx = evaluate { } {
        accessor = c.acc;
        inherit (c) recompute hashOf;
      };
      r = retract ctx c.deadId "recompute-without";
      oracle = evaluate { } {
        accessor = c.accRetract;
        inherit (c) recompute hashOf;
      };
    in
    r.store == oracle.store;
  retractFailing = builtins.filter (seed: !(retractSound seed)) (lib.range 1 120);

  # ===== cyclic-domain guard ===================================================
  # Same 2-SCC {x,y}/producer p/consumer c shape used elsewhere this session.
  # Built via `fixpoint` (evaluate's STRATIFIED arm) — a bare `evaluate` without one
  # throws unconditionally on ANY cyclic accessor regardless of the edit tested.
  cyclicAcc = fx.mkPlaneAccessor {
    edges = [
      {
        from = "x";
        to = "y";
      }
      {
        from = "y";
        to = "x";
      }
      {
        from = "x";
        to = "p";
      }
      {
        from = "c";
        to = "y";
      }
    ];
    nodeData = {
      p.weight = 5;
      x.weight = 1;
      y.weight = 1;
      c.weight = 0;
    };
  };
  cyclicRecompute =
    a: s: id:
    lib.foldl' lib.max (a.nodeData id).weight (map (d: s.${d}) (a.dependencies id));
  cyclicCtx =
    evaluate
      {
        fixpoint = {
          lattices =
            lib.genAttrs
              [
                "p"
                "x"
                "y"
                "c"
              ]
              (_: {
                bottom = 0;
                join = _: v: v;
                maxIter = 100;
              });
        };
      }
      {
        accessor = cyclicAcc;
        recompute = cyclicRecompute;
        inherit hashOf;
      };

  # dependentsOf(p) = {c,x,y} — retract "p"'s revCone reaches BOTH members of the
  # pre-existing {x,y} SCC even though p itself is never part of it and the edit
  # (a plain deletion) creates no new edge at all.
  retractReachesCycle = builtins.tryEval (
    builtins.deepSeq (retract cyclicCtx "p" "recompute-without").store true
  );
  # dependentsOf(c) = {} — retracting the leaf consumer c never touches the SCC.
  retractMissesCycle = builtins.tryEval (builtins.deepSeq (retract cyclicCtx "c" null).store true);

  # qAcc: cyclicAcc plus an unwired leaf q, so applyEdgeDelta can give p a
  # genuinely NEW, non-cyclic-for-p edge (p -> q) — addedEdges is non-empty and
  # the touched node (p) is honestly NOT self-reachable in the new topology, yet
  # revCone(p) = {c,x,y} still reaches the untouched, pre-existing {x,y} SCC.
  qAcc = fx.mkPlaneAccessor {
    edges = [
      {
        from = "x";
        to = "y";
      }
      {
        from = "y";
        to = "x";
      }
      {
        from = "x";
        to = "p";
      }
      {
        from = "c";
        to = "y";
      }
    ];
    nodeData = {
      p.weight = 5;
      x.weight = 1;
      y.weight = 1;
      c.weight = 0;
      q.weight = 0;
    };
  };
  qCtx =
    evaluate
      {
        fixpoint = {
          lattices =
            lib.genAttrs
              [
                "p"
                "x"
                "y"
                "c"
                "q"
              ]
              (_: {
                bottom = 0;
                join = _: v: v;
                maxIter = 100;
              });
        };
      }
      {
        accessor = qAcc;
        recompute = cyclicRecompute;
        inherit hashOf;
      };
  edgeDeltaReachesCycle = builtins.tryEval (
    builtins.deepSeq (applyEdgeDelta qCtx "p" [ "q" ]).store true
  );
  # c's revCone is just {c} (nobody depends on c) — dropping its own edge to y
  # never touches the SCC.
  edgeDeltaMissesCycle = builtins.tryEval (
    builtins.deepSeq (applyEdgeDelta cyclicCtx "c" [ ]).store true
  );

  queued = fx.queued { inherit genMemo engine; };
  inherit (queued) settledAs allSettled queue;
in
{
  flake.tests.structural = {
    # ===== edits still queued by `applyDelta` / `batch` reach the delta's result =====
    test-queued-edit-survives-an-unrelated-retract = {
      expr = settledAs (queued.cold (removeAttrs queued.chainEdges [ "x" ]) { c = 200; }) (
        retract queued.pending "x" null
      );
      expected = allSettled {
        a = 211;
        b = 210;
        c = 200;
      };
    };
    test-queued-edit-survives-an-unrelated-edge-delta = {
      expr = settledAs (queued.cold queued.chainEdges { c = 200; }) (
        applyEdgeDelta queued.pending "x" [ ]
      );
      expected = allSettled {
        a = 211;
        b = 210;
        c = 200;
        x = 1000;
      };
    };
    test-a-rewired-reader-sees-the-queued-edit = {
      expr = settledAs (queued.cold (queued.chainEdges // { x = [ "c" ]; }) { c = 200; }) (
        applyEdgeDelta queued.pending "x" [ "c" ]
      );
      expected = allSettled {
        a = 211;
        b = 210;
        c = 200;
        x = 1200;
      };
    };
    # y is known to the relation and not yet a node; the delta builds it over the queued c.
    test-a-fresh-producer-is-built-over-the-queued-edit = {
      expr =
        let
          known = queued.chainEdges // {
            y = [ "c" ];
          };
          ws = queued.weights // {
            y = 7;
          };
          before = queued.coldOf (
            queued.accessorOf known ws // { nodes = builtins.attrNames queued.chainEdges; }
          );
          after = queued.cold (known // { x = [ "y" ]; }) {
            c = 200;
            y = 7;
          };
          grown = applyEdgeDelta (queue before queued.c200) "x" [ "y" ];
        in
        settledAs after grown;
      expected = allSettled {
        a = 211;
        b = 210;
        c = 200;
        x = 1207;
        y = 207;
      };
    };
    test-a-queued-node-can-be-retracted-beside-another-queued-edit = {
      expr =
        let
          both = queue queued.pending [
            {
              id = "x";
              weight = 3;
            }
          ];
        in
        settledAs (queued.cold (removeAttrs queued.chainEdges [ "x" ]) { c = 200; }) (
          retract both "x" null
        );
      expected = allSettled {
        a = 211;
        b = 210;
        c = 200;
      };
    };
    # The retracted node's own queued data is never read: it has no `weight`, and that error is one
    # nothing could catch.
    test-the-queued-data-of-the-retracted-node-is-not-read = {
      expr = settledAs (queued.cold (removeAttrs queued.chainEdges [ "x" ]) { }) (
        retract (genMemo.applyDelta queued.chain "x" { }) "x" null
      );
      expected = allSettled {
        a = 111;
        b = 110;
        c = 100;
      };
    };
    # The graph the answer belongs to is the one after the delta: the queued c reaches a cycle only
    # before it, and the queued b sits in that cycle.
    test-a-delta-that-breaks-a-cycle-serves-the-queued-edits = {
      expr =
        (applyEdgeDelta (queue queued.pendingCycle [
          {
            id = "b";
            weight = 30;
          }
        ]) "b" [ "c" ]).store;
      expected = {
        a = 200;
        b = 200;
        c = 200;
        x = 1000;
      };
    };
    # A queued edit may name a producer only the delta builds: `pick` reads the id in its data, and
    # `fresh` is known to the relation and not yet a node. c, which both read, is queued beside it.
    test-a-queued-edit-may-read-the-producer-the-delta-builds = {
      expr =
        let
          edges = {
            c = [ ];
            old = [ ];
            pick = [
              "c"
              "old"
            ];
            fresh = [ "c" ];
          };
          data = {
            c.v = 5;
            old.v = 1;
            pick.sel = "old";
            fresh.v = 70;
          };
          at =
            nodes: edges': data':
            genMemo.evaluate { } engine {
              accessor = {
                inherit nodes;
                dependencies = id: edges'.${id};
                nodeData = id: data'.${id};
                parent = _: null;
              };
              recompute =
                a: s: id:
                let
                  d = a.nodeData id;
                in
                if d ? sel then s.${d.sel} else lib.foldl' (acc: dep: acc + s.${dep}) d.v (a.dependencies id);
              inherit hashOf;
            };
          before = at [ "c" "old" "pick" ] edges data;
          newEdges = [
            "c"
            "fresh"
          ];
          pick.sel = "fresh";
          c.v = 6;
          after = at [ "c" "fresh" "old" "pick" ] (edges // { pick = newEdges; }) (
            data // { inherit pick c; }
          );
          got = applyEdgeDelta (genMemo.applyDelta (genMemo.applyDelta before "pick"
            pick
          ) "c" c) "pick" newEdges;
        in
        {
          inherit (got) store;
          asCold = got.store == after.store && got.trace == after.trace;
        };
      expected = {
        store = {
          c = 6;
          fresh = 76;
          old = 1;
          pick = 76;
        };
        asCold = true;
      };
    };
    test-a-retract-that-breaks-a-cycle-serves-its-own-queued-nodes = {
      expr =
        (retract (queue queued.cycle [
          {
            id = "b";
            weight = 300;
          }
          {
            id = "a";
            weight = 4;
          }
        ]) "b" "recompute-without").store;
      expected = {
        a = 4;
        c = 100;
        x = 1000;
      };
    };

    # ===== the structural soundness gates =====
    test-edge-varying-120-seeds = {
      expr = edgeVaryingFailing;
      expected = [ ];
    };
    test-retract-120-seeds = {
      expr = retractFailing;
      expected = [ ];
    };

    # ===== applyEdgeDelta hand pins =====
    test-edge-repoint-a = {
      expr = edgeRepointed.store.a;
      expected = 101;
    };
    test-edge-repoint-b-reused = {
      expr = edgeRepointed.store.b;
      expected = 110;
    };
    test-edge-repoint-c-reused = {
      expr = edgeRepointed.store.c;
      expected = 100;
    };

    # ===== dedup newEdges ([b c c] must not double-count) =====
    test-edge-dedup-a = {
      expr = edgeDedup.store.a;
      expected = 211;
    };

    # ===== new-producer sub-build (fresh dep target is built) =====
    test-new-producer-builds = {
      expr = npSucceeds;
      expected = true;
    };
    test-new-producer-a = {
      expr = npDelta.store.a;
      expected = 58;
    };
    test-new-producer-z = {
      expr = npDelta.store.z;
      expected = 57;
    };
    test-new-producer-w = {
      expr = npDelta.store.w;
      expected = 7;
    };

    # ===== located cycle recheck (caught, not infinite recursion) =====
    test-cycle-recheck-caught = {
      expr = cycleIsCaught;
      expected = true;
    };
    test-no-cycle-succeeds = {
      expr = noCycleSucceeds;
      expected = true;
    };

    # ===== trace.deps rewritten for edge-touched nodes =====
    test-edge-trace-deps-rewritten = {
      expr = edgeTraceDeps;
      expected = [ "c" ];
    };

    # ===== retract (recompute-without) hand pins =====
    test-retract-a = {
      expr = retractStoreA;
      expected = 11;
    };
    test-retract-b = {
      expr = retractStoreB;
      expected = 10;
    };
    test-retract-c-removed-store = {
      expr = retractCremoved;
      expected = true;
    };
    test-retract-c-removed-trace = {
      expr = retractTraceCremoved;
      expected = true;
    };
    test-retract-trace-deps-rewritten = {
      expr = retractTraceDepsB;
      expected = [ ];
    };

    # ===== retract error policy =====
    test-retract-error-blames-in-edges = {
      expr = retractErrorCaught;
      expected = true;
    };
    test-retract-error-root-ok = {
      expr = retractRootSucceeds;
      expected = true;
    };
    test-retract-root-removed = {
      expr = retractRootAremoved;
      expected = true;
    };

    # ===== chaining (structural ∘ structural ∘ data) == thrice-edited rebuild =====
    test-chain-structural-equiv = {
      expr = chainEquiv;
      expected = true;
    };

    # ===== cyclic-domain guard =====
    test-control-cyclic-fixture-is-a-genuine-scc = {
      expr = builtins.sort builtins.lessThan (graph.cycles (fx.graphOf cyclicAcc));
      expected = [
        "x"
        "y"
      ];
    };
    test-retract-refuses-cyclic-domain = {
      expr = retractReachesCycle.success;
      expected = false;
    };
    test-control-retract-safe-edit-still-works = {
      expr = retractMissesCycle.success;
      expected = true;
    };
    test-applyEdgeDelta-refuses-cyclic-domain = {
      expr = edgeDeltaReachesCycle.success;
      expected = false;
    };
    test-control-applyEdgeDelta-safe-edit-still-works = {
      expr = edgeDeltaMissesCycle.success;
      expected = true;
    };
  };
}
