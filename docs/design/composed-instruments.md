# Composed instruments

Status: design note, 2026-12-15. Nothing here is built. It is not a decision;
the swaption prototype in section 6 comes after the IRS demonstration (D-129).

## 1. Question

Many instruments are made of others: a swaption is an option on a swap, a cap
is a row of caplets, a credit-linked note is a funded note with a credit
default swap on a reference company. Can the Julia types and the generation
from Allium (D-132) carry this?

## 2. Design

Composition, not inheritance. A swaption is not a kind of swap; it holds one.

```julia
struct Swaption{U<:RatesInstrument} <: Instrument
    underlying::U
    expiry::Date
end

capabilities(::Type{OisSwap}) = (GirrDelta,)
capabilities(::Type{Swaption{U}}) where {U} =
    (capabilities(U)..., GirrVega, GirrCurvature)
```

A wrapper adds its requirements to those of what it wraps. Capabilities are
computed from the composition, not listed for every combination, so nesting
needs no depth limit.

A book holding different instruments is a `Vector{Instrument}`. Dispatch once
per position, then keep each pricing function type-stable.

## 3. Three kinds of composition

| Kind | Example | Rule |
|---|---|---|
| Option on an underlying | swaption | Price the composite; value and risk are not the sum of parts |
| Strip | cap (caplets) | A true sum of independent options (MAR21 treats caplets so) |
| Bundled | callable bond, credit-linked note | Parts priced jointly under one model |

## 4. Rules

1. **Terms or reference.** A swaption's swap is part of its terms and is held by
   value. A reference company, an index, a basket or a listed underlying is an
   identifier into bitemporal reference data, never a nested value and never a
   type parameter (constituents change over time).
2. **The wrapper asks the underlying.** GIRR vega has two dimensions (MAR21,
   vega GIRR): option maturity, and residual maturity of the underlying at
   expiry. Every admissible underlying must answer the second, so it is a
   required function of the underlying (`residual_maturity_at(expiry)`).
3. **Hashing and serialisation** use a canonical tagged tree (variant tag and
   fields, recursive). Julia type names never appear, so renaming code does not
   change a stored hash. A reference is hashed with the version of the data it
   resolved to.
4. **Lifecycle.** Exercise is a Succession (D-023): a physically settled
   swaption becomes its embedded swap; a cash-settled one becomes a payment.
5. **Convention to state in the spec.** A field typed by an abstract type, such
   as `underlying: RatesInstrument`, means any concrete descendant. This is our
   convention, not Allium semantics.

## 5. What has to change

Verified on 2026-12-15:

- `allium check` (3.7.2) accepts `underlying: RatesInstrument`.
- `tools/instrument_gen` refuses it ("abstract type; not supported").

To build: the generator emits a type parameter for such a field, recurses in
`validate`, and combines capabilities as in section 2 (today it lists concrete
types).

Pricing: by `juliaactuary-standards.md` (checked 2026-11-14), FinanceModels
covers swap legs and calibrates Hull-White to swaption quotes, but has no
Black or Bachelier swaption pricing, no American exercise, no embedded options,
no credit default swaps. Those are ours to write.

## 6. Test that could disprove the design

One `Swaption` over `OisSwap`, with no hand edits to generated code. All of:

1. The generator emits `Swaption{U<:RatesInstrument}`; `validate` recurses.
2. It requires GIRR delta, vega and curvature.
3. The vega bucket key (expiry, residual maturity at expiry) is read through
   the underlying's required function.
4. The canonical hash round-trips through JSON, differs from the bare swap's,
   and contains no Julia type name.
5. A `Vector{Instrument}` of a swap and a swaption prices, with type-stable
   pricing functions.
6. Physical exercise gives an `OisSwap` whose hash equals the embedded one's.

A failure of 1, 3 or 6 means the design is wrong, not only the code.

## 7. Not now

Credit-linked notes, baskets, strips, callable bonds and any columnar layout
for nested instruments wait until an instrument needs them.
