defmodule Transport.IRVE.V3.FieldChecks do
  @moduledoc """
  Checks the fields of a vendored Table Schema, one check per `field:rule` code
  (e.g. `nb_pdc:required`, `nb_pdc:type`, `nb_pdc:minimum`).

  Each check gives a boolean series aligned on the rows: `true` passes, `false` fails, `nil` was not evaluated.
  An error is reported once: the type (or format) is only checked on present values, the constraints only
  on values of the right type.

  Array and object fields only get `required` here, their content being JSON. `unique` is a table-level check.
  """

  alias Explorer.Series
  alias Transport.DataFrame.Validation.Primitives
  alias Transport.IRVE.V3.Primitives, as: V3Primitives

  @table_level_constraints ~w(unique)

  @doc """
  Checks an all-strings data frame against the schema fields: a list of `{code, boolean series}`, in schema order.
  Unknown types and constraints raise; any other schema construct is left aside.
  """
  def run(%Explorer.DataFrame{} = df, %{"fields" => fields}) do
    for %{"name" => name} = field <- fields,
        {rule, check} <- field_checks(df[name], field),
        do: {"#{name}:#{rule}", check}
  end

  # required → type → constraints: each step is only evaluated where the previous one holds.
  defp field_checks(values, %{"constraints" => constraints} = field) do
    {required, constraints} = Map.pop!(constraints, "required")
    present = Primitives.has_value(values)
    {type_checks, well_typed} = type_check(values, field, present)

    required_check(required, present) ++ type_checks ++ constraint_checks(values, constraints, well_typed)
  end

  defp required_check(true, present), do: [{"required", present}]
  defp required_check(false, _present), do: []

  # Returns the type check (if the field has one) and where values are present and well-typed.
  defp type_check(values, %{"type" => type} = field, present) do
    case type_rule(type, field["format"]) do
      nil ->
        {[], present}

      {rule, valid?} ->
        check = only_where(present, valid?.(values))
        {[{rule, check}], Series.and(present, check)}
    end
  end

  defp type_rule("string", nil), do: nil
  defp type_rule("string", "email"), do: {"format", &Primitives.email?/1}
  defp type_rule("integer", nil), do: {"type", &Primitives.integer_value?/1}
  defp type_rule("number", nil), do: {"type", &Primitives.numeric?/1}
  defp type_rule("boolean", nil), do: {"type", &Primitives.boolean_value?/1}
  defp type_rule("date", fmt), do: {"type", &Primitives.date?(&1, fmt)}
  defp type_rule("datetime", fmt), do: {"type", &V3Primitives.datetime?(&1, fmt)}
  defp type_rule(type, nil) when type in ["array", "object"], do: nil

  defp constraint_checks(values, constraints, well_typed) do
    for {key, value} <- Enum.sort(constraints),
        key not in @table_level_constraints,
        do: {key, only_where(well_typed, constraint_valid?(key, value, values))}
  end

  defp constraint_valid?("pattern", pattern, values), do: V3Primitives.full_match(values, pattern)
  defp constraint_valid?("enum", allowed, values), do: Primitives.is_in_enum(values, allowed)
  defp constraint_valid?("minimum", min, values), do: Primitives.is_greater_or_equal(values, min)
  defp constraint_valid?("maximum", max, values), do: V3Primitives.is_less_or_equal(values, max)

  # `nil` (not evaluated) where `gate` does not hold.
  defp only_where(gate, check), do: Series.select(gate, check, Series.from_list([nil], dtype: :boolean))
end
