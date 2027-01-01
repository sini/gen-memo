# Byte-parity over VARYING attribute grammars — the plane's defining property, run against a family
# of shapes rather than one fixture.
#
# A plane output is byte-identical to a cold evaluation of the same input. That is a definition and
# not a target: a plane that is fast and not byte-parity is not a faster plane, it is a wrong one.
# This suite is the standing instrument for it on the warm fold.
#
# Attribute DAGs are derived from integer seeds, never randomly: `a_i` reads `a_j` (j < i) iff
# ((seed * 13 + 7i + 5j + ij) mod 11) mod 3 ≠ 0, so every generated grammar is acyclic by
# construction, depends genuinely on both `i` and `j`, and yields a distinct topology per seed.
#
# WHAT THIS SUITE STRENGTHENED, ON ARRIVAL FROM THE RETIRING LIBRARY, AND WHY IT HAD TO. The property
# that travelled here ran over a shape with exactly ONE node. That node is the edited one, so it is
# the seed of every cone, so it is always dirty, so it always recomputes — the property could not
# observe a reused value in any of its seeds, and would have read identically against a plane that
# reused nothing. A parity oracle whose every node recomputes is a parity oracle for the evaluator.
#
# The shape here carries a SECOND node that reads the first across a declared edge. It is not the
# edited node, so whether it is recomputed turns entirely on the cone being read correctly, and its
# value differs before and after the edit — so a cone that came back empty serves it stale and the
# equality fails. `test-cone-consumer-is-armed` states that dependence as its own cell rather than
# leaving it to be inferred from the parity result.
{
  genMemo,
  genScope,
  engine,
  fx,
  lib,
  ...
}:
let
  inherit (genMemo) warmOverride;

  modp = a: b: a - b * (a / b);
  range = n: builtins.genList (x: x) n;
  aName = i: "a${toString i}";
  n = 8;
  readsOf =
    seed: i: builtins.filter (j: modp (modp (seed * 13 + 7 * i + 5 * j + i * j) 11) 3 != 0) (range i);
  topologyOf = seed: map (readsOf seed) (range n);

  # a_i = i + (the edited node's base, at a_0) + the sum of what it reads. The base therefore flows
  # from a_0 up the whole DAG, so an edit to it moves every attribute of the edited node.
  attributesFor =
    seed:
    builtins.listToAttrs (
      map (i: {
        name = aName i;
        value =
          self: id:
          i
          + (if i == 0 then (self.node id).decls.base or 0 else 0)
          + builtins.foldl' (acc: j: acc + self.get id (aName j)) 0 (readsOf seed i);
      }) (range n)
    )
    // {
      # The cross-node read. On `node` it is a constant, so no cycle is formed. On `other` it reads
      # the edited node's TOP attribute (`a7`, exercising the seeded DAG's depth) and its BOTTOM
      # attribute (`a0`, which carries `base` directly), guaranteeing the read moves under every
      # seed even if a generated DAG happens to disconnect `a7` from `a0`.
      crossed =
        self: id: if id == "other" then self.get "node" (aName (n - 1)) + self.get "node" (aName 0) else 0;
      # ★ `children` IS DECLARED, NOT OMITTED. `scopeFor` declares no
      # `parentGraph`, so both nodes are roots and `{ }` is the true containment answer; gen-scope
      # refuses the UNDECLARED case because a walk that descends nothing is indistinguishable from
      # a scope whose nodes have no children.
      children = _self: _id: { };
    };

  # The vocabulary these nodes' kinds are names in. A kind is a name in a REGISTERED vocabulary
  # rather than a free string, so the fixture registers the one kind it declares.
  hostKinds = genScope.mkKinds [ (genScope.mkKind { } "host") ];

  scopeFor =
    v:
    genScope.mkRoots {
      kinds = hostKinds;
      decls = {
        node.base = v;
        other = { };
      };
      kindById = {
        node = "host";
        other = "host";
      };
    };

  # `other` depends on `node`, so it is inside `node`'s reverse cone and must be recomputed.
  declaredDependencies = id: if id == "other" then [ "node" ] else [ ];

  mkCtx =
    seed: v:
    genScope.foldEquations { } {
      scope = scopeFor v;
      parseParent = _: null;
      schedule.equations = builtins.mapAttrs (_: f: { compute = f; }) (attributesFor seed);
      declaredDependencies = fx.contractRelation (scopeFor v) declaredDependencies;
    };
  project =
    ctx: id: attr:
    ctx.eval.get id attr;

  seeds = [
    1
    2
    3
    4
    5
  ];

  warmed =
    seed:
    warmOverride engine (mkCtx seed 3) "node" {
      base = 9;
    };
  probeNames = map aName (range n) ++ [ "crossed" ];
in
{
  _module.args.warmParityFx = {
    inherit mkCtx seeds probeNames;
  };

  flake.tests.warm-parity = {
    # Reps–Teitelbaum–Demers 1983 soundness: the warm result equals the cold evaluation with the
    # declaration pre-applied, on every attribute of every node, over every seeded grammar.
    # Soundness, not minimality — the cone is an over-approximation and this says nothing about how
    # little was recomputed.
    test-warm-equals-cold-over-seeds = {
      expr = builtins.all (
        seed:
        let
          w = warmed seed;
          c = mkCtx seed 9;
        in
        builtins.all (id: builtins.all (a: project w id a == project c id a) probeNames) [
          "node"
          "other"
        ]
      ) seeds;
      expected = true;
    };

    # THE GENERATOR ACTUALLY VARIES. Every seed yields a distinct attribute DAG topology, and each
    # seed carries at least one proper non-empty/non-full predecessor subset (confirming genuine
    # dependence on both `i` and `j`, not a constant row mask repeating mod 3).
    test-seeds-produce-distinct-topologies = {
      expr = {
        distinctCount = builtins.length (lib.unique (map topologyOf seeds));
        allVaryWithinRow = builtins.all (
          seed:
          builtins.any (
            i:
            let
              rs = readsOf seed i;
              k = builtins.length rs;
            in
            k > 0 && k < i
          ) (range n)
        ) seeds;
      };
      expected = {
        distinctCount = builtins.length seeds;
        allVaryWithinRow = true;
      };
    };

    # THE ARM. `other` is not the edited node, so whether it recomputes turns entirely on the cone
    # being read correctly, and its `crossed` value moves with the edit under EVERY seed. Stated as
    # its own cell rather than left to be inferred: if the two sides were equal for a seed, the
    # parity cell would hold on that seed against a plane that reused everything, and nothing in a
    # green run would say so. It fired once already — see `crossed`'s own note.
    test-cone-consumer-is-armed = {
      expr = builtins.all (
        seed: project (mkCtx seed 3) "other" "crossed" != project (mkCtx seed 9) "other" "crossed"
      ) seeds;
      expected = true;
    };
  };
}
