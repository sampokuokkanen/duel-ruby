# frozen_string_literal: true

# SimpleCov's strict profile: line, branch and method coverage, each held
# to 100% (COVERAGE=false to run some of the tests, and mutant runs its
# own).
if ENV["COVERAGE"] != "false" && RUBY_ENGINE == "ruby" && !defined?(Mutant)
  require "simplecov"
  SimpleCov.start("strict") do
    root File.expand_path("..", __dir__)
    skip %r{\A/?test/}
  end
end

require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "yaml"

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "duel/ruby_bench/script"
require "duel/command/ruby-bench"
require "duel/testing"
# Mutant runs the tests itself (and autorun, at exit, would run them all
# again in every one of its processes).
require defined?(Mutant) ? "minitest" : "minitest/autorun"
require "minitest/strict"

# Where the tests' directories go, with a path short enough for a
# worker's Unix socket. The process that made it removes it when the
# tests are done (under mutant, a test may be killed before its
# teardown, and minitest's hooks don't run). (Before mutant's coverage
# declarations, which define Mutant themselves.)
module TestFiles
  ROOT = Dir.mktmpdir("drb", Duel::Lane.short_tmp)
  OWNER = Process.pid
  cleanup = -> { FileUtils.rm_rf(ROOT) if Process.pid == OWNER }
  defined?(Mutant) ? at_exit(&cleanup) : Minitest.after_run(&cleanup)
  # (Git looks for a repository no higher: a test's project is never
  # taken for a part of Duel's own.)
  ENV["GIT_CEILING_DIRECTORIES"] = File.realpath(ROOT)
  # (A JIT turned on for every Ruby, by a variable a developer keeps set,
  # is no test's: Duel fails a worker whose environment turns on a JIT
  # it doesn't run.)
  ENV.delete("RUBY_YJIT_ENABLE")
  ENV.delete("RUBY_ZJIT_ENABLE")
end

begin
  # `cover "Duel::RubyBench*"` tells mutant which tests exercise which code.
  require "mutant/minitest/coverage"
rescue LoadError
  # mutant is CRuby's: elsewhere coverage declarations do nothing.
  module Minitest
    class Test
      def self.cover(_expression) = nil
    end
  end
end

class PluginTest < Minitest::Test
  # Under mutant, each test runs in a directory of its own, so whatever a
  # mutation makes of the working directory lands there.
  SANDBOXED = defined?(Mutant)

  def setup
    if SANDBOXED
      @sandbox_left = Dir.pwd
      Dir.chdir(Dir.mktmpdir("sandbox", TestFiles::ROOT))
    end
    @saved_config = Duel.instance_variable_get(:@config)
    @saved_benchmarks = Duel.benchmarks.dup
    @saved_records = Duel.records.dup
    @saved_hooks = Duel.file_hooks.to_h { |file, hooks| [file, hooks.transform_values(&:dup)] }
    [Duel.benchmarks, Duel.records, Duel.file_hooks].each(&:clear)
    # A thread's error is raised where it's joined, as Duel expects.
    @saved_abort = Thread.abort_on_exception
    Thread.abort_on_exception = false
  end

  def teardown
    Dir.chdir(@sandbox_left) if SANDBOXED
    Thread.abort_on_exception = @saved_abort
    Duel.config = @saved_config
    Duel.benchmarks.replace(@saved_benchmarks)
    Duel.records.replace(@saved_records)
    Duel.file_hooks.clear.merge!(@saved_hooks) # (keeping its default)
  end

  # A directory for the test, removed after it.
  def tmpdir = @tmpdir ||= Dir.mktmpdir("test", TestFiles::ROOT)

  # Runs the block with environment variables set (or, nil, unset).
  def with_env(vars)
    saved = vars.keys.to_h { |name| [name, ENV.fetch(name, nil)] }
    vars.each { |name, value| ENV[name] = value }
    yield
  ensure
    saved&.each { |name, value| ENV[name] = value }
  end

  # Replaces +object+'s method +name+ with +body+ during the block.
  def stub(object, name, body)
    original = object.method(name)
    object.define_singleton_method(name, &body)
    yield
  ensure
    if original.owner == object.singleton_class
      object.define_singleton_method(name, original)
    else
      object.singleton_class.remove_method(name)
    end
  end

  # Yields FakeWorkers that every worker process made during the block
  # is (see Duel::Testing.with_fake_workers).
  def with_fake_workers(&) = Duel::Testing.with_fake_workers(&)

  # What the suite of #upstream says of its benchmarks.
  LISTED = {"adds" => {"desc" => "a script"}, "nested" => {"category" => "other"}, "gems" => {"category" => "headline"},
            "tiny" => {"category" => "micro"}, "shares" => {"default_harness" => "ractor"}, "missing-add" => {"desc" => "elsewhere"}}.freeze

  # Their scripts. (Each loads the suite's loader, as they do, which is
  # whichever file +loader+ is.)
  SCRIPTS = {
    "adds.rb" => <<~RUBY,
      require_relative "../lib/harness/loader"
      N = 1000
      def work = @sum = N.times.sum
      run_benchmark(10) { work }
      raise "wrong" unless @sum == 499_500
    RUBY
    "nested/benchmark.rb" => <<~RUBY,
      require_relative "../../lib/harness/loader"
      Dir.chdir __dir__
      N = make_shareable([File.read("input.txt")])
      def work = N.first.to_i.times.sum
      run_benchmark(10, ractor_args: [1]) { work }
    RUBY
    "nested/input.txt" => "2000",
    "gems/benchmark.rb" => "use_gemfile\n",
    "tiny.rb" => "run_benchmark(5) { 1000.times { } }\n",
    "shares.rb" => "run_benchmark(5) { Ractor.new { } }\n"
  }.freeze

  # A repository like ruby-bench's, of SCRIPTS, and its one commit.
  def upstream
    dir = File.join(tmpdir, "upstream")
    Duel::Testing.project(dir, "benchmarks.yml" => YAML.dump(LISTED), "lib/harness/loader.rb" => "raise 'no harness' unless defined?(run_benchmark)\n",
      **SCRIPTS.transform_keys { |name| "benchmarks/#{name}" })
    git(dir, "init", "-q")
    [dir, commit(dir)]
  end

  def commit(dir)
    git(dir, "add", "--all")
    git(dir, "-c", "commit.gpgsign=false", "commit", "-q", "-m", "x")
    git(dir, "rev-parse", "HEAD").chomp
  end

  def git(dir, *args)
    out, status = Duel::Spawn.open3(:capture2e, "git", "-C", dir, "-c", "user.name=x", "-c", "user.email=x@example.com", *args)

    assert_predicate status, :success?, out
    out
  end
end
