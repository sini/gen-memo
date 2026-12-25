# What `recompute` sees: its own data and its declared dependencies, on a warm run as on a cold one.
# c is the node that reads; x and y are edited or arrive around it. Outcome, what cannot be seen and
# the kind of refusal are separate cells; how long a chain may be is `ci/tests-process.nix`.
{
  lib,
  genMemo,
  engine,
  ...
}:
let
  hashOf = v: builtins.hashString "sha256" (builtins.toJSON v);
  refused = "refused";
  try =
    e:
    let
      r = builtins.tryEval (builtins.deepSeq e e);
    in
    if r.success then r.value else refused;
  accessorOf = nodes: edges: ws: {
    inherit nodes;
    dependencies = id: edges.${id} or [ ];
    nodeData = id: { w = ws.${id} or 0; };
    parent = _: null;
  };
  weights = {
    x = 1;
    y = 10;
    z = 7;
  };
  all = [
    "c"
    "x"
    "y"
  ];
  # `read` is c's computation; every other node answers its own weight.
  computing =
    read: a: store: id:
    if id == "c" then read a store else (a.nodeData id).w;
  evaluated = recompute: accessor: genMemo.evaluate { } engine { inherit accessor recompute hashOf; };
  lattices = lib.genAttrs [ "c" "p" "q" "x" ] (_: {
    bottom = 0;
    join = _: v: v;
    maxIter = 100;
  });

  # y moves from 10 to 99: c through every data-change driver, against cold.
  onData =
    edges: read:
    let
      recompute = computing read;
      before = evaluated recompute (accessorOf all edges weights);
      after = accessorOf all edges (weights // { y = 99; });
      queued = genMemo.applyDelta before "y" { w = 99; };
    in
    map (ctx: try ctx.store.c) [
      (evaluated recompute after)
      (genMemo.splice engine before "y" { w = 99; })
      (genMemo.propagateEager engine before { y.w = 99; })
      (genMemo.applyEdgeDelta engine queued "x" [ ])
      (genMemo.restabilize engine (before // { fixpoint = { inherit lattices; }; }) "y" { w = 99; })
    ];
  # Before the graph grows, after y joins it and after z does: [ before cold warm cold warm ].
  whileGrowing =
    read:
    let
      recompute = computing read;
      grown =
        nodes: evaluated recompute (accessorOf nodes { x = lib.subtractLists [ "c" "x" ] nodes; } weights);
      before = grown [
        "c"
        "x"
      ];
      one = genMemo.applyEdgeDelta engine before "x" [ "y" ];
      two = genMemo.applyEdgeDelta engine one "x" [
        "y"
        "z"
      ];
    in
    map (ctx: try ctx.store.c) [
      before
      (grown all)
      one
      (grown (all ++ [ "z" ]))
      two
    ];
  # x starts to read c: [ cold warm ].
  onRewire =
    read:
    let
      recompute = computing read;
      before = evaluated recompute (accessorOf [ "c" "x" ] { } weights);
    in
    map (ctx: try ctx.store.c) [
      (evaluated recompute (accessorOf [ "c" "x" ] { x = [ "c" ]; } weights))
      (genMemo.applyEdgeDelta engine before "x" [ "c" ])
    ];
  five = v: lib.replicate 5 v;
  twice = v: lib.replicate 2 v;

  sumOf =
    a: store: id:
    lib.foldl' (acc: dep: acc + store.${dep}) (a.nodeData id).w (a.dependencies id);
  maxOf =
    a: store: id:
    lib.foldl' (acc: dep: lib.max acc (store.${dep})) (a.nodeData id).w (a.dependencies id);
  # Every place that hands `recompute` on, reached with one of the caller's functions: `affectedSet`,
  # `runScc` called directly with a fixed input, a producer an edge delta builds, a retract, an acyclic stratum.
  sumOrMax =
    a: store: id:
    (
      if
        builtins.elem id [
          "p"
          "q"
        ]
      then
        maxOf
      else
        sumOf
    )
      a
      store
      id;
  sites =
    let
      pair = [
        "c"
        "x"
      ];
      swap = ctx: recompute: ctx // { inherit recompute; };
    in
    {
      affected =
        recompute:
        (genMemo.affectedSet engine (swap (evaluated sumOf (
          accessorOf all { c = [ "y" ]; } weights
        )) recompute) (accessorOf all { c = [ "y" ]; } (weights // { y = 99; })) [ "y" ]).hashes.c;
      loop =
        recompute:
        (genMemo.runScc engine.ascend {
          accessor =
            accessorOf [ "p" "q" "x" ]
              {
                p = [ "q" ];
                q = [ "p" ];
              }
              {
                p = 3;
                q = 5;
              };
          store.ext = 9;
          higherStrata.x = 1;
          scc = [
            "p"
            "q"
          ];
          inherit recompute;
          inherit lattices;
        }).p;
      producer =
        recompute:
        (genMemo.applyEdgeDelta engine (swap (evaluated (
          _: _: _:
          1
        ) (accessorOf pair { z = [ "c" ]; } weights)) recompute) "x" [ "z" ]).store.z;
      retract =
        recompute:
        (genMemo.retract engine (swap (evaluated sumOf (
          accessorOf all { c = [ "x" ]; } weights
        )) recompute) "x" "recompute-without").store.c;
      stratum =
        recompute:
        (genMemo.evaluate { fixpoint = { inherit lattices; }; } engine {
          accessor = accessorOf pair { } weights;
          inherit recompute hashOf;
        }).store.c;
    };
in
{
  flake.tests.reads = {
    # ===== OUTCOME: what is declared is served, and stays lazy =====
    test-a-declared-value-is-served = {
      expr = onData { c = [ "y" ]; } (a: store: (a.nodeData "c").w + store.y);
      expected = five 99;
    };
    test-an-unread-declared-value-stays-unforced = {
      expr =
        (evaluated (
          _: store: id:
          if id == "y" then
            throw "gen-memo test: y was forced"
          else
            {
              held = store.y;
              answer = store ? y;
            }
            .answer
        ) (accessorOf all { c = [ "y" ]; } weights)).store.c;
      expected = true;
    };
    test-each-site-serves-a-declared-read = {
      expr = map (site: try (site sumOrMax)) (builtins.attrValues sites);
      expected = [
        (hashOf 99)
        5
        8
        0
        0
      ];
    };
    test-the-context-keeps-the-callers-function = {
      expr =
        let
          recompute = {
            __functor = _: sumOf;
            tag = "the caller's";
          };
          before = evaluated recompute (accessorOf all { c = [ "y" ]; } weights);
          step = ctx: genMemo.applyEdgeDelta engine (genMemo.splice engine ctx "y" { w = 99; }) "x" [ ];
          after = step (step before);
        in
        {
          tag = after.recompute.tag or "another function";
          inherit (after.store) c;
        };
      expected = {
        tag = "the caller's";
        c = 99;
      };
    };

    # ===== NON-OBSERVATION: an undeclared node cannot be seen, warm or cold, as the graph grows =====
    # Each question is asked before the graph grows, after y joins it and after z does; each answer
    # stands beside a cold evaluation of the same graph.
    test-an-undeclared-node-is-not-seen-while-the-graph-grows = {
      expr = lib.mapAttrs (_: whileGrowing) {
        has = _: store: store ? y;
        orElse = _: store: store.y or 0;
        names = _: store: builtins.attrNames store;
        values = _: store: builtins.length (builtins.attrValues store);
        mapped = _: store: builtins.mapAttrs (id: _: id) store;
      };
      expected = lib.mapAttrs (_: lib.replicate 5) {
        has = false;
        orElse = 0;
        names = [ ];
        values = 0;
        mapped = { };
      };
    };
    test-an-edit-of-an-undeclared-node-is-not-seen = {
      expr = onData { } (_: store: store.y or 0);
      expected = five 0;
    };
    test-each-site-hands-over-the-declared-keys-alone = {
      expr = map (
        site:
        try (
          site (
            a: store: id:
            lib.subtractLists (a.dependencies id) (builtins.attrNames store)
          )
        )
      ) (builtins.attrValues sites);
      # The loop member has its own last value (q is declared) and the caller's fixed input beside its dependency,
      # and not x, a node it does not declare.
      expected = [
        (hashOf [ ])
        [
          "ext"
          "p"
        ]
        [ ]
        [ ]
        [ ]
      ];
    };
    test-the-keys-are-the-declared-ones = {
      expr =
        (evaluated
          (
            _: store: _:
            builtins.attrNames store
          )
          (
            accessorOf all {
              c = [
                "y"
                "x"
              ];
            } weights
          )
        ).store.c;
      expected = [
        "x"
        "y"
      ];
    };

    # ===== KIND OF REFUSAL: catchable here, by message in `ci/tests-error.nix` =====
    test-another-nodes-data-is-refused = {
      expr = onData { c = [ "y" ]; } (a: _: (a.nodeData "y").w);
      expected = five refused;
    };
    test-another-nodes-data-is-refused-in-a-loop-and-by-an-engine-of-the-callers = {
      expr =
        let
          own.schedule =
            {
              accessor,
              domain,
              base,
              recompute,
              isClean,
            }:
            lib.fix (s: lib.genAttrs domain (id: recompute accessor (base // s) id));
        in
        {
          loop = try (
            sites.loop (
              a: _: _:
              (a.nodeData "x").w
            )
          );
          own =
            try
              (genMemo.evaluate { } own {
                accessor = accessorOf all { c = [ "y" ]; } weights;
                recompute = computing (a: _: (a.nodeData "y").w);
                inherit hashOf;
              }).store.c;
        };
      expected = {
        loop = refused;
        own = refused;
      };
    };
    test-the-graph-around-a-node-is-refused = {
      expr = {
        nodes = whileGrowing (a: _: builtins.length a.nodes);
        dependencies = onRewire (a: _: a.dependencies "x");
      };
      expected = {
        nodes = five refused;
        dependencies = twice refused;
      };
    };

    # ===== WHAT IS NO OTHER NODE OF THE GRAPH ARRIVES AS IT WAS GIVEN =====
    # `parent` and a field of the caller's own, before and after every operation, against cold.
    test-the-other-accessor-fields-arrive-unchanged = {
      expr =
        let
          accessorWith =
            nodes: edges:
            accessorOf nodes edges weights
            // {
              parent = id: "over ${id}";
              kind = id: "host ${id}";
            };
          read = a: _: [
            (a.parent "c")
            (a.parent "y")
            ((a.kind or (_: "lost")) "c")
            (a ? absent)
          ];
          recompute = computing read;
          before = evaluated recompute (accessorWith all { c = [ "y" ]; });
        in
        map (ctx: ctx.store.c) [
          before
          (genMemo.splice engine before "y" { w = 99; })
          (genMemo.applyEdgeDelta engine before "c" [ "x" ])
          (genMemo.retract engine before "y" "recompute-without")
        ];
      expected = lib.replicate 4 [
        "over c"
        "over y"
        "host c"
        false
      ];
    };
    test-a-field-the-accessor-lacks-stays-absent = {
      expr =
        (genMemo.runScc engine.ascend {
          accessor.dependencies = _: [ ];
          store = { };
          higherStrata = { };
          scc = [ "c" ];
          recompute =
            a: _: _:
            builtins.attrNames a;
          inherit lattices;
        }).c;
      expected = [ "dependencies" ];
    };
    test-a-dependency-may-carry-string-context = {
      expr =
        (evaluated (computing (_: store: store.y)) (
          accessorOf all {
            c = [
              (builtins.appendContext "y" (builtins.getContext (builtins.toFile "ctx" "")))
            ];
          } weights
        )).store.c;
      expected = 10;
    };

    # ===== LOOPS: a member sees its own last value; outside a loop a node has none =====
    # p and q read each other and add their own last value until 40. Cold, and after an edit back to
    # the same data from a store that already holds 40: the solver starts from `bottom` either way.
    test-a-loop-member-reads-its-own-last-value = {
      expr =
        let
          recompute =
            a: store: id:
            lib.min 40 ((store.${id} or (throw "gen-memo test: own last value lost")) + maxOf a store id);
          cold =
            ws:
            genMemo.evaluate { fixpoint = { inherit lattices; }; } engine {
              accessor = accessorOf [ "p" "q" ] {
                p = [ "q" ];
                q = [ "p" ];
              } ws;
              inherit recompute hashOf;
            };
          low = {
            p = 0;
            q = 0;
          };
          high = low // {
            p = 3;
          };
        in
        {
          cold = (cold high).store;
          warm = (genMemo.restabilize engine (cold low) "p" { w = 3; }).store;
          coldAfter = (cold low).store;
          warmFromHigh = (genMemo.restabilize engine (cold high) "p" { w = 0; }).store;
        };
      expected = {
        cold = {
          p = 40;
          q = 40;
        };
        warm = {
          p = 40;
          q = 40;
        };
        coldAfter = {
          p = 0;
          q = 0;
        };
        warmFromHigh = {
          p = 0;
          q = 0;
        };
      };
    };
    # A ring p -> q -> r -> p, a second loop u <-> v, f that reads p alone, and x beside them. Every
    # node answers the keys it sees, so any difference between warm and cold shows. An edit in the
    # ring, an edge that opens it, a member retracted, and the graph grown beside it.
    test-members-of-one-loop-see-each-other-and-nobody-else-does = {
      expr =
        let
          ring = {
            p = [ "q" ];
            q = [ "r" ];
            r = [ "p" ];
            u = [ "v" ];
            v = [ "u" ];
            f = [ "p" ];
            x = [ ];
          };
          fixpoint.lattices = lib.genAttrs (builtins.attrNames ring ++ [ "z" ]) (_: {
            bottom = [ ];
            join = _: v: v;
            maxIter = 20;
          });
          keys =
            edges:
            genMemo.evaluate { inherit fixpoint; } engine {
              accessor = accessorOf (builtins.attrNames edges) edges weights;
              recompute =
                _: store: _:
                builtins.attrNames store;
              inherit hashOf;
            };
          before = keys ring;
          same = warm: edges: warm.store == (keys edges).store;
        in
        {
          seen = before.store;
          edited = same (genMemo.restabilize engine before "r" { w = 9; }) ring;
          opened = same (genMemo.applyEdgeDelta engine before "r" [ ]) (ring // { r = [ ]; });
          retracted = same (genMemo.retract engine before "r" "recompute-without") (
            removeAttrs ring [ "r" ] // { q = [ ]; }
          );
          grown = same (genMemo.applyEdgeDelta engine before "x" [ "z" ]) (
            ring
            // {
              x = [ "z" ];
              z = [ ];
            }
          );
          joined = try (genMemo.applyEdgeDelta engine before "p" [ "f" ]).store.p;
        };
      expected = {
        seen =
          lib.genAttrs [ "p" "q" "r" ] (_: [
            "p"
            "q"
            "r"
          ])
          // lib.genAttrs [ "u" "v" ] (_: [
            "u"
            "v"
          ])
          // {
            f = [ "p" ];
            x = [ ];
          };
        edited = true;
        opened = true;
        retracted = true;
        grown = true;
        joined = refused;
      };
    };
    test-outside-a-loop-the-old-value-of-a-node-is-hidden = {
      expr = onData { c = [ "y" ]; } (_: store: store ? c);
      expected = five false;
    };

    # ===== WHAT AN ENGINE SEES =====
    test-an-engine-sees-what-it-always-saw = {
      expr =
        let
          seen =
            schedule:
            (genMemo.evaluate { } { inherit schedule; } {
              accessor = accessorOf [ "c" "x" ] { } weights;
              recompute = sumOf;
              inherit hashOf;
            }).store.c;
          look = args: {
            c = {
              names = builtins.attrNames args;
              isFunction = builtins.isFunction args.recompute;
              functionArgs = builtins.functionArgs args.recompute;
            };
            x = 0;
          };
        in
        {
          closed = seen (
            {
              accessor,
              domain,
              base,
              recompute,
              isClean,
            }@args:
            look args
          );
          open = seen ({ recompute, ... }@args: look args);
          whole = seen (args: look args);
          ownArgument = seen (
            {
              prepare ? "mine",
              ...
            }@args:
            look args // { x = prepare; }
          );
        };
      expected =
        let
          five' = [
            "accessor"
            "base"
            "domain"
            "isClean"
            "recompute"
          ];
          same = {
            names = five';
            isFunction = true;
            functionArgs = { };
          };
        in
        {
          closed = same;
          open = same;
          whole = same;
          ownArgument = same;
        };
    };

    # ===== ENGINES: the guard does not lean on the reference scheduler =====
    # The caller's own scheduler, a wrapper around the reference scheduler that changes `recompute`,
    # and the reference scheduler handed a plain function.
    test-every-engine-is-held-to-the-declaration = {
      expr =
        let
          drive =
            value: domain: base:
            let
              s = base // lib.genAttrs domain (value s);
            in
            s;
          plain.schedule =
            {
              accessor,
              domain,
              base,
              recompute,
              isClean,
            }:
            drive (s: id: if isClean id then base.${id} else recompute accessor s id) domain base;
          wrapping.schedule =
            { recompute, ... }@args:
            engine.schedule (
              args
              // {
                recompute =
                  a: store: id:
                  [ "wrapped" ] ++ [ (recompute a store id) ];
              }
            );
          at =
            engine': read:
            (genMemo.evaluate { } engine' {
              accessor = accessorOf all { c = [ "y" ]; } weights;
              recompute = computing read;
              inherit hashOf;
            }).store.c;
          each = read: [
            (at plain read)
            (at wrapping read)
            (at engine read)
          ];
        in
        {
          declared = each (_: store: store.y);
          undeclared = each (_: store: store ? x);
          bare =
            (engine.schedule {
              accessor = { };
              domain = [ "a" ];
              base.b = 2;
              recompute =
                _: store: id:
                "${id}${toString store.b}";
              isClean = _: false;
            }).a;
        };
      expected = {
        declared = [
          10
          [
            "wrapped"
            # y's own value came through the wrapper too
            [
              "wrapped"
              10
            ]
          ]
          10
        ];
        undeclared = [
          false
          [
            "wrapped"
            false
          ]
          false
        ];
        bare = "a2";
      };
    };
    # An engine's own field on the accessor arrives; its own key in the store does not, before and
    # after a node of that name joins the graph.
    test-an-engine-adds-to-the-accessor-and-not-to-the-store = {
      expr =
        let
          own.schedule =
            {
              accessor,
              domain,
              base,
              recompute,
              isClean,
            }:
            lib.fix (
              s:
              lib.genAttrs domain (
                id:
                if isClean id then
                  base.${id}
                else
                  recompute (accessor // { limit = 5; }) (base // s // { y = 5; }) id
              )
            );
          grown =
            nodes: edges:
            genMemo.evaluate { } own {
              accessor = accessorOf nodes edges weights;
              recompute = computing (
                a: store: [
                  a.limit
                  (store.y or "none")
                ]
              );
              inherit hashOf;
            };
          before = grown [ "c" "x" ] { };
        in
        map (ctx: ctx.store.c) [
          before
          (grown all { x = [ "y" ]; })
          (genMemo.applyEdgeDelta own before "x" [ "y" ])
        ];
      expected = lib.replicate 3 [
        5
        "none"
      ];
    };
    # Engines that settle the dependencies first, hand over the declared part, or a complete table:
    # each is called with the arguments of the pass and with no other. Cold, and after an edit of b.
    test-an-engine-is-asked-nothing = {
      expr =
        let
          engineOf = value: {
            schedule =
              {
                accessor,
                domain,
                base,
                recompute,
                isClean,
              }:
              lib.fix (
                s:
                lib.genAttrs domain (
                  id:
                  if isClean id then
                    base.${id}
                  else
                    value {
                      inherit accessor s base;
                      view = base // s;
                      compute = store: recompute accessor store id;
                      deps = accessor.dependencies id;
                    }
                )
              );
          };
          run =
            own:
            let
              cold = genMemo.evaluate { } own {
                accessor = accessorOf [ "a" "b" "c" ] {
                  b = [ "a" ];
                  c = [ "b" ];
                } { b = 1; };
                recompute = sumOf;
                inherit hashOf;
              };
            in
            [
              cold.store.c
              (genMemo.splice own cold "b" { w = 10; }).store.c
            ];
        in
        lib.mapAttrs (_: value: run (engineOf value)) {
          settling = e: builtins.deepSeq (map (d: e.view.${d}) e.deps) (e.compute e.view);
          declaredPart = e: e.compute (lib.genAttrs e.deps (d: e.view.${d}));
          completeTable = e: e.compute (lib.genAttrs e.accessor.nodes (id: e.s.${id} or e.base.${id}));
        };
      expected =
        let
          right = [
            1
            10
          ];
        in
        {
          settling = right;
          declaredPart = right;
          completeTable = right;
        };
    };
  };
}
