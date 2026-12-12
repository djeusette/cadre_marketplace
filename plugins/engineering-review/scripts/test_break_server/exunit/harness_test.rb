require_relative "test_helper"

# The harness's own rules, with no Elixir run: mix misses a swap made in the
# second of its last compile, so a copy is settled before a swap.
class HarnessTest < Minitest::Test
  include ExunitHelper

  Fake = Struct.new(:root) do
    def run(_tests, changed:) = :ran

    def swap(_brk) = yield
  end

  def setup
    @root = "/no/such/copy/#{object_id}"
    # Early in a second, so none ticks over during a test.
    sleep(1 - (Time.now.to_f % 1.0)) if Time.now.to_f % 1.0 > 0.5
  end

  def teardown = ExunitHelper::TOUCHED.delete(@root)

  def test_a_copy_touched_this_second_waits_for_the_next
    ExunitHelper.touched(@root)

    slept = settling

    assert_equal 1, slept.size
    assert_operator slept.first, :>, 0
    assert_operator slept.first, :<=, 1.01
  end

  def test_a_copy_touched_in_an_earlier_second_does_not_wait
    ExunitHelper::TOUCHED[@root] = Time.now.to_i - 1

    assert_empty settling
  end

  def test_a_copy_never_touched_does_not_wait
    assert_empty settling
  end

  def test_a_green_run_touches_its_copy
    green(Fake.new(@root), ["test/calc_test.exs"])

    assert_equal Time.now.to_i, ExunitHelper::TOUCHED.fetch(@root)
  end

  def test_a_broken_run_touches_its_copy
    broken_run(Fake.new(@root), brk)

    assert_equal Time.now.to_i, ExunitHelper::TOUCHED.fetch(@root)
  end

  def test_a_broken_run_settles_its_copy_before_the_swap
    ExunitHelper.touched(@root)
    slept = []
    ExunitHelper.define_singleton_method(:sleep) { slept << _1 }

    broken_run(Fake.new(@root), brk)

    assert_equal 1, slept.size
  ensure
    ExunitHelper.singleton_class.send(:remove_method, :sleep)
  end

  private

  # What `settle` sleeps, without sleeping.
  def settling
    slept = []
    ExunitHelper.define_singleton_method(:sleep) { slept << _1 }
    ExunitHelper.settle(@root)
    slept
  ensure
    ExunitHelper.singleton_class.send(:remove_method, :sleep)
  end
end
