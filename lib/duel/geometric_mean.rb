# frozen_string_literal: true

require_relative "stats"

module Duel
  # The geometric mean of the benchmarks' ratios of CPU time between two
  # runtimes, in which each counts as much as another, however long it
  # takes, with a confidence interval for it. The interval is for the mean
  # of these benchmarks, not of any that could have been written.
  #
  # A lane's workers measure all of its benchmarks, so one whose luck
  # makes it slower (where things landed in its memory, say) is slower at
  # all of them, and more benchmarks don't average that out. So where
  # benchmarks were judged by process (Lane#judge_processes), a worker is
  # a sample, not a benchmark: its score is the mean of the logarithms of
  # its medians, and the mean is as sure as the scores of a lane's workers
  # are alike. Any other benchmark (a process benchmark, or one judged
  # over pairs) is as sure as its own interval says.
  #
  # The variances of all of these add up to the mean's, for a Student's t
  # interval with Welch and Satterthwaite's degrees of freedom. It's taken
  # on logarithms, where being twice as fast and twice as slow are as far
  # from 1.
  # @api private
  class GeometricMean
    # The metric it's of.
    METRIC = "cpu"

    # Of those of +results+ that were timed, or nil where none was.
    def self.of(results, confidence:)
      timed = results.select { |result| result.timed.key?(METRIC) }
      new(timed, confidence:) unless timed.empty?
    end

    # The mean: above 1 is slower.
    attr_reader :ratio

    # +results+ were all timed, one at least.
    def initialize(results, confidence:)
      @results = results
      @confidence = confidence
      @ratio = Math.exp(results.sum { |result| Math.log(timed(result).fetch("median")) } / results.size)
    end

    # [low, high] bounds of the interval, or nil where a benchmark has too
    # few samples for one of its own.
    def interval
      each = variances or return
      variance = each.sum(&:first)
      return [ratio, ratio] if variance.zero?

      freedom = variance**2 / each.sum { |part, free| part**2 / free }
      margin = Math.exp(Stats.students_t(@confidence, freedom) * Math.sqrt(variance))
      [ratio / margin, ratio * margin]
    end

    # Whether the interval has 1 in it, so that either runtime may be the
    # faster one. (Without an interval, nothing says so.)
    def too_close?
      low, high = interval || (return false)
      1.between?(low, high)
    end

    private

    def timed(result) = result.timed.fetch(METRIC)

    # What each lane's workers, on each runtime, and each benchmark that
    # wasn't judged by process, add to the variance of the mean's
    # logarithm, with its degrees of freedom, or nil where a benchmark has
    # no interval to tell it by.
    def variances
      by_process, others = @results.partition { |result| result.processes.key?(METRIC) }
      lanes = by_process.map { |result| result.processes.fetch(METRIC) }.group_by { |each| each.fetch("lane") }
      each = others.filter_map { |result| variance_of(timed(result)) }
      return if each.size < others.size

      lanes.values.flat_map { |measured| [measured.map { |one| one.fetch("baseline") }, measured.map { |one| one.fetch("candidate") }].map { |side| variance_of_workers(side) } } + each
    end

    # Of a lane's workers on one runtime, by their medians at each
    # benchmark it +measured+.
    def variance_of_workers(measured)
      # (Each one's share of the mean.)
      scores = measured.transpose.map { |medians| medians.sum { |value| Math.log([value, 1].max) } / @results.size }
      mean = scores.sum / scores.size
      free = scores.size - 1
      [scores.sum { |score| (score - mean)**2 } / free / scores.size, free]
    end

    # Of a benchmark by its own interval, as wide as twice Student's t
    # times its deviation.
    def variance_of(timed)
      interval = timed.fetch("interval") or return
      low, high = interval #: [Float, Float]
      free = timed.fetch("pairs") - 1
      [((Math.log(high) - Math.log(low)) / 2 / Stats.students_t(@confidence, free) / @results.size)**2, free]
    end
  end
end
