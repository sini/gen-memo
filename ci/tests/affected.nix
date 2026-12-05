{
  genMemo,
  graph,
  engine,
  fx,
  ...
}:
let
  evaluate = opts: genMemo.evaluate opts engine;
  inherit (genMemo) affected;

  # chain: a->b->c->d (edges a=["b"], …) — a depends on b depends on c depends on d.
  ctx = evaluate { } {
    accessor = (fx.planeOf graph.fixtures.chain);
    recompute =
      _acc: _s: id:
      id;
    hashOf = builtins.toString;
  };
in
{
  flake.tests.affected = {
    # dependent cone of the leaf "d" = everyone who transitively depends on it.
    test-affected-chain-d = {
      expr = builtins.sort builtins.lessThan (affected ctx "d");
      expected = [
        "a"
        "b"
        "c"
      ];
    };
    # re-export of graph.dependentsOf over the ctx's accessor.
    test-affected-eq-dependentsOf = {
      expr = affected ctx "d";
      expected = graph.dependentsOf (fx.graphOf ctx.accessor) "d";
    };
    # nothing depends on the root "a".
    test-affected-root = {
      expr = affected ctx "a";
      expected = [ ];
    };
  };
}
