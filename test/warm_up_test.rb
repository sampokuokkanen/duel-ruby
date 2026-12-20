# frozen_string_literal: true

require_relative "test_helper"
require "duel/warm_up"

# How a benchmark warms up, from how long its laps take.
class WarmUpTest < DuelTest
  cover "Duel::WarmUp*"

  # Laps, in milliseconds: +each+ as many times as given with it.
  def warm_up(*each, steady: true) = Duel::WarmUp.new(each.flat_map { |ms, times| [(ms * 1_000_000).round] * times }, steady)

  def test_warm_at_once
    one = warm_up([2, 300])

    assert_equal [2_000_000, 0, 0.0, nil, 0.6], [one.steady_lap, one.cold, one.seconds, one.slowdown, one.taken]
  end

  # Warm from the first five laps in a row whose median is within 5% of
  # the steady lap's: three of them are.
  def test_the_laps_it_took
    one = warm_up([10, 4], [6, 3], [2, 300])

    assert_equal 5, one.cold
    assert_in_delta 0.046, one.seconds
    assert_in_delta 4.6, one.slowdown
    assert_equal 2_000_000, one.steady_lap
    assert_equal [0, 8], [2.1, 2.11].map { |ms| warm_up([ms, 10], [2, 300]).cold }, "5%"
    assert_equal 0, warm_up([9, 2], [2, 300]).cold, "a pause, or two"
    assert_equal 1, warm_up([9, 3], [2, 300]).cold
  end

  # Its steady lap is the median of the last 200, or of fewer.
  def test_its_steady_lap
    assert_equal 1_000_000, warm_up([5, 300], [1, 101], [3, 99]).steady_lap
    assert_equal 3_000_000, warm_up([1, 99], [3, 101]).steady_lap
    assert_equal 5_000_000, warm_up([1, 101], [5, 101], [1, 99]).steady_lap
    few = warm_up([5, 1], [1, 2])

    assert_equal [1_000_000, 0, 0.0], [few.steady_lap, few.cold, few.seconds], "fewer than a row"
  end

  # From the lap after which it's never behind again, for as long as both
  # ran.
  def test_ahead_of
    other = warm_up([4, 10])

    assert_in_delta 0.018, warm_up([10, 1], [1, 9]).ahead_of(warm_up([2, 10])), 1e-9
    assert_in_delta 0.0, warm_up([1, 10]).ahead_of(other), 0.0, "at once"
    assert_in_delta 0.0, warm_up([4, 1], [1, 9]).ahead_of(other), 0.0, "as far, not behind"
    assert_in_delta 0.012, warm_up([10, 1], [1, 9]).ahead_of(other), 1e-9
    assert_nil warm_up([4, 10]).ahead_of(other), "as fast"
    assert_nil warm_up([5, 10]).ahead_of(other)
  end

  # Behind again after it was ahead, as a JIT compiles it again, say.
  def test_behind_again
    assert_in_delta 0.026, warm_up([1, 2], [20, 1], [1, 9]).ahead_of(warm_up([4, 12])), 1e-9
  end

  # Past what either ran, each lap is as long as its steady one.
  def test_ahead_after_they_ran
    one = warm_up([100, 1], [1, 4])

    assert_in_delta 0.132, one.ahead_of(warm_up([4, 5])), 1e-9
    assert_in_delta 0.132, one.ahead_of(warm_up([4, 20])), 1e-9
    assert_in_delta 0.132, warm_up([100, 1], [1, 60]).ahead_of(warm_up([4, 3])), 1e-9
  end

  # The first runtime warms up as well, and what either ran counts as it
  # was: not as its steady lap, nor for as long as one of them ran.
  def test_ahead_of_one_that_warms_up
    other = warm_up([20, 3], [4, 9])

    # (Behind by 28, 56, 84, then by 3 less a lap: 28 laps.)
    assert_in_delta 0.172, warm_up([48, 3], [1, 9]).ahead_of(other), 1e-9
    assert_in_delta 0.0, warm_up([19, 3], [1, 40]).ahead_of(other), 0.0
    assert_in_delta 0.0, warm_up([19, 3], [1, 4]).ahead_of(warm_up([20, 3], [4, 40])), 0.0
    # (Behind by 5, 10, 15, then ahead by a lap of 100 of the other's.)
    once = Duel::WarmUp.new([25, 25, 25, 2, 2, 2, 2, 2, 2].map { |ms| ms * 1_000_000 }, true)
    slow = Duel::WarmUp.new([20, 20, 20, 100, 4, 4, 4, 4, 4].map { |ms| ms * 1_000_000 }, true)

    assert_in_delta 0.077, once.ahead_of(slow), 1e-9
  end

  # For as long as either ran: one falls behind after the other's last.
  def test_behind_after_the_others_last_lap
    assert_in_delta 0.052, warm_up([1, 8], [40, 1], [1, 20]).ahead_of(warm_up([4, 5])), 1e-9
    assert_in_delta 0.047, warm_up([1, 5]).ahead_of(warm_up([4, 6], [0.5, 40], [4, 60])), 1e-9
  end

  # Part of a lap counts as one.
  def test_ahead_after_part_of_a_lap
    assert_in_delta 0.021, warm_up([10, 1], [1, 4]).ahead_of(warm_up([1.8, 5])), 1e-9
  end

  def test_a_summary
    first = warm_up([4, 300])
    each = [warm_up([10, 4], [1, 300]), warm_up([8, 4], [1, 300]), warm_up([6, 4], [1, 300])]
    summary = Duel::WarmUp.summary(each, [first] * 3, faster: true)

    assert_equal [true, true], [summary.steady, summary.faster]
    assert_equal [each[1].seconds, each[1].slowdown, each[1].ahead_of(first)], [summary.seconds, summary.slowdown, summary.ahead]
    assert_operator summary.ahead, :>, 0
    slower = Duel::WarmUp.summary(each, [first] * 3, faster: false)

    assert_equal [each[1].seconds, false, nil], [slower.seconds, slower.faster, slower.ahead]
    assert_nil Duel::WarmUp.summary(each, [first, first, warm_up([0.5, 300])], faster: true).ahead, "they don't agree"
    assert_nil Duel::WarmUp.summary(each, [], faster: true).ahead, "nothing to be ahead of"
  end

  # Most of them at once is at once, and one that isn't steady isn't.
  def test_a_summary_of_some
    at_once = warm_up([1, 300])
    summary = Duel::WarmUp.summary([at_once, at_once, warm_up([8, 4], [1, 300])], [], faster: false)

    assert_equal [0.0, true, nil], [summary.seconds, summary.steady, summary.slowdown]
    each = [at_once, warm_up([8, 4], [1, 300]), warm_up([8, 4], [1, 300])]

    assert_equal [each[1].seconds, each[1].slowdown], Duel::WarmUp.summary(each, [], faster: false).then { |one| [one.seconds, one.slowdown] }
    cold = warm_up([8, 4], [1, 300], steady: false)
    summary = Duel::WarmUp.summary([at_once, cold, cold], [], faster: false)

    assert_equal [cold.taken, false, nil], [summary.seconds, summary.steady, summary.slowdown]
  end
end
