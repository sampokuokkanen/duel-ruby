# frozen_string_literal: true

require_relative "geometric_mean"
require_relative "runtime_result"

module Duel
  # Two of the runtimes of a run (see RuntimeRun): how many times slower or
  # faster one, the candidate, is than another, the baseline, at each
  # benchmark that both define.
  # @api private
  class RuntimeComparison
    # What a benchmark that failed says of the candidate, by the version
    # that can't run it (see Result#unable), or nil for an error.
    UNABLE = {"candidate" => "can't run", "baseline" => "not compared", nil => "error"}.freeze

    # How many times slower or faster, for a +ratio+ of CPU times, or "as
    # fast" where that's neither, to two places.
    def self.speed(ratio)
      times = format("%.2f", [ratio, 1 / ratio].max)
      return "as fast" if times == "1.00"

      "#{times}x #{(ratio > 1) ? "slower" : "faster"}"
    end

    # What +result+ says of the candidate: how many times slower or faster
    # it is, "same" within the run's limit, "too close to call" where the
    # timing didn't settle, "not timed" where it took too little, or
    # "can't run" where only it fails, "not compared" where only the
    # baseline does, or "error".
    def self.verdict(result)
      return UNABLE.fetch(result.unable) if result.error

      timed = result.timed["cpu"] or return "not timed"
      case timed.fetch("verdict")
      when "same" then "same"
      when "unsettled" then "too close to call"
      else speed(timed.fetch("median"))
      end
    end

    # The first line of +error+, without the name of the worker that a
    # benchmark failed in.
    def self.why(error) = error.partition("\n").first.sub(/\A\w+-\d+:? /, "")

    # What +mean+, a GeometricMean, says of the candidate: how many times
    # slower or faster it is, or "too close to call" where its interval
    # has 1 in it.
    def self.overall(mean) = mean.too_close? ? "too close to call" : speed(mean.ratio)

    # The sides of the run that it compares (see Side.name_of).
    attr_reader :base, :side

    def initialize(run, base, side)
      @run = run
      @base = base
      @side = side
    end

    # The runtimes it compares.
    def baseline = @run.runtimes.fetch(base)

    def candidate = @run.runtimes.fetch(side)

    # What +result+, a RuntimeResult, found of the two, as a Result.
    def of(result) = result.pair(base, side)

    # The Result of each benchmark that both define.
    def results
      both = @run.defines(base) & @run.defines(side)
      @run.results.select { |result| both.include?(result.name) }.map { |result| of(result) }
    end

    # The names of the benchmarks timed on both.
    def timed = results.select { |result| result.timed.key?("cpu") }.map(&:name)

    # The benchmarks, of those --filter matches, that one of the runtimes
    # doesn't define and the other does, by the name of the runtime that
    # doesn't.
    def undefined
      {baseline.name => @run.defines(side) - @run.defines(base), candidate.name => @run.defines(base) - @run.defines(side)}
    end

    # The files of benchmarks that couldn't be loaded, with why, by the
    # runtime they couldn't be on.
    def unloaded = @run.unloaded.slice(baseline.name, candidate.name)

    # The runtime that can't run +result+'s benchmark, where the other may
    # (see Result#unable), or nil.
    def unable(result) = {"baseline" => baseline, "candidate" => candidate}[result.unable]

    # How many benchmarks were timed on both, of how many that either
    # defines.
    def coverage = [timed.size, results.size + undefined.values.sum(&:size)]

    # Whether at least one benchmark was timed on both, and none failed but for
    # those that a runtime can't run.
    def passed? = coverage.first.positive? && results.all? { |result| result.error.nil? || result.unable }

    # The GeometricMean of the benchmarks +names+d, or nil where none of
    # them was timed on both.
    def mean(names) = GeometricMean.of(results.select { |result| names.include?(result.name) }, confidence: @run.settings.confidence)
  end
end
