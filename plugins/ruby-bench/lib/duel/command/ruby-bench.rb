# frozen_string_literal: true

require "duel/command/runtimes"
require "duel/ruby_bench/suite"
require "duel/ruby_bench/version"

module Duel
  # The commands of `duel` registered with Duel.command, which `duel
  # NAME` requires from duel/command/NAME.
  module Command
    # `duel ruby-bench`: `duel runtimes`, on the benchmarks of ruby-bench
    # that need no gems (see Duel::RubyBench::Suite), not the project's.
    # The runtimes are still those that the project's .duel.rb names, where
    # there's one.
    # @api private
    class RubyBench < Runtimes
      Duel.command("ruby-bench", self)

      # How many workers of each runtime run a benchmark, unless the options
      # or .duel.rb say: the fewest that a 99% interval is over. An iteration
      # of these takes a tenth of a second or more, and some take hundreds
      # of megabytes.
      PROCESSES = 5

      # What `duel ruby-bench --help` says first.
      USAGE = "Usage: duel ruby-bench [options] [RUNTIME...]\n\n" \
        "Compares each RUNTIME with the first on ruby-bench (#{Duel::RubyBench::Suite::URL}): those of its benchmarks\n" \
        "that need no gems. A RUNTIME is as for `duel runtimes`: one that .duel.rb names, or a Ruby's version or path,\n" \
        "with + and a JIT if it's to run with one. Its options are --micro, --revision and those of `duel runtimes`, but\n" \
        "--candidate, --file and -e.\n\n"

      private

      def settle(settings)
        raise OptionParser::InvalidOption, "--candidate (duel ruby-bench runs ruby-bench's code)" if settings.candidate_dir
        raise OptionParser::InvalidOption, "--file (duel ruby-bench brings its own benchmarks: --filter picks among them)" if settings.files
        raise OptionParser::InvalidOption, "-e (duel ruby-bench brings its own benchmarks: --filter picks among them)" if settings.code

        super
      end

      def left_out_variables = super + %w[DUEL_CANDIDATE]

      def usage = USAGE

      def parser(settings)
        super.tap do |o|
          o.on("--micro", "Run the suite's microbenchmarks too") { @micro = true }
          o.on("--revision REF", "The commit, branch or tag of ruby-bench to run (#{Duel::RubyBench::Suite::REVISION[0, 7]} by default)") { |v| @revision = v }
        end
      end

      # Runs as `duel runtimes` does, in the suite's copy.
      def perform(config, settings)
        @project = config
        suite = Duel::RubyBench::Suite.new(File.join(config.state, "ruby-bench"), **{revision: @revision}.compact)
        suite.fetch
        benchmarks = suite.benchmarks(micro: @micro)
        out.puts "ruby-bench: #{benchmarks.size} of its #{suite.size} benchmarks need no gems#{" and aren't micro (--micro)" unless @micro}"
        set(settings, :processes, PROCESSES) if settings.by_engine.include?(:processes)
        path = settings.config_path = suite.project(benchmarks, cold: settings.cold)
        super(Duel.load_config(path), settings)
      end

      # (Those of the project's .duel.rb, not of the suite's.)
      def runtimes(_config) = super(@project)
    end
  end
end
