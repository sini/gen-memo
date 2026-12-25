# One loop per process, read by `tests-process.nix` for its counters: `members` nodes in one ring,
# which all climb together to `rounds`, so that members and rounds can grow apart.
{
  members,
  rounds,
  preludeSrc,
  graphSrc,
  libSrc,
  scheduleFile,
}:
let
  prelude = import preludeSrc { };
  graph = import graphSrc { inherit prelude; };
  memo = import libSrc { inherit prelude graph; };
  # A bounded ascent of the caller's own. It lays no set over another, so every merge that is counted
  # is the library's or the scheduler's.
  ascend =
    {
      members,
      bottomOf,
      advance,
      settledBy,
      bound,
    }:
    builtins.foldl'
      (
        state: _:
        if state.settled then
          state
        else
          let
            next = advance state.values;
            settled = builtins.all (m: settledBy m state.values.${m} next.${m}) members;
          in
          builtins.seq settled {
            inherit settled;
            values = next;
            rounds = state.rounds + 1;
          }
      )
      {
        settled = false;
        values = prelude.genAttrs members bottomOf;
        rounds = 0;
      }
      bound;
  engine = import scheduleFile { inherit prelude; } // {
    inherit ascend;
  };

  n = builtins.fromJSON members;
  top = builtins.fromJSON rounds;
  name = i: "n${toString i}";
  ids = builtins.genList name n;
  next = builtins.listToAttrs (
    builtins.genList (i: {
      name = name i;
      value = [ (name (if i == n - 1 then 0 else i + 1)) ];
    }) n
  );
  larger = a: b: if a > b then a else b;
in
(memo.evaluate
  {
    fixpoint.lattices = prelude.genAttrs ids (_: {
      bottom = 0;
      join = larger;
      maxIter = top + 1;
    });
  }
  engine
  {
    accessor = {
      nodes = ids;
      dependencies = id: next.${id};
      nodeData = _: { inherit top; };
      parent = _: null;
    };
    recompute =
      a: store: id:
      let
        value = 1 + builtins.foldl' (most: dep: larger most store.${dep}) 0 (a.dependencies id);
      in
      if value > (a.nodeData id).top then (a.nodeData id).top else value;
    hashOf = builtins.toJSON;
  }
).store.${name 0}
