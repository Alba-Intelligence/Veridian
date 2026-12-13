# The public API of the S4 invariant compiler (invariants.exs), also used by the S3a contracts
# (front end, symbol table, expression compiler, emission, quint runs). Library module of
# tools/contract_check; loaded by lib/load.exs.

defmodule ContractCheck.Invariants do
  @moduledoc false

  alias ContractCheck.Invariants.{Check, Compiler, Dispositions, Emitter, Loader, Observer}

  # Front end and symbol table.
  defdelegate allium_parse(path, allium \\ "allium"), to: Loader
  defdelegate find_nodes(x, kind), to: Loader
  defdelegate load_spec(path, allium \\ "allium"), to: Loader
  defdelegate span_text(src, span), to: Loader
  defdelegate clause(text), to: Loader
  defdelegate load(mapping_path, opts \\ []), to: Loader
  defdelegate alias_models(aliases, allium, root), to: Loader
  defdelegate mapping_errors(ctx), to: Loader
  defdelegate entity(ctx, qname), to: Loader
  defdelegate field_decl(e, field), to: Loader
  defdelegate declared?(src, kw, name), to: Loader

  # Expression compiler, simplifier, Quint emitter.
  defdelegate c(node, env, ctx), to: Compiler
  defdelegate value(ty, lit, ctx), to: Compiler
  defdelegate simp(ir), to: Emitter
  defdelegate emit(ir), to: Emitter

  # Dispositions, generated module, check.
  defdelegate compile(mapping_path, opts \\ []), to: Dispositions
  defdelegate model_tags(src), to: Dispositions
  defdelegate coverage_lines(result), to: Dispositions
  defdelegate generate(mapping_path, opts \\ []), to: Observer
  defdelegate check(mapping_path, opts \\ []), to: Check
  defdelegate quint_run(dir, out, invariants, witnesses, sim, extra \\ []), to: ContractCheck.QuintRun
end
