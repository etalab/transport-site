defmodule Transport.ApplicationTest do
  use ExUnit.Case, async: false

  test "warm_up_polars_lazy_engine/0 runs a lazy query end-to-end" do
    df = Transport.Application.warm_up_polars_lazy_engine()

    refute Explorer.DataFrame.lazy?(df)
    assert Explorer.DataFrame.to_rows(df) == [%{"a" => 1}]
  end
end
