# Multi-edit, removal, and recorded-trace parity against cold evaluation (G28).
#
# Single-edit value-only tests cannot see stale trace entries that poison a later revert:
# the auditor's `trace2` mutant updated `trace` only for edited ids and passed all 319
# cells on a single edit, then returned a stale store on the revert edit.
#
# This suite checks:
#   1. Seeded 6-step sequences over `mkStructuralCase` (eager edit, eager revert, queued
#      data + `applyEdgeDelta`, queued data + `retract "recompute-without"`, post-removal
#      `splice`, and `batch` + `propagate` revert), comparing every observable value,
#      raw `accessor` topology, raw recorded `trace` (`deps` order included, since
#      `lib/strategies.nix` compares `trace.${id}.deps == accessor'.dependencies id`),
#      empty queue, and Mokhov Def. 3.1 final-store consistency after every step.
#   2. Rich-value multi-edit + revert + removal sequences over `fx.queued` shape covering
#      identical-content paths at different locations and identical-text strings with
#      different `builtins.getContext`, via an independent observer rather than `lib/hash.nix`.
#   3. Cyclic multi-edit + revert + queued edit sequences over `restabilize`.
#   4. Multi-edit + revert sequences over `warmOverride` and `warmResolve`, sharing the
#      seeded `gen-scope` grammar fixture from `warm-parity.nix` (`warmParityFx`).
#   5. Live failing controls (`trace2`, `trace1`, `cone1`, stale-removal trace, and
#      incomplete `warmDecision` at `gen-memo`'s boundary), wrapping the real drivers
#      rather than duplicating production scheduling machinery.
#
# Scope boundary: the five `gen-merge` `evalModuleTree`/`compose` warm-relation causes
# (MW-1 through MW-5) live above `gen-memo`'s stratum and remain separate.
{
  genMemo,
  engine,
  fx,
  lib,
  mkStructuralCase,
  warmParityFx,
  ...
}:
let
  # Independent value observer: captures `typeOf`, string text + `getContext`, path
  # location via `toString`, and derivation `drvPath`/`outPath` without calling `lib/hash.nix`.
  observeVal =
    v:
    if builtins.isString v then
      {
        __t = "string";
        s = builtins.unsafeDiscardStringContext v;
        c = builtins.getContext v;
      }
    else if builtins.isPath v then
      {
        __t = "path";
        p = toString v;
      }
    else if builtins.isList v then
      {
        __t = "list";
        xs = map observeVal v;
      }
    else if builtins.isAttrs v then
      if (v.type or null) == "derivation" && v ? drvPath then
        {
          __t = "drv";
          drvPath = observeVal v.drvPath;
          outPath = if v ? outPath then observeVal v.outPath else null;
        }
      else
        {
          __t = "attrs";
          vs = builtins.mapAttrs (_: observeVal) v;
        }
    else
      {
        __t = builtins.typeOf v;
        inherit v;
      };

  # Full raw state of a settled memo ctx: raw node/dep lists, raw recorded `trace`,
  # observable store values (with context and path location), and settled queue.
  snapshot = ctx: {
    inherit (ctx.accessor) nodes;
    dependencies = lib.genAttrs ctx.accessor.nodes ctx.accessor.dependencies;
    storeKeys = builtins.attrNames ctx.store;
    traceKeys = builtins.attrNames ctx.trace;
    store = builtins.mapAttrs (_: observeVal) ctx.store;
    inherit (ctx) trace;
    pending = ctx.pending.dirty or [ ];
  };

  # Mokhov 2018 Def. 3.1: every node in the settled store equals `recompute` over the
  # final accessor and final store.
  consistent =
    ctx:
    builtins.all (
      id: observeVal (ctx.recompute ctx.accessor ctx.store id) == observeVal ctx.store.${id}
    ) ctx.accessor.nodes;

  matchesCold = warm: cold: snapshot warm == snapshot cold && consistent warm;

  # ── 1. Seeded 6-step edit/revert/topology/removal sequence over `mkStructuralCase` ──

  edgesOf =
    acc:
    lib.concatMap (
      id:
      map (to: {
        from = id;
        inherit to;
      }) (acc.dependencies id)
    ) acc.nodes;

  weightsOf = acc: lib.genAttrs acc.nodes acc.nodeData;

  runSeededSequence =
    eagerDriver: seed:
    let
      case = mkStructuralCase seed;
      inherit (case)
        acc
        changedId
        newEdges
        deadId
        recompute
        hashOf
        ids
        ;
      e0 = edgesOf acc;
      w0 = weightsOf acc;

      coldOf =
        edges: nodeData:
        genMemo.evaluate { } engine {
          accessor = fx.mkPlaneAccessor { inherit edges nodeData; };
          inherit recompute hashOf;
        };

      srcId = "n0";
      altId = if deadId == "n0" then "n1" else "n0";
      otherAlive = builtins.head (builtins.filter (id: id != deadId && id != altId) ids);
      bump =
        ws: id: delta:
        ws // { ${id}.weight = ws.${id}.weight + delta; };

      ctx0 = coldOf e0 w0;

      # Step 1: eager data edit on `srcId`.
      w1 = bump w0 srcId 73;
      ctx1 = eagerDriver engine ctx0 { ${srcId} = w1.${srcId}; };
      cold1 = coldOf e0 w1;

      # Step 2: eager revert of `srcId` back to `w0` (kills stale-trace drivers like `trace2`).
      ctx2 = eagerDriver engine ctx1 { ${srcId} = w0.${srcId}; };
      cold2 = coldOf e0 w0;

      # Step 3: queued data edit on `altId` + topology edit on `changedId -> newEdges`.
      w3 = bump w0 altId 19;
      e3 =
        builtins.filter (e: e.from != changedId) e0
        ++ map (to: {
          from = changedId;
          inherit to;
        }) newEdges;
      ctx3 = genMemo.applyEdgeDelta engine (genMemo.applyDelta ctx2 altId w3.${altId}) changedId newEdges;
      cold3 = coldOf e3 w3;

      # Step 4: queued data edit on `otherAlive` + node removal (`retract "recompute-without"`).
      w4 = removeAttrs (bump w3 otherAlive 31) [ deadId ];
      e4 = builtins.filter (e: e.from != deadId && e.to != deadId) e3;
      ctx4 = genMemo.retract engine (genMemo.applyDelta ctx3 otherAlive
        w4.${otherAlive}
      ) deadId "recompute-without";
      cold4 = coldOf e4 w4;

      # Step 5: post-removal data edit on `altId` via `splice`.
      w5 = bump w4 altId 53;
      ctx5 = genMemo.splice engine ctx4 altId w5.${altId};
      cold5 = coldOf e4 w5;

      # Step 6: post-removal batched revert on `altId` and `otherAlive` via `batch` + `propagate`.
      w6 = w5 // {
        ${altId} = w4.${altId};
        ${otherAlive} = w0.${otherAlive};
      };
      ctx6 = genMemo.propagate engine (
        genMemo.batch ctx5 [
          {
            id = altId;
            newDecls = w6.${altId};
          }
          {
            id = otherAlive;
            newDecls = w6.${otherAlive};
          }
        ]
      );
      cold6 = coldOf e4 w6;

      steps = [
        (matchesCold ctx1 cold1)
        (matchesCold ctx2 cold2)
        (matchesCold ctx3 cold3)
        (matchesCold ctx4 cold4)
        (matchesCold ctx5 cold5)
        (matchesCold ctx6 cold6)
      ];
    in
    {
      allMatch = builtins.all (x: x) steps;
      movedOnStep1 = ctx1.store != ctx0.store;
      revertedOnStep2 = ctx2.store == ctx0.store;
      removedOnStep4 = !(builtins.elem deadId ctx4.accessor.nodes) && !(ctx4.trace ? ${deadId});
      movedOnStep5 = ctx5.store != ctx4.store;
      movedOnStep6 = ctx6.store != ctx5.store;
    };

  seeds = lib.range 1 12;

  # ── 2. Rich-value (path location + string context) multi-edit + revert + removal ──

  richCase =
    let
      fixed =
        builder:
        derivation {
          name = "gen-memo-multi-edit-fixed";
          system = "x86_64-linux";
          inherit builder;
          outputHashMode = "flat";
          outputHashAlgo = "sha256";
          outputHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
        };
      strOne = "${fixed "/bin/one"}";
      strTwo = "${fixed "/bin/two"}";
      pathOne = ../same-content/one/note.txt;
      pathTwo = ../same-content/two/note.txt;

      edges0 = {
        a = [ "b" ];
        b = [ "c" ];
        c = [ ];
        x = [ ];
      };
      data0 = {
        a.tag = "a";
        b.tag = "b";
        c.payload = pathOne;
        x.payload = "x0";
      };
      mkAcc = edges: data: {
        nodes = builtins.attrNames edges;
        dependencies = id: edges.${id};
        nodeData = id: data.${id};
        parent = _: null;
      };
      recompute = a: s: id: {
        own = a.nodeData id;
        deps = lib.genAttrs (a.dependencies id) (d: s.${d});
      };
      hashOf = v: builtins.hashString "sha256" (builtins.toJSON v);
      cold =
        edges: data:
        genMemo.evaluate { } engine {
          accessor = mkAcc edges data;
          inherit recompute hashOf;
        };

      c0 = cold edges0 data0;
      d1 = data0 // {
        c.payload = pathTwo;
      };
      r1 = genMemo.propagateEager engine c0 { c = d1.c; };
      r2 = genMemo.propagateEager engine r1 { c = data0.c; };

      d3a = data0 // {
        c.payload = strOne;
      };
      r3a = genMemo.splice engine r2 "c" d3a.c;
      d3b = data0 // {
        c.payload = strTwo;
      };
      r3b = genMemo.splice engine r3a "c" d3b.c;
      r4 = genMemo.propagateEager engine r3b { c = d3a.c; };

      e5 = removeAttrs edges0 [ "x" ];
      d5 = removeAttrs (data0 // { c.payload = strTwo; }) [ "x" ];
      r5 = genMemo.retract engine (genMemo.applyDelta r4 "c" d5.c) "x" "recompute-without";

      d6 = d5 // {
        b.tag = "b2";
      };
      r6 = genMemo.splice engine r5 "b" d6.b;
    in
    {
      controlsArmed =
        strOne == strTwo
        && observeVal strOne != observeVal strTwo
        && builtins.readFile pathOne == builtins.readFile pathTwo
        && observeVal pathOne != observeVal pathTwo;
      steps = [
        (matchesCold r1 (cold edges0 d1))
        (matchesCold r2 (cold edges0 data0))
        (matchesCold r3a (cold edges0 d3a))
        (matchesCold r3b (cold edges0 d3b))
        (matchesCold r4 (cold edges0 d3a))
        (matchesCold r5 (cold e5 d5))
        (matchesCold r6 (cold e5 d6))
      ];
    };

  # ── 3. Cyclic multi-edit + revert + queued edit over `restabilize` ──

  cyclicCase =
    let
      q = fx.queued { inherit genMemo engine; };
      c1 = genMemo.restabilize engine q.cycle "c" { weight = 200; };
      c2 = genMemo.restabilize engine c1 "c" { weight = 100; };
      c3 =
        genMemo.restabilize engine
          (q.queue c2 [
            {
              id = "c";
              weight = 300;
            }
          ])
          "x"
          {
            weight = 1500;
          };
    in
    {
      steps = [
        (matchesCold c1 (q.coldCycle q.cycleEdges { c = 200; }))
        (matchesCold c2 (q.coldCycle q.cycleEdges { }))
        (matchesCold c3 (
          q.coldCycle q.cycleEdges {
            c = 300;
            x = 1500;
          }
        ))
      ];
      moved = c1.store.a == 200 && c2.store.a == 100 && c3.store.a == 300 && c3.store.x == 1500;
    };

  # ── 4. Multi-edit + revert over `warmOverride` / `warmResolve` (shared `warmParityFx`) ──

  warmFold =
    let
      inherit (warmParityFx) mkCtx seeds probeNames;
      probeIds = [
        "node"
        "other"
      ];
      sealSnapshot = ctx: {
        inherit (ctx.accessor) nodes;
        dependencies = lib.genAttrs probeIds ctx.accessor.dependencies;
        traceAt = lib.genAttrs probeIds ctx.accessor.trace;
        inherit (ctx) trace;
        values = lib.genAttrs probeIds (
          id: lib.genAttrs probeNames (attr: observeVal (ctx.eval.get id attr))
        );
      };
      brokenWarmStep =
        ctx: newBase:
        let
          scope' = ctx.scope // {
            nodes = ctx.scope.nodes // {
              node = ctx.scope.nodes.node // {
                decls = (ctx.scope.nodes.node.decls or { }) // {
                  base = newBase;
                };
              };
            };
          };
          badDecision = {
            isClean = nid: nid != "node";
            reusable = ctx.eval.facade.resolutional;
            identitiesHeld = (genMemo.warmDecision ctx.accessor ctx.eval.facade [ "node" ]).identitiesHeld;
          };
        in
        ctx
        //
          engine.foldEquations
            {
              inherit (ctx) settings;
              prior = ctx.eval;
              decision = badDecision;
            }
            {
              scope = scope';
              inherit (ctx) parseParent schedule declaredDependencies;
            };
    in
    {
      allSeedsMatch = builtins.all (
        seed:
        let
          s0 = mkCtx seed 3;
          s1 = genMemo.warmOverride engine s0 "node" { base = 9; };
          s2 = genMemo.warmOverride engine s1 "node" { base = 3; };
          s3 = genMemo.warmResolve engine s2 { node.base = 17; };
        in
        sealSnapshot s1 == sealSnapshot (mkCtx seed 9)
        && sealSnapshot s2 == sealSnapshot (mkCtx seed 3)
        && sealSnapshot s3 == sealSnapshot (mkCtx seed 17)
      ) seeds;

      brokenDecisionCaught = builtins.all (
        seed:
        let
          s0 = mkCtx seed 3;
          bad1 = brokenWarmStep s0 9;
          cold1 = mkCtx seed 9;
        in
        bad1.eval.get "node" "a0" == cold1.eval.get "node" "a0"
        && bad1.eval.get "other" "crossed" == s0.eval.get "other" "crossed"
        && sealSnapshot bad1 != sealSnapshot cold1
      ) seeds;
    };

  # ── 5. Live failing controls wrapping the real drivers (no copied driver machinery) ──

  # `trace2`: wraps real `propagateEager`, keeping prior `ctx.trace` except edited ids,
  # then lets the real second `propagateEager` call run against that stale trace.
  brokenTrace2 =
    eng: ctx: changes:
    let
      real = genMemo.propagateEager eng ctx changes;
      editedIds = builtins.attrNames changes ++ (ctx.pending.dirty or [ ]);
    in
    real
    // {
      trace = ctx.trace // lib.genAttrs editedIds (id: real.trace.${id});
    };

  # `trace1`: wraps real `splice` with the same edited-ids-only trace bug.
  brokenTrace1Splice =
    eng: ctx: changedId: newDecls:
    let
      real = genMemo.splice eng ctx changedId newDecls;
      editedIds = [ changedId ] ++ (ctx.pending.dirty or [ ]);
    in
    real
    // {
      trace = ctx.trace // lib.genAttrs editedIds (id: real.trace.${id});
    };

  q = fx.queued { inherit genMemo engine; };
  cold100 = q.chain;
  cold200 = q.cold q.chainEdges { c = 200; };
in
{
  flake.tests.multi-edit-parity = {
    # 1. Seeded 6-step edit/revert/topology/removal parity across 12 DAG seeds (72 transitions).
    test-seeded-multi-edit-and-removal-parity = {
      expr =
        let
          results = map (runSeededSequence genMemo.propagateEager) seeds;
        in
        {
          allStepsMatchCold = builtins.all (r: r.allMatch) results;
          allMovedStep1 = builtins.all (r: r.movedOnStep1) results;
          allRevertedStep2 = builtins.all (r: r.revertedOnStep2) results;
          allRemovedStep4 = builtins.all (r: r.removedOnStep4) results;
          allMovedStep5 = builtins.all (r: r.movedOnStep5) results;
          allMovedStep6 = builtins.all (r: r.movedOnStep6) results;
        };
      expected = {
        allStepsMatchCold = true;
        allMovedStep1 = true;
        allRevertedStep2 = true;
        allRemovedStep4 = true;
        allMovedStep5 = true;
        allMovedStep6 = true;
      };
    };

    # 2. Rich-value multi-edit + revert + removal parity (path locations & string contexts).
    test-rich-value-multi-edit-and-removal-parity = {
      expr = {
        inherit (richCase) controlsArmed;
        allStepsMatchCold = builtins.all (x: x) richCase.steps;
      };
      expected = {
        controlsArmed = true;
        allStepsMatchCold = true;
      };
    };

    # 3. Cyclic multi-edit + revert + queued edit parity via `restabilize`.
    test-cyclic-multi-edit-and-revert-parity = {
      expr = {
        allStepsMatchCold = builtins.all (x: x) cyclicCase.steps;
        inherit (cyclicCase) moved;
      };
      expected = {
        allStepsMatchCold = true;
        moved = true;
      };
    };

    # 4. Multi-edit + revert parity on `warmOverride` / `warmResolve` over shared `warmParityFx`.
    test-warm-fold-multi-edit-and-revert-parity = {
      expr = warmFold.allSeedsMatch;
      expected = true;
    };

    # ── LIVE FAILING CONTROLS (planted reds caught by the same oracle) ──

    # Control A (`trace2`): edit 1 passes store-only and fails trace parity; real second edit
    # against that stale trace poisons `store.a` (`211 != 111`) and breaks Def. 3.1 consistency.
    test-control-trace2-caught = {
      expr =
        let
          e1 = brokenTrace2 engine cold100 { c.weight = 200; };
          e2 = genMemo.propagateEager engine e1 { c.weight = 100; };
          seededResults = map (runSeededSequence brokenTrace2) seeds;
        in
        {
          edit1StoreOnlyBlind = e1.store == cold200.store;
          edit1CaughtByOracle = !(matchesCold e1 cold200);
          edit2StorePoisoned = e2.store.a == 211 && cold100.store.a == 111;
          edit2ConsistencyBroken = !(consistent e2);
          edit2CaughtByOracle = !(matchesCold e2 cold100);
          seededCaughtByOracle = builtins.any (r: !r.allMatch) seededResults;
        };
      expected = {
        edit1StoreOnlyBlind = true;
        edit1CaughtByOracle = true;
        edit2StorePoisoned = true;
        edit2ConsistencyBroken = true;
        edit2CaughtByOracle = true;
        seededCaughtByOracle = true;
      };
    };

    # Control B (`trace1`): same stale-trace wrapper on `splice`, followed by real `splice` revert.
    test-control-trace1-caught = {
      expr =
        let
          e1 = brokenTrace1Splice engine cold100 "c" { weight = 200; };
          e2 = genMemo.splice engine e1 "c" { weight = 100; };
        in
        {
          edit1StoreOnlyBlind = e1.store == cold200.store;
          edit1CaughtByOracle = !(matchesCold e1 cold200);
          edit2StorePoisoned = e2.store.a == 211 && cold100.store.a == 111;
          edit2ConsistencyBroken = !(consistent e2);
          edit2CaughtByOracle = !(matchesCold e2 cold100);
        };
      expected = {
        edit1StoreOnlyBlind = true;
        edit1CaughtByOracle = true;
        edit2StorePoisoned = true;
        edit2ConsistencyBroken = true;
        edit2CaughtByOracle = true;
      };
    };

    # Control C (`cone1`): plants stale transitive node `a` onto the real settled result.
    test-control-cone1-caught = {
      expr =
        let
          real1 = genMemo.propagateEager engine cold100 { c.weight = 200; };
          e1 = real1 // {
            store = real1.store // {
              a = cold100.store.a;
            };
            trace = real1.trace // {
              a = cold100.trace.a;
            };
          };
        in
        {
          transitiveNodeStale = e1.store.a == 111 && cold200.store.a == 211;
          consistencyBroken = !(consistent e1);
          caughtByOracle = !(matchesCold e1 cold200);
        };
      expected = {
        transitiveNodeStale = true;
        consistencyBroken = true;
        caughtByOracle = true;
      };
    };

    # Control D (stale-removal trace): `retract` leaving `c` in `trace` keys or in `b.trace.deps`
    # passes store-only and is caught by the raw trace oracle.
    test-control-stale-removal-trace-caught = {
      expr =
        let
          good = genMemo.retract engine cold100 "c" "recompute-without";
          coldAfter = q.cold {
            a = [ "b" ];
            b = [ ];
            x = [ ];
          } { };
          staleKey = good // {
            trace = good.trace // {
              c = cold100.trace.c;
            };
          };
          staleDeps = good // {
            trace = good.trace // {
              b = good.trace.b // {
                deps = [ "c" ];
              };
            };
          };
        in
        {
          goodMatchesCold = matchesCold good coldAfter;
          staleKeyStoreOnlyBlind = staleKey.store == coldAfter.store;
          staleKeyCaught = !(matchesCold staleKey coldAfter);
          staleDepsStoreOnlyBlind = staleDeps.store == coldAfter.store;
          staleDepsCaught = !(matchesCold staleDeps coldAfter);
        };
      expected = {
        goodMatchesCold = true;
        staleKeyStoreOnlyBlind = true;
        staleKeyCaught = true;
        staleDepsStoreOnlyBlind = true;
        staleDepsCaught = true;
      };
    };

    # Control E (incomplete `warmDecision` at `gen-memo`'s boundary): dropping `other`
    # from the dirty cone reuses stale `other.crossed` and is caught across all 5 seeds.
    test-control-broken-warm-decision-caught = {
      expr = warmFold.brokenDecisionCaught;
      expected = true;
    };
  };
}
