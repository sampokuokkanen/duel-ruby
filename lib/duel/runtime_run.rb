# frozen_string_literal: true

require_relative "geometric_mean"
require_relative "message"
require_relative "runner"
require_relative "runtime_comparison"
require_relative "runtime_lane"

module Duel
  # Measures every benchmark on two or more runtimes (see Runtime), on the
  # same code. Two Rubies differ in what they count (objects,
  # instructions), and in how fast they are, so it compares CPU time alone,
  # and says how many times slower or faster each is than another: every
  # pair of them, from the same samples (see RuntimeLane). Nothing it
  # measures is a regression: it fails only where a benchmark does. It's
  # `duel runtimes`.
  # @api private
  class RuntimeRun < Runner
    # The most runtimes of which every pair is printed, and in the Markdown
    # report: with more, each next to the first is.
    EVERY_PAIR = 3

    # Why each runtime that couldn't be compared couldn't, by its name.
    attr_reader :left_out

    def initialize(config, settings, runtimes, out:)
      super(config, settings, settings.candidate_dir || config.root, out:)
      @runtimes = runtimes.each_with_index.to_h { |runtime, i| [Side.name_of(i), runtime] }
      @left_out = {}
    end

    # The runtimes compared, by the name of their side, the first first.
    # Set by #run: those that started.
    def runtimes = @runtimes.slice(*@sides.keys)

    def first = @runtimes.fetch("baseline")

    # Each runtime compared, by name, with its Ruby (see
    # Runtime#described).
    def described = runtimes.to_h { |side, runtime| [runtime.name, runtime.described(rubies.fetch(side))] }

    # The tree whose code they run.
    def root = File.expand_path(@base_root)

    # The benchmarks, of those to measure (see Settings#pick), that each runtime doesn't
    # define, and another does, by the runtime's name.
    def undefined
      every = settings.pick(benchmarks.keys)
      named { |side| every - defines(side) }
    end

    # The names of the benchmarks, of those to measure, that the
    # runtime of +side+ defines. Set by #run.
    def defines(side) = settings.pick(@defines.fetch(side))

    # The files of benchmarks that couldn't be loaded, with why, by the
    # runtime they couldn't be on.
    def unloaded = named { |side| broken.fetch(side) }

    # The bundle's gems that each runtime goes without (see Runtime#gems),
    # by its name.
    def gems_left_out = runtimes.each_value.to_h { |runtime| [runtime.name, runtime.gems(config.root).last] }

    # What it measured: a RuntimeResult for each benchmark that more than
    # one runtime defines. Set by #run.
    attr_reader :results

    # A comparison of each pair of the runtimes: the first with each other,
    # then the second with each after it, and so on.
    def comparisons
      sides = runtimes.keys
      sides.each_with_index.flat_map { |base, i| sides.drop(i + 1).map { |side| RuntimeComparison.new(self, base, side) } }
    end

    # Those that are printed (see EVERY_PAIR).
    def shown = (runtimes.size > EVERY_PAIR) ? with_first : comparisons

    # Each other runtime next to the first.
    def with_first = comparisons.first(runtimes.size - 1)

    # Each pair without the first.
    def others = comparisons.drop(runtimes.size - 1)

    # The benchmarks timed on every runtime: means of different benchmarks
    # couldn't be compared. But one that timed none has no mean, so it
    # takes none from the others.
    def timed_everywhere = with_first.map(&:timed).reject(&:empty?).reduce(:&) || []

    # Each failure of a benchmark: its name, the name of the runtime it
    # failed on (or nil, where that can't be told), the error, and whether
    # that's the runtime's gap (see RuntimeResult::Failure).
    def failed
      results.flat_map do |result|
        each = result.failures.map { |side, failure| [result.name, runtimes.fetch(side).name, failure.message, failure.unable] } #: Array[failed]
        result.broken&.then { |broken| each << [result.name, failed_on(broken), broken, false] }
        each
      end
    end

    # What couldn't be measured besides a benchmark's speed: "memory",
    # "compiling" or "warm-up", the benchmark's name, the runtime's, and why.
    def untold
      results.flat_map do |result|
        unweighed = result.footprints.transform_values(&:error).compact #: Hash[String, String]
        unasked = result.jit_stats.transform_values(&:error).compact #: Hash[String, String]
        errors = {"memory" => unweighed, "compiling" => unasked, "warm-up" => result.cold_errors}
        errors.flat_map { |what, each| each.map { |side, error| [what, result.name, runtimes.fetch(side).name, error] } }
      end
    end

    # Whether each runtime was compared with the first (see
    # RuntimeComparison#passed?), and none was left out.
    def passed?(_results = nil) = left_out.empty? && with_first.all?(&:passed?)

    private

    # The name of the runtime that the +error+ of a benchmark broken on
    # every one says it failed on first, or nil where it says none (see
    # Runner#errored).
    def failed_on(error)
      label = error[/\A[\w:]+: (\w+)-\d/, 1]
      side, = @sides.find { |_, each| each.label == label }
      runtimes.fetch(side).name if side
    end

    def learn(lane)
      super
      @defines = lane.defines
    end

    def failed_result(name, error) = RuntimeResult.new(name, broken: error)

    # The runtimes' names, with what the block says of each one's side.
    def named = runtimes.to_h { |side, runtime| [runtime.name, yield(side)] }

    def lane_class = RuntimeLane

    def judging = RuntimeLane::JUDGING

    def sides = @runtimes.to_h { |name, runtime| [name, Side.new(name, root, nil, {PARTIAL => "1"}, nil, runtime)] }

    # Each runtime's side (see Runner#find_rubies), but those whose Ruby
    # doesn't start, which are left out. One whose Ruby isn't installed, or
    # doesn't have its JIT, is a mistake, which stops them all before any is
    # measured.
    def find_rubies
      @sides = sides
      @sides.each do |name, side|
        find_ruby(side)
      rescue Failed => e
        leave_out(name, e)
      end
    end

    # (A prepare block may raise anything. And the runtimes' names, JITs
    # and options make their environments differ: see Runtime.padding.)
    def prepare
      default_by_engine(find_rubies)
      @sides.each do |name, side|
        prepare_side(side)
      rescue StandardError, ScriptError => e
        leave_out(name, e)
      end
      each = @sides.values
      Runtime.padding(each.map(&:with_options)).each_with_index do |added, i|
        side = each.fetch(i)
        side.env = side.env.merge(added)
      end
      @sides
    end

    # Leaves out the runtime of +side+, as +error+ says why: it's told, and
    # the rest are compared. Without the first, or any other, there's
    # nothing to compare, so it fails as the first that couldn't be did.
    def leave_out(side, error)
      name = @runtimes.fetch(side).name
      # (What it says, after what it is, unless it's one of Duel's.)
      why = error.is_a?(Error) ? Message.text(error.message) : Message.why(error)
      left_out[name] = why
      @sides.delete(side)
      raise Error, why if side == "baseline"
      raise Error, left_out.each_value.first if @sides.size < 2

      out.puts "\nERROR #{name} wasn't compared: #{why}"
    end

    # Runs the block again without each runtime whose workers don't start.
    def leaving_out
      yield
    rescue RuntimeLane::CantStart => e
      leave_out(e.side, e.reason)
      retry
    end

    def fit = leaving_out { super }

    def measure_first = leaving_out { super }

    def load_benchmarks
      leaving_out { super }
      announce_missing
    end

    # What #run does, with every runtime prepared.
    def compare_all
      raise Error, "duel runtimes compares CPU time, which c.measure(\"cpu\", skip: true) leaves out" if config.skip?("cpu")

      super
    end

    # Those that more than one runtime defines. (A file that loads on none
    # is broken, whatever it runs on.)
    def measurable
      files = broken.each_value.map(&:keys).reduce(:&)
      unless files.empty?
        whys = broken.fetch(broken.keys.fetch(1))
        raise Error, "can't load on #{runtimes.each_value.map(&:name).join(" or ")}: #{files.map { |file| "#{file} (#{whys.fetch(file)})" }.join(", ")}"
      end

      super.select { |name| runtimes.each_key.count { |side| defines(side).include?(name) } > 1 }
    end

    def announce(names)
      *others, last = runtimes.each_value.drop(1).map(&:name)
      out.puts "Comparing #{Runner.count(names.size, "benchmark")}, #{settings.jobs} at a time, on #{others.join(", ")}#{" and " unless others.empty?}#{last} with #{first.name}, in #{root} " \
        "(a #{(settings.confidence * 100).round(1)}% interval, #{interval_over})"
      described.each { |name, ruby| out.puts "  #{name}: #{ruby}" }
      runtimes.each_value { |runtime| announce_gems(runtime) }
      announce_missing
    end

    # Says which benchmarks a runtime doesn't have, and why.
    def announce_missing
      unloaded.each { |runtime, files| files.each { |file, why| out.puts "  can't load on #{runtime}: #{file} (#{why})" } }
      undefined.each { |runtime, missing| missing.each { |name| out.puts "  not compared: #{name}, which isn't defined on #{runtime}" } }
    end

    # Nothing but to keep them: what `duel` does besides (across the board,
    # profiles, improvements) is about two versions of the code.
    def conclude(results, _names)
      @results = results #: Array[RuntimeResult]
    end

    # How +result+ did: of two runtimes, with its interval, and of more,
    # next to the first.
    def line(result)
      return format("  %-*s error", width, result.name) if result.broken

      verdicts = with_first.map { |comparison| verdict(comparison, result) }.join(", ")
      return format("  %-*s %s", width, result.name, verdicts) if result.pairs.empty?

      format("  %-*s %5.1fs n=%-6d %s", width, result.name, result.seconds, result.n, verdicts)
    end

    # What +result+ says of the runtime that +comparison+ compares with the
    # first: by its name, where it's one of several, or with its interval.
    def verdict(comparison, result)
      pair = comparison.of(result)
      said = RuntimeComparison.verdict(pair)
      return "#{comparison.candidate.name} #{said}" if runtimes.size > 2

      unable = comparison.unable(pair)
      return "can't run on #{unable.name}" if unable

      cpu = pair.timed["cpu"] or return said
      low, high = cpu.fetch("interval")
      format("cpu %.3f [%.3f, %.3f] %s", cpu.fetch("median"), low, high, said)
    end

    def report(_results, _seconds)
      out.puts
      failed.each do |name, runtime, error, unable|
        out.puts(unable ? "#{name} can't run on #{runtime}: #{RuntimeComparison.why(error)}" : "ERROR #{name}#{", on #{runtime}" if runtime}: #{error}")
      end
      untold.each { |what, name, runtime, error| out.puts "the #{what} of #{name} on #{runtime} wasn't measured: #{RuntimeComparison.why(error)}" }
      shown.each do |comparison|
        ran, of = comparison.coverage
        out.puts "Compared #{ran} of #{Runner.count(of, "benchmark")}#{" on #{comparison.candidate.name} with #{comparison.baseline.name}" if runtimes.size > 2}" if ran < of
      end
      cut_short_note&.then { |note| out.puts "TIME LIMIT: #{note}" }
      shown.each { |comparison| comparison.mean(timed_everywhere)&.then { |mean| out.puts overall(comparison, mean) } }
    end

    # What the geometric +mean+ says of +comparison+.
    def overall(comparison, mean)
      bounds = mean.interval&.then { |low, high| format(" [%.3f, %.3f]", low, high) }
      "#{comparison.candidate.name}, next to #{comparison.baseline.name}: #{RuntimeComparison.overall(mean)} (the geometric mean of its benchmarks: " \
        "#{format("%.3f", mean.ratio)}#{bounds})"
    end
  end
end
