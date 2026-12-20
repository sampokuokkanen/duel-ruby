# frozen_string_literal: true

require_relative "footprint"
require_relative "jit_stats"
require_relative "result"
require_relative "warm_up"

module Duel
  # What a run on two or more runtimes found of one benchmark (see
  # RuntimeLane#compare): how it did on each of them, by the name of its
  # side (see Side.name_of), and its CPU time on each pair of them, from
  # the same samples. (What a Result has of two versions, it has none of:
  # no ratio between runtimes is a regression.)
  # @api private
  class RuntimeResult < Result
    # Why it failed on a runtime: the error's +message+, and whether that's
    # the runtime's gap, as the benchmark runs on another (+unable+), or it
    # failed for another reason.
    Failure = Struct.new(:message, :unable)

    # {[side, another, after it in the run's order] => CPU time on the two,
    # as Result#timed has it of two versions}.
    attr_reader :pairs

    # {side => its Failure}.
    attr_reader :failures

    # Why it failed on every runtime, or wasn't measured, or nil.
    attr_reader :broken

    # Each worker's median CPU time, by side, where it's judged over the
    # workers, and their lane's number (see Result#processes).
    attr_accessor :medians, :lane

    # {side => its process's Footprint}, where that can be told.
    attr_reader :footprints

    # {side => what its JIT said (a JITStats)}, where it's one of CRuby's.
    attr_reader :jit_stats

    # {side => a WarmUp of each of its new processes}, where --cold asks
    # for them, and {side => why they couldn't be measured}.
    attr_reader :warm_ups, :cold_errors

    def initialize(name, broken: nil)
      super(name)
      @broken = broken
      @pairs = {}
      @failures = {}
      @footprints = {}
      @jit_stats = {}
      @warm_ups = {}
      @cold_errors = {}
    end

    # How the runtime of +side+ warmed up, next to the first (a
    # WarmUp::Summary), or nil where that wasn't measured.
    def warm_up(side)
      each = warm_ups[side]
      return if each.nil? || cold_errors.key?(side)

      WarmUp.summary(each, warm_ups.fetch("baseline", []), faster: pairs.dig(["baseline", side], "verdict") == "faster")
    end

    # Why it failed, anywhere: then its lane's workers may be gone (see
    # Runner#measure_all).
    def error = broken || failures.each_value.first&.message

    # What it found of the runtime of +side+, next to +base+'s, as a
    # comparison of two versions has it, +base+'s the baseline.
    def pair(base, side)
      Result.new(name).tap do |result|
        result.n = n
        result.seconds = seconds
        version, failure = {"candidate" => failures[side], "baseline" => failures[base]}.compact.first
        result.error = broken || failure&.message
        result.unable = version if failure&.unable
        cpu = pairs[[base, side]] or next
        result.timed["cpu"] = cpu
        each = medians or next
        result.processes["cpu"] = {"lane" => lane, "baseline" => each.fetch(base), "candidate" => each.fetch(side)}
      end
    end
  end
end
