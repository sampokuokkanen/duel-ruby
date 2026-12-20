# frozen_string_literal: true

module Duel
  # Compares runtimes on ruby-bench (see Duel::Command::RubyBench).
  module RubyBench
    # One of ruby-bench's benchmarks, a script that gives what's to be
    # timed to run_benchmark, as a block. The suite's own harness times
    # that, in ways that only some Rubies can. Here, Duel does, so this
    # is all that a worker loads, and it needs no more than the Ruby.
    # (The suite's loader loads no harness where there's a
    # run_benchmark already.)
    # @api private
    module Script
      # What the suite's harness seeds Ruby's random numbers with.
      SEED = 1337

      # Thrown by run_benchmark where the rest of the script isn't to run.
      CUT = :duel_ruby_bench_cut

      # The block that the script at +path+ gives run_benchmark. The
      # script runs to its end, with the block run once, as many scripts
      # then check what it made. With +check+ false, neither happens: the
      # block is still as cold as it can be.
      #
      # Its methods and constants are those of a class of its own, as one
      # worker loads many scripts, and several name theirs alike. (See
      # .binding_of_its_own.) It's run from where it is, with no arguments
      # (some take theirs from ARGV, which has a worker's), and no
      # warnings: what it requires isn't its own class's, and two of the
      # suite's require files that define the same constants.
      def self.load(path, check: true)
        left = Dir.pwd
        arguments = ARGV.dup
        verbose = $VERBOSE
        begin
          $VERBOSE = nil
          ARGV.clear
          srand(SEED)
          @given = nil
          @check = check
          catch(CUT) { eval(File.read(path, encoding: "UTF-8"), binding_of_its_own, path) } # rubocop:disable Security/Eval, Style/EvalWithLocation -- it's the suite's code, to run
        ensure
          $VERBOSE = verbose
          ARGV.replace(arguments)
          Dir.chdir(left)
        end
        @given or raise Error, "#{path} runs no benchmark"
      end

      # Where a script is run: in a new class, with an instance of it as
      # self. (Kernel#load would do with a module, but gives the script a
      # self with a singleton class, and YJIT specializes no call on one:
      # fib would take it over three times as long as it does when it's
      # loaded as the suite does.)
      def self.binding_of_its_own
        its = Class.new.include(Main)
        its.class_eval("def its_binding = binding") # rubocop:disable Style/EvalWithLocation -- nothing in it can fail
        its.new.its_binding
      end
      private_class_method :binding_of_its_own

      # Takes the block that a script gives run_benchmark.
      def self.give(block)
        @given = block
        @check ? block.call : throw(CUT)
      end

      # What a script's self has that only Ruby's own main does otherwise.
      module Main
        private

        def define_method(name, &block) = self.class.define_method(name, &block)
      end

      # What the scripts call: the suite's harness has these.
      module Harness
        private

        # (The suite's hint of how many iterations to run, and what its
        # Ractors get, are for its own harnesses.)
        def run_benchmark(_iterations, **, &block) = Script.give(block)

        # Makes a constant that Ractors can share, as the suite's does,
        # which freezes it, on a Ruby that has them.
        def make_shareable(object, copy: false) = defined?(Ractor.make_shareable) ? Ractor.make_shareable(object, copy:) : object
      end
    end
  end
end

Object.include(Duel::RubyBench::Script::Harness)
