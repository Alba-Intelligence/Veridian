# Veridian guide

Status: documentation spike, draft, private (D-084). Written 2026-11-21;
updated 2026-12-13 for D-127.

Veridian computes regulatory figures for a bank. A figure is only useful if
someone can ask four questions of it and get checkable answers: *which rule
does this follow, where is that rule written down precisely, what shows the
code does what is written, and what shows it was run on the inputs and
environment claimed?* This guide explains why the infrastructure is shaped the
way it is, so that those four questions have answers.

Read in this order:

1. [Why this infrastructure](01-why-this-infrastructure.md): the layers, the
   reason for each, and what each one does and does not guarantee.
2. [Nix as formal control of the infrastructure](02-nix-as-infrastructure-control.md):
   what the environment definition gives, and its limits.
3. [From regulation to test](03-from-regulation-to-test.md): how to point at a
   part of a regulation and follow it through specification, model, code and
   tests with `tools/reg-trace.sh`, with a worked example and the gaps.

## Conventions used throughout

- **D-nnn** is an entry in `docs/design/decisions.md`. Every reason given here
  points at one, so a reader can check the reasoning where it was made.
- **Verified** is never used without saying how. Each layer has its own
  strength, stated where it is introduced and repeated in the tool's output:
  *reviewed by people* (specification), *checked by random simulation on a
  small instance* (model), *exhaustive check of a small instance* (three
  models, opt-in Veil), *replay of sampled traces* (conformance of code to
  model), *direct test* (code against a stated expectation), *golden vector*
  (a frozen value from an independent implementation). Trace validation and
  runtime monitors are PLANNED. None of them is a proof of compliance, and
  none is a proof of the code (D-127 part 5). Compliance is the bank's;
  Veridian supplies evidence.
- Status words: IMPLEMENTED, PARTLY, SPIKE, PLANNED. A planned item is marked
  as planned where it is named.
- Regulation text is cited and linked, never quoted. The link names the whole
  text; the identifier (for example `MAR21.20`) names the part.
