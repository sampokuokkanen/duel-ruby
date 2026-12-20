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
      Report.head(status, exit, settings, message:, kind: "runtimes").merge("root" => nil, "at" => nil, "commit" => nil, "baseline" => nil, "runtimes" => none, "pairs" => none,
        "memory" => none, "jit_stats" => none, "warm_up" => none, "not_compared" => failed)
    end

    # +seconds+, to read: in milliseconds where it's less than one.
    def self.time(seconds)
      return "at once" if seconds.zero?

      (seconds < 1) ? format("%.1fms", seconds * 1000) : format("%.1fs", seconds)
    end

    # +run+ is a RuntimeRun that ran, +exit+ its status, +at+ when (a
    # Time), +commit+ what the tree is on, if Git says, and +history+ the
    # RuntimeHistory to compare it with, if any.
    def initialize(run, exit:, at:, commit: nil, history: nil)
      @run = run
      @exit = exit
      @at = at
      @commit = commit
      @history = history
      @timed = run.timed_everywhere
    end

    # What the memory's table is of.
    MEMORY = "Memory, once each has done the same work:"

    # And that of what the JITs say.
    JITS = "What each JIT compiled, and how its code ran once warm:"

    # And the warm-up's.
    COLD = "Warm-up, in new processes:"

    # And that of earlier runs.
    def trend = "Over time, next to #{@run.first.name}'s CPU time:"

    # The tables: of CPU time, a column for each comparison, where there's
    # more than one (one's own lines say it all), and of memory, of what
    # JITs did and of warming up, where those were measured, and of earlier runs.
    def text
      head, rows, mean = table
      time = aligned("CPU time, next to #{@run.first.name}'s:", [head, *rows, mean]) if @run.runtimes.size > 2
      memory = aligned(MEMORY, weights) if weighed.any?
      cold = aligned(COLD, warm_ups) if warmed.any?
      jits = aligned(JITS, jit_rows) if asked.any?
      [time, memory, jits, cold, history].join
    end

    def markdown
      failed = @run.results.count { |result| result.broken || result.failures.each_value.any? { |failure| !failure.unable } }
      mark = @exit.zero? ? Report::PASSED_MARK : Report::FAILED_MARK
      others = @run.with_first.map { |comparison| comparison.candidate.name }
      heading = failed.zero? ? "#{others.join(", ")} compared with #{@run.first.name}" : "#{Runner.count(failed, "benchmark")} failed"
      head, rows, mean = table
      ["### #{mark} Duel: #{Report.escape(heading)}", "CPU time, next to #{Report.code(@run.first.name)}'s:",
        piped(head, rows, mean), *([MEMORY, piped(weights.first, weights.drop(1))] if weighed.any?),
        *([JITS, piped(jit_rows.first, jit_rows.drop(1))] if asked.any?),
        *([COLD, piped(warm_ups.first, warm_ups.drop(1))] if warmed.any?), *since_table,
        (@run.described.map { |name, ruby| "- #{Report.code(name)}: #{Report.code(ruby)}" } + (notes + since).map { |note| "- #{Report.escape(note)}" }).join("\n")].join("\n\n") + "\n"
    end

    def to_h
      Report.head(@exit.zero? ? "passed" : "failed", @exit, @run.settings, kind: "runtimes").merge(
        "root" => @run.root,
        "at" => @at.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "commit" => @commit,
        "baseline" => runtime("baseline"),
        "runtimes" => @run.with_first.map do |comparison|
          runtime(comparison.side).merge("seconds" => @run.seconds, **compared(comparison), "not_defined" => comparison.undefined, "not_loaded" => comparison.unloaded,
            "gems_left_out" => @run.gems_left_out.slice(@run.first.name, comparison.candidate.name), "cut_short" => @run.cut_short)
        end,
        "pairs" => @run.others.map { |comparison| {"baseline" => comparison.baseline.name, "name" => comparison.candidate.name, **compared(comparison)} },
        "memory" => weighed.map { |result| {"name" => result.name, "runtimes" => result.footprints.to_h { |side, footprint| [@run.runtimes.fetch(side).name, weight(footprint)] }} },
        "jit_stats" => asked.map { |result| {"name" => result.name, "runtimes" => result.jit_stats.to_h { |side, stats| [@run.runtimes.fetch(side).name, jit_stats(stats)] }} },
        "warm_up" => warmed.map { |result| {"name" => result.name, "runtimes" => result.warm_ups.to_h { |side, _| [@run.runtimes.fetch(side).name, warm_up(result, side)] }} },
        "not_compared" => @run.left_out
      )
    end

    private

    # The table of earlier runs (see RuntimeHistory#table), or nil.
    def past = @past ||= @history&.table(to_h)

    # What there's to say of them (see RuntimeHistory#notes).
    def since = @history&.notes(to_h).to_a

    # The table in Markdown, under what it's called, or nothing.
    def since_table = past&.then { |head, rows, means| [trend, piped(head, rows, *means)] }

    # All of that as text, or nil without a history.
    def history
      head, rows, means = past
      said = since.join("\n")
      table = aligned(trend, [head, *rows, *means]) if head
      "#{table}#{"\n" unless table || said.empty?}#{said}"
    end

    # +rows+, of a table called +title+, in columns, as text.
    def aligned(title, rows)
      widths = rows.transpose.map { |column| column.map(&:size).max }
      "\n#{title}\n" + rows.map { |row| "  #{row.zip(widths).map { |cell, width| cell.ljust(width) }.join("  ").rstrip}\n" }.join
    end

    # A table in Markdown, whose +rows+ each start with a benchmark's name,
    # and whose +last+ ones don't.
    def piped(head, rows, *last)
      [head, head.map { "---" }, *rows.map { |row| [Report.code(Report.cell(row.fetch(0)))] + row.drop(1) }, *last].map { |row| "| #{row.join(" | ")} |" }.join("\n")
    end

    # The results of the benchmarks whose memory was measured.
    def weighed = @run.results.select { |result| result.footprints.any? }

    # The memory's table: its head, a column for each runtime, and a row for
    # each benchmark.
    def weights
      [["benchmark", *@run.runtimes.each_value.map(&:name)],
        *weighed.map { |result| [result.name, *@run.runtimes.each_key.map { |side| weight_cell(result.footprints[side]) }] }]
    end

    # What +footprint+ says: the memory, and how much of it is for the JIT's
    # code.
    def weight_cell(footprint)
      resident = footprint&.resident or return "not measured"
      code = footprint.code
      "#{Runner.mb(resident)}#{" (#{code >> 10}KB for code)" if code}"
    end

    def weight(footprint) = {"resident" => footprint.resident, "jit_code" => footprint.code, "unit" => "B", "error" => footprint.error}

    # The results of the benchmarks that a JIT was asked about.
    def asked = @run.results.select { |result| result.jit_stats.any? }

    # The table of what the JITs say: its head, and a row for each benchmark
    # on each runtime with one.
    def jit_rows
      rows = asked.flat_map { |result| result.jit_stats.map { |side, stats| [result.name, @run.runtimes.fetch(side).name, *jit_cells(stats)] } }
      [["benchmark", "runtime", "compiled", "ran compiled", "side exits an iteration", "calls not specialized"], *rows]
    end

    # What +stats+, a JITStats, says. (A cell is empty where the JIT
    # doesn't count that.)
    def jit_cells(stats)
      return ["not measured", "", "", ""] if stats.error

      took = stats.compile_seconds&.then { |seconds| " in #{RuntimeReport.time(seconds)}" if seconds.positive? }
      ["#{stats.compiled}#{took}", percent(stats.ran_compiled), exits_cell(stats), percent(stats.unspecialized)]
    end

    def percent(share) = share ? format("%.1f%%", share * 100) : ""

    # How many, and what most were for: of one in a hundred iterations or
    # fewer, none.
    def exits_cell(stats)
      exits = stats.side_exits or return ""
      few = format("%.2f", exits)
      (few == "0.00") ? "none" : [few, stats.exit_reason&.then { |reason| "(#{reason})" }].compact.join(" ")
    end

    def jit_stats(stats)
      {"compiled" => stats.compiled, "compile_seconds" => stats.compile_seconds, "ran_compiled" => stats.ran_compiled, "side_exits" => stats.side_exits,
       "exit_reason" => stats.exit_reason, "calls_not_specialized" => stats.unspecialized, "iterations" => stats.iterations, "once_warm" => stats.gained,
       "stats" => stats.after, "error" => stats.error}
    end

    # The results of the benchmarks whose warm-ups were measured.
    def warmed = @run.results.select { |result| result.warm_ups.any? }

    # The warm-ups' table: its head, and a row for each benchmark on each
    # runtime.
    def warm_ups
      first = @run.first.name
      rows = warmed.flat_map do |result|
        @run.runtimes.map { |side, runtime| [result.name, runtime.name, *warm_up_cells(result.warm_up(side), side)] }
      end
      [["benchmark", "runtime", "steady after", "until then", "ahead of #{first} after"], *rows]
    end

    # What +summary+, the warm-up of +side+'s, says.
    def warm_up_cells(summary, side)
      return ["not measured", "", ""] unless summary

      slowdown = summary.slowdown
      [summary.steady ? RuntimeReport.time(summary.seconds) : "not in #{RuntimeReport.time(summary.seconds)}",
        slowdown ? RuntimeComparison.speed(slowdown) : "", (side == "baseline") ? "" : ahead_cell(summary)]
    end

    def ahead_cell(summary)
      return "not faster" unless summary.faster

      summary.ahead&.then { |ahead| RuntimeReport.time(ahead) } || "too close to call"
    end

    def warm_up(result, side)
      summary = result.warm_up(side)
      {"steady" => summary&.steady, "seconds" => summary&.seconds, "slowdown" => summary&.slowdown, "ahead_after" => summary&.ahead, "error" => result.cold_errors[side]}
    end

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
        @run.untold.map { |what, name, runtime, error| "the #{what} of #{name}, on #{runtime}, wasn't measured: #{RuntimeComparison.why(error)}" } +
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
