# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fake_workers"
require "duel/runtime_run"

# Two or more runtimes' workers, all taking turns, and what they found.
class RuntimeLaneTest < DuelTest
  cover "Duel::RuntimeLane*"
  cover "Duel::RuntimeResult*"
  cover "Duel::Side*"
  cover "Duel::Lane*"

  SIDES = ["baseline", "candidate", "runtime 3"].freeze

  def config = @config ||= Duel::Config.new(tmpdir)

  # A lane of fake workers of the runtimes of +sides+, whose clock ticks
  # once a look, closed once the block is done with it.
  def lane(sides: SIDES, judging: Duel::RuntimeLane::JUDGING, measuring: nil, **set)
    runtimes = sides.to_h { |name| [name, Duel::Side.new(name, tmpdir, RbConfig.ruby, {}, "ruby", nil)] }
    options = {judging:, measuring:}.compact
    opened = Duel::RuntimeLane.new(config, settings(**set), runtimes, **options)
    clock = 1000
    lock = Mutex.new
    opened.define_singleton_method(:monotonic) { lock.synchronize { clock += 1 } }
    yield opened
  ensure
    opened&.stop
  end

  # The labels sampled of +name+, in order.
  def sampled(workers, name) = workers.requests("sample").filter_map { |label, of, _| label if of == name }

  def speeds(result) = result.pairs.transform_values { |cpu| [cpu.fetch("median"), cpu.fetch("verdict")] }

  # Every pair's is of the same samples: one each in turn, the runtimes
  # taking turns at going first.
  def test_every_pair_over_the_turns
    with_fake_workers do |workers|
      workers.per_iteration.update("candidate" => 200_000, "runtime 3" => 50_000)
      workers.benchmark("a")
      lane(processes: 3) do |l|
        result = l.compare("a")

        assert_equal({%w[baseline candidate] => [2.0, "slower"], ["baseline", "runtime 3"] => [0.5, "faster"], ["candidate", "runtime 3"] => [0.25, "faster"]},
          speeds(result))
        assert_equal [["a", nil, {}, nil, nil], Float], [[result.name, result.error, result.failures, result.broken, result.medians], result.seconds.to_f.class]
        assert_operator result.n, :>, 0
        judged = result.pairs.each_value.map { |cpu| cpu.fetch("pairs") }.uniq

        assert_equal 1, judged.size
        turns = sampled(workers, "a").last(judged.first * 3).each_slice(3).to_a

        assert(turns.all? { |turn| turn.map { |label| label[0, 4] }.sort == %w[base head rt03] }, "one of each, every turn")
        assert_equal [%w[base-1 head-1 rt03-1], %w[head-2 rt03-2 base-2], %w[rt03-3 base-3 head-3], %w[base-1 head-2 rt03-3], %w[head-3 rt03-1 base-2]],
          turns.first(5), "the runtimes take turns at going first, and their workers at meeting each other's"
        assert_equal 10, judged.first
        assert_equal [{n: result.n, runs: Duel::Lane::RUNS, count: false}], workers.requests("sample").last(30).map(&:last).uniq
        assert_equal 9, turns.map { |turn| turn.sort.first(2) }.uniq.size, "each worker meets every other's"
        assert_equal 9, turns.map { |turn| turn.sort.last(2) }.uniq.size
        assert_equal 9, turns.map { |turn| turn.sort.values_at(0, 2) }.uniq.size
      end
    end
  end

  def test_every_pair_over_the_workers
    with_fake_workers do |workers|
      slower = {"base-2" => 1.1}
      workers.benchmark("a") do |side, n, label|
        each = {"baseline" => 100_000, "candidate" => 200_000, "runtime 3" => 50_000}.fetch(side) * slower.fetch(label, 1)
        {"timed" => {"cpu" => (n * each).to_i}, "counted" => {}, "heap" => 0}
      end
      lane(processes: 5, confidence: 0.9) do |l|
        result = l.compare("a")

        assert_equal({%w[baseline candidate] => [2.0, "slower"], ["baseline", "runtime 3"] => [0.5, "faster"], ["candidate", "runtime 3"] => [0.25, "faster"]},
          speeds(result))
        assert_equal SIDES, result.medians.keys
        assert_equal [1.0, 1.1, 1.0, 1.0, 1.0], result.medians.fetch("baseline").map { |median| median.fdiv(result.n * 100_000).round(3) }
        assert_equal l.instance_variable_get(:@id), result.lane
        cpu = result.pairs.fetch(%w[baseline candidate])

        assert_equal [5, 20], [cpu.fetch("processes"), cpu.fetch("pairs")], "as few rounds as there may be"
        pair = result.pair("candidate", "runtime 3")

        assert_equal({"lane" => result.lane, "baseline" => result.medians.fetch("candidate"), "candidate" => result.medians.fetch("runtime 3")},
          pair.processes.fetch("cpu"))
        turns = sampled(workers, "a").last(cpu.fetch("pairs") * 3).each_slice(3).to_a

        assert_equal [%w[base head rt03 base head], %w[head rt03 base head rt03], %w[rt03 base head rt03 base]],
          turns.map { |turn| turn.first[0, 4] }.each_slice(5).first(3), "who goes first, in each round"
        assert_equal %w[head-2 rt03-3 base-1], turns.fetch(5)
        assert_equal [{n: result.n, runs: Duel::Lane::RUNS, count: false}], workers.requests("sample").last(60).map(&:last).uniq
        assert(turns.each_slice(5).all? { |round| round.flatten.tally.values == [1] * 15 }, "every worker, once a round")
      end
    end
  end

  # It stops once every pair is decided, not when one is.
  def test_until_every_pair_is_decided
    with_fake_workers do |workers|
      # (The third's ratio to the second is now 1, now 1.1: by the sample, or where
      # the workers are judged, by the worker.)
      [{processes: 1}, {processes: 5, confidence: 0.9}].each do |set|
        samples = Hash.new(0)
        workers.benchmark("a") do |side, n, label|
          odd = (set.key?(:confidence) ? label[-1].to_i : samples[label] += 1).odd?
          each = {"baseline" => 300_000, "candidate" => 100_000, "runtime 3" => odd ? 110_000 : 100_000}
          {"timed" => {"cpu" => n * each.fetch(side)}, "counted" => {}, "heap" => 0}
        end
        pairs = ->(sides) { lane(sides:, **set) { |l| l.compare("a").pairs.each_value.first.fetch("pairs") } }

        assert_operator pairs.call(SIDES), :>, pairs.call(SIDES.values_at(0, 2))
        assert_equal pairs.call(SIDES), pairs.call(SIDES.values_at(1, 2)), "as many as the closest pair takes"
      end
    end
  end

  # How long it goes on is its measuring's to say.
  class Fixed < Duel::Measuring
    attr_reader :asked

    def most_pairs(benchmark, by_process:) = (@asked ||= []).push([benchmark.fetch("name"), by_process]) && 25

    def settle?(benchmark) = benchmark.fetch("name") != "a"
  end

  def test_its_measuring
    with_fake_workers do |workers|
      %w[a b].each { |name| workers.benchmark(name) }
      {{processes: 1} => [false, [25, 10]], {processes: 5, confidence: 0.9} => [true, [25, 20]]}.each do |set, (by_process, pairs)|
        measuring = Fixed.new
        took = lane(measuring:, **set) { |l| %w[a b].map { |name| l.compare(name).pairs.each_value.first.fetch("pairs") } }

        assert_equal [pairs, [["a", by_process], ["b", by_process]]], [took, measuring.asked]
      end
    end
  end

  # One a runtime fails on is measured again on the rest, from the start.
  def test_one_that_a_runtime_cant_run
    with_fake_workers do |workers|
      workers.per_iteration.update("runtime 3" => 50_000)
      %w[a b].each { |name| workers.benchmark(name) }
      workers.fail("head-2", "sample", "a")
      lane(processes: 2) do |l|
        result = l.compare("a")

        assert_equal [["baseline", "runtime 3"]], result.pairs.keys
        assert_equal({"candidate" => Duel::RuntimeResult::Failure.new("head-2: RuntimeError: oops", true)}, result.failures)
        assert_equal ["head-2: RuntimeError: oops", nil], [result.error, result.broken]
        last = workers.log.rindex { |label, op, name| label == "head-2" && op == "teardown" && name == "a" }

        assert last, "torn down"
        assert_equal [], workers.log.drop(last + 1).select { |label, *| label.start_with?("head") }
        assert_equal 3, l.compare("b").pairs.size, "the next is measured on every one"
        refute_equal workers.requests("setup").count { |label, name| [label, name] == ["base-1", "a"] }, 1
      end
    end
  end

  # With only one left, it's asked for what the last to fail was: where it
  # fails too, the benchmark is broken, as it failed first.
  def test_one_that_every_runtime_but_one_fails
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.fail("base-1", "setup", "a", error: Duel::Failed.new("base-1: first"))
      workers.fail("rt03-1", "sample", "a", error: Duel::Failed.new("rt03-1: second"))
      lane(processes: 1) do |l|
        result = l.compare("a")

        assert_equal [{"baseline" => "base-1: first", "runtime 3" => "rt03-1: second"}, {}], [result.failures.transform_values(&:message), result.pairs]
        assert_includes 1..1000, result.seconds, "of a clock that starts at 1000"
        assert_equal [%w[setup], ["sample", {n: 1, runs: 3, count: false}], %w[teardown]],
          workers.log.select { |label, *| label == "head-1" }.last(3).map { |_, op, _, args| [op, (args unless args.empty?)].compact }
      end
      %w[sample setup].each do |op|
        # (Each a new error: one raised twice would keep its first cause.)
        workers.fail("base-1", "setup", "a", error: Duel::Failed.new("base-1: first"))
        workers.fail("rt03-1", "sample", "a", error: Duel::Failed.new("rt03-1: second"))
        workers.fail("head-1", op, "a", error: Duel::Failed.new("head-1: third"))

        lane(processes: 1) { |l| assert_equal "base-1: first", assert_raises(Duel::Failed) { l.compare("a") }.message }
      end
    end
  end

  # What was asked of the last to fail, and of no attempt before its own.
  def test_what_the_only_one_left_is_asked
    with_fake_workers do |workers|
      asked = ->(label) { workers.log.select { |its, *| its == label } }
      taken = 0
      workers.benchmark("a") do |side, n, _|
        raise Duel::Failed, "head-1: oops" if side == "candidate" && (taken += 1) > 4

        {"timed" => {"cpu" => n * 100_000}, "counted" => {}, "heap" => 0}
      end
      lane(sides: SIDES.first(2), processes: 1) do |l|
        assert_equal ["candidate"], l.compare("a").failures.keys
        failed = asked.call("head-1").select { |_, op| op == "sample" }.map { |_, *request| request }

        assert_equal 5, failed.size
        assert_equal [["setup", "a", {}], *failed, ["teardown", "a", {}]], asked.call("base-1").last(7).map { |_, *request| request }
      end
      taken = 0
      workers.benchmark("a") do |side, n, _|
        # (The third fails as it's set up again.)
        workers.fail("rt03-1", "setup", "a") && raise(Duel::Failed, "head-1: oops") if side == "candidate" && (taken += 1) > 4

        {"timed" => {"cpu" => n * 100_000}, "counted" => {}, "heap" => 0}
      end
      lane(processes: 1) do |l|
        assert_equal ["candidate", "runtime 3"], l.compare("a").failures.keys
        assert_equal ["setup", "sample", "teardown"], asked.call("base-1").last(3).map { |_, op| op }
      end
    end
  end

  # Where a worker's gone, so it can't let go of a benchmark either, it's
  # what it failed of first that's said, and the rest let go of theirs.
  def test_one_whose_worker_is_gone
    with_fake_workers do |workers|
      workers.benchmark("a")
      gone = lambda do |message|
        workers.fail("base-10", "sample", "a", error: Duel::Failed.new(message))
        workers.fail("base-1", "teardown", "a", error: Duel::Failed.new("base-1: closed stream"))
      end
      gone.call("base-10 worker exited")
      lane(processes: 10) do |l|
        result = l.compare("a")

        assert_equal({"baseline" => "base-10 worker exited"}, result.failures.transform_values(&:message))
        head = workers.log.select { |label, op| label == "head-3" && op != "sample" }.map { |_, op| op }

        assert_equal %w[setup teardown setup teardown], head
      end
      gone.call("nobody: oops")

      lane(processes: 10) { |l| assert_equal "nobody: oops", assert_raises(Duel::Failed) { l.compare("a") }.message }
    end
  end

  # An error that's of no runtime's worker stops it.
  def test_an_error_of_no_runtime
    with_fake_workers do |workers|
      workers.benchmark("a")
      ["nobody: oops", "rt04-1: oops", "oops base-1: x"].each do |message|
        workers.fail("base-1", "setup", "a", error: Duel::Failed.new(message))

        lane(processes: 1) { |l| assert_equal message, assert_raises(Duel::Failed) { l.compare("a") }.message }
      end
    end
  end

  # Those that not every runtime defines are measured on those that do.
  def test_one_that_not_every_runtime_defines
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.benchmark("only", only: "baseline")
      workers.benchmark("head", only: "candidate")
      workers.define_singleton_method(:benchmarks) do |side = nil|
        its = (side == "runtime 3") ? super().except("a") : super(side)
        (side == "baseline") ? its.merge("only" => its.fetch("only").merge("judge" => %w[timed])) : its
      end
      lane(processes: 1) do |l|
        assert_equal %w[a only head], l.benchmarks.keys
        assert_equal({"baseline" => %w[a only], "candidate" => %w[a head], "runtime 3" => %w[only head]}, l.defines)
        assert_equal [%w[baseline candidate]], l.compare("a").pairs.keys
        assert_equal %w[timed], l.benchmarks.fetch("only").fetch("judge"), "the first's"
        assert_equal [["baseline", "runtime 3"]], l.compare("only").pairs.keys
      end
    end
  end

  def test_a_process_benchmark
    with_fake_workers do |workers|
      workers.benchmark("p", process: {"command" => ["x"], "runs" => nil}) do |side, _, _|
        {"timed" => {"cpu" => {"baseline" => 100_000_000, "candidate" => 200_000_000, "runtime 3" => 50_000_000}.fetch(side)}}
      end
      lane(processes: 2) do |l|
        result = l.compare("p")

        assert_equal [2.0, 0.5, 0.25], speeds(result).each_value.map(&:first)
        assert_equal [10], result.pairs.each_value.map { |cpu| cpu.fetch("pairs") }.uniq, "one that's slower is, at a round's end"
        assert_empty workers.requests("setup")
      end
      workers.fail("head-2", "run", "p")
      lane(processes: 2) do |l|
        result = l.compare("p")

        assert_equal [false, [["baseline", "runtime 3"]]], [result.failures.fetch("candidate").unable, result.pairs.keys], "another of its workers ran it as many times"
      end
    end
  end

  # One that's decided, and no slower, is so after any of its turns.
  def test_a_process_benchmark_that_settles_early
    with_fake_workers do |workers|
      workers.benchmark("p", process: {"command" => ["x"], "runs" => nil}) do |side, _, _|
        {"timed" => {"cpu" => {"baseline" => 200_000_000, "candidate" => 100_000_000, "runtime 3" => 50_000_000}.fetch(side)}}
      end

      lane(processes: 2) { |l| assert_includes 2..9, l.compare("p").pairs.each_value.first.fetch("pairs") }
    end
  end

  # One that fails at random runs where it failed, as many times as it
  # had, on the runtime that it failed on: that's no gap of its.
  def test_a_process_that_fails_at_random
    with_fake_workers do |workers|
      taken = 0
      workers.benchmark("p", process: {"command" => ["x"], "runs" => nil}) do |side, _, _|
        raise Duel::Failed, "head-1: x exited with 1" if side == "candidate" && (taken += 1) == 4

        {"timed" => {"cpu" => 100_000_000}}
      end
      lane(sides: SIDES.first(2), processes: 2) do |l|
        result = l.compare("p")

        assert_equal({"candidate" => Duel::RuntimeResult::Failure.new("head-1: x exited with 1", false)}, result.failures)
        assert_equal %w[head-1] * 4 + %w[base-1] * 4, workers.requests("run").last(8).map(&:first)
      end
    end
  end

  # What's timed too quickly is judged on nothing.
  def test_nothing_timed
    with_fake_workers do |workers|
      workers.benchmark("a") { |_, n, _| {"timed" => {"cpu" => n}, "counted" => {}, "heap" => n << 30} }

      lane(processes: 1) { |l| assert_equal [{}, nil], [l.compare("a").pairs, l.compare("a").error] }
    end
  end

  # The runtime that takes the most memory is left out, where that's what
  # the benchmark took, and its workers killed.
  def test_too_much_memory
    with_fake_workers do |workers|
      %w[a b].each { |name| workers.benchmark(name) }
      gigabyte = 1 << 30
      killed = -> { workers.log.select { |_, op| op == "kill" }.map(&:first).uniq }
      workers.resident.update("base-1" => gigabyte / 4, "head-1" => gigabyte / 4, "rt03-2" => 3 * gigabyte)
      lane(processes: 2, memory_limit: 2.0) do |l|
        result = l.compare("a")

        assert_equal [%w[baseline candidate]], result.pairs.keys
        assert_equal ["runtime 3"], result.failures.keys
        assert_same false, result.failures.fetch("runtime 3").unable
        assert_includes result.error, "(rt03-2 alone takes 3.0 GB)"
        assert_equal %w[rt03-1 rt03-2], killed.call, "not the one that was asked as it was found"
        assert_equal 2, workers.requests("setup").count { |label, _| label == "head-1" }, "from the start"
      end
      workers.resident.clear
      lane(processes: 1, memory_limit: 2.0) do |l|
        l.compare("a")
        workers.resident["rt03-1"] = 3 * gigabyte
        workers.fail("rt03-1", "teardown", "b")

        assert_raises(Duel::TooMuchMemory) { l.compare("b") }
      end
    end
  end

  # It's let go of first, though the killed can't let go.
  def test_too_much_memory_with_a_worker_gone
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.resident["base-1"] = 3 << 30
      workers.fail("base-1", "teardown", "a", error: Duel::Failed.new("base-1 worker exited"))
      lane(processes: 1, memory_limit: 2.0) do |l|
        assert_equal ["baseline"], l.compare("a").failures.keys
        assert_equal %w[setup teardown setup teardown], workers.log.select { |label, op| label == "head-1" && op != "sample" }.map { |_, op| op }
      end
    end
  end

  # With only one left, it's asked for a sample, and where that fails, it's
  # for the memory that the benchmark fails.
  def test_too_much_memory_on_one_of_two
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.resident["head-1"] = 3 << 30
      lane(sides: SIDES.first(2), processes: 1, memory_limit: 2.0) do |l|
        assert_equal ["candidate"], l.compare("a").failures.keys
        assert_equal [["setup"], ["sample", 1], ["teardown"]], workers.log.select { |label, *| label == "base-1" }.last(3).map { |_, op, _, args| [op, args[:n]].compact }
      end
      workers.fail("base-1", "setup", "a")
      workers.benchmark("a") { |_, n, _| workers.fail("base-1", "setup", "a") && {"timed" => {"cpu" => n * 100_000}, "counted" => {}, "heap" => 0} }
      workers.instance_variable_get(:@failures).clear

      lane(sides: SIDES.first(2), processes: 1, memory_limit: 2.0) { |l| assert_raises(Duel::TooMuchMemory) { l.compare("a") } }
    end
  end

  # Only the runtime that took the most as it was found is stopped, though
  # another's workers, asked at once, take more by the time they're looked
  # at. The next time, it's whichever is then.
  def test_stops_one_runtime_at_a_time
    with_fake_workers do |workers|
      workers.benchmark("a")
      lane(processes: 1, memory_limit: 2.0) do |l|
        by_side = l.instance_variable_get(:@by_side)
        l.instance_variable_set(:@taking_part, by_side)
        l.instance_variable_set(:@compared, 1)
        killed = []
        each = by_side.transform_values(&:first)
        each.each { |side, worker| worker.define_singleton_method(:kill) { killed << side } }
        watch, lock = %i[@watch @lock].map { |name| l.instance_variable_get(name) }
        held = []
        watch.define_singleton_method(:taken) { |its| super(its).tap { held << lock.owned? } }
        watched = lambda do |side, gigabytes|
          workers.resident[each.fetch(side).label] = gigabytes << 30
          l.send(:watched, each.fetch(side))
        end

        assert_raises(Duel::TooMuchMemory) { watched.call("candidate", 3) }
        over = watched.call("runtime 3", 4)

        assert_instance_of Duel::TooMuchMemory, over
        assert_equal ["candidate"], killed.uniq
        result = Duel::RuntimeResult.new("a")
        l.send(:leave_out_largest, result, over)

        assert_equal ["candidate"], result.failures.keys
        assert_raises(Duel::TooMuchMemory) { watched.call("runtime 3", 4) }
        assert_equal ["candidate", "runtime 3"], killed.uniq
        assert_equal [true], held.uniq, "one thread at a time"
      end
    end
  end

  # As they wait for a sample, too: one of the largest runtime's is
  # stopped, and another ends its own.
  def test_watches_a_long_sample
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.resident.replace("base-1" => 0, "head-1" => 3 << 30)
      lane(processes: 1, memory_limit: 2.0) do |l|
        l.instance_variable_set(:@taking_part, l.instance_variable_get(:@by_side))
        l.instance_variable_set(:@asked, {})
        ended = []
        firsts = l.send(:firsts)
        firsts.each_value do |worker|
          worker.define_singleton_method(:request) do |*, **, &looking|
            3.times { looking.call }
            ended << label
            :reply
          end
        end

        assert_raises(Duel::TooMuchMemory) { l.send(:ask, firsts.fetch("candidate"), "sample", "a", n: 1) }
        assert_empty ended
        l.instance_variable_get(:@watch).instance_variable_get(:@taken)["head-1"] = 3 << 30

        assert_raises(Duel::TooMuchMemory) { l.send(:ask, firsts.fetch("baseline"), "sample", "a", n: 1) }
        assert_equal %w[base-1], ended
        assert_equal({"head-1" => [[["sample", {n: 1}], 1]], "base-1" => [[["sample", {n: 1}], 1]]}, l.instance_variable_get(:@asked))
        l.instance_variable_get(:@watch).instance_variable_get(:@taken)["head-1"] = 0

        assert_equal :reply, l.send(:ask, firsts.fetch("baseline"), "sample", "a", n: 1)
      end
    end
  end

  # Its workers are the first runtime's first, whatever order they're given
  # in, and a worker has the second's tree, where there is one.
  def test_in_whatever_order
    with_fake_workers do |workers|
      lane(sides: SIDES.reverse, processes: 2) do |l|
        assert_equal %w[base-1 base-2 head-1 head-2 rt03-1 rt03-2], l.instance_variable_get(:@by_side).values.flatten.map(&:label)
        assert_equal %w[base-1 base-2], l.instance_variable_get(:@bases).map(&:label)
      end
      workers.made.clear

      lane(sides: SIDES.values_at(0, 2), processes: 1) { |l| assert_equal %w[base-1 rt03-1], l.instance_variable_get(:@by_side).values.flatten.map(&:label) }

      assert_equal [tmpdir], workers.made.flat_map { |_, root, candidate| [root, candidate] }.uniq
    end
  end

  # A build in the tree that they all run is each one's own.
  def test_one_tree
    feature = "x.#{RbConfig::CONFIG["DLEXT"]}"
    with_fake_workers do |workers|
      SIDES.each { |side| workers.extensions[side] = {feature => File.join(File.realpath(tmpdir), "lib", feature)} }

      lane(processes: 1) { |l| assert_equal 3, l.defines.size }
    end
  end

  def test_workers_collect_as_the_config_says
    config.gc = :off
    with_fake_workers do |workers|
      lane(processes: 1) { |l| l.send(:fresh, "candidate") { nil } }

      assert_equal({"base-1" => :off, "head-1" => :off, "rt03-1" => :off}, workers.made.first(3).to_h { |label, *, options| [label, options.fetch(:gc)] })
    end
  end

  # Whatever keeps a worker from starting is its runtime's.
  def test_one_that_cant_start
    with_fake_workers do |workers|
      made = workers.method(:make)
      [Duel::Failed.new("rt03-1 worker exited"), LoadError.new("no file"), RuntimeError.new("oops")].each do |error|
        stub(Duel::WorkerProcess, :new, ->(label, *args, **options) { label.start_with?("rt03") ? raise(error.class, error.message) : made.call(label, *args, **options) }) do
          raised = assert_raises(Duel::RuntimeLane::CantStart) { lane { nil } }

          assert_equal ["runtime 3", error.message, Duel::Message.why(raised.reason)], [raised.side, raised.reason.message, raised.message]
        end
      end
    end
  end

  MB = 1 << 20

  # Each runtime's memory once a new worker has run it as many times as
  # the others' have, less Duel's own.
  def test_its_memory
    with_fake_workers do |workers|
      workers.per_iteration.update("candidate" => 200_000, "runtime 3" => 50_000)
      workers.benchmark("a")
      workers.resident.default_proc = ->(_, label) { {"base" => 10, "head" => 20, "rt03" => 2}.fetch(label[0, 4]) * MB }
      workers.code["candidate"] = 4096
      asked = []
      own = lambda do |version, dir, timeout:|
        asked << [version.name, dir, timeout]
        3 * MB
      end
      stub(Duel::Footprint, :duels, own) do
        lane(processes: 2, timeout: 9.0, memory_limit: 1.0) do |l|
          results = %w[a a].map { |name| l.compare(name) }
          result = results.first

          assert_equal({"baseline" => [7 * MB, nil, nil], "candidate" => [17 * MB, 4096, nil], "runtime 3" => [0, nil, nil]},
            result.footprints.transform_values(&:to_a))
          assert_equal result.footprints, results.last.footprints
          stretches = workers.requests("stretch")
          # (The slowest takes 0.2 ms an iteration.)
          runs = 2_000_000_000.fdiv(result.n * 200_000).ceil

          assert_equal %w[base-7 head-7 rt03-7].map { |label| [label, "a", {n: result.n, runs:}] }, stretches.first(3)
          assert_equal({timeout: 9.0}.values * 3, asked.map(&:last), "Duel's is measured once")
          assert_equal SIDES, asked.map(&:first)
          assert_equal [l.instance_variable_get(:@dir)], asked.map { |_, dir| dir }.uniq
          assert_includes workers.log, %w[rt03-7 stop]
          assert_equal [nil], workers.made.last(6).map { |*, options| options.fetch(:gc) }.uniq, "its Ruby's as it is"
          assert_equal "setup", workers.log.find { |label, *| label == "head-7" }.fetch(1)
        end
      end
    end
  end

  # The slowest is whichever it is.
  def test_the_slowest_sets_the_work
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.resident.default = MB
      runs = [100_000, 10_000_000].permutation.map do |first, second|
        workers.per_iteration.update("baseline" => first, "candidate" => second)
        stub(Duel::Footprint, :duels, ->(*, **) { 0 }) { lane(sides: SIDES.first(2), processes: 1) { |l| l.compare("a") } }
        workers.requests("stretch").last.last.then { |args| args.fetch(:n) * args.fetch(:runs) }
      end

      assert_equal [200, 200], runs
    end
  end

  # Where that can't be told, there's none, and nothing runs to see.
  def test_no_memory_to_tell
    with_fake_workers do |workers|
      workers.benchmark("a")

      lane { |l| assert_empty l.compare("a").footprints }

      assert_empty workers.requests("stretch")
    end
  end

  # It fails nothing, as the benchmark has been measured: not where a
  # worker fails at it, nor past the deadline, nor where one takes too much.
  def test_memory_that_cant_be_measured
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.resident.default = MB
      workers.fail("head-4", "stretch", "a", error: Duel::Failed.new("head-4: oops"))
      stub(Duel::Footprint, :duels, ->(*, **) { 0 }) do
        lane(processes: 1) do |l|
          result = l.compare("a")

          assert_equal [[MB, nil, nil], [nil, nil, "head-4: oops"], [MB, nil, nil]], result.footprints.values.map(&:to_a)
          assert_nil result.error
          assert_equal 3, result.pairs.size
        end
        lane(processes: 1) do |l|
          l.define_singleton_method(:judge) { |*args| super(*args).tap { @deadline = 0 } }

          assert_equal ["the run reached its time limit"], l.compare("a").footprints.values.map(&:error).uniq
        end
      end
    end
  end

  def test_memory_past_its_limit
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.resident.default = 300 * MB
      made = workers.method(:answer)
      workers.define_singleton_method(:answer) do |worker, op, name, args|
        resident["rt03-4"] = 1025 * MB if op == "stretch"
        made.call(worker, op, name, args)
      end
      looking = Duel::Testing::FakeWorkers::Worker.instance_method(:request)
      looked = ->(worker, args, options, look) { looking.bind_call(worker, *args, **options).tap { look&.call } }
      stub(Duel::Footprint, :duels, ->(*, **) { 0 }) do
        lane(processes: 1, memory_limit: 1.0) do |l|
          fresh = l.method(:spawn)
          l.define_singleton_method(:spawn) do |*args, **options|
            fresh.call(*args, **options).tap { |worker| worker.define_singleton_method(:request) { |*a, **o, &look| looked.call(worker, a, o, look) } }
          end

          assert_equal [nil, nil, "rt03-4 took more than the 1.0 GB that a benchmark's workers may"], l.compare("a").footprints.values.map(&:error)
        end
      end

      assert_equal [%w[rt03-4 kill]], workers.log.select { |entry| entry.last == "kill" }
    end
  end

  # Exactly its limit isn't more.
  def test_memory_at_its_limit
    with_fake_workers do |workers|
      lane(processes: 1, memory_limit: 1.0) do |l|
        worker = workers.make("rt03-9", ".", ".", ".")

        assert_nil l.send(:too_much, worker), "it can't be told"
        workers.resident["rt03-9"] = 1024 * MB

        assert_nil l.send(:too_much, worker)
        workers.resident["rt03-9"] += 1

        assert_raises(Duel::TooMuchMemory) { l.send(:too_much, worker) }
      end
    end
  end

  # A process benchmark's is its own process's.
  def test_a_process_benchmarks_memory
    with_fake_workers do |workers|
      peaks = {"baseline" => 5, "candidate" => 6, "runtime 3" => 7}
      workers.benchmark("a", process: {"command" => "x", "runs" => nil}) { |side, _, _| {"timed" => {"cpu" => 100_000_000}, "peak" => peaks.fetch(side)} }
      workers.resident.default = MB

      lane { |l| assert_equal({"baseline" => [5, nil, nil], "candidate" => [6, nil, nil], "runtime 3" => [7, nil, nil]}, l.compare("a").footprints.transform_values(&:to_a)) }
      peaks.transform_values! { nil }

      lane { |l| assert_empty l.compare("a").footprints }
      assert_empty workers.requests("stretch")
    end
  end

  # One that isn't timed runs as many times as any.
  def test_the_memory_of_one_judged_on_its_counts
    with_fake_workers do |workers|
      workers.benchmark("a", judge: %w[counted])
      workers.benchmark("b") { |*| {"timed" => {"cpu" => 0}, "counted" => {}, "heap" => 0} }
      workers.resident.default = MB
      stub(Duel::Footprint, :duels, ->(*, **) { 0 }) { lane(processes: 1) { |l| assert_equal 3, l.compare("a").footprints.size } }

      assert_equal [{n: Duel::COUNTS_ONLY, runs: 1}], workers.requests("stretch").map(&:last).uniq
    end
  end

  # With one runtime left, there's nothing to compare.
  def test_no_memory_with_one_left
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.resident.default = MB
      workers.fail("head-1", "sample", "a")
      stub(Duel::Footprint, :duels, ->(*, **) { 0 }) do
        lane(sides: SIDES.first(2), processes: 1) { |l| assert_empty l.compare("a").footprints }
        lane(processes: 1) { |l| assert_equal ["baseline", "runtime 3"], l.compare("a").footprints.keys }
      end
    end
  end

  # A killed worker's error may be raised first, of several at once: it's
  # the memory that's told of.
  def test_what_a_killed_worker_says
    with_fake_workers do |workers|
      %w[a b].each { |name| workers.benchmark(name) }
      workers.fail("head-1", "sample", "b", error: Duel::Failed.new("head-1 worker exited"))
      lane(processes: 1) do |l|
        l.compare("a")
        over = Duel::TooMuchMemory.new("too much")
        l.instance_variable_get(:@watch).define_singleton_method(:over) { over }

        assert_same over, assert_raises(Duel::TooMuchMemory) { l.compare("b") }
      end
    end
  end

  # What's raised is what failed, though a worker can't let go either, and
  # every worker is asked to.
  def test_tearing_down
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.fail("base-1", "teardown", "a")
      lane(processes: 1) do |l|
        tearing = ->(&block) { l.send(:tearing_down, l.send(:firsts).values, "a", &block) }
        error = Duel::TimeUp.new("oops")

        assert_same error, assert_raises(Duel::TimeUp) { tearing.call { raise error } }
        assert_equal %w[base-1 head-1 rt03-1], workers.requests("teardown").map(&:first)
        assert_match(/\Abase-1/, assert_raises(Duel::Failed) { tearing.call { nil } }.message, "its own, where nothing else did")
        workers.fail("base-1", "teardown", "a", error: nil)

        assert_equal :done, tearing.call { :done }
      end
    end
  end

  # Each of CRuby's JITs is asked what it did, in a new worker that
  # counts it, whatever else RUBYOPT has.
  def test_asking_the_jits
    with_fake_workers do |workers|
      workers.per_iteration["candidate"] = 200_000
      workers.benchmark("a")
      workers.jit = {"baseline" => "yjit", "runtime 3" => "zjit"}
      workers.counters["baseline"] = [{"x" => 1}, {"x" => 5}]
      lane(processes: 1) do |l|
        l.instance_variable_get(:@sides).fetch("runtime 3").env = {"RUBYOPT" => "-W0"}
        result = l.compare("a")

        assert_equal ["baseline", "runtime 3"], result.jit_stats.keys
        assert_equal [{"x" => 1}, {"x" => 5}, 1, nil], result.jit_stats.fetch("baseline").to_a
        runs = 2_000_000_000.fdiv(result.n * 200_000).ceil

        assert_equal %w[base-4 rt03-4].map { |label| [label, "a", {n: result.n, runs:}] }, workers.requests("jit")
        assert_equal %w[setup jit stop], workers.log.filter_map { |label, op| op if label == "rt03-4" }
        assert_equal [[[ENV["RUBYOPT"], "--yjit-stats=quiet"].compact.join(" "), nil], ["-W0 --zjit-stats=quiet", nil]],
          workers.made.last(2).map { |*, options| [options.fetch(:env).fetch("RUBYOPT"), options.fetch(:gc)] }
      end
    end
  end

  # Failing fails nothing, and there's nothing to ask of one left, or of a
  # process benchmark.
  def test_jits_that_cant_be_asked
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.benchmark("process", process: {"command" => "x", "runs" => nil}) { |*| {"timed" => {"cpu" => 100_000_000}} }
      workers.jit = "yjit"
      workers.fail("head-4", "jit", "a", error: Duel::Failed.new("head-4: oops"))
      lane(processes: 1) do |l|
        assert_empty l.compare("process").jit_stats
        result = l.compare("a")

        assert_equal [nil, "head-4: oops", nil], result.jit_stats.each_value.map(&:error)
        assert_equal [{}, {}, 0, "head-4: oops"], result.jit_stats.fetch("candidate").to_a
        assert_nil result.error
        l.define_singleton_method(:too_much) { |worker| raise Duel::TooMuchMemory, "#{worker.label} is too big" }
        made = l.method(:spawn)
        l.define_singleton_method(:spawn) do |*args, **options|
          made.call(*args, **options).tap { |worker| worker.define_singleton_method(:request) { |*a, **o, &look| super(*a, **o).tap { look&.call } } }
        end

        assert_equal ["base-4 is too big", "head-4: oops", "rt03-4 is too big"], l.compare("a").jit_stats.each_value.map(&:error)
        l.define_singleton_method(:judge) { |*args| super(*args).tap { @deadline = 0 } }

        assert_equal ["the run reached its time limit"], l.compare("a").jit_stats.each_value.map(&:error).uniq
      end
    end
  end

  # With --cold, each runtime in turn warms the benchmark up in three new
  # workers, from its first iteration on, until it's steady.
  def test_warming_up
    with_fake_workers do |workers|
      workers.per_iteration["candidate"] = 50_000
      workers.benchmark("a")
      workers.laps.update("baseline" => [[4] * 300], "candidate" => [[9] * 5, [1] * 300])
      lane(processes: 1, cold: true) do |l|
        result = l.compare("a")

        assert_equal [SIDES, [3]], [result.warm_ups.keys, result.warm_ups.each_value.map(&:size).uniq]
        one = result.warm_ups.fetch("candidate").first

        assert_equal [([9] * 5) + ([1] * 300 * 4), true], one.to_a, "three windows no faster than one that was"
        assert_empty result.cold_errors
        # (The fake clock's last window is past its time.)
        laps = workers.requests("laps")

        assert_equal [["a", {n: result.n, seconds: Duel::Lane::STEADY}]], laps.map { |_, *asked| asked }.uniq
        assert_equal %w[base-4 head-4 rt03-4] * 3, laps.map(&:first).chunk_while { |a, b| a == b }.map(&:first)
        assert_equal [{trial: false}], workers.log.filter_map { |label, op, _, args| args if label.end_with?("-4") && op == "setup" }.uniq
        assert_equal [nil], workers.made.last(9).map { |*, options| options.fetch(:gc) }.uniq
        assert_equal 9, workers.log.count { |label, op| label.end_with?("-4") && op == "stop" }
        assert_equal [0.0, true, nil, true, nil], result.warm_up("runtime 3").to_a, "its laps say it isn't"
        warm = result.warm_up("candidate")

        assert_equal [true, true, one.seconds, one.ahead_of(result.warm_ups.fetch("baseline").first)], [warm.steady, warm.faster, warm.seconds, warm.ahead]
      end
    end
  end

  # It isn't steady once its time is up: CRuby's JITs' at least, or the
  # runtimes' own.
  def test_never_warm
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.laps.default = nil
      workers.laps["baseline"] = Array.new(200) { |i| [1000 - (i * 4)] }
      windows = lambda do |warm|
        lane(sides: SIDES.first(2), processes: 1, warm: 0.0, cold: true) do |l|
          l.instance_variable_set(:@warm, warm)
          each = l.compare("a").warm_ups.fetch("baseline")

          assert_equal [false], each.map(&:steady).uniq
          each.first.laps.size
        end
      end

      # (The clock ticks a second a look.)
      assert_equal [11, 11, 21], [0.0, 10.0, 20.0].map(&windows)
    end
  end

  # One that fails at it has none, and the rest theirs.
  def test_a_warm_up_that_fails
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.fail("head-4", "laps", "a", error: Duel::Failed.new("head-4: oops"))
      lane(processes: 1, cold: true) do |l|
        result = l.compare("a")

        assert_equal({"candidate" => "head-4: oops"}, result.cold_errors)
        assert_nil result.warm_up("candidate")
        assert_equal 3, result.warm_ups.fetch("runtime 3").size
        assert_equal 1, workers.requests("laps").count { |label, *| label == "head-4" }, "not tried again"
      end
      lane(processes: 1, cold: true) do |l|
        l.define_singleton_method(:judge) { |*args| super(*args).tap { @deadline = 0 } }
        result = l.compare("a")

        assert_equal [SIDES, ["the run reached its time limit"]], [result.cold_errors.keys, result.cold_errors.values.uniq]
        assert_nil result.warm_up("baseline")
      end
    end
  end

  # Nor is there a first to be ahead of, where the benchmark fails on it.
  def test_a_warm_up_without_the_first
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.fail("base-1", "sample", "a")
      lane(processes: 1, cold: true) do |l|
        result = l.compare("a")

        assert_equal SIDES.drop(1), result.warm_ups.keys
        assert_equal [0.0, true, nil, false, nil], result.warm_up("candidate").to_a
      end
    end
  end

  # Nor one that takes too much memory.
  def test_a_warm_up_past_the_memory_limit
    with_fake_workers do |workers|
      workers.benchmark("a")
      lane(processes: 1, cold: true, memory_limit: 1.0) do |l|
        l.define_singleton_method(:too_much) { |worker| raise Duel::TooMuchMemory, "#{worker.label} is too big" }
        made = l.method(:spawn)
        l.define_singleton_method(:spawn) do |*args, **options|
          made.call(*args, **options).tap { |worker| worker.define_singleton_method(:request) { |*a, **o, &look| super(*a, **o).tap { look&.call } } }
        end

        assert_equal ["base-4 is too big", "head-4 is too big", "rt03-4 is too big"], l.compare("a").cold_errors.values
      end
    end
  end

  # It's not asked for, or there's nothing to warm up, or to compare.
  def test_no_warm_up
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.benchmark("counted", judge: %w[counted])
      workers.benchmark("process", process: {"command" => "x", "runs" => nil}) { |*| {"timed" => {"cpu" => 100_000_000}} }
      cold = ->(name, **set) { lane(processes: 1, **set) { |l| l.compare(name).then { |result| [result.warm_ups, result.warm_up("baseline")] } } }

      assert_equal [[{}, nil]] * 3, [cold.call("a"), cold.call("counted", cold: true), cold.call("process", cold: true)]
      workers.fail("head-1", "sample", "a")

      assert_equal [{}, nil], cold.call("a", cold: true, sides: SIDES.first(2))
      assert_empty workers.requests("laps")
    end
  end

  # CPU time alone is judged: the rest can't be compared between Rubies.
  def test_what_it_judges
    judging = Duel::RuntimeLane::JUDGING
    cpu = {"name" => "cpu"}

    assert_same false, judging.new_on_baseline?(nil), "they run the same code"
    assert_same false, judging.counts?
    assert_equal [cpu], judging.metrics(nil, [{"name" => "allocations"}, cpu, {"name" => "other"}])
  end

  def test_a_result
    result = Duel::RuntimeResult.new("a")
    result.n = 5
    result.seconds = 2.5
    cpu = {"median" => 2.0}
    result.pairs[["candidate", "runtime 3"]] = cpu
    result.failures["baseline"] = Duel::RuntimeResult::Failure.new("gap", true)
    pair = result.pair("candidate", "runtime 3")

    assert_equal ["a", 5, 2.5, nil, nil, {"cpu" => cpu}, {}], [pair.name, pair.n, pair.seconds, pair.error, pair.unable, pair.timed, pair.processes]
    said = ->(base, side) { result.pair(base, side).then { |each| [each.error, each.unable, each.timed] } }

    assert_equal ["gap", "baseline", {}], said.call("baseline", "candidate")
    result.failures["candidate"] = Duel::RuntimeResult::Failure.new("slow", false)

    assert_equal ["slow", nil, {}], said.call("baseline", "candidate")
    assert_equal ["gap", "candidate", {}], said.call("runtime 3", "baseline")
    assert_equal "gap", result.error
    broken = Duel::RuntimeResult.new("b", broken: "every")

    assert_equal %w[every every every], [broken.error, broken.broken, broken.pair("baseline", "candidate").error]
    assert_nil Duel::RuntimeResult.new("c").error
  end

  def test_the_sides_names
    sides = Array.new(12) { |i| Duel::Side.new(Duel::Side.name_of(i), tmpdir) }

    assert_equal ["baseline", "candidate", "runtime 3", "runtime 12"], sides.map(&:name).values_at(0, 1, 2, 11)
    assert_equal %w[base head rt03 rt12], sides.map(&:label).values_at(0, 1, 2, 11)
  end
end
