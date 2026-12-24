# Fixture constructors for the PLANE'S accessor shape.
#
# gen-graph's `mkGraph` builds a GRAPH: a record whose relation is named `edges`, the generic
# scope->scope relation its operators bind. The plane's accessor is a different object — its
# relation is `dependencies`, the declared node-level dependency relation. The two were shape-
# identical until the names were separated, which is precisely why fixtures reached for `mkGraph`
# and nothing noticed: a coincidence of shape read as an identity of kind.
#
# ★ THE `edges` FIELD IS REMOVED RATHER THAN LEFT ALONGSIDE, AND THAT IS THE WHOLE POINT OF THIS
# FILE. A fixture handing the plane a record carrying BOTH names would keep passing if some plane
# path still read `.edges` — which is the one defect class a relation rename can introduce, masked
# by the very instrument that exists to catch it. Removing the old name makes any missed read fail
# loudly instead.
{ graph }:
rec {
  # planeOf — adapt any gen-graph graph record (its own `fixtures`, or anything built by its
  # constructors) to the plane's accessor shape.
  planeOf = g: builtins.removeAttrs g [ "edges" ] // { dependencies = g.edges; };

  # The common case: build one from an edge list in the same call.
  mkPlaneAccessor = args: planeOf (graph.mkGraph args);

  # graphOf — the crossing back, for the handful of cells that call a gen-graph operator DIRECTLY
  # as an oracle against a plane result.
  #
  # ★ DEFINED HERE RATHER THAN IMPORTED FROM `lib/graph-view.nix`, DELIBERATELY. Those cells assert
  # that the plane's answer equals gen-graph's over the same relation; an oracle that reached for
  # the subject's own adapter would go green on a defect inside that adapter, which is the one
  # place a relation rename is most likely to put one.
  # contractRelation — a fixture's relation, written as a function over the scope's root ids, put
  # through the constructor the seal carries. A ctx the plane is handed carries that value and no
  # other: the warm pass is armed with it, as the cold fold is.
  contractRelation =
    scope: dependenciesOf:
    graph.mkDeclaredEdges (
      builtins.mapAttrs (
        id: _: map (graph.mkNodeRef (x: scope.nodes ? ${x})) (dependenciesOf id)
      ) scope.nodes
    );

  graphOf = a: builtins.removeAttrs a [ "dependencies" ] // { edges = a.dependencies; };

  # queued — the graph the pending-edit cells of four suites share: a -> b -> c with x beside it,
  # and a two-member cycle a <-> b over c for the cells that need a declared fixpoint. `image` is
  # what a returned ctx is compared on against a cold evaluation of the final graph.
  queued =
    { genMemo, engine }:
    let
      hashOf = v: builtins.hashString "sha256" (builtins.toJSON v);
      weights = {
        a = 1;
        b = 10;
        c = 100;
        x = 1000;
      };
      accessorOf = edges: ws: {
        nodes = builtins.attrNames edges;
        dependencies = id: edges.${id};
        nodeData = id: { weight = ws.${id}; };
        parent = _: null;
      };
      sum =
        a: s: id:
        builtins.foldl' (acc: dep: acc + s.${dep}) (a.nodeData id).weight (a.dependencies id);
      max =
        a: s: id:
        builtins.foldl' (acc: dep: if s.${dep} > acc then s.${dep} else acc) (a.nodeData id).weight (
          a.dependencies id
        );
    in
    rec {
      inherit accessorOf weights;
      chainEdges = {
        a = [ "b" ];
        b = [ "c" ];
        c = [ ];
        x = [ ];
      };
      cycleEdges = chainEdges // {
        b = [
          "a"
          "c"
        ];
      };
      fixpoint = {
        lattices = builtins.mapAttrs (_: _: {
          bottom = 0;
          join = _: v: v;
          maxIter = 100;
        }) cycleEdges;
      };
      coldOf =
        accessor:
        genMemo.evaluate { } engine {
          inherit accessor hashOf;
          recompute = sum;
        };
      cold = edges: ws: coldOf (accessorOf edges (weights // ws));
      coldCycle =
        edges: ws:
        genMemo.evaluate { inherit fixpoint; } engine {
          accessor = accessorOf edges (weights // ws);
          inherit hashOf;
          recompute = max;
        };
      queue =
        ctx: ws:
        genMemo.batch ctx (
          map (w: {
            inherit (w) id;
            newDecls.weight = w.weight;
          }) ws
        );
      c200 = [
        {
          id = "c";
          weight = 200;
        }
      ];
      chain = cold chainEdges { };
      cycle = coldCycle cycleEdges { };
      pending = queue chain c200;
      pendingCycle = queue cycle c200;
      image = ctx: {
        inherit (ctx) store trace;
        inherit (ctx.accessor) nodes;
        data = map ctx.accessor.nodeData ctx.accessor.nodes;
        dependencies = map ctx.accessor.dependencies ctx.accessor.nodes;
      };
      # The returned ctx, its second drain and a demand through `forceCtx`, each against cold.
      settledAs = cold': ctx: {
        returned = image ctx == image cold';
        drained = image (genMemo.propagate engine ctx) == image cold';
        forced = image (genMemo.forceCtx engine ctx "a").ctx == image cold';
        queue = ctx.pending.dirty or [ ];
        inherit (ctx) store;
      };
      allSettled = store: {
        returned = true;
        drained = true;
        forced = true;
        queue = [ ];
        inherit store;
      };
    };
}
