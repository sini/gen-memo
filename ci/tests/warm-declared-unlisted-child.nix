# A warm update against a fresh fold: `z` declares and reads the child `kid` that `o` grows.
{
  graph,
  genMemo,
  genScope,
  engine,
  ...
}:
let
  S = genScope;
  kid = S.mintNtaId {
    host = "o";
    name = "y";
    group = "g";
    key = "k";
  };
  eq = name: stratum: compute: {
    inherit name stratum compute;
    kind = "synthesized";
    readsAttrs = [ ];
  };
  # `o` grows `kid` while its first definition is a set, seeded from that set's `s`
  grow =
    self: id:
    let
      d = builtins.head (self.get id "defs");
    in
    if builtins.isAttrs d then
      {
        g.k = [
          {
            attr = "defs";
            def = 0;
            at = [ "s" ];
          }
        ];
      }
    else
      { };
  fold =
    {
      onDemand,
      start ? {
        s = 1;
      },
    }:
    edit:
    S.foldEquations { } {
      scope = S.mkRoots {
        kinds = S.mkKinds [
          (S.mkKind { } "plain")
          (S.mkKind ({ nta.y = grow; } // (if onDemand then { ntaOnDemand = [ "y" ]; } else { })) "host")
        ];
        kindById = {
          o = "host";
          z = "plain";
          lone = "plain";
        };
        decls = {
          o.defs = [ start ];
          z.defs = [ 0 ];
          lone.defs = [ 0 ];
        }
        // edit;
      };
      schedule.equations = {
        children = eq "children" "structural" (_: _: { });
        imports = eq "imports" "structural" (_: _: [ ]);
        defs = eq "defs" "resolution" (
          self: id:
          let
            d = (self.node id).decls;
          in
          if d ? seed then map (e: e.value) d.seed else d.defs
        );
        read = eq "read" "resolution" (
          self: id:
          if id != "z" then
            null
          else
            let
              r = builtins.tryEval (self.get kid "defs");
            in
            if r.success then r.value else "absent"
        );
      };
      parseParent =
        id:
        let
          d = S.decodeNta id;
        in
        if d == null then null else d.host;
      declaredDependencies = graph.mkDeclaredEdges { z = [ (graph.mkSpawnedNodeRef kid) ]; };
    };
  both =
    o: id: decls:
    let
      see = c: {
        reader = c.eval.get "z" "read";
        child = c.eval.get kid "defs";
      };
    in
    {
      fresh = see (fold o { ${id} = decls; });
      warm = see (genMemo.warmOverride engine (fold o { }) id decls);
    };
  same = v: {
    fresh = v;
    warm = v;
  };
  two = same {
    reader = [ 2 ];
    child = [ 2 ];
  };
  one = same {
    reader = [ 1 ];
    child = [ 1 ];
  };
  moved = {
    defs = [ { s = 2; } ];
  };
  other = {
    defs = [ 9 ];
  };
in
{
  flake.tests.warm-declared-unlisted-child = {
    test-control-listed-child-host-edited = {
      expr = both { onDemand = false; } "o" moved;
      expected = two;
    };
    test-control-listed-child-unrelated-edit = {
      expr = both { onDemand = false; } "lone" other;
      expected = one;
    };
    test-control-on-demand-child-unrelated-edit = {
      expr = both { onDemand = true; } "lone" other;
      expected = one;
    };
    test-on-demand-child-host-edited = {
      expr = both { onDemand = true; } "o" moved;
      expected = two;
    };
    test-child-that-appears = {
      expr = both {
        onDemand = false;
        start = 0;
      } "o" moved;
      expected = two;
    };
  };
}
