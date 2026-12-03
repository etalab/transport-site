defmodule Transport.IRVE.V3.FieldChecks do
  @moduledoc """
  Checks the cells of one IRVE v3 file (statique, dynamique or tarifs) against the rules that its
  Table Schema declares on each field. The caller passes the file's data frame and the matching schema.

  Each rule gives one check, named `field:rule` (e.g. `nb_pdc:required`, `nb_pdc:type`, `nb_pdc:minimum`).
  A check is a boolean `Explorer.Series` with one value per row: `true` passes, `false` fails, `nil` was
  not evaluated. The caller turns the checks into the columns of a data frame.

  This structure is highly storage optimized: rows are matched by position, so no data is copied, and Parquet
  stores each check bit-packed (one bit per row), which zstd shrinks to almost nothing on mostly-`true` columns.

  A rule is only evaluated where it makes sense: type or format on non-empty cells, constraints on
  well-typed values (e.g. `nb_pdc:minimum` is `nil` for `"abc"`). Every other rule runs on every cell.

  Not implemented at this point:
  - check against JSON columns content, either lists or more complex objects (only `required` is checked);
  - the `unique` constraint.

  Prior art: the IRVE v2 validator, its series-based primitives and its vectorized data frame pipeline.
  The v2 primitives (`Transport.DataFrame.Validation.Primitives`) are reused whenever available, but never
  modified, to leave v2 untouched; the missing ones are added to `Transport.IRVE.V3.Primitives`.
  """

  alias Explorer.Series
  alias Transport.DataFrame.Validation.Primitives
  alias Transport.IRVE.V3.Primitives, as: V3Primitives

  # currently excluded from checks
  @table_level_constraints ~w(unique)

  @doc """
  Returns the checks as a list of `{field_and_rule_code, boolean Explorer series}`, in schema order.
  The data frame columns must be raw CSV strings (untyped). Raises on a field type or constraint it does
  not know; other schema keys are ignored.
  """
  def run(%Explorer.DataFrame{} = df, %{"fields" => fields}) do
    for %{"name" => name} = field <- fields,
        {rule, check} <- checks_per_rule(df[name], field),
        do: {"#{name}:#{rule}", check}
  end

  # The checks of one field (a column of raw strings), as `[{rule, check}]`.
  defp checks_per_rule(values, %{"constraints" => constraints} = field) do
    # `required` sits among the constraints in the schema, but is checked on its own.
    {required, constraints} = Map.pop!(constraints, "required")
    # The type is only checked if the cell is not empty.
    present = Primitives.has_value(values)
    # The constraints are only checked if the value has the right type.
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

  defp type_rule("string" = _type, nil = _format), do: nil
  defp type_rule("string", "email"), do: {"format", &Primitives.email?/1}
  defp type_rule("integer", nil), do: {"type", &Primitives.integer_value?/1}
  defp type_rule("number", nil), do: {"type", &Primitives.numeric?/1}
  defp type_rule("boolean", nil), do: {"type", &Primitives.boolean_value?/1}
  defp type_rule("date", fmt), do: {"type", &Primitives.date?(&1, fmt)}
  defp type_rule("datetime", fmt), do: {"type", &V3Primitives.datetime?(&1, fmt)}
  defp type_rule(type, nil) when type in ["array", "object"], do: nil

  defp constraint_checks(values, constraints, well_typed) do
    for {key, value} <- Enum.sort(constraints),
        # temporary
        key not in @table_level_constraints,
        do: {key, only_where(well_typed, constraint_valid?(key, value, values))}
  end

  defp constraint_valid?("pattern", pattern, values), do: Primitives.is_matching_the_pattern(values, pattern)
  defp constraint_valid?("enum", allowed, values), do: Primitives.is_in_enum(values, allowed)
  defp constraint_valid?("minimum", min, values), do: Primitives.is_greater_or_equal(values, min)
  defp constraint_valid?("maximum", max, values), do: V3Primitives.is_less_or_equal(values, max)

  # Bypasses a rule on rows where its prerequisite (`gate`) does not hold, e.g. bypass type checking if the
  # cell is empty, bypass constraints if the type is not valid. Those rows get `nil` (not evaluated).
  defp only_where(gate, check), do: Series.select(gate, check, Series.from_list([nil], dtype: :boolean))
end
