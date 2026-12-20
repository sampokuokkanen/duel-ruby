# frozen_string_literal: true

require "duel"
require "fileutils"
require "yaml"

module Duel
  module RubyBench
    # A copy of ruby-bench in +dir+, fetched with Git, and made a project
    # of Duel's: with a .duel.rb, and a file of the benchmarks to compare.
    # @api private
    class Suite
      URL = "https://github.com/ruby/ruby-bench"

      # The commit of the suite that's compared on, unless another is
      # asked for: one whose benchmarks are known to work here, so that
      # two runs are of the same code.
      REVISION = "c3c0da1106dfc775c3ad6060504354a4e48431f5"

      # What every worker loads first.
      SCRIPT = File.join(__dir__.to_s, "script.rb")

      attr_reader :dir

      def initialize(dir, revision: REVISION, url: URL)
        @dir = File.expand_path(dir)
        @revision = revision
        @url = url
      end

      # Fetches the revision, unless it's there already, and checks it out
      # as it was.
      def fetch
        unless fetched?
          FileUtils.mkdir_p(dir)
          git("init")
          git("fetch", "--depth", "1", @url, @revision)
          git("checkout", "--force", "FETCH_HEAD")
        end
        git("reset", "--hard")
      end

      # The scripts of the benchmarks that any Ruby could run, by name:
      # those that need no gems, and aren't made to measure Ractors or the
      # garbage collector, with a harness of their own. Those the suite
      # calls micro are left out but with +micro+.
      def benchmarks(micro: false)
        listed.filter_map do |name, about|
          next if about.key?("default_harness") || (about["category"] == "micro" && !micro)

          path = [File.join(dir, "benchmarks", "#{name}.rb"), File.join(dir, "benchmarks", name, "benchmark.rb")].find { |file| File.file?(file) }
          [name, path] if path && !File.binread(path).include?("use_gemfile")
        end.to_h
      end

      # How many benchmarks the suite has.
      def size = listed.size

      # Writes the project's files, for +benchmarks+ (see #benchmarks), and
      # returns the path of its .duel.rb. With +cold+, no benchmark runs
      # before Duel does it (see Script.load).
      def project(benchmarks, cold: false)
        FileUtils.mkdir_p(File.join(dir, "duel"))
        File.write(File.join(dir, "duel", "ruby_bench_duel.rb"), <<~RUBY)
          # (Written by duel-ruby-bench.)
          require #{SCRIPT.dump}

          #{benchmarks}.each do |name, path|
            duel(name) do
              once { @run = Duel::RubyBench::Script.load(path, check: #{!cold}) }
              @run.call
            end
          end
        RUBY
        File.join(dir, ".duel.rb").tap { |path| File.write(path, "Duel.configure { |c| c.library = nil }\n") }
      end

      private

      # What the suite says of each of its benchmarks, by name.
      def listed = YAML.safe_load_file(File.join(dir, "benchmarks.yml"))

      # (In a directory that isn't a repository yet, Git answers for the one
      # that it's in, whose commit is another.)
      def fetched? = Spawn.open3(:capture2e, "git", "-C", dir, "rev-parse", "HEAD").first.chomp == @revision

      # (With each file as the suite has it, on Windows too.)
      def git(*args)
        said, status = Spawn.open3(:capture2e, "git", "-C", dir, "-c", "core.autocrlf=false", *args)
        raise Error, "couldn't get ruby-bench (git #{args.first}): #{said.rstrip}" unless status.success?
      end
    end
  end
end
