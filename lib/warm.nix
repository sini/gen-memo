# warm — the override cone as a reuse DECISION, and the fold that carries it to an evaluator.
#
# THE EVALUATOR IS HANDED IN, NEVER TAKEN AS A DEPENDENCY. The fold receives the engine as an
# argument and calls it; this library declares no evaluator input, because the plane decides for an
# evaluator it is given and taking one as a dependency would invert the direction the whole design
# rests on. What the fold does with it is CALL it — assemble the edited roots, a decision and a
# prior, and let the evaluator produce every value. A caller of an evaluator is not an evaluator: it
# binds no self-referential store of its own and produces no node value by applying a caller's
# computation. The evaluator handed in is the sole recompute engine.
#
# The fold reads one capability off the engine: `foldEquations`, the entry that seals a cold fold
# and, handed a prior and a decision, the warm one. It is the evaluation environment the caller
# already has, so the record may carry more and the fold reads nothing else.
#
# THE FOLD AUTHORS NO FINGERPRINT. The warm decision is the dirty cone and reads no hash, so a
# comparison here has no reader. Where one is needed, the hash plane takes the caller's `hashOf`
# (`evaluate`, `affectedSet`), and the library supplies none: a `1` edited to `1.0` is observable
# (`builtins.typeOf`, `1 / 2` against `1.0 / 2`), and only the caller can say which edits its
# dependents can tell apart. No memo ctx is built over the warm evaluation, since reuse across
# evaluations would need a prior this plane did not produce.
#
# THE WARM PASS IS SEALED BY THE ENTRY THAT SEALS A COLD ONE. The ctx this fold returns is a plane
# output, so its accessor, its relation and its trace must be what a cold fold of the edited data
# publishes (ADR-0008 item 2). The seal constructs all three in one place, over the evaluation that
# ran, and this fold constructs none of them: a relation re-derived here would be a second site free
# to drift from the first, and one carried over from the ctx it was handed is the prior's.
#
# THE DECISION IS THE INTERFACE, AND IT IS EXPORTED APART FROM THE FOLD. `warmDecision` is the whole
# of what this plane contributes to a warm evaluation: three total functions, `isClean`, `reusable`
# and `identitiesHeld`, and no values. The fold is decide-then-call on top of it, so a caller that
# wants only the decision takes only the decision, and the record that crosses the boundary has
# nowhere to put a result even if it wanted one.
#
# `identitiesHeld` IS A REFUSAL, AND IT IS THE ONE DECISION HERE WITH NO DEGRADED ARM. The other two
# answer "may this be reused"; a wrong answer there costs recomputation and nothing else, which is
# why the reuse refusal next door (`disabledModules` on an edited module) falls back to cold with a
# populated `reason` and keeps going. This one answers "did an instance's minted identity move
# between the prior evaluation and this one", and falling back to cold is worthless for it: a cold
# evaluation of the same modules emits the SAME moved identity — the move is a property of the
# module set, not of the reuse path. So the verdict is a throw naming the coordinate, the kind and
# both identities, and the only value an admitting caller observes is the EMPTY moved set. That
# asymmetry is why it is a third function rather than another `reason` string.
#
# IT HOLDS NO VALUES, LIKE THE OTHER TWO. What crosses is two maps of coordinate → minted identity
# STRING, never a config and never a node value. Building those maps is the FACT, and it belongs to
# whoever holds both evaluations at once — the evaluator, not this plane. This plane decides over
# the fact and does not go looking for it, which is the direction `isClean` already runs in.
#
# `isClean` IS THE COMPLEMENT OF THE DIRTY CONE, AND THE CONE IS READ RATHER THAN COMPUTED. The
# edited ids and the OPEN READERS, together with their reverse-reachable dependents, are `dirtySet`,
# which reads `graph.dependentsOf`; every other node is clean. An open reader is a listed node with a
# dependency the node list does not carry: a child built on demand, or one that does not exist yet.
# No path through such a child can be followed, so its reader counts as changed on every edit. A
# prior that is no evaluator's has its caller's relation taken as given: closing it is the caller's
# duty. Reps–Teitelbaum–Demers 1983 §4.3: that is a SOUND
# OVER-APPROXIMATION of AFFECTED and not AFFECTED itself — the paper states of its own set that
# "AFFECTED is determined as a result of the updating process itself" — so the cone is always
# correct to recompute and is never minimal. The hash post-filter that narrows it is `affectedSet`.
# Narrowing the WARM cone the same way is not merely unimplemented, it is a bad trade inside one
# evaluation: detecting unchanged values would force (hash) the dominant per-host spine, and the
# evaluator would then force it again — the dominant cost paid twice to save part of it once. The
# exact-AFFECTED cutoff pays off across evaluations, and reuse across evaluations is not built.
#
# `reusable` IS THE EVALUATOR'S OWN VOCABULARY, READ OFF THE FACADE. What may be served warm is the
# resolutional projection the evaluator publishes — its attribute names minus the structural
# partition — and this plane neither recomputes that partition nor keeps a second answer to it. The
# filter that stood here decided warm-servability from a DECLARED stratum, one library away, on the
# author's say-so; a derived classifier answers the same question and therefore governs, since the
# burden of proof falls on the declaration and no argument that derivation is impossible can be
# given when the derivation is sitting on the accessor. What survives that supersession is the
# SIGNATURE — node in, attribute names out — which is `Decision.reusable`'s own shape.
#
# AND THE COST OF THE WIDER PARTITION, ON THE RECORD, because the note this replaces stated it at
# the narrow reading. The superseded filter excused itself with "children and derived-children are
# never warm-served anyway", which was true of two literal names. The partition the evaluator
# applies is wider — the whole `edges-*` family and `includes` as well — so a warm evaluation pays
# edge-set recomputation it did not pay before. That is a cost fact and not a correctness fact, and
# it is taken deliberately: an edge set IS the labelled reachability relation, and the reason
# structure is always recomputed applies to it exactly.
#
# THE FOLD READS `ctx.scope`, AND `ctx.roots` IS NOT A SECOND SOURCE FOR IT. The evaluator entry
# takes `{ nodes, nodeOrder, kinds }` — the node set together with the declared vertex order and the
# kind registry it was validated against — so the record travels through here WHOLE and the splice
# reaches into `.nodes`. Rebuilding a record at the call site is not an option and not merely an
# inelegant one: it drops the registry, and an order recovered from `attrNames` is alphabetical
# rather than declared. Both are silent and both change what the evaluator does.
#
# The seal publishes the node map as `roots` as well, and this fold deliberately does NOT read it.
# The two carry the same nodes, nothing types the ctx that holds them, and a fold that took its
# membership test from one and handed the other to the evaluator would splice into a node map it did
# not evaluate on any ctx where they had drifted apart. One source, and `.nodes` off it.
#
# What the fold WRITES is both, because the ctx it returns is consumed by whoever holds it next: a
# `roots` left at its pre-edit value is a stale node map published under a live name, which is the
# same silent-drift failure read from the other end.
#
# THE SPLICE IS THIS LIBRARY'S OWN CONSTRUCTION AND CARRIES NO ATTRIBUTION. The content that arrived
# here credited a reverse-topological splice to Acar 2002; `topolog` occurs 0 times in that paper's
# archived extraction, against a live control of `adaptiv` ⇒ 76 in the same run. What is genuinely
# Acar's — the change/propagate split — lives in `drivers.nix` and is cited there.
{ prelude, graph, ... }:
let
  inherit (import ./dirtySet.nix { inherit prelude graph; }) dirtySet;

  # The declaration keys whose presence in an edit moves an EDGE rather than a value. The fold below
  # decides reuse from a cone read over the topology as it stands; an edit that reshapes the graph
  # invalidates the cone that authorised the decision, so it is refused by name rather than served a
  # decision computed against a topology that no longer holds. Topology change is `structural.nix`'s
  # concern — `applyEdgeDelta` and `retract` — over the store ctx those operate on.
  #
  # gen-scope's edge index is not among them: it rides the node record's own field
  # `labelledEdges`, outside `decls`, so an edit (which merges into `decls`) cannot reach it, and a
  # caller key spelled `__edges` in an edit is the caller's data, served like any other value.
  edgeKeys = [
    "includes"
    "neededBy"
    "parent"
  ];
  changesTopology = newDecls: builtins.any (k: newDecls ? ${k}) edgeKeys;

  # The kind an identity was minted under, read off the identity itself. `hashIdentity` emits
  # `"<kind>:<sha256>"`, so the kind travels IN the datum and the refusal needs no second argument
  # carrying it — one less thing a caller can supply inconsistently with the maps.
  kindOf = h: builtins.head (builtins.split ":" h);

  # The MOVED set: coordinates present in BOTH evaluations whose minted identity differs. Present in
  # both is the whole membership test — an instance that appears or disappears between the two is a
  # different edit and this predicate says nothing about it.
  movedIdentities =
    priorIdentities: nextIdentities:
    builtins.filter (p: (nextIdentities ? ${p}) && priorIdentities.${p} != nextIdentities.${p}) (
      builtins.attrNames priorIdentities
    );

  # `remerged` names the declaration locations this re-compose re-merged — the contributing
  # declarations, in the evaluator's own vocabulary. It is a message ingredient and nothing else, so
  # it is defaulted and read ONLY inside the throw: on the admitting path it is never forced, which
  # matters because enumerating it is O(declared-locs) spine work at the evaluator.
  #
  # `identitiesHeld { remerged ? [ ]; } { priorIdentities; nextIdentities; }` (rule
  # R7). The option is one closed set, first. The two maps are ONE record by R7 (b): they are the same
  # sort, a before and an after, the owner's `{ from; to; }` case, and nothing but a name tells them
  # apart. The record is a door too (open, R5), guarded against the options step (`optionsStep`), so
  # `remerged` given on the record is refused by name rather than silently dropped. Both specs are
  # bound once, here.
  identitiesHeldOptions = prelude.door {
    name = "gen-memo.identitiesHeld";
    next = identitiesHeldMapsSpec;
    optional = [ "remerged" ];
  };
  identitiesHeldMapsSpec = {
    name = "gen-memo.identitiesHeld";
    required = [
      "priorIdentities"
      "nextIdentities"
    ];
    open = true;
    optionsStep = identitiesHeld;
  };
  identitiesHeldMaps = prelude.door identitiesHeldMapsSpec;
  identitiesHeld = identitiesHeldOptions (o: identitiesHeldMaps (identitiesHeldCore o));
  identitiesHeldCore =
    o: args:
    let
      inherit (args) priorIdentities nextIdentities;
      remerged = o.remerged or [ ];
      moved = movedIdentities priorIdentities nextIdentities;
    in
    if moved == [ ] then
      moved
    else
      let
        p = builtins.head moved;
        from = priorIdentities.${p};
        to = nextIdentities.${p};
      in
      throw "gen-memo.identitiesHeld: minted identity moved on a warm re-compose at '${p}' (kind '${kindOf from}', was '${from}', now '${to}', re-merged declarations: ${builtins.concatStringsSep ", " remerged}, ${toString (builtins.length moved)} instance(s) moved)";

  # `warmDecision accessor prior seeds` (R7): positional, the topology and the
  # prior facade as configuration and the seeds — the edit's ids — as the subject, last.
  warmDecision =
    accessor: prior: seeds:
    let
      # Set rather than list: membership is asked once per node per attribute.
      dirty = prelude.genAttrs (
        if prior ? resolutional then
          let
            reads = prelude.genAttrs accessor.nodes accessor.dependencies;
            # A declared target may carry store-path string context; an attribute name may not.
            isListed = target: reads ? ${builtins.unsafeDiscardStringContext target};
            open = builtins.filter (id: !(builtins.all isListed reads.${id})) accessor.nodes;
            listedReads = accessor // {
              dependencies = id: builtins.filter isListed reads.${id};
            };
          in
          dirtySet { accessor = listedReads; } (seeds ++ open)
        else
          dirtySet { inherit accessor; } seeds
      ) (_: true);
    in
    {
      isClean = nid: !(dirty ? ${nid});
      reusable = prior.resolutional;
      # Closed over nothing from this record on purpose: the two maps are the whole input, so the
      # function is testable without constructing an accessor or a prior facade. It rides the
      # decision record rather than the library root because it IS part of what the plane decides
      # for one warm evaluation, and a second entry point would be a second way to ask.
      inherit identitiesHeld;
    };

  # Splice a set of data-change edits into the roots, mark the union of their reverse cones dirty,
  # and hand the evaluator ONE warm pass. Batching is not an optimisation bolted onto the single
  # case: the cone of the edits and the open readers is a single cone, so N edits cost one decision
  # and one evaluation.
  warmSplice =
    engine: ctx: edits:
    assert
      (builtins.all (id: builtins.hasAttr id ctx.scope.nodes) (builtins.attrNames edits))
      || throw "gen-memo.warm: edit target(s) must be root nodes — ${
        builtins.toJSON (
          builtins.filter (id: !(builtins.hasAttr id ctx.scope.nodes)) (builtins.attrNames edits)
        )
      } not in roots (a node spawned during evaluation is not editable; edit the root that spawns it).";
    # The engine record is a caller's, so it is checked at the entry by name: a record built for the
    # evaluator this fold used to call aborts on a missing attribute nothing can catch.
    assert
      engine ? foldEquations
      || throw "gen-memo.warm: the engine record carries no `foldEquations` (it carries ${builtins.toJSON (builtins.attrNames engine)}). A warm pass is sealed by the entry that seals a cold one: add gen-scope's own, `engine // { inherit (genScope) foldEquations; }`; an engine carrying `evalWarm` alone is the record this fold took before.";
    let
      ids = builtins.attrNames edits;
      scope' = ctx.scope // {
        nodes = builtins.foldl' (
          ns: id:
          ns
          // {
            ${id} = ns.${id} // {
              decls = (ns.${id}.decls or { }) // edits.${id};
            };
          }
        ) ctx.scope.nodes ids;
      };
      # TWO READERS OF ONE PRIOR, AND ONLY ONE OF THEM IS THE PLANE. The decision is this plane's
      # read, so it reads the restricted facade — `get`, `nodeIds`, `resolutional` and nothing
      # else. The prior handed through the seal is the EVALUATOR's read: it serves a clean attribute
      # through the demand form its declaration takes (`get`, or `getRepresentative` for a quotient
      # carrier), so it is handed the prior evaluation itself, which this fold neither reads nor
      # holds beyond the ctx it was given. Nothing is materialised and handed forward, and nothing
      # persists past this evaluation: what is reused is a result held live in the evaluation the
      # caller is already inside.
      #
      # The decision reads the PRIOR's relation, off the ctx it was handed: the cone is taken over the
      # topology the prior evaluation ran on, and the returned relation is a function of this
      # decision, so reading that one here would be a self-reference.
      decision = warmDecision ctx.accessor ctx.eval.facade ids;

      # `foldEquations { settings; prior; decision; } { scope; parseParent; schedule;
      # declaredDependencies; }`: the cold fold's own entry, handed the prior evaluation and the
      # decision. What it returns is the seal of the warm evaluation — accessor, trace, roots, scope,
      # eval — built by the expressions that build a cold seal.
      sealed =
        engine.foldEquations
          {
            inherit (ctx) settings;
            prior = ctx.eval;
            inherit decision;
          }
          {
            scope = scope';
            inherit (ctx) parseParent schedule;
            # The warm pass runs under the contract the cold fold ran under, so it refuses what that fold
            # refuses. The seal carries the contracted relation; anything else, a missing field
            # included, is refused here by name, since `null` would reach the evaluator as "no
            # contract" and serve an undeclared read. The check is a marker test: it holds of any
            # value the constructor built, not of the one behind the ctx's own `accessor`.
            declaredDependencies =
              if ctx ? declaredDependencies && graph.isDeclaredEdges ctx.declaredDependencies then
                ctx.declaredDependencies
              else
                throw "gen-memo.warm: the ctx's `declaredDependencies` must be the relation `gen-graph.mkDeclaredEdges` returns, as `foldEquations` seals it; received ${
                  if ctx ? declaredDependencies then builtins.typeOf ctx.declaredDependencies else "no such field"
                }. The warm pass is armed with the relation the cold fold was armed with, and a ctx that carries none would be served reads the cold fold refuses.";
          };
    in
    ctx // sealed;
in
{
  inherit warmDecision;

  # `warmOverride engine ctx id newDecls` (R7): positional, in `splice`'s own
  # order — the id locates the edit and the new declarations are its subject, last.
  warmOverride =
    engine: ctx: id: newDecls:
    assert
      !(changesTopology newDecls)
      || throw "gen-memo.warmOverride: edge-move on '${id}' — this fold decides reuse from a cone read over the current topology and cannot serve an edit that reshapes it; topology change is applyEdgeDelta's.";
    warmSplice engine ctx { ${id} = newDecls; };

  # The batch form. One guard per edit, one union cone, one evaluation — `warmSplice` already
  # unions the cones, so this is a guard-and-delegate wrapper and not a second fold. It takes the
  # edits themselves rather than a list of changed ids: a pure batch has to carry the data-change
  # payload, and a bare id list cannot.
  #
  # `warmResolve engine ctx edits` (R7): the one-field record became its field.
  warmResolve =
    engine: ctx: edits:
    assert
      builtins.all (id: !(changesTopology edits.${id})) (builtins.attrNames edits)
      || throw "gen-memo.warmResolve: edge-move in batch — this fold decides reuse from a cone read over the current topology and cannot serve an edit that reshapes it; topology change is applyEdgeDelta's.";
    warmSplice engine ctx edits;
}
