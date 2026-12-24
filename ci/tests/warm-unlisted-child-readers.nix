# A warm update and a node that declares a read of a child the node list does not carry (ADR-0008 item 2).
{
  graph,
  prelude,
  genMemo,
  genScope,
  engine,
  ...
}:
let
  S = genScope;
  inherit (builtins)
    attrNames
    elem
    filter
    head
    isAttrs
    mapAttrs
    toJSON
    tryEval
    deepSeq
    ;
  kid =
    name: host:
    S.mintNtaId {
      inherit host name;
      group = "g";
      key = "k";
    };
  y = kid "y";
  x = kid "x";
  # an id with store-path string context
  marked = s: builtins.appendContext s (builtins.getContext (builtins.toFile "ctx" ""));
  # a host whose first definition is a set `{ s = …; }` grows one child holding that `s`
  grow =
    self: id:
    let
      d = head (self.get id "defs");
    in
    if isAttrs d && d ? s then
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
  copy =
    h: id:
    let
      d = head (h.node id).decls.defs;
    in
    if isAttrs d then { "${id}-c".decls.defs = [ d.s ]; } else { };
  kinds = S.mkKinds [
    (S.mkKind { } "plain")
    (S.mkKind { nta.x = grow; } "listed")
    (S.mkKind {
      nta.y = grow;
      ntaOnDemand = [ "y" ];
    } "demand")
    (S.mkKind {
      nta.y = _: _: throw "an on-demand builder nobody asked for ran";
      ntaOnDemand = [ "y" ];
    } "mine")
    (S.mkKind {
      below = [ "plain" ];
      spawns.plain = {
        produced = "plain";
        builder = copy;
      };
    } "spawner")
  ];
  set = s: { defs = [ { inherit s; } ]; };
  num = n: { defs = [ n ]; };
  hosts = {
    l = "listed";
    a = "listed";
    o = "demand";
    p = "demand";
    q = "demand";
    n = "demand";
    d = "demand";
    v = "demand";
    m = "mine";
    s = "spawner";
    c = "listed";
  };
  start = {
    l = set 1;
    o = set 1;
    p = set 1;
    q = set 1;
    n = set { s = 1; };
    d = set 1;
    v = set 1;
    c = set 1;
  };
  # reader -> what it declares and reads; `zM` declares and does not read
  rd = {
    zL = [ (marked (x "l")) ];
    zO = [ (y "o") ];
    rO = [ "zO" ];
    rrO = [ "rO" ];
    ${y "p"} = [ (y "o") ];
    zP = [ (y "p") ];
    rP = [ "zP" ]; # through two unlisted children
    ${y "q"} = [ "w" ];
    zQ = [ (y "q") ];
    q = [ (y "q") ];
    ${x "c"} = [ (y "q") ]; # the child reads a node that is not its host
    zN = [ (y (y "n")) ];
    zD = [ (y "d") ];
    zV = [ (y "v") ];
    zM = [ (y "m") ];
    zA = [ (x "a") ];
    rA = [ "zA" ];
    zS = [ "s-c" ];
    rS = [ "zS" ];
    zT = [ "typo" ];
  };
  names = filter (i: S.decodeNta i == null) (
    attrNames (
      hosts
      // rd
      // {
        w = 0;
        lone = 0;
      }
    )
  );
  try =
    v:
    let
      r = tryEval (deepSeq v v);
    in
    if r.success then r.value else "absent";
  eq = stratum: compute: {
    inherit stratum compute;
    kind = "synthesized";
    readsAttrs = [ ];
  };
  fold =
    edit:
    S.foldEquations { } {
      scope = S.mkRoots {
        inherit kinds;
        decls =
          builtins.listToAttrs (
            map (name: {
              inherit name;
              value = num 0;
            }) names
          )
          // start
          // edit;
        kindById = builtins.listToAttrs (
          map (name: {
            inherit name;
            value = hosts.${name} or "plain";
          }) names
        );
      };
      schedule.equations = {
        children = eq "structural" (_: _: { });
        imports = eq "structural" (_: _: [ ]);
        defs = eq "resolution" (
          self: id:
          let
            k = (self.node id).decls;
          in
          if k ? seed then map (e: e.value) k.seed else k.defs
        );
        val = eq "resolution" (
          self: id:
          self.get id "defs"
          ++ (if id == y "v" then [ (builtins.length self.allNodeIds) ] else [ ])
          ++ (if id == "zM" then [ ] else map (t: try (self.get t "val")) (rd.${id} or [ ]))
        );
      };
      parseParent =
        id:
        let
          k = S.decodeNta id;
        in
        if k != null then
          k.host
        else if id == "s-c" then
          "s"
        else
          null;
      declaredDependencies = graph.mkDeclaredEdges (mapAttrs (_: map graph.mkSpawnedNodeRef) rd);
    };
  # everything the sealed result answers, node by node
  see =
    c:
    builtins.listToAttrs (
      map (name: {
        inherit name;
        value = {
          val = c.eval.get name "val";
          deps = c.trace.${name}.deps;
        };
      }) c.accessor.nodes
    );
  warm =
    c: e:
    let
      ids = attrNames e;
    in
    if builtins.length ids == 1 then
      genMemo.warmOverride engine c (head ids) e.${head ids}
    else
      genMemo.warmResolve engine c e;
  apart =
    got: want:
    filter (i: toJSON (got.${i} or null) != toJSON (want.${i} or null)) (attrNames (got // want));
  cold = fold { };
  after =
    c: e: full:
    try (apart (see (warm c e)) (see (fold full)));
  readersMoved = e: filter (i: rd ? ${i}) (apart (see (fold e)) (see cold));
  case = e: {
    wrong = after cold e e;
    moved = readersMoved e;
  };
  right = moved: {
    wrong = [ ];
    inherit moved;
  };
  one = warm cold { s = set 2; };
  dirtyOver =
    prior:
    let
      d = genMemo.warmDecision cold.accessor prior [ "lone" ];
    in
    try (filter (i: !(d.isClean i)) cold.accessor.nodes);
  dirty = [
    "lone"
    (x "c")
    "q"
    "rA"
    "rO"
    "rP"
    "rS"
    "rrO"
    "zA"
    "zD"
    "zM"
    "zN"
    "zO"
    "zP"
    "zQ"
    "zS"
    "zT"
    "zV"
  ];
  # this library over a gen-graph that refuses an edge to an unlisted node
  strict = import ../../lib {
    inherit prelude;
    graph = graph // {
      dependentsOf =
        g:
        if builtins.all (i: builtins.all (t: elem t g.nodes) (g.edges i)) g.nodes then
          graph.dependentsOf g
        else
          throw "open relation";
    };
  };
in
{
  flake.tests.warm-unlisted-child-readers = {
    test-control-listed-child = {
      expr = case { l = set 2; };
      expected = right [ "zL" ];
    };
    test-control-unrelated-edit = {
      expr = case { lone = num 9; };
      expected = right [ ];
    };
    test-on-demand-child-host-edited = {
      expr = case { o = set 2; };
      expected = right [
        "rO"
        "rP"
        "rrO"
        "zO"
        "zP"
      ];
    };
    test-child-that-reads-another-node = {
      expr = case { w = num 2; };
      expected = right [
        (x "c")
        "q"
        "zQ"
      ];
    };
    test-child-of-an-on-demand-child = {
      expr = case { n = set { s = 2; }; };
      expected = right [ "zN" ];
    };
    test-listed-child-appears = {
      expr = case { a = set 2; };
      expected = right [
        "rA"
        "zA"
        "zV"
      ];
    };
    test-spawned-child-appears = {
      expr = case { s = set 2; };
      expected = right [
        "rS"
        "zS"
        "zV"
      ];
    };
    test-on-demand-child-disappears = {
      expr = case { d = num 0; };
      expected = right [ "zD" ];
    };
    test-batch = {
      expr = case {
        o = set 2;
        s = set 2;
      };
      expected = right [
        "rO"
        "rP"
        "rS"
        "rrO"
        "zO"
        "zP"
        "zS"
        "zV"
      ];
    };
    test-warm-over-warm = {
      expr = {
        again = after one { s = set 3; } { s = set 3; };
        gone = after one { s = num 0; } { };
      };
      expected = {
        again = [ ];
        gone = [ ];
      };
    };
    # the readers with an unlisted target, what reads them, and the edit; every other node is reused
    test-reuse = {
      expr = dirtyOver cold.eval.facade;
      expected = dirty;
    };
    test-the-full-evaluation-record-decides-the-same = {
      expr = dirtyOver cold.eval;
      expected = dirty;
    };
    test-relation-handed-over-is-closed = {
      expr = try ((strict.warmDecision cold.accessor cold.eval.facade [ "lone" ]).isClean "w");
      expected = true;
    };
    # a prior that is no evaluator: the caller's relation is taken as given and not read for the check
    test-caller-built-relation-is-not-scanned = {
      expr = try (
        (genMemo.warmDecision {
          nodes = [ "a" ];
          dependencies = _: throw "scanned";
        } { } [ ]).isClean
          "a"
      );
      expected = true;
    };
  };
}
