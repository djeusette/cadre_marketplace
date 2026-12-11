defmodule BreakFixture.ReportTest do
  use ExUnit.Case, async: true

  test "the report lists every platform" do
    assert BreakFixture.Report.platforms() == [:fly, :vercel]
  end
end
