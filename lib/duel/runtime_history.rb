# frozen_string_literal: true

require "fileutils"
require "json"
require_relative "runtime_comparison"

module Duel
  # The JSON reports that `duel runtimes --history DIR` keeps in +DIR+, a
  # file for each run, and how each benchmark's ratio to the first runtime
  # has changed over them. A ratio to a build that stays the same can be
  # compared with one from another day, on another machine, where a time
  # can't. So only runs whose first runtime is this one's count.
  # @api private
  class RuntimeHistory
    # How many earlier runs a table shows.
    SHOWN = 4

    # What the first runtime of two runs has to have in common.
    SAME = %w[name jit ruby].freeze

    # The counters of a JIT that aren't kept: hundreds for each benchmark.
    COUNTERS = %w[stats once_warm].freeze

    # What a measure says next to the last one where their intervals aren't
    # apart.
    UNCLEAR = "no clear change"

    def initialize(dir)
      @dir = dir
      FileUtils.mkdir_p(dir)
      @kept = Dir.children(dir).grep(/\.json\z/).sort.map { |name| read(File.join(dir, name)) }.select { |report| report["kind"] == "runtimes" && report["baseline"] }
    rescue SystemCallError => e
      raise Error, "--history #{dir}: #{e}"
    end

    # Writes +report+ (RuntimeReport#to_h) there, named for when it ran.
    def keep(report)
      jits = report.fetch("jit_stats").map do |each|
        each.merge("runtimes" => each.fetch("runtimes").transform_values { |stats| stats.except(*COUNTERS) })
      end
      File.write(File.join(@dir, "#{report.fetch("at").delete(":")}.json"), "#{JSON.generate(report.merge("jit_stats" => jits))}\n")
    end

    # The table of how +report+'s ratios compare with those of the last few
    # runs: its head, a row for each benchmark on each runtime, and one for
    # each runtime's geometric mean, or nil without an earlier run.
    def table(report)
      earlier = comparable(report).last(SHOWN)
      return if earlier.empty?

      head = ["benchmark", "runtime", *RuntimeHistory.dates(earlier.map { |each| each.fetch("at") }), "now", "since the last"]
      before = earlier.map { |each| RuntimeHistory.measures(each) }
      rows, means = RuntimeHistory.measures(report).partition { |(name, _), _| name.instance_of?(String) }.map do |measures|
        measures.map { |(name, runtime), now| [name.instance_of?(String) ? name : "geometric mean", runtime, *cells(before.map { |each| each[[name, runtime]] }, now)] }
      end #: [Array[Array[String]], Array[Array[String]]]
      [head, rows.group_by(&:first).values.flatten(1), means]
    end

    # What's to be said of them besides: which build each runtime was, the
    # last time, where it was another, or that there was no last time.
    def notes(report)
      last = comparable(report).last or
        return ["kept in #{@dir}, which has no earlier run with the same #{report.fetch("baseline").fetch("name")} to compare with"]

      date, = RuntimeHistory.dates([last.fetch("at")])
      rubies = last.fetch("runtimes").to_h { |runtime| runtime.fetch_values("name", "ruby") }
      report.fetch("runtimes").filter_map do |runtime|
        name, ruby = runtime.fetch_values("name", "ruby")
        was = rubies.fetch(name, ruby)
        "#{name} was #{was} on #{date}" unless was == ruby
      end
    end

    # The dates of the times +at+ (as in a report), with the time of day
    # where two are of one date.
    def self.dates(at)
      dates = at.map { |time| time.partition("T").first }
      (dates.uniq.size == dates.size) ? dates : at.map { |time| time.sub("T", " ").sub(/:\d+Z/, "") }
    end

    # What +report+ measured of each runtime next to the first, as
    # {[benchmark, runtime] => {"ratio", "interval"}}. A geometric mean is
    # under the names of the benchmarks that it's of, as it's only to be
    # compared with one of the same.
    def self.measures(report)
      timed = report.fetch("runtimes").to_h do |runtime|
        [runtime.fetch("name"), runtime.fetch("benchmarks").to_h { |benchmark| benchmark.fetch_values("name", "cpu") }.compact]
      end
      common = timed.each_value.map(&:keys).reject(&:empty?).reduce(:&).to_a.sort
      measures = {} #: Hash[[String | Array[String], String], report]
      report.fetch("runtimes").each do |runtime|
        name, mean, interval = runtime.fetch_values("name", "geometric_mean", "geometric_mean_interval")
        timed.fetch(name).each { |benchmark, cpu| measures[[benchmark, name]] = cpu }
        measures[[common, name]] = {"ratio" => mean, "interval" => interval} if mean
      end
      measures
    end

    def self.speed(measure) = RuntimeComparison.speed(measure.fetch("ratio"))

    # How +now+ compares with +last+, a measure before it (or nil): by how
    # much it's slower or faster, where their intervals are apart.
    def self.change(last, now)
      return "new" unless last

      low, high = now.fetch("interval")
      last_low, last_high = last.fetch("interval")
      apart = low && last_low && (low > last_high || high < last_low)
      apart ? RuntimeComparison.speed(now.fetch("ratio") / last.fetch("ratio")) : UNCLEAR
    end

    private

    # A row's cells: the measures before it (+past+, each nil where there
    # was none), +now+'s, and how that compares with the last of them.
    def cells(past, now)
      [*past.map { |each| each ? RuntimeHistory.speed(each) : "" }, RuntimeHistory.speed(now), RuntimeHistory.change(past.compact.last, now)]
    end

    # The runs kept whose first runtime is that of +report+, oldest first.
    def comparable(report)
      first = report.fetch("baseline").slice(*SAME)
      @kept.select { |each| each.fetch("baseline").slice(*SAME) == first }
    end

    def read(path)
      JSON.parse(File.read(path))
    rescue JSON::ParserError
      raise Error, "--history: #{path} isn't JSON"
    end
  end
end
