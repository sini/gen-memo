# AN EVALUATED CTX IS CLOSED: `evaluate` refuses an accessor whose relation names, from a node, an id
# `nodes` does not list. It reads `graph.cycles` over the whole accessor before it builds, and the
# partition refuses a graph with a missing name. So a walk over the relation of a ctx `evaluate`
# built can leave `nodes` only from a start the caller supplies, which is why the forward walks
# (`graph-view.nix`, `walkView`) give gen-graph no `nodes`: it would add no certainty there.
{
  genMemo,
  engine,
  ...
}:
let
  evaluate = opts: genMemo.evaluate opts engine;
  completes = x: (builtins.tryEval (builtins.deepSeq x true)).success;
  # a → x; `x` is listed or not
  build =
    opts: nodes:
    evaluate opts {
      accessor = {
        inherit nodes;
        dependencies = id: if id == "a" then [ "x" ] else [ ];
      };
      recompute =
        a: s: id:
        builtins.foldl' (sum: dep: sum + s.${dep} or 0) 1 (a.dependencies id);
      hashOf = v: builtins.hashString "sha256" (builtins.toJSON v);
    };
  fixpoint = {
    lattices = { };
  };
in
{
  flake.tests.built-ctx-closed = {
    test-evaluate-refuses-a-dependency-outside-nodes = {
      expr = map completes [
        (build { } [ "a" ])
        (build { inherit fixpoint; } [ "a" ])
      ];
      expected = [
        false
        false
      ];
    };
    # The same relation with the target listed builds, so the refusal above is the unlisted name.
    test-control-the-listed-twin-builds = {
      expr =
        map
          (
            opts:
            (build opts [
              "a"
              "x"
            ]).store
          )
          [
            { }
            { inherit fixpoint; }
          ];
      expected = [
        {
          a = 2;
          x = 1;
        }
        {
          a = 2;
          x = 1;
        }
      ];
    };
  };
}
