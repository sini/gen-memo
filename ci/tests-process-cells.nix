# One dependency chain per process, read by `tests-process.nix`. A chain past the evaluator's
# `max-call-depth` ends in a stack overflow no `tryEval` contains, so each length has a process of
# its own.
{
  scheduler,
  pass,
  links,
  preludeSrc,
  graphSrc,
  libSrc,
  scheduleFile,
}:
let
  prelude = import preludeSrc { };
  graph = import graphSrc { inherit prelude; };
  memo = import libSrc { inherit prelude graph; };
  engine =
    {
      reference = import scheduleFile { inherit prelude; };
      # Engines of a caller's own. `genAttrs` puts a function between the thunk and the node's
      # computation and holds a frame for it; `listed` does not.
      genAttrs.schedule =
        {
          accessor,
          domain,
          base,
          recompute,
          isClean,
        }:
        let
          view = base // s;
          s = prelude.genAttrs domain (id: if isClean id then base.${id} else recompute accessor view id);
        in
        s;
      listed.schedule =
        {
          accessor,
          domain,
          base,
          recompute,
          isClean,
        }:
        let
          view = base // s;
          s = builtins.listToAttrs (
            map (id: {
              name = id;
              value = if isClean id then base.${id} else recompute accessor view id;
            }) domain
          );
        in
        s;
    }
    .${scheduler};

  n = builtins.fromJSON links;
  name = i: "n${toString i}";
  positions = builtins.genList (i: i) n;
  dependencies = builtins.listToAttrs (
    map (i: {
      name = name i;
      value = if i == 0 then [ ] else [ (name (i - 1)) ];
    }) positions
  );
  built = memo.evaluate { } engine {
    accessor = {
      nodes = builtins.attrNames dependencies;
      dependencies = id: dependencies.${id};
      nodeData = _: { weight = 1; };
      parent = _: null;
    };
    recompute =
      a: store: id:
      builtins.foldl' (sum: dep: sum + store.${dep}) (a.nodeData id).weight (a.dependencies id);
    hashOf = v: builtins.hashString "sha256" (builtins.toJSON v);
  };
  last = name (n - 1);
  # Forced from the first node up, so that the edit's pass is the only deep one.
  settled = builtins.foldl' (
    done: i: builtins.seq built.store.${name i} (builtins.seq built.trace.${name i}.hash done)
  ) true positions;
in
{
  cold = built.store.${last};
  warm = builtins.seq settled (memo.splice engine built (name 0) { weight = 5; }).store.${last};
}
.${pass}
