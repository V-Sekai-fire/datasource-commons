# Spike 5042: is a `logic` guest its own ORAS artifact, or inlined?

## The question

PROTOCOL.md leaves open "whether the guest is pushed as its own ORAS artifact, the term then holding its
digest, or inlined in the build's chunks." This is a packaging decision, not a prototype, and it is settled by
constraints already in the spec. Transfer bytes do not settle it.

## The constraints that decide it

1. The artifact kinds are closed. PROTOCOL.md's kinds are a closed, append-only enumeration of `avatar`,
   `scene`, `build`, and `motion`, and PROTOCOL.md states that "behaviour is not a kind of its own." A
   standalone guest artifact would need either a new `guest` kind, which is a closed-world violation, or an
   overloaded existing kind. Inlining needs neither.
2. The pin is a content hash. CORE.md says player-authored logic "is pinned by the digest of the OCI/ORAS
   artifact it is published as," and PROTOCOL.md says the `logic` term is "carried like any other blob and
   pinned by content hash." In an OCI/ORAS and casync store, a blob's content digest (SHA-512/256) is its
   address whether or not it carries a separate manifest. The term holds the blob digest either way, so a
   separate manifest adds nothing the pin needs.
3. casync deduplication is automatic and packaging-independent. The chunker is content-defined, as spike 5037 shows,
   so a chunk the client already holds is never fetched twice. A guest shared by many builds deduplicates to
   one chunk-set whether it sits in its own artifact or inline in each build. "A separate artifact
   deduplicates the shared guest" is therefore not a reason, because inlining deduplicates it too.

## Resolution

Carry the guest as a content-addressed blob inside the `build` or `motion` artifact, and let the `logic` term
hold that blob's SHA-512/256 digest. No new artifact kind is added, the pin rule is satisfied by the content
digest, and casync deduplicates a shared guest across builds at no cost. "Own ORAS artifact versus inlined"
collapses, because the blob is content-addressed regardless, and a separate manifest buys nothing while
costing a kind.

## Proven and assumed

The decision follows from constraints: the closed kinds in PROTOCOL.md and the digest-pin rule in CORE.md.
These are spec facts, not a measurement.

The one confirmatory check is not run here: that casync transfer bytes are equal for inline and separate. It
would chunk `guest ++ geometry` for `K` builds sharing one guest and compare the unique chunks against
chunking the guest alone, using the fork's pure header `contrib/fz/src/casync/casync_index.h`, the way spike
5037's `cuts.cpp` and the fork's `fdbserver/netphys/tools/casync_programs_differential.cpp` already drive it.
The expected result is equal, confirming that bytes do not separate the options. If that tool already covers
it, reuse its result rather than add one.

## Implied doc edit (not yet applied)

PROTOCOL.md closes the open note: the guest is an inline content-addressed blob in the `build` or `motion`
artifact, the `logic` term holds its SHA-512/256 digest, and no `guest` kind is added, since the closed-kinds
rule forbids it. casync deduplicates a shared guest across builds regardless.
