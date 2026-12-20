# frozen_string_literal: true

require_relative "lane"
require_relative "runtime_result"

module Duel
  # Workers of two or more runtimes (see RuntimeRun), the same code on
  # each, all taking turns: so what slows the machine for a while slows
  # each alike, and every pair of runtimes is judged from the same samples.
  # @api private
  class RuntimeLane < Lane
    # CPU time alone.
    class Judging < Duel::Judging
      def metrics(_benchmark, measured) = measured.select { |spec| spec.fetch("name") == "cpu" }

      # (None is new: they run the same code.)
      def new_on_baseline?(_benchmark) = false

      # (Nor are they reported, and peak memory takes fresh workers, which
      # could fail a benchmark that runs.)
      def counts? = false
    end

    # A comparison's judging.
    JUDGING = Judging.new.freeze

    # A runtime's workers couldn't start: +side+'s, for +reason+.
    class CantStart < Failed
      attr_reader :side, :reason

      def initialize(side, reason)
        super(Message.why(reason))
        @side = side
        @reason = reason
      end
    end

    # Those that any of its runtimes defines, in the first's order.
    def benchmarks = firsts.each_value.map(&:benchmarks).reduce { |all, its| all.merge(its) { |_, first, _| first } }

    # Measures a benchmark on every runtime that defines it, and returns
    # its RuntimeResult. One that it fails on is left out, and it's
    # measured again on the rest, from the start: what they measured had
    # its samples among theirs. With only one left, there's nothing to
    # compare it with, so it's asked only for what the last to fail was
    # (see #runs?): where it fails too, the benchmark is broken, and that
    # fails as the first did.
    def compare(name)
      result = RuntimeResult.new(name)
      started = monotonic
      @compared += 1
      @taking_part = @by_side.select { |_, workers| workers.first.benchmarks.key?(name) }
      first = nil #: Failed?
      begin
        @asked = {}
        take_turns(name, result)
      rescue Failed => e
        error, asked = leave_out(name, result, e)
        first ||= error
        retry if @taking_part.size > 1
        raise first unless runs?(@taking_part.values.first, name, asked)
      end
      if @taking_part.size > 1
        weigh(name, result)
        ask_jits(name, result)
        warm_up(name, result) if @settings.cold
      end
      result.seconds = monotonic - started
      result
    end

    private

    # Only those that measure the benchmark.
    attr_reader :taking_part

    # CPU time that the slowest runtime takes, about, for the work that
    # each has done when its memory is read: enough for a JIT to compile a
    # benchmark, and for the garbage collector to have run.
    STRETCH_NS = 2_000_000_000

    # What a process that runs nothing but the benchmark takes on each
    # runtime, once each has run it as many times as the others. (A
    # process benchmark's is its own process's peak.)
    def weigh(name, result)
      return result.memory&.each { |side, peak| result.footprints[side] = Footprint.new(peak) } if process_of(name)

      n = result.n #: Integer
      @taking_part.each do |side, workers|
        result.footprints[side] = footprint(side, name, n, stretches(result)) if workers.first.resident
      end
    end

    # How many stretches of as many iterations as a sample's make some
    # STRETCH_NS on the slowest runtime.
    def stretches(result)
      slowest = result.pairs.each_value.flat_map { |cpu| cpu.fetch_values("baseline", "candidate") }.max || STRETCH_NS #: Metric::value
      STRETCH_NS.fdiv(slowest).ceil
    end

    # The Footprint of a new worker of +side+ that has run +n+ iterations
    # of +name+ +runs+ times, on a Ruby that starts as it would without
    # Duel (on JRuby, with the JVM's own collector). (One that fails at it, or takes more memory
    # than all of the lane's may, fails nothing: the benchmark has been
    # measured.)
    def footprint(side, name, n, runs)
      on_time
      fresh(side, gc: nil) do |worker|
        worker.request("setup", name)
        code = worker.request("stretch", name, n:, runs:) { too_much(worker) }.fetch("code")
        Footprint.new([worker.resident.to_i - duels(side), 0].max, code)
      end
    rescue Failed, TimeUp => e
      Footprint.new(nil, nil, e.message)
    end

    # What each runtime's JIT says it did for the benchmark, where that's
    # one of CRuby's (see JITStats). To count it slows the code, so it's
    # asked in a process of its own, that nothing is timed in. (A process
    # benchmark's is a Ruby of its own.)
    def ask_jits(name, result)
      return if process_of(name)

      n = result.n #: Integer
      @taking_part.each do |side, workers|
        flags = JITStats::OPTIONS[workers.first.jit] or next
        result.jit_stats[side] = ask_jit(side, name, n, stretches(result), flags)
      end
    end

    # The JITStats of a new worker of +side+, started with +flags+. (As for
    # a Footprint, failing fails nothing.)
    def ask_jit(side, name, n, runs, flags)
      on_time
      fresh(side, gc: nil, flags:) do |worker|
        worker.request("setup", name)
        said = worker.request("jit", name, n:, runs:) { too_much(worker) }
        JITStats.new(said.fetch("before"), said.fetch("after"), said.fetch("iterations"))
      end
    rescue Failed, TimeUp => e
      none = {} #: Hash[String, untyped]
      JITStats.new(none, none, 0, e.message)
    end

    # How many new processes of each runtime warm a benchmark up, each
    # runtime's in turn: each goes a little differently.
    COLD = 3

    # How a benchmark warms up on each runtime (see WarmUp), where it was
    # timed. (A process benchmark's processes are always new.)
    def warm_up(name, result)
      return if result.pairs.empty? || process_of(name)

      n = result.n #: Integer
      COLD.times do
        (@taking_part.keys - result.cold_errors.keys).each do |side|
          (result.warm_ups[side] ||= []) << cold(side, name, n)
        rescue Failed, TimeUp => e
          result.cold_errors[side] = e.message
        end
      end
    end

    # The WarmUp of a new worker of +side+, which runs laps of +n+
    # iterations of +name+ from its first one on, until they're steady, or
    # for as long as a runtime may take to warm up: a JIT's time at least.
    def cold(side, name, n)
      on_time
      fresh(side, gc: nil) do |worker|
        worker.request("setup", name, trial: false)
        ends = monotonic + [@warm, CRUBY_JIT_WARM].max
        laps = [] #: Array[Integer]
        steady = settle do
          its = worker.request("laps", name, n:, seconds: STEADY) { too_much(worker) }.fetch("laps")
          laps.concat(its)
          Stats.median(its) unless monotonic > ends
        end
        WarmUp.new(laps, steady)
      end
    end

    # What Duel itself takes in a worker of +side+ (see Footprint.duels).
    def duels(side)
      @duels ||= {} #: Hash[String, Integer]
      @duels[side] ||= Footprint.duels(@sides.fetch(side), @dir, timeout: @settings.timeout)
    end

    # Kills +worker+, and fails, where it alone takes more memory than the
    # lane's workers may together.
    def too_much(worker)
      return if worker.resident.to_i <= @watch.limit

      worker.kill
      raise TooMuchMemory, "#{worker.label} took more than the #{Memory.gigabytes(@watch.limit)} GB that a benchmark's workers may"
    end

    # (A process benchmark's workers have nothing to set up: see
    # Lane#compare.)
    def take_turns(name, result)
      return measure_process(name, result) if process_of(name)

      tearing_down(every_worker, name) do
        in_parallel(every_worker) { |worker| worker.request("setup", name) }
        measure(name, result)
      end
    end

    # Leaves out of the benchmark's measurement the runtime that +error+ is
    # of, and notes why in +result+: returns the error, and what was asked
    # of the worker that failed. An error of no runtime's is
    # raised. (Its workers may be gone: see RuntimeResult#error.)
    def leave_out(name, result, error)
      over = @watch.over
      return leave_out_largest(result, over) if over

      label = error.message.partition(/[ :]/).first
      side, workers = @taking_part.find { |_, each| each.any? { |worker| worker.label == label } } || raise
      asked = @asked.values_at(label, label.partition("-").first).compact.first || SAMPLE
      @taking_part = @taking_part.except(side)
      # (A process that then runs where it failed fails at random, and may
      # on any.)
      result.failures[side] = RuntimeResult::Failure.new(error.message, !(process_of(name) && runs?(workers, name, asked)))
      [error, asked]
    end

    # What a worker that failed before anything was asked of it, but to set
    # up, is taken to have been asked.
    SAMPLE = [[["sample", {n: 1, runs: 1, count: false}], 1]].freeze #: Array[Lane::asked]

    # What +worker+ replies (see Lane#ask). Where they all take too much
    # memory, the workers killed for it are those of the runtime that takes
    # the most, and the rest go on: one of theirs, that's asked as it's
    # found, ends its sample first, so as to take another request.
    def ask(worker, op, name, **args)
      note(worker.label, op, args)
      over = nil #: TooMuchMemory?
      reply = worker.request(op, name, **args) { over ||= watched(worker) }
      over ||= watched(worker)
      raise over if over

      reply
    end

    # Fails where +worker+ is one of those killed, or returns the error
    # where it's another (see #ask), or nil where they may take what they do.
    def watched(worker)
      @watch.check(worker)
    rescue TooMuchMemory => e
      _, workers = largest
      workers.each(&:kill)
      raise if workers.include?(worker)

      e
    end

    # The side whose workers take the most memory, of those taking part,
    # and those workers: once they all took too much, whichever it was as
    # that was first found. (Workers that are asked at once each find it, by
    # when another's may take more, and only one's are to be killed.)
    def largest
      @lock.synchronize { @largest ||= @taking_part.max_by { |_, workers| @watch.taken(workers) } } #: [String, Array[WorkerProcess]]
    end

    # Where they all took too much memory (+over+ says), leaves out the
    # runtime whose workers took the most, which were killed for it. But
    # where the workers had measured other benchmarks, it may be those'
    # garbage, so it's raised, for new ones (see Runner#compare_on).
    def leave_out_largest(result, over)
      raise over unless @compared == 1

      side, workers = largest
      @largest = nil
      @watch.forget(workers)
      @taking_part = @taking_part.except(side)
      result.failures[side] = RuntimeResult::Failure.new(over.message, false)
      [over, SAMPLE]
    end

    # The +index+th turn: a sample (of +n+ iterations) from a worker of
    # each runtime, which takes its workers in turn, at a pace of its own,
    # so that each meets every other's. The runtimes take turns at going
    # first.
    def pair(name, n, index, runs: RUNS, count: false)
      turn(name, n, index, index / @bases.size, first: index, runs:, count:)
    end

    # A sample from the +i+th worker of the first runtime in a +round+ of
    # them, and from each other's that meets it then.
    def turn(name, n, i, round, first:, runs:, count:)
      workers = @taking_part.each_value.with_index.map { |its, place| its.fetch(met(i, round, place)) }
      sampled(name, n, workers, first:, runs:, count:)
    end

    # The number of the worker, of the runtime at +place+ among them, that
    # samples in the +i+th turn of a +round+.
    def met(i, round, place) = (i + (place * round)) % @bases.size

    # Judges CPU time on each pair of runtimes, as a Lane does on its two
    # versions (over the pairs, or over the workers), until every pair is
    # decided.
    def judge(name, n, floors, result)
      spec = cpu_spec
      return unless above_floors?(floors, spec)

      benchmark = benchmarks.fetch(name)
      settle = @measuring.settle?(benchmark)
      by_process = by_process?(name)
      most = @measuring.most_pairs(benchmark, by_process:)
      if by_process
        judge_over_workers(name, n, spec, rounds(@bases.size, most), settle, result)
      else
        judge_over_turns(name, n, spec, most, settle, result)
      end
    end

    # Every pair of those taking part, each by its place among them.
    def pairs
      sides = @taking_part.keys
      sides.each_with_index.flat_map { |base, i| sides.each_with_index.drop(i + 1).map { |side, j| [[base, i], [side, j]] } }
    end

    # Each pair of runtimes' CPU time, judged over +most+ turns at most
    # (see Lane#judge).
    def judge_over_turns(name, n, spec, most, settle, result)
      turns = [] #: Array[Array[Metric::value]]
      every = process_of(name)
      of = lambda do |i, j|
        turns.map { |values| [values.fetch(i), values.fetch(j)] } #: Array[[Metric::value, Metric::value]]
      end
      most.times do |index|
        turns << pair(name, n, index).map { |sample| sample.fetch("timed").fetch("cpu") }
        round = (turns.size % STEP).zero?
        next unless settle
        next unless round || every
        break if pairs.all? { |(_, i), (_, j)| decided?(verdict(ratios(of.call(i, j)), spec), round) }
      end
      pairs.each { |(base, i), (side, j)| result.pairs[[base, side]] = timed_over_pairs(of.call(i, j), spec) }
    end

    # Each pair of runtimes' CPU time, judged over their workers, from
    # +most+ rounds at most of a sample from each (see
    # Lane#judge_processes).
    def judge_over_workers(name, n, spec, most, settle, result)
      k = @bases.size
      values = Array.new(@taking_part.size) { Array.new(k) { [] } } #: Array[Array[Array[Metric::value]]]
      rounds = 0
      of = ->(i, j) { medians({"baseline" => values.fetch(i), "candidate" => values.fetch(j)}) }
      most.times do |round|
        k.times do |i|
          samples = turn(name, n, i, round, first: i + round, runs: RUNS, count: false)
          samples.each_with_index { |sample, place| values.fetch(place).fetch(met(i, round, place)) << sample.fetch("timed").fetch("cpu") }
        end
        rounds += 1
        next if !settle || rounds < MIN_ROUNDS
        break if pairs.all? { |(_, i), (_, j)| decided?(process_verdict(of.call(i, j), spec), true) }
      end
      pairs.each { |(base, i), (side, j)| result.pairs[[base, side]] = timed_over_workers(of.call(i, j), spec, rounds * k) }
      result.lane = @id
      result.medians = @taking_part.keys.zip(values).to_h.then { |by_side| medians(by_side) }
    end

    # (Whatever keeps a worker from starting is its runtime's: a prepare
    # block may raise anything.)
    def spawn(side, index, gc: @config.gc, flags: nil)
      super
    rescue StandardError, ScriptError => e
      raise CantStart.new(side, e)
    end
  end
end
