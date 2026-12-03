defmodule Transport.IRVE.V3.FieldChecks do
  @moduledoc """
  Checks the cells of one IRVE v3 file (statique, dynamique or tarifs) against the rules that its
  Table Schema declares on each field. The caller passes the file's data frame and the matching schema.

  Each rule gives one check, named `field:rule` (e.g. `nb_pdc:required`, `nb_pdc:type`, `nb_pdc:minimum`).
  A check is a boolean `Explorer.Series` with one value per row: `true` passes, `false` fails, `nil` was
  not evaluated. The caller turns the checks into the columns of a data frame.

  This structure is highly storage optimized: rows are matched by position, so no data is copied, and Parquet
  stores each check bit-packed (one bit per row), which zstd shrinks to almost nothing on mostly-`true` columns.

  A wrong value gives a single error, not one per rule: each rule is only evaluated on the rows where
  the previous one passed (required, then type or format, then constraints). For instance, an empty
  `nb_pdc` fails `nb_pdc:required`, and `nb_pdc:type` and `nb_pdc:minimum` are `nil`; an `nb_pdc` of
  `"abc"` fails `nb_pdc:type`, and `nb_pdc:minimum` is `nil`.

  Not checked here:
  - the content of array and object fields, which is JSON (only `required` is checked);
  - the `unique` constraint (no two rows with the same value), which compares rows.
  """

  alias Explorer.Series
  alias Transport.DataFrame.Validation.Primitives
  alias Transport.IRVE.V3.Primitives, as: V3Primitives

  @table_level_constraints ~w(unique)

  @doc """
  Returns the checks as a list of `{code, boolean series}`, in schema order. The data frame columns must be
  strings, as read from the CSV. Raises on a field type or constraint it does not know; other schema keys are ignored.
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
