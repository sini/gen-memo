# reads — what a caller's `recompute` is handed.
#
# Reuse is decided from the declared relation: a node is dirty iff its own data moved or a declared
# dependency of it did. That decision is sound only if `recompute` reads no other node, so every site
# that hands a caller's `recompute` to an engine goes through `scheduleWith`, and the loop solver,
# which applies it itself, through `memberReads`.
#
#   recompute accessor store id
#     store    : the declared dependencies of `id`. A member of a loop has every member's last value
#                beside them, and `runScc` the fixed inputs its caller gave. A key the caller's
#                engine adds does not arrive: nothing tells it from an undeclared node, and the plane
#                puts no question to an engine. It belongs on the accessor.
#     accessor : `nodeData` and `dependencies` answer for `id` alone, and `nodes` is refused, each by
#                name and catchably. Every other field is passed on as it came. `parent` is one of
#                them: no operation of this library changes it. A field of the caller's that repeats
#                the edges or the data is not brought up to date by an edit.
#
# A read of an undeclared node is Nix's own missing-attribute error, which `tryEval` does not catch: a
# set with a key for it would show that the node exists.
#
# ★ NO MEMBER OF A LOOP IS STALE FOR ANOTHER, DECLARED OR NOT. A loop is solved as one unit: an edit
# that reaches one member reaches all, each starts at its `bottom` on a warm pass as on a cold one, and
# the current round lies over the prior store. An edge edit that opens the loop recomputes every
# former member, since each reaches the edited node without that node's own edges; one that leaves or
# closes a loop in its cone is refused. Outside a loop a node has no last value of its own: the one an
# edited store still holds is from before the edit, and it stays hidden.
#
# The guard bounds what is handed over. A `recompute` that closes over another accessor, an old
# store or data that varies between evaluations is outside it.
{ }:
let
  json = builtins.toJSON;
  ownOnly =
    id: field: value: asked:
    if asked == id then
      value
    else
      throw "gen-memo: `recompute` of ${json id} asked for `accessor.${field} ${json asked}`: a node reads its own ${field} only, because an edit of another node's does not reach it; declare the dependency and read its value";

  # The two arguments a node is handed before its id. Keys are chosen here and no value is forced; an
  # id may carry string context, a key may not.
  readsOf =
    accessor: store: id:
    let
      ids = accessor.dependencies id;
    in
    {
      accessor =
        accessor
        // builtins.intersectAttrs accessor {
          nodeData = ownOnly id "nodeData" (accessor.nodeData id);
          dependencies = ownOnly id "dependencies" ids;
          nodes = throw "gen-memo: `recompute` of ${json id} asked for `accessor.nodes`: the graph around a node can change without the node being recomputed";
        };
      store = builtins.intersectAttrs (builtins.groupBy builtins.unsafeDiscardStringContext ids) store;
    };

  declaredOnly =
    recompute: accessor: store: id:
    let
      reads = readsOf accessor store id;
    in
    recompute reads.accessor reads.store id;

  # What a member of a loop reads: its own accessor, and the declared dependencies that lie `outside`
  # its loop. Neither moves while the loop is solved, so both are chosen once per solve and not once
  # per round. `shared` has the keys that every member sees in a round.
  #
  # ★ `outside` IS LAID BESIDE A ROUND ONLY WHERE IT HOLDS SOMETHING (`./restabilize.nix`). Lix copies
  # both sides of a `//`, so a merge per member copies members x members in every round.
  memberReads =
    shared: accessor: store: id:
    let
      reads = readsOf accessor store id;
    in
    {
      inherit (reads) accessor;
      outside = removeAttrs reads.store (builtins.attrNames (builtins.intersectAttrs shared reads.store));
    };
in
{
  inherit memberReads;

  # The one call of an engine's `schedule`.
  #
  # Nix keeps a call open while the call it ends in runs, so a guard that applies the caller's function
  # holds one call frame more on every link of a dependency chain. The scheduler this repository ships
  # takes the guard and the function apart and applies the function itself (`__readsOf`), which holds
  # none. That argument is between these two files and no interface: an engine of the caller's own is
  # called with the five arguments and a `recompute` already guarded.
  scheduleWith =
    engine: args:
    if builtins.isFunction engine.schedule && builtins.functionArgs engine.schedule ? __readsOf then
      engine.schedule (args // { __readsOf = readsOf; })
    else
      engine.schedule (args // { recompute = declaredOnly args.recompute; });
}
