# frozen_string_literal: true

require_relative "report"
require_relative "runtime_run"

module Duel
  # The report of `duel runtimes`: how many times slower or faster each
  # runtime is than the first, and than each other, at every benchmark, as
  # text (the terminal's last lines), Markdown and JSON (documented in
  # docs/json.md).
  # @api private
  class RuntimeReport
    # A run that didn't compare: +status+ ("nothing_to_compare", or
    # "error"), its +exit+ status, and +message+, what it said.
    def self.note(status, exit, message, settings)
      none = [] #: Array[JSONReport::value]
      failed = {} #: Hash[String, String]
      Report.head(status, exit, settings, message:, kind: "runtimes").merge("root" => nil, "baseline" => nil, "runtimes" => none, "pairs" => none,
        "not_compared" => failed)
    end

    # +run+ is a RuntimeRun that ran, and +exit+ its status.
    def initialize(run, exit:)
      @run = run
      @exit = exit
      @timed = run.timed_everywhere
    end

    # A table, a column for each comparison, where there's more than one
    # (one's own lines say it all).
    def text
      head, rows, mean = table
      rows = [head, *rows, mean]
      widths = rows.transpose.map { |column| column.map(&:size).max }
      "\nCPU time, next to #{@run.first.name}'s:\n" +
        rows.map { |row| "  #{row.zip(widths).map { |cell, width| cell.ljust(width) }.join("  ").rstrip}\n" }.join
    end

    def markdown
      failed = @run.results.count { |result| result.broken || result.failures.each_value.any? { |failure| !failure.unable } }
      mark = @exit.zero? ? Report::PASSED_MARK : Report::FAILED_MARK
      others = @run.with_first.map { |comparison| comparison.candidate.name }
      heading = failed.zero? ? "#{others.join(", ")} compared with #{@run.first.name}" : "#{Runner.count(failed, "benchmark")} failed"
      head, rows, mean = table
      cells = [head, head.map { "---" }, *rows.map { |row| [Report.code(Report.cell(row.fetch(0)))] + row.drop(1) }, mean]
      ["### #{mark} Duel: #{Report.escape(heading)}", "CPU time, next to #{Report.code(@run.first.name)}'s:",
        cells.map { |row| "| #{row.join(" | ")} |" }.join("\n"),
        (@run.described.map { |name, ruby| "- #{Report.code(name)}: #{Report.code(ruby)}" } + notes.map { |note| "- #{Report.escape(note)}" }).join("\n")].join("\n\n") + "\n"
    end

    def to_h
      Report.head(@exit.zero? ? "passed" : "failed", @exit, @run.settings, kind: "runtimes").merge(
        "root" => @run.root,
        "baseline" => runtime("baseline"),
        "runtimes" => @run.with_first.map do |comparison|
          runtime(comparison.side).merge("seconds" => @run.seconds, **compared(comparison), "not_defined" => comparison.undefined, "not_loaded" => comparison.unloaded,
            "gems_left_out" => @run.gems_left_out.slice(@run.first.name, comparison.candidate.name), "cut_short" => @run.cut_short)
        end,
        "pairs" => @run.others.map { |comparison| {"baseline" => comparison.baseline.name, "name" => comparison.candidate.name, **compared(comparison)} },
        "not_compared" => @run.left_out
      )
    end

    private

    # A runtime, by its side.
    def runtime(side)
      runtime = @run.runtimes.fetch(side)
      {"name" => runtime.name, "jit" => runtime.jit&.name, "ruby" => @run.rubies.fetch(side)}
    end

    # What +comparison+ found.
    def compared(comparison)
      mean = comparison.mean(@timed)
      compared, of = comparison.coverage
      {"geometric_mean" => mean&.ratio, "geometric_mean_interval" => mean&.interval, "compared" => compared, "of" => of,
       "benchmarks" => comparison.results.map { |result| benchmark(result, comparison) }}
    end

    # What the runtimes left out, and their errors, a line each.
    def notes
      @run.gems_left_out.filter_map { |runtime, gems| "#{runtime} runs without the bundle's gems that aren't all Ruby: #{gems.join(", ")}" unless gems.empty? } +
        @run.unloaded.flat_map { |runtime, files| files.map { |file, why| "#{file}, which can't load on #{runtime}: #{why}" } } +
        @run.undefined.flat_map { |runtime, missing| missing.map { |benchmark| "#{benchmark}, which isn't defined on #{runtime}" } } +
        @run.failed.map { |name, runtime, error, _| "#{name}#{", on #{runtime}" if runtime}: #{RuntimeComparison.why(error)}" } +
        [@run.cut_short_note].compact + @run.left_out.map { |name, why| "#{name} wasn't compared: #{why.partition("\n").first}" }
    end

    # The table's head (the runtimes next to the first, and any others'
    # pairs that are shown), a row for each benchmark (its verdict on
    # each), and their geometric means.
    def table
      every = @run.benchmarks.keys.grep(@run.settings.filter)
      results = @run.results.to_h { |result| [result.name, result] }
      heads = @run.shown.map { |comparison| (comparison.base == "baseline") ? comparison.candidate.name : "#{comparison.candidate.name} next to #{comparison.baseline.name}" }
      rows = every.map { |name| [name, *@run.shown.map { |comparison| cell(comparison, results[name]) }] }
      of = " (#{@timed.size} of #{every.size})" unless @timed.size == every.size
      means = @run.shown.map { |comparison| comparison.mean(@timed)&.then { |mean| RuntimeComparison.overall(mean) } || "not timed" }
      [["benchmark", *heads], rows, ["geometric mean#{of}", *means]]
    end

    # +result+'s verdict in +comparison+'s column.
    def cell(comparison, result)
      return "not compared" unless result && comparison.results.map(&:name).include?(result.name)

      RuntimeComparison.verdict(comparison.of(result))
    end

    def benchmark(result, comparison)
      timed = result.timed["cpu"]
      # (Read only where it's timed, so measured, with an n.)
      n = result.n #: Integer
      cpu = timed && {"ratio" => timed.fetch("median"), "interval" => timed.fetch("interval"), "verdict" => timed.fetch("verdict"),
                      "baseline" => timed.fetch("baseline").fdiv(n), "runtime" => timed.fetch("candidate").fdiv(n), "unit" => timed.fetch("unit")}
      {"name" => result.name, "cpu" => cpu, "iterations" => result.n, "seconds" => result.seconds, "error" => result.error,
       "cant_run_on" => comparison.unable(result)&.name}
    end
  end
end
