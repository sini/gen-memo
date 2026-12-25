# structural — topology-changing deltas: retract + applyEdgeDelta.
#
# v1's `override` is a DATA-change only (edges fixed; lib/override.nix). These ops
# move the topology: `retract` deletes a node and splices it out of its
# dependents; `applyEdgeDelta` replaces a node's declared edge set (and sub-builds
# any newly-reachable producers). Both rebuild a FULL accessor record (v1
# override only swaps `nodeData`), re-write `trace.deps` for every node whose
# edge-set the delta touched, and — for the cycle-RISKING op — re-run a located,
# tryEval-catchable cycle check (a new edge can close a cycle the build-time
# precheck never saw), never Nix's uncatchable infinite recursion.
#
# Theory citations:
#   - Radul 2009 §6.2 `kick-out!` — retract is the DESTRUCTIVE delete half only
#     (NAME-faithful): no TMS-rememberable worldview / no premise lattice. Ours is
#     the contract declared-edge producer set, not a minimal-premise support set.
#   - Acar 2002 §4.5 — obsolete-edge splice-out is the retract MECHANISM (prune the
#     dead node + recompute its dependent cone). "Purity" here = PERSISTENCE of the
#     reader closures (Acar §8), NOT effect-freedom — `requiredBy` catches DECLARED
#     in-edges only, not the ambient hidden read (the K5/H4 risk, unenforceable in
#     pure Nix).
#   - Forgy 1982 — `applyEdgeDelta` is `modify = delete + add` over a node's edge
#     set (the change-token vocabulary; the rebuild mechanism is Acar/RTD).
#
# Dependency convention: accessor.dependencies id = ids that id depends on (consumer→producer).
{ prelude, graph, ... }:
let
  inherit (import ./hash.nix { }) hashGuarded;
  inherit (import ./reads.nix { }) scheduleWith;
  inherit (import ./graph-view.nix { }) graphView walkView;
  inherit ((import ./drivers.nix { inherit prelude graph; }).cores) queuedNodes;

  # withQueued — `domain` grown by the `queued` ids and their dependents over the graph AFTER the
  # delta. A pending edit is recomputed in the delta's own pass, never drained first: over the graph
  # before the delta a queued edit may read a node only the delta builds, or sit in a cycle only the
  # delta removes.
  withQueued =
    queued: accessor': domain:
    if queued == [ ] then
      domain
    else
      prelude.unique (
        domain ++ queued ++ prelude.concatMap (graph.dependentsOf (graphView accessor')) queued
      );

  # mkAccessor — full accessor record rebuild (v2 §3.4). Mirrors registry.nix
  # mkGraph: `dependencies` is wrapped with prelude.unique (the registry.nix:74 dedup),
  # and `parent` is carried through. Unlike v1 override's partial `// { nodeData }`,
  # structural ops move `nodes`/`dependencies`, so the whole record is rebuilt.
  #
  # ★ IT PRESERVES THE DOMAIN IT IS GIVEN AND NARROWS NOTHING. `prelude.unique` is a
  # normalization of the ANSWER, never a restriction of the QUESTION: this wrapper
  # asks nothing about membership, so an accessor rebuilt here answers for exactly
  # the ids its input relation answered for. That is what lets the SAME constructor
  # serve both accessor contracts — the caller-built relation, total over probed ids,
  # and the substrate-contracted one, fail-closed off its node set. The two domains
  # are stated once, at `graph-view.nix`.
  #
  # A graph accessor record is a DATA record (R5), so the argument stays
  # one open record: a `prelude.door` that refuses a missing field by name, catchably, when it is
  # applied, and admits an extra one. `mkAccessorCore` is the unchecked core this file's own
  # structural deltas call.
  mkAccessorCore =
    args:
    let
      inherit (args)
        dependencies
        nodes
        nodeData
        parent
        ;
    in
    {
      inherit nodes nodeData parent;
      dependencies = id: prelude.unique (dependencies id);
    };
  mkAccessor = prelude.door {
    name = "gen-memo.mkAccessor";
    required = [
      "dependencies"
      "nodes"
      "nodeData"
      "parent"
    ];
    open = true;
  } mkAccessorCore;

  # cycleGuard — refuse (LOCATED, tryEval-catchable, never Nix infinite recursion)
  # any `domain` that reaches a cycle in accessor'.dependencies. `domain` is the
  # FULL set of ids the caller's own `engine.schedule` call is about to resolve
  # (retract's revCone; applyEdgeDelta's revCone ∪ newProducers; the queued edits' cones in both) — never just the
  # edited node.
  #
  # It WAS `reCycleCheck` (self-reachability restricted to the
  # touched node only). MEASURED that restriction is unsound: `retract`/
  # `applyEdgeDelta`'s follow-on `spliceStore` calls the SAME bare
  # `prelude.fix` knot drivers.nix/affectedSet.nix guard against, and a domain
  # member that is cyclic in accessor' black-holes Nix's own uncatchable
  # "infinite recursion" — REGARDLESS of whether the cycle was newly closed by
  # this edit (in which case the touched node is self-reachable, the old check's
  # case) or was ALREADY there and merely happens to sit downstream of the
  # touched node (retract has NO precondition ruling this out — "deletion only
  # shrinks the graph" answers "can this CREATE a cycle", never "can a
  # PRE-EXISTING one already be in the domain"; applyEdgeDelta's old touched-only
  # recheck had the identical blind spot whenever the new edges are non-cyclic
  # for the touched node itself). `graph.cycles` restricted to `domain` catches
  # both shapes with one check: a newly-closed cycle always contains the touched
  # node, which is always ∈ domain (revCone is seeded there), so nothing the old
  # check caught is lost. Returns the accessor unchanged on success (so it can
  # wrap a let-binding).
  cycleGuard =
    accessor': domain:
    let
      domainSet = prelude.genAttrs domain (_: true);
      offenders = builtins.filter (id: domainSet ? ${id}) (graph.cycles (graphView accessor'));
      blame = {
        why = "cycle";
        cycle = offenders;
        # one representative cyclic path for the located blame (offenders are
        # self-reachable, so a path from the first offender back to itself exists).
        path =
          let
            o = builtins.head offenders;
          in
          graph.pathsBetween { } (walkView accessor') o o;
      };
    in
    if offenders == [ ] then
      accessor'
    else
      throw "gen-memo: structural delta's domain reaches a cycle: ${builtins.toJSON blame}";

  # spliceStore — reverse-cone recompute over a base store + obsolete prune.
  # `base` is the store the engine reads through (already pruned of any dead key);
  # `revCone` is the set of ids to recompute (the dependents whose values move).
  # A revCone node reads its FRESH value from the in-progress store; everything else
  # falls through to `base` — the authoritative merged view, since the cone alone
  # would miss non-cone deps. `keep` is the final node set: store keys NOT in keep are
  # pruned (obsolete-node removal). Acar §4.5 splice-out.
  #
  # A structural delta moves the topology, so nothing in the cone may be served from
  # the prior store — the decision here is `nothing is clean`, and the whole cone is
  # the domain.
  spliceStore =
    {
      engine,
      accessor',
      base,
      revCone,
      recompute,
      keep,
    }:
    let
      spliced =
        base
        // scheduleWith engine {
          accessor = accessor';
          domain = revCone;
          inherit base recompute;
          isClean = _: false;
        };
      keepSet = prelude.genAttrs keep (_: true);
    in
    prelude.filterAttrs (id: _: keepSet ? ${id}) spliced;
in
{
  inherit mkAccessor;

  # retract — delete deadId from the graph (Radul kick-out!, destructive half).
  #
  # retractPolicy ∈ { "error", "recompute-without" } (default "error"):
  #   "error"             — throw a LOCATED blame if deadId has DECLARED in-edges
  #                         (some dependent still names it as a producer). The
  #                         conservative default: a declared reader of a deleted
  #                         producer is treated as a contract violation.
  #   "recompute-without" — splice deadId out of every dependent's dependency list
  #                         and re-fold the dependent cone sans deadId. Soundness is
  #                         claimed for structural (edge-folding) readers: a reader
  #                         that sums over `accessor.dependencies id` simply drops the
  #                         deadId term. A reader that hard-reads deadId by NAME
  #                         (outside the declared relation) is the unenforceable K5/H4
  #                         ambient read — out of contract.
  #
  # Node removal cannot CREATE a cycle (deletion only shrinks the graph) — but it
  # can still expose an ALREADY-cyclic remainder to `spliceStore`'s engine.schedule,
  # so the domain (revCone) is guarded (see cycleGuard's header).
  retract =
    engine: ctx: deadId: retractPolicy:
    let
      policy = if retractPolicy == null then "error" else retractPolicy;
      inherit (ctx) recompute hashOf accessor;

      # Declared in-edges: dependents that name deadId as a producer.
      requiredBy = builtins.filter (id: builtins.elem deadId (accessor.dependencies id)) accessor.nodes;

      # The node-removed accessor: deadId dropped from nodes; every dependent's
      # dependency list has deadId spliced out (an edge a→deadId is DROPPED, not
      # redirected). nodeData/dependencies fall through for the surviving nodes.
      nodes' = builtins.filter (id: id != deadId) accessor.nodes;
      dependencies' = id: builtins.filter (d: d != deadId) (accessor.dependencies id);
      accessor' =
        accessor
        // mkAccessorCore {
          dependencies = dependencies';
          nodes = nodes';
          inherit (accessor) nodeData parent;
        };

      # Reverse cone of deadId = its dependents (the nodes whose value moves when
      # deadId vanishes). Computed over the PRIOR accessor (deadId still present),
      # so dependentsOf can see who pointed at it. The queued edits' cones join it.
      queued = builtins.filter (id: id != deadId) (queuedNodes ctx);
      revCone = withQueued queued accessor' (graph.dependentsOf (graphView accessor) deadId);

      # THE GUARD (see cycleGuard's header). revCone is the exact
      # domain `spliceStore` below hands `engine.schedule`.
      checkedAccessor = cycleGuard accessor' revCone;

      # Splice base: deadId removed FIRST. A dependent that still hard-reads deadId
      # by name would then throw "missing" (correct — that is the out-of-contract
      # ambient read), rather than silently reading a STALE value.
      baseWithoutDead = removeAttrs ctx.store [ deadId ];
      store' = spliceStore {
        inherit engine recompute;
        accessor' = checkedAccessor;
        base = baseWithoutDead;
        inherit revCone;
        keep = nodes';
      };

      # Re-write trace.deps for EVERY edge-touched node (the dependents whose
      # dependency list lost deadId) + drop deadId's own trace entry, and re-hash the
      # cone nodes whose value moved. Edge-touched = requiredBy (their declared
      # dependencies changed); they must carry FRESH deps (else verify/support read stale deps).
      traceWithoutDead = removeAttrs ctx.trace [ deadId ];
      trace' =
        traceWithoutDead
        // prelude.genAttrs revCone (id: {
          deps = checkedAccessor.dependencies id;
          hash = hashGuarded hashOf store'.${id};
        });

      blame = {
        why = "retract-in-edges";
        dead = deadId;
        inherit requiredBy;
      };
    in
    if policy == "error" && requiredBy != [ ] then
      throw "gen-memo: retract of node with declared in-edges: ${builtins.toJSON blame}"
    else
      {
        store = store';
        trace = trace';
        accessor = checkedAccessor;
        inherit recompute hashOf;
      };

  # applyEdgeDelta — replace changedId's edge set with newEdges (the
  # topology-changing override v1 lacked; Forgy modify = delete + add).
  #
  #   - newEdges is DEDUPED (prelude.unique) to match the mkGraph edge contract
  #     (registry.nix:74). `[b c c]` must collapse to `[b c]` else the recompute
  #     fold double-counts the dup (the CONFIRMED bug: store.a = 211 not 311).
  #   - nodes' = prelude.unique (nodes ++ newEdges) — grows if a new target appears.
  #   - NEW PRODUCERS: a newEdges target z may name a node not in the prior nodes
  #     (or whose forward closure adds nodes). z is a *dependency* of changedId,
  #     NOT a *dependent*, so the reverse cone never binds it ⇒ `recompute
  #     changedId`'s `s.z` would throw "missing". So the newly-reachable producer
  #     subgraph is SUB-BUILT over accessor', in the same pass as the reverse cone.
  #   - cycleGuard covers the FULL domain (revCone ∪ newProducers) — a cycle can
  #     reach this op either newly-closed by the added edges, or PRE-EXISTING and
  #     merely downstream of changedId (unconditional, never
  #     skipped — see cycleGuard's header for why the old touched-only,
  #     added-edges-gated recheck was unsound).
  #
  # ★★★ THE NEW-PRODUCER WALK BELONGS TO THE CALLER-BUILT ACCESSOR CONTRACT, AND THIS
  # IS THE SITE WHERE THAT MATTERS. `forwardReach` probes `dependencies` at an id that
  # is BY DEFINITION not yet a member — discovering ids outside the node set is the
  # feature, not an edge case — so this operation REQUIRES a relation total over
  # probed ids. A substrate-contracted relation is fail-closed instead: it owes no
  # answer at a non-member. The two contracts are stated once at `graph-view.nix`;
  # `ci/tests/accessor-modes.nix` measures both the probe and the refusal. Read that
  # statement before adding a membership check here: this operation belongs to the
  # caller-built contract, and a check would close the discovery it exists for.
  applyEdgeDelta =
    engine: ctx: changedId: newEdges:
    let
      inherit (ctx) recompute hashOf accessor;
      newEdgesU = prelude.unique newEdges;

      # The new dependency function (changedId's out-edges replaced). It is
      # independent of the node-set, so forward reachability can be queried off
      # it before the node-set is finalized.
      dependencies' = id: if id == changedId then newEdgesU else accessor.dependencies id;

      # New producers: forward-reachable from newEdges over the new edge function,
      # minus the prior node set. These are fresh DEPENDENCIES that the reverse cone
      # fix does not bind, so the full node-set must grow to include them and they
      # must be SUB-BUILT with it (else `recompute changedId`'s
      # `s.z` throws "missing").
      priorSet = prelude.genAttrs accessor.nodes (_: true);
      forwardReach = prelude.unique (
        newEdgesU ++ prelude.concatMap (graph.reachableFrom { edges = dependencies'; }) newEdgesU
      );
      newProducers = builtins.filter (id: !(priorSet ? ${id})) forwardReach;

      # New full accessor: changedId's dependencies replaced; node set grown by ALL
      # the newly-reachable producers (not just the direct newEdges targets — a fresh
      # target may itself read further fresh producers). dependencies'/nodeData/parent
      # fall through for everyone else.
      nodes' = prelude.unique (accessor.nodes ++ newProducers);
      accessor' =
        accessor
        // mkAccessorCore {
          dependencies = dependencies';
          nodes = nodes';
          inherit (accessor) nodeData parent;
        };

      # Reverse cone of changedId over the NEW accessor (added edges pull new
      # producers in as DEPS, not dependents; removed edges shrink the cone).
      revCone = prelude.unique ([ changedId ] ++ graph.dependentsOf (graphView accessor') changedId);

      # Everything the pass resolves: the changed node's cone, the fresh producers and the
      # queued edits' cones. ONE domain, because a fresh producer may read a queued node.
      # Nothing in it has a prior value to be clean against.
      rebuilt = withQueued (queuedNodes ctx) accessor' (prelude.unique (revCone ++ newProducers));

      # THE GUARD (see cycleGuard's header), over that whole domain. A newly-closed cycle
      # always contains changedId, which is always ∈ revCone, so this subsumes the old
      # touched-only recheck as well as covering the pre-existing-downstream-cycle case it
      # missed. BEFORE any splice. keep = nodes' (no obsolete prune here; nodes only grow).
      checkedAccessor = cycleGuard accessor' rebuilt;
      store' = spliceStore {
        accessor' = checkedAccessor;
        inherit engine recompute;
        base = ctx.store;
        revCone = rebuilt;
        keep = nodes';
      };

      # Re-write trace.deps for the edge-touched node (changedId) + re-hash the
      # cone nodes whose value moved + the new producers. changedId's deps MUST be
      # the FRESH newEdgesU (else verify/support read stale deps).
      trace' =
        ctx.trace
        // prelude.genAttrs rebuilt (id: {
          deps = checkedAccessor.dependencies id;
          hash = hashGuarded hashOf store'.${id};
        });
    in
    {
      store = store';
      trace = trace';
      accessor = checkedAccessor;
      inherit recompute hashOf;
    };
}
