require "minitest/autorun"
require_relative "../lib/calc"

class CalcTest < Minitest::Test
  def test_add
    assert_equal 5, Calc.add(2, 3)
  end

  # Zero is never checked: `n >= 0` goes unnoticed.
  def test_positive
    assert Calc.positive?(5)
    refute Calc.positive?(-1)
  end
end
