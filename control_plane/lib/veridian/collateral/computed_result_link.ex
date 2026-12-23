defmodule Veridian.Collateral.ComputedResultLink do
  @moduledoc """
  Part of `Veridian.Collateral.Intake` (`Intake.link_computed_result/5`): links a
  collateral call to the 32b result computed for its agreement and valuation date
  (D-146 G-Q4). Stores the result's calc_id, the check difference (the reported amount
  less the computed amount; a computed no collateral call counts as 0) and whether the
  computed payer differs (only when it has one), as 32c `CheckDifferenceShown` reads
  them.

  OPEN (design note `docs/design/collateral-call-records-design.md` G-Q4 and section H):
  spec 32c has no rule for this link (`LinkComputedResult` is not written), so the order
  of a late link against the lifecycle events is not stated. 32c
  `RecordCollateralCallIssued` sets the check fields at issue time; this code sets them
  only here, after the collateral call is issued. A later link replaces an earlier one.

  Called by the run that computed the 32b node, as a source adapter: the permission
  `collateral.lifecycle.record` for the agreement's counterparty is checked as for an
  event (`Intake.permit/5`; a refusal is logged and returns `{:error, :not_permitted}`),
  and the link writes a `LifecycleEventReceipt` of kind `computed_result_linked`,
  outcome applied, with the computed result as received, in the transaction of the
  link. `computed` is `%{amount: Decimal | nil, payer: :counterparty | :bank | nil}`;
  `opts` carries `:clock`.
  """

  require Ash.Query

  alias Veridian.{Clock, Id}

  alias Veridian.Collateral.{
    AgreementState,
    CollateralCall,
    Events,
    Intake,
    LifecycleEventReceipt,
    References
  }

  @doc "Links the collateral call to its computed result; see the moduledoc."
  @spec link(String.t(), String.t(), Id.t(), map(), keyword()) ::
          :ok
          | {:error,
             :unknown_collateral_call
             | :unknown_agreement
             | :not_permitted
             | {:invalid, atom()}
             | term()}
  def link(source, collateral_call_ref, calc_id, computed, opts) do
    clock = Keyword.fetch!(opts, :clock)

    with :ok <- check(calc_id, computed),
         {:ok, agreement_ref} <- agreement(collateral_call_ref),
         {:ok, terms} <- Intake.terms(agreement_ref),
         :ok <-
           Intake.permit(source, "LinkComputedResult", collateral_call_ref, agreement_ref, terms) do
      now = Events.usec(Clock.utc_now(clock))
      link = %{source: source, calc_id: calc_id, computed: computed, now: now}

      case Intake.transact(fn -> write(agreement_ref, collateral_call_ref, link) end) do
        {:ok, :ok} -> :ok
        error -> error
      end
    end
  rescue
    error in ArgumentError -> {:error, error}
  end

  defp check(%Id{kind: :calc}, %{amount: amount, payer: payer} = computed)
       when map_size(computed) == 2 do
    cond do
      amount != nil and
          AgreementState.validate(probe(), %{amount: amount}, amount: :amount) != :ok ->
        {:error, {:invalid, :amount}}

      payer not in [nil, :counterparty, :bank] ->
        {:error, {:invalid, :payer}}

      true ->
        :ok
    end
  end

  defp check(%Id{kind: :calc}, _computed), do: {:error, {:invalid, :computed}}
  defp check(_calc_id, _computed), do: {:error, {:invalid, :calc_id}}

  defp probe, do: AgreementState.new("", Decimal.new(0))

  defp agreement(collateral_call_ref) do
    case References.collateral_call_agreement(collateral_call_ref) do
      nil -> {:error, :unknown_collateral_call}
      agreement_ref -> {:ok, agreement_ref}
    end
  end

  defp write(agreement_ref, collateral_call_ref, link) do
    Intake.lock!(agreement_ref)

    collateral_call =
      Ash.read_one!(
        CollateralCall
        |> Ash.Query.filter(collateral_call_ref == ^collateral_call_ref)
      )

    computed_amount = link.computed.amount || Decimal.new(0)

    Ash.update!(collateral_call, %{
      check_calc_digest: link.calc_id.digest,
      check_calc_scheme: Atom.to_string(link.calc_id.scheme),
      check_difference: Decimal.sub(collateral_call.amount, computed_amount),
      payer_differs: link.computed.payer != nil and link.computed.payer != collateral_call.payer,
      updated_at: link.now
    })

    Ash.create!(LifecycleEventReceipt, %{
      agreement_ref: agreement_ref,
      event_kind: :computed_result_linked,
      payload: payload(collateral_call_ref, link),
      outcome: :applied,
      source: link.source,
      received_at: link.now,
      recorded_at: link.now
    })

    :ok
  end

  # The link as received: the calc_id as text, a missing amount or payer as null.
  defp payload(collateral_call_ref, link) do
    %{
      "collateral_call_ref" => collateral_call_ref,
      "calc_id" => Id.to_string(link.calc_id),
      "computed_amount" =>
        link.computed.amount && Decimal.to_string(link.computed.amount, :normal),
      "computed_payer" => link.computed.payer && Atom.to_string(link.computed.payer)
    }
  end
end
