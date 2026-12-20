# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fake_workers"
require "duel/footprint"
require "duel/runner"

# What Duel itself takes in a runtime's process.
class FootprintTest < DuelTest
  cover "Duel::Footprint*"

  Reader = Struct.new(:resident)

  def side(env: {"X" => "1"}, engine: "ruby") = Duel::Side.new("candidate", tmpdir, RbConfig.ruby, env, engine, nil)

  # A worker's, with nothing of the project's, less the Ruby's own.
  def test_duels
    with_fake_workers do |workers|
      workers.resident["head-0"] = 500
      asked = []
      idle = lambda do |*args|
        asked << args
        120
      end
      stub(Duel::Footprint, :idle, idle) do
        assert_equal 380, Duel::Footprint.duels(side, tmpdir, timeout: 7.0)
        workers.resident["head-0"] = 100

        assert_equal 0, Duel::Footprint.duels(side, tmpdir, timeout: 7.0), "no less than none"
      end
      empty = File.join(tmpdir, "empty")

      assert_equal [RbConfig.ruby, "ruby", {"X" => "1"}], asked.first
      assert_equal ["head-0", empty, empty, tmpdir,
        {config_path: nil, env: {"X" => "1"}, timeout: 7.0, ruby: RbConfig.ruby, engine: "ruby", gc: :between_samples}], workers.made.first
      assert_empty Dir.children(empty)
      assert_equal [%w[head-0 stop]] * 2, workers.log
    end
  end

  # It ends, whatever comes of it.
  def test_duels_stops_its_worker
    with_fake_workers do |workers|
      stub(Duel::Footprint, :idle, ->(*) { raise Duel::Failed, "oops" }) do
        assert_raises(Duel::Failed) { Duel::Footprint.duels(side, tmpdir, timeout: 7.0) }
      end

      assert_equal [%w[head-0 stop]], workers.log
    end
  end

  # With what its runtime has it start with.
  def test_duels_with_the_runtimes_options
    version = side
    version.define_singleton_method(:with_options) { |given = env| given.merge("OPTIONS" => "1") }
    with_fake_workers do |workers|
      stub(Duel::Footprint, :idle, ->(_, _, env) { env.size }) { Duel::Footprint.duels(version, tmpdir, timeout: 7.0) }

      assert_equal({"X" => "1", "OPTIONS" => "1"}, workers.made.first.last.fetch(:env))
    end
  end

  # Of the process that says it's running, which may not be the one
  # started.
  def test_idle
    child = Object.new
    log = []
    child.define_singleton_method(:stop) { |seconds| log << [:stop, seconds] }
    input, output = Array.new(2) { StringIO.new("42\n") }
    started = lambda do |env, command|
      log << [env, command]
      [child, input, output]
    end
    stub(Duel::Spawn::STARTER, :piped, started) do
      stub(Duel::Native::Memory, :reader, ->(pid) { (log << pid) && Reader.new(2048) }) do
        assert_equal 2048, Duel::Footprint.idle(RbConfig.ruby, "ruby", {"X" => "1"})
      end
      assert_equal [[{"X" => "1"}, [RbConfig.ruby, "-e", Duel::Footprint::IDLE]], 42, [:stop, Duel::WorkerProcess::STOP_WAIT]], log
      assert_equal [true, true], [input, output].map(&:closed?)
      input, output = Array.new(2) { StringIO.new("42\n") }

      assert_equal 0, stub(Duel::Native::Memory, :reader, ->(_) {}) { Duel::Footprint.idle(RbConfig.ruby, "ruby", {}) }, "it can't be told"
    end
  end

  # One that says nothing didn't start: what Duel takes can't be told.
  def test_idle_that_doesnt_start
    log = []
    child = Object.new
    child.define_singleton_method(:stop) { |_| log << :stopped }

    stub(Duel::Spawn::STARTER, :piped, ->(*) { [child, StringIO.new, StringIO.new] }) do
      assert_equal "x/ruby didn't start", assert_raises(Duel::Failed) { Duel::Footprint.idle("x/ruby", "ruby", {}) }.message
    end

    assert_equal [:stopped], log
  end

  # JRuby's starts as its workers do.
  def test_idle_on_jruby
    commands = []
    started = lambda do |env, command|
      commands << [env, command]
      [Struct.new(:ended) { def stop(_) = nil }.new, StringIO.new, StringIO.new("42\n")]
    end
    launch = ->(ruby, engine, env) { [ruby, engine, env.keys.join] }
    collecting = []
    environment = Duel::Rubies.method(:worker_environment)
    stub(Duel::Spawn::STARTER, :piped, started) do
      stub(Duel::Rubies, :launch, launch) do
        stub(Duel::Rubies, :worker_environment, ->(*args, gc:) { (collecting << gc) && environment.call(*args, gc:) }) do
          stub(Duel::Native::Memory, :reader, ->(_) { Reader.new(1) }) { Duel::Footprint.idle("jruby", "jruby", {"JRUBY_OPTS" => "-J-Xmx1g"}) }
        end
      end
    end

    assert_equal [:between_samples], collecting

    assert_equal [[{"JRUBY_OPTS" => ["-J-Xmx1g", *Duel::Rubies::JRUBY_WORKER].join(" ")}, ["jruby", "jruby", "JRUBY_OPTS", "-e", Duel::Footprint::IDLE]]], commands
  end

  # For real: a Ruby takes some megabytes.
  def test_idle_for_real
    skip "no way to tell another process's memory here" unless Duel::Native::Memory.reader(Process.pid)

    assert_operator Duel::Footprint.idle(RbConfig.ruby, RUBY_ENGINE, {}), :>, 1 << 20
  end
end
