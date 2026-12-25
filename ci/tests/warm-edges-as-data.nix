# A CALLER'S `__edges` IN A WARM EDIT IS DATA; A TOPOLOGY KEY STILL INVALIDATES (den-hoag-7nqvq).
#
# gen-scope publishes a node's edge index on the record's own field `labelledEdges`, outside `decls`. A warm
# edit merges into `decls` (`warmSplice`) and so cannot reach the index, which is why `edgeKeys`
# does not list the index's old key: an edit carrying a key spelled `__edges` is the caller's data,
# admitted and served like any other value, and the warm view equals the cold evaluation of a scope
# built with the same `decls`. The keys that move an edge (`includes`, `parent`) are still refused.
#
# Fixture after `warm-override-cross-node.nix`: `consumer` imports `producer`, and `sees` reads the
# producer's `p-val`.
{
  genMemo,
  genScope,
  engine,
  fx,
  ...
}:
let
  inherit (genMemo) warmOverride warmResolve;
  hostKinds = genScope.mkKinds [ (genScope.mkKind { } "host") ];
  mkScope =
    declsP: declsC:
    genScope.mkRoots {
      kinds = hostKinds;
      importGraph = genScope.graph.edge {
        from = "consumer";
        to = "producer";
      };
      decls = {
        producer = declsP;
        consumer = declsC;
      };
      kindById = {
        producer = "host";
        consumer = "host";
      };
    };
  attributes = {
    children = _self: _id: { };
    imports = self: id: (self.node id).labelledEdges.I or [ ];
    p-val = self: id: (self.node id).decls.v or 0;
    p-data = self: id: (self.node id).decls.__edges or null;
    sees = self: id: if id == "consumer" then (self.get "producer" "p-val") + 100 else 0;
  };
  declaredDependencies = id: if id == "consumer" then [ "producer" ] else [ ];
  mkCtx =
    scope:
    genScope.foldEquations { } {
      inherit scope;
      parseParent = _: null;
      schedule.equations = builtins.mapAttrs (_: f: { compute = f; }) attributes;
      declaredDependencies = fx.contractRelation scope declaredDependencies;
    };
  ctx0 = mkCtx (mkScope { v = 1; } { });
  view = ctx: {
    p-val = ctx.eval.get "producer" "p-val";
    p-data = ctx.eval.get "producer" "p-data";
    sees = ctx.eval.get "consumer" "sees";
    consumer-imports = ctx.eval.get "consumer" "imports";
  };
  dataEdit = {
    v = 9;
    __edges = {
      mine = [ "x" ];
    };
  };
  single = warmOverride engine ctx0 "producer" dataEdit;
  batch = warmResolve engine ctx0 {
    producer = dataEdit;
    consumer = {
      w = 1;
    };
  };
  coldSingle = mkCtx (mkScope dataEdit { });
  coldBatch = mkCtx (mkScope dataEdit { w = 1; });
  refuses = v: !(builtins.tryEval (builtins.deepSeq v v)).success;
in
{
  flake.tests.warm-edges-as-data = {
    # The control: an ordinary value edit is admitted and re-derives across the declared edge.
    test-an-ordinary-edit-is-admitted = {
      expr = view (warmOverride engine ctx0 "producer" { v = 9; });
      expected = {
        p-val = 9;
        p-data = null;
        sees = 109;
        consumer-imports = [ "producer" ];
      };
    };
    # A single edit carrying `__edges` as data: admitted, the data kept, the import relation intact.
    test-a-single-edit-carrying-edges-data-is-admitted-and-kept = {
      expr = view single;
      expected = {
        p-val = 9;
        p-data = {
          mine = [ "x" ];
        };
        sees = 109;
        consumer-imports = [ "producer" ];
      };
    };
    test-the-single-edit-equals-cold = {
      expr = view single == view coldSingle;
      expected = true;
    };
    # The batch form, beside a second ordinary edit.
    test-a-batch-edit-carrying-edges-data-is-admitted-and-kept = {
      expr = view batch;
      expected = {
        p-val = 9;
        p-data = {
          mine = [ "x" ];
        };
        sees = 109;
        consumer-imports = [ "producer" ];
      };
    };
    test-the-batch-edit-equals-cold = {
      expr = view batch == view coldBatch;
      expected = true;
    };
    # Editing the node that HAS edges: a caller `__edges` never reaches the import relation.
    test-a-consumer-edit-carrying-edges-data-leaves-its-imports = {
      expr = (view (warmOverride engine ctx0 "consumer" { __edges.mine = [ "x" ]; })).consumer-imports;
      expected = [ "producer" ];
    };
    # Genuine topology still invalidates, single and batch.
    test-an-includes-edit-is-refused = {
      expr = refuses (view (warmOverride engine ctx0 "producer" { includes = [ "consumer" ]; }));
      expected = true;
    };
    test-a-parent-edit-is-refused = {
      expr = refuses (view (warmOverride engine ctx0 "producer" { parent = "consumer"; }));
      expected = true;
    };
    test-a-batch-carrying-includes-is-refused = {
      expr = refuses (
        view (
          warmResolve engine ctx0 {
            producer = {
              v = 9;
            };
            consumer = {
              includes = [ "producer" ];
            };
          }
        )
      );
      expected = true;
    };
  };
}
