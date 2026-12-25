# hash — internal content-hash guarding, shared by build and the override cone.
#
# Mokhov 2018 assumes a TOTAL `hash :: Hashable v => v -> Hash v` (§3.1) feeding
# the verifying trace (§4.2.2). Nix `hashOf` is PARTIAL on function-bearing values
# (not toJSON-able; the error is uncatchable by tryEval) — no Hashable instance.
# Modelled structurally: such values get `hash = null` and are conservatively
# always-dirty (never false-clean). ★ THE NULL RULE ITSELF HAS NO PAPER BEHIND IT —
# it is an operational Nix fact and not a theorem, and the disclaimer travels with
# the rule wherever the rule goes.
#
# ★★ THERE ARE THREE PARTIALITIES, and all three land on that null rule. `hashGuarded` is the
# only application site of the constructions below, so the ten call sites that hand it a whole
# node value are covered at one place.
#   1. FUNCTION-BEARING — the rule above.
#   2. NON-WELL-FOUNDED — a value whose walk does not end. A self-loop, a two-cycle or an
#      unboundedly generated value is an ordinary readable Nix value with no finite walk, and
#      an unbounded walker meets the evaluator's call-depth ceiling on it — an abort `tryEval`
#      does not contain, where the cold evaluation it decides for has a value. A DERIVATION is
#      the ordinary member of the class (a config value containing a package), and `project`
#      below normalises it to a keyed, sealed image before anything descends; EVERYTHING ELSE is met by a
#      BOUNDED walk whose exhaustion lands on null.
#   3. A CATCHABLE BOTTOM IN THE WALK'S PREFIX. A cold read forces only what its consumer
#      reads; the walk forces every position up to the first function, so it is strictly
#      stricter, and a lazy `throw` (or `assert`) no consumer reads fails the walk where the
#      cold read returns. nixpkgs is the ordinary case: its first attribute in name order, its
#      aliases and its meta checks (unfree, broken, insecure) are lazy throws. A walk that
#      throws is caught and lands on null. The catch is around the WALK and never around
#      `hashOf`: the walk forces a superset of what `hashOf` forces, so a throw out of
#      `hashOf` is the caller's own and stays loud.
#
# THE RESIDUE, the enumerated exception (ADR-0025 item 1): a missing attribute, a type error,
# `abort` and a stack overflow in the walk's prefix are UNCATCHABLE by any Nix construction,
# so they still take the evaluation down where a cold read succeeds — unchanged from before
# the catch existed.
#
# WHY A PROJECTION AND NOT A REFUSAL. A config value containing a package is the
# ORDINARY shape, so a plane that refused derivation-valued nodes would refuse
# ordinary configurations, and a construction whose correct behaviour is to reject
# the common case is not a construction. The value is CARRIABLE — its drvPath
# resolves fine — it is only UNHASHABLE.
#
# NOT PART OF THE PUBLIC SURFACE, deliberately. `lib/default.nix` does not fold this
# file in; the files that need the guards import it directly. That is the state this
# content shipped in and it is kept rather than widened in passing: the plane hashes
# for its own reuse decision, and the evaluator it decides for is owed no hash surface
# at all. Putting any of these on the export list would be a new surface arriving under
# cover of a move — the projection least of all: it is an admission-time normalisation
# internal to hashing, not a value transformation the plane offers anyone.
{ ... }:
let
  # THE ONE BOUND, an engine constant. Past it the walk ends `exhausted` and the
  # value is always-dirty, which changes what the plane COSTS and never what it ANSWERS.
  #
  # `maxDepth` (D) is a real ceiling. The walk below spends two evaluator call frames per level
  # (the walker and the `builtins.any` that calls it), so D levels cost 2·D frames against a
  # default `max-call-depth` of 10000; D = 2500 leaves the other half to whatever called the
  # plane. ONE D for upstream Nix, Determinate and Lix. Derivation in the README (Limitations).
  # The budget assumes a `hashOf` that spends one frame per level, as the plane's `toJSON` does;
  # `hashOf` is the caller's, and a deeper-recursing one narrows the caller's half.
  #
  # WHAT THE BOUND COSTS, as properties rather than figures:
  #   - the walker family: at most D closures per `unhashable`, built once per import of this
  #     file and only as deep as a value has reached. Nothing per value.
  #   - R1, a value that exhausts: Θ(D × the acyclic mass the walk completes before each step
  #     down the cycle). A self-loop costs D steps; bulk ahead of the back edge in name order is
  #     re-walked on every unrolling.
  #   - R2, reuse: an acyclic value with a container at image depth ≥ D is always-dirty. The
  #     unbounded walk hashed it only when its caller left room, at caller depth c only below
  #     depth (10000 − c)/2, so the loss is cost and never answer.
  #
  # ★ THE FALLBACK IS SILENT, and that is recorded rather than accepted: nothing tells a
  # consumer its node went always-dirty on the bound. `classify` names the reason and stays
  # internal (tests read it); emitting it is owed through the warned-outcome channel
  # that was ruled — the result carrying its own provenance — and is not built here.
  maxDepth = 2500;

  # THE DEPTH IS WHICH WALKER RUNS, NOT AN ARGUMENT. `walkerAt k` decides a position at nesting
  # depth k, and its children are decided by the walker one level down, bound once in its closure,
  # so a position costs exactly what the unbounded walk cost it: no counter, no partial
  # application, no comparison. The family is built lazily, once, as deep as a value reaches.
  # Past D the walker is `past`, which answers `true` on any container. Every walker answers
  # `true` on a function and short-circuits, so the walk is a PREFIX of the unbounded depth-first
  # walk in the same order: it forces nothing that walk did not force and stops no later.
  # The builtins are bound locally: a `builtins.X` select inside a walker nested this deep
  # walks a longer environment chain per position than the unbounded walk did.
  # `onUnseen` is what a string with context or a path answers: `false` where the walk only asks for
  # finiteness, a throw where it also asks whether `toJSON` would drop something (`hashGuarded`).
  walkerFrom =
    onFunction: onUnseen:
    let
      inherit (builtins)
        isFunction
        isList
        isAttrs
        isString
        isPath
        hasContext
        any
        attrValues
        ;
      walkerAt =
        k:
        let
          next = if k + 1 == maxDepth then past else walkerAt (k + 1);
        in
        v:
        if isFunction v then
          onFunction
        else if isList v then
          any next v
        else if isAttrs v then
          any next (attrValues v)
        else if isString v then
          hasContext v && onUnseen
        else
          isPath v && onUnseen;
      past =
        v:
        isFunction v && onFunction
        || isList v
        || isAttrs v
        || (if isString v then hasContext v else isPath v) && onUnseen;
    in
    walkerAt 0;
  unhashable = walkerFrom true false;
  exhausts = walkerFrom false false;
  unhashableOrUnseen = walkerFrom true (throw "gen-memo: a string with context or a path");
  # `exhausts` walks PAST functions, so it can reach a throw `unhashable` stopped short of. If
  # `unhashable` returned true without throwing and `exhausts` throws, `unhashable` stopped at a
  # function: a bound reached first is reached identically by `exhausts`, which then answers true.
  classify =
    v:
    let
      projected = project v;
      r = builtins.tryEval (unhashable projected);
      e = builtins.tryEval (exhausts projected);
    in
    if !r.success then
      "throws"
    else if !r.value then
      "finite"
    else if e.success && e.value then
      "exhausted"
    else
      "function";

  # The derivation shape, tested at EVERY position rather than at the root. A root-only
  # test fixes the root instance and leaves the class expressible one attribute deeper,
  # which is a repair rather than a construction.
  #
  # `v ? drvPath` is not decoration: the projection below READS `drvPath`, so the
  # predicate that admits a value to that branch must test for it. `type = "derivation"`
  # is the marker convention, and an attrset carrying the marker without the attribute —
  # a stub, a fixture, a redacted or serialised derivation record — is unremarkable.
  # Under a marker-only predicate such a value dies on the missing attribute, and that
  # death is UNCATCHABLE, so the guard would have introduced at admission exactly the
  # failure mode it exists to remove. Under this predicate it falls through to ordinary
  # descent instead.
  isDrv = v: builtins.isAttrs v && (v.type or null) == "derivation" && v ? drvPath;

  # THE SHORT-CIRCUIT IS THE WHOLE MECHANISM. A derivation is self-referential through
  # its own `all`, so a walker that descends into it diverges — and one that recognises
  # it FIRST never descends. Recognising before descending is what removes the class at
  # every depth rather than at the root.
  #
  # ★ THE IMAGE OF A DERIVATION (owner-ruled 2026-09-30). The
  # OUTERMOST derivation's `drvPath` is read and keys the image as `__drvPath`; every other own
  # attribute is hashed structurally, except the attributes that make it self-referential (`all`
  # and the output attributes), which are dropped; its `outPath` is blinded like any other. Under the bare `{ __drvPath }` image
  # three sub-classes read UNCHANGED where a cold evaluation distinguishes them, and the image
  # separates all three: (1) a literal record spelling the tag; (2) the marker shape, a derivation
  # overlaid with `//`, which keeps its drvPath (`drv // { meta.description = …; }`, at any depth);
  # (3) the output-path coercion, under which `toJSON` reads any attrset carrying `outPath` as that
  # string alone, so `outPath` (and `__toString`) is BLINDED, renamed under the reserved prefix, at
  # every position.
  #
  # ★ THE KEY ESCAPE (owner ruling 2026-10-04). `blind` is the only site where an
  # attrset's keys enter the image, and it maps them through `escName`: `outPath` ↦ `__outPath`,
  # every key beginning `__` ↦ that key with one more `_`, every other key ↦ itself. The three
  # branches have disjoint images (`{ "__outPath" }`, keys beginning `___`, keys not beginning `__`),
  # so the map is injective, and its image holds neither a stand-in key (`__drvPath`, `__sealed`,
  # `__nestedDrv`) nor a key `toJSON` coerces on (`outPath`, `__toString`). No user data can spell a
  # stand-in, at any position.
  #
  # ★ INSIDE A DERIVATION'S ATTRIBUTES THE IMAGE SEALS, and what it seals is the residue. Reading
  # a nested `drvPath`, or walking `passthru`, instantiates whatever that value reaches (NixOS
  # tests, package sets, alias throws): measured over 2855 nixpkgs packages, 19.8x thunks, past
  # 6 GB on a single package, and 8 of 29 chunks dead. Pure Nix cannot decide those positions
  # without forcing them, so they are sealed present/absent:
  #   - a function is `{ __sealed = true; }`;
  #   - a nested derivation is `{ __nestedDrv = true; }`, and its `drvPath` is never read;
  #   - `passthru`, `tests` and every top-level attribute named in `passthru` are
  #     `{ __sealed = true; }`. The names are matched in the escaped key space, so an attribute
  #     named in `passthru` as `outPath` or `__toString` is sealed too: it collides by sealing,
  #     never by spelling a stand-in.
  # THE DECLARED EXCEPTION (ADR-0025 item 1; the suite's residue-is-stated cell): two values
  # read UNCHANGED that differ only at (R1) a changed function inside a derivation's attributes;
  # (R2) a nested derivation swapped where it does not feed the outer `drvPath` (a build input
  # still separates through it); (R3) anything inside `passthru` or `tests`, or in a top-level
  # attribute named in `passthru`; (R5) a derivation's output attributes or `all`, which the image
  # drops. Presence separates at every seal. 12 of the 2855 packages carry a package set outside
  # `passthru` (Haskell `scope`, Lisp `pkgs`) whose walk throws: caught, so always-dirty.
  #
  # ★★ WHY THE PROJECTION IS NOT INJECTIVE: IT SEALS AND DROPS, AND FOR NO OTHER REASON. Every
  # collision above forgets information (a seal keeps presence only, a drop keeps nothing); none
  # is a user value spelling a stand-in, because the key escape puts every stand-in outside the
  # image of user data. `project`'s codomain is a subset of its domain, and that does NOT make it
  # idempotent: `project (project drv)` escapes the image's `__drvPath` and so differs from
  # `project drv`, which is how the escape separates a literal image from the value it images.
  #
  # ★ WHAT IS NOT REMOVED HERE: the GENERAL non-well-founded class. The projection is
  # lazy and passes a plain self-referential attrset through; the bounded walk above is
  # what meets it. A total acyclicity predicate is still not constructible — deciding it
  # needs the descent that never ends — and the walk does not decide it: it SEMI-decides
  # bounded finiteness, and its bound falls back to always-dirty rather than refuse. A
  # bound that refuses would be the ceiling invented to bound a cost; one that falls back
  # changes cost only.
  escName =
    k:
    if k == "outPath" then
      "__outPath"
    else if builtins.substring 0 2 k == "__" then
      "_" + k
    else
      k;
  blind =
    v: m:
    let
      touched = builtins.filter (k: k == "outPath" || builtins.substring 0 2 k == "__") (
        builtins.attrNames v
      );
    in
    if touched == [ ] then
      m
    else
      removeAttrs m touched
      // builtins.listToAttrs (
        map (k: {
          name = escName k;
          value = m.${k};
        }) touched
      );
  inDrv =
    v:
    if builtins.isFunction v then
      { __sealed = true; }
    else if isDrv v then
      { __nestedDrv = true; }
    else if builtins.isList v then
      map inDrv v
    else if builtins.isAttrs v then
      blind v (builtins.mapAttrs (_: inDrv) v)
    else
      v;
  project =
    v:
    if isDrv v then
      let
        own = removeAttrs v (
          [
            "all"
            "drvPath"
          ]
          ++ (v.outputs or [ (v.outputName or "out") ])
        );
        sealedKeys = [
          "passthru"
          "tests"
        ]
        ++ map escName (builtins.attrNames (v.passthru or { }));
      in
      builtins.mapAttrs (k: x: if builtins.elem k sealedKeys then { __sealed = true; } else inDrv x) (
        blind own own
      )
      // {
        __drvPath = v.drvPath;
      }
    else if builtins.isList v then
      map project v
    else if builtins.isAttrs v then
      blind v (builtins.mapAttrs (_: project) v)
    else
      v;

  # ★ WHAT A READER SEES AND `toJSON` DROPS: a string's context (the `.drv` it pulls in) and a path's
  # location (the directory it sits in; `toJSON` writes the store copy of its content). `hashOf` is
  # handed both as they are, so one that takes a string or a path directly goes on working, and
  # what it may have dropped is digested here, position by position, beside its answer. Every other
  # leaf is `null`, so neither a location nor a context can be spelled by one.
  unseen =
    v:
    if builtins.isString v then
      if builtins.hasContext v then builtins.getContext v else null
    else if builtins.isPath v then
      toString v
    else if builtins.isList v then
      map unseen v
    else if builtins.isAttrs v then
      builtins.mapAttrs (_: unseen) v
    else
      null;
  # ★ NO `hashOf` ANSWER CAN SPELL A MARKED HASH. A marked string begins `__unseen:`; a plain one is
  # itself, and one beginning `__` gains one more `_`, so the two never meet, the rule `escName`
  # follows for keys. An answer that is no string is marked as a record under the same reserved name.
  plainHash = h: if builtins.isString h && builtins.substring 0 2 h == "__" then "_" + h else h;
  markedHash =
    projected: h:
    let
      digest = builtins.hashString "sha256" (builtins.toJSON (unseen projected));
    in
    # A `hashOf` that answers `null` says "always-dirty" (`hashEq`), and a marked `null` would not.
    if h == null then
      null
    else if builtins.isString h then
      "__unseen:${digest}:${h}"
    else
      {
        __unseen = digest;
        __hash = h;
      };
in
{
  inherit
    project
    classify
    maxDepth
    ;

  # `hashOf` runs over the PROJECTED value, and the walk reads the same image, so it certifies
  # exactly the value `hashOf` is handed, a derivation's `drvPath` content included.
  # Projection preserves functions OUTSIDE a derivation (they fall through unchanged), so the
  # discrimination the null rule rests on is untouched there: a function beside a derivation
  # still answers `null`. A function INSIDE a derivation's attributes is sealed (R1), so a
  # package carrying one still hashes. What changes is that the derivation no longer takes the
  # evaluation down first.
  #
  # The walk runs under `tryEval`, so a walk that throws is null (the third partiality): the
  # node is always-dirty and recomputed, and its answer is the cold one. That is not the cold
  # COST: the walk still pays to reach its verdict, on top of the recompute, so a node carrying
  # a package set that the throw used to end early now pays for the walk (a node holding
  # `pkgs.perlPackages`: +1.28 M thunks over the import floor, per first hash).
  #
  # ★ THE CERTIFICATE IS SCOPED, and the scope is the enumerated exception (ADR-0025 item 1,
  # README Limitations): the walk needs up to 2·D frames and runs to completion before a
  # one-frame-per-level `hashOf` needs up to D, so a CALLER already deeper than `max-call-depth`
  # − 2·D still meets the abort this walk removes everywhere else — 4990 open caller frames
  # for the self-loop and 4992 for the deepest admitted chain, measured with the suite's
  # `underFrames` at the default on all three evaluators, one frame below the unguarded walk
  # (the `tryEval`). A consumer `hashOf` that spends more per level narrows it.
  #
  # **`gen-resolve.classKey` RETIRED WITH NO SUCCESSOR CONSTRUCT, and its CEILING did not
  # retire with it.** `classKey` was a stable digest of a consumer-designated attribute's
  # resolved value, offered as a CONSERVATIVE KEY AND EXPLICITLY NOT A SOUNDNESS PROOF: it
  # NARROWS reuse candidates and does not prove two nodes interchangeable. Its stated term
  # on every consumer was that reuse keyed on it MUST be backed by a BYTE-IDENTITY GATE —
  # drvPath equality of the materialized output — as the total correctness oracle. **Key
  # narrows; gate decides.** Inheriting a key without that term makes it a claim it was
  # never written to be.
  #
  # **HALF OF THAT TERM IS VACUOUS HERE, BY THIS PLANE'S OWN DESIGN.** The warning was
  # scoped to a cross-invocation cache, and this plane holds no cross-invocation persistence
  # in any form. There is no such consumer to warn.
  #
  # **THE OTHER HALF IS LIVE AND UNGUARDED, AND IT IS THIS BINDING.** The intra-evaluation
  # reuse decision is keyed on `hashGuarded` and decided by `hashEq`/`hashMoved`, with NO
  # byte-identity gate behind it — the digest is the whole oracle. `project` is
  # non-injective because it seals and drops (stated above), and its residual direction is
  # FALSE-CLEAN, the unsound one. So the retired key's term reads here as: *this plane is the
  # consumer that was told to install a gate, and it has not.* One ruling narrowed the class
  # to the declared residue above, another closed its spelling member by the key escape
  # (the suite's residue-is-stated cell pins each remaining member as a collision), and
  # neither installed the gate; this comment records the term rather than discharging it.
  #
  # ANCHOR: R10.1-RIDER-CLASSKEY-CEILING
  hashGuarded =
    hashOf: value:
    let
      projected = project value;
      # Throws at the first string with context or path, so a value with neither is walked once.
      plain = builtins.tryEval (unhashableOrUnseen projected);
      r = builtins.tryEval (unhashable projected);
    in
    if plain.success then
      if plain.value then null else plainHash (hashOf projected)
    else if !r.success || r.value then
      null
    else
      markedHash projected (hashOf projected);

  # Null-safe hash comparison. A null hash means "unhashable / always-dirty"
  # (`hashGuarded`: a function, a walk past its bound, or a walk that throws). Nix `null == null` is TRUE, so a naive
  # `nh != oh` with both null would read as unchanged ⇒ false-clean ⇒ unsound.
  # Route ALL hash comparisons through these so the guard cannot diverge.
  hashEq = nh: oh: nh != null && oh != null && nh == oh;
  hashMoved = nh: oh: nh == null || oh == null || nh != oh;
}
