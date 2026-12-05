# Models and decoding

`torn.current` contains the 775 component schemas of the official 6.22.0 spec, and
`torn.compatibility` contains 549 maintained model types for combined, v1 and other
responses the spec does not describe exactly. `torn.operations` describes all 249
operations.

The generated operation descriptors expose `Params` (also `Parameters`),
`Response`, `path`, `operation_id`, `method`, `media_type`, `stability`, optional
`upstream_cache_ttl_seconds`, and the source
operation contract. Response objects provide direct typed fields; nullable
required fields use `?T`, while optional official fields use
`model.Presence(T)` with `absent`, `null`, and `value` states. Maps contain
typed `entries` and a `get` accessor. Unions expose actual Zig tagged
alternatives in source branch order, named after the referenced schemas with shared
CamelCase prefix/suffix words removed (`job`/`company`/`null`, `money`/`item`/...),
or after the branch kind (`named`, `string`, `integer`, `pattern`, `<schema>_list`).
Enums are open (`model.Open(E)`): unknown wire values decode to `.unknown` with
the raw text; strict mode (`Options.mode = .strict`, `contracts.*`) rejects them.
Properties relaxed by `spec/shared/spec-overrides.json` are `Presence(T)` and listed
in the struct's `relaxed_fields`; `json_schema` keeps the official contract.

The decoder selects a successfully decoded union branch with the greatest
nested recognized-field coverage, retaining source order for ties. Literal
enum fields prefer branches that recognize the value: an unknown value still
decodes, with lower coverage than a branch that knows it. This avoids a permissive earlier object
branch silently discarding fields belonging to a later, more specific
branch. Compatibility competition, employment, trade, and warfare unions
add explicit discriminator/shape rules and permitted unknown variants.
Overlapping official enum-or-string `oneOf` contracts use compatible
any-match validation: documented enum strings match both declared branches.

`contracts.decodeCurrent` validates the full official schema in addition to
concrete typed decoding.
`contracts.decodeNamed` accepts an explicit schema name. Use the named API
for scalar/domain aliases: Zig aliases of the same integer or string type
share type identity, so reflection alone cannot distinguish their different
source constraints. Client exact operations retain the operation contract
needed to select the response schema explicitly.

`model.decode` provides concrete structural decoding; it does not by itself
apply every official source constraint. Compatibility structs deliberately
apply maintained defaults, aliases, canonical keys, flattened extras, and
custom position/string-like/company-news normalization. Supplying both a
canonical key and its alias produces `AliasCollision`, even for equal
values. Unknown official fields remain in the owned result's raw tree.

An owned result retains every borrowed string and buffer until `deinit`.
`originalJson` serializes the retained original input.
`toJson` serializes the current typed value, preserving retained unknown
fields and canonicalizing maintained aliases. `model.stringify` serializes
a standalone typed value, without an original input tree. Presence states,
exact integer values, untagged JSON union payloads, map objects, and numeric
enums are handled explicitly. Compatibility trade serializers restore the
wire discriminator and flatten the variant's stored extra fields.

Required properties the spec declares without a value schema remain required
raw JSON values, rather than invented types. Open log values and explicitly maintained
unknown variants also retain raw values. Current elimination requires
`captains`; a payload containing only historical `leaders` is rejected.

## Raw values

Locations the spec leaves unconstrained keep raw JSON. Explicit open objects use
`Map(Raw)` so their object domain is concrete. Maintained exact-number branches use
`model.ExactNumber { lexeme }`, which accepts only valid JSON numbers and
preserves their notation without conversion through floating point.

Checked decode, validation, and serialization APIs accept an optional
`model.Checkpoint` callback that can return `Canceled` or `Timeout`. It runs
before/after synchronous JSON scanning/emission and between recursive
conversion/validation/serialization nodes. Partial arenas and output
buffers are cleaned up on cancellation. The standard library scanner and
emitter perform synchronous spans between checkpoints; there is no
instruction-level interruption guarantee inside those spans.
