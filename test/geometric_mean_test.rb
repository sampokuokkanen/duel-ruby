# frozen_string_literal: true

require_relative "test_helper"
require "duel/geometric_mean"
require "duel/result"

class GeometricMeanTest < DuelTest
  cover "Duel::GeometricMean*"

  # A benchmark judged by process: its workers' medians, in +lane+.
  def by_process(baseline, candidate, lane: 1, median: Duel::Stats.shift(baseline, candidate))
    Duel::Result.new("a").tap do |result|
      result.timed["cpu"] = {"median" => median, "interval" => [0.001, 1000.0], "pairs" => 60}
      result.processes["cpu"] = {"lane" => lane, "baseline" => baseline, "candidate" => candidate}
    end
  end

  # One judged over its pairs.
  def over_pairs(median, interval, pairs: 60)
    Duel::Result.new("b").tap { |result| result.timed["cpu"] = {"median" => median, "interval" => interval, "pairs" => pairs} }
  end

  def mean(*results, confidence: 0.99) = Duel::GeometricMean.of(results, confidence:)

  def assert_interval(low, high, mean)
    found = mean.interval

    assert_in_delta low, found.first, low * 2e-5
    assert_in_delta high, found.last, high * 2e-5
  end

  def test_the_mean
    assert_in_delta 2.0, mean(over_pairs(1.0, [1.0, 1.0]), Duel::Result.new("not timed"), over_pairs(4.0, [4.0, 4.0])).ratio
    assert_nil mean
    assert_nil mean(Duel::Result.new("not timed"))
  end

  # One benchmark alone, over pairs, has its own interval (about its
  # median, on logarithms).
  def test_over_pairs
    assert_interval 1.5, 8 / 3.0, mean(over_pairs(2.0, [1.5, 1.5 * (16 / 9.0)]))
    # (Four, with 40 degrees of freedom together, and 10 each.)
    each = Math.exp(0.2)
    margin = 0.2 / 2.22814 / 2 * 2.02108

    assert_interval 2 * Math.exp(-margin), 2 * Math.exp(margin), mean(*Array.new(4) { over_pairs(2.0, [2 / each, 2 * each], pairs: 11) }, confidence: 0.95)
  end

  # Without an interval for one, there's none for the mean, and nothing to
  # say that it's too close to call.
  def test_too_few_pairs
    one = mean(over_pairs(2.0, [1.9, 2.1]), over_pairs(1.0, nil, pairs: 3))

    assert_nil one.interval
    assert_same false, one.too_close?
    assert_in_delta Math.sqrt(2), one.ratio
  end

  # Student's t interval (Welch's) for the difference between the workers'
  # logarithms.
  def test_by_process
    logs = [0.0, 0.01, 0.02, 0.03, 0.04]
    workers = ->(by) { logs.map { |log| 1e6 * by * Math.exp(log) } }
    # (A variance of 0.00025 each, over 5, twice, with 8 degrees of freedom.)
    margin = 3.35539 * Math.sqrt(0.00025 / 5 * 2)

    assert_interval 2 * Math.exp(-margin), 2 * Math.exp(margin), mean(by_process(workers.call(1), workers.call(2)))
    # (Workers that are slower at one benchmark are at the others.)
    assert_interval 2 * Math.exp(-margin), 2 * Math.exp(margin), mean(*Array.new(9) { |i| by_process(workers.call(1 + i), workers.call(2 + (2 * i))) })
    # (In a lane of their own, they're others, so as sure as 16 workers' are.)
    halved = 2.92078 * Math.sqrt(0.00025 / 5 * 2 / 2)

    assert_interval 2 * Math.exp(-halved), 2 * Math.exp(halved), mean(*[1, 2].map { |lane| by_process(workers.call(1), workers.call(2), lane:) })
    # (One steady on the second, with 4 degrees of freedom.)
    once = 4.60409 * Math.sqrt(0.00025 / 5)

    assert_interval 2 * Math.exp(-once), 2 * Math.exp(once), mean(by_process(workers.call(1), [2e6] * 5, median: 2.0))
  end

  # Those judged by process and those that aren't, together.
  def test_both_kinds
    logs = [0.0, 0.01, 0.02, 0.03, 0.04]
    workers = logs.map { |log| 1e6 * Math.exp(log) }
    both = mean(by_process(workers, [2e6] * 5, median: 2.0), over_pairs(2.0, [2 * Math.exp(-0.02), 2 * Math.exp(0.02)]))
    parts = [[0.00025 / 5 / 4, 4], [(0.02 / Duel::Stats.students_t(0.99, 59) / 2)**2, 59]]
    variance = parts.sum(&:first)
    margin = Math.exp(Duel::Stats.students_t(0.99, variance**2 / parts.sum { |part, free| part**2 / free }) * Math.sqrt(variance))

    assert_interval 2 / margin, 2 * margin, both
  end

  # Workers that took no time at all count as 1, as a pair's do.
  def test_no_time
    assert_equal [1.0, 1.0], mean(by_process([0, 1, 0, 1, 0], [1, 1, 1, 0, 0], median: 1.0)).interval
    low, high = mean(by_process([1, 2, 1, 2, 1], [1] * 5, median: 1.0)).interval

    assert_operator low, :<, high
  end

  def test_too_close
    {[0.9, 1.1] => true, [0.9, 1 / 0.9] => true, [1.1, 1.2] => false, [0.8, 0.9] => false}.each do |(low, high), close|
      assert_same close, mean(over_pairs(Math.sqrt(low * high), [low, high])).too_close?, "[#{low}, #{high}]"
    end
    assert_same true, mean(over_pairs(1.0, [1.0, 1.0])).too_close?, "as fast, but no sign of which is faster"
  end
end
