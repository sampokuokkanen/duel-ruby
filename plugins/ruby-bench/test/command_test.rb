# frozen_string_literal: true

require_relative "test_helper"

# `duel ruby-bench` (Duel::Command::RubyBench), run as `duel` runs it, on
# a suite like ruby-bench.
class CommandTest < PluginTest
  cover "Duel::Command::RubyBench*"

  Suite = Duel::RubyBench::Suite

  def cli(*argv, env: {}) = Duel::CLI.new(argv, env: env, out: (@out = StringIO.new), err: (@err = StringIO.new))

  # `duel ruby-bench`, in a project of its own, with +config+ for its
  # .duel.rb: its status, its report, and the suites and runs it made.
  def ruby_bench(*argv, env: {}, config: "Duel.configure { |c| c.runtime(:a) && c.runtime(:b) }\n")
    url, revision = @upstream ||= upstream
    project = FileUtils.mkdir_p(File.join(tmpdir, "project")).first
    File.write(File.join(project, ".duel.rb"), config)
    json = File.join(tmpdir, "report.json").tap { |path| FileUtils.rm_f(path) }
    make = Suite.method(:new)
    run = Duel::RuntimeRun.method(:new)
    suites = @suites = []
    runs = @runs = []
    status = stub(Suite, :new, ->(dir, **options) { make.call(dir, revision:, url:, **options).tap { |suite| suites << [suite.dir, options] } }) do
      stub(Duel::RuntimeRun, :new, ->(*args, **options) { run.call(*args, **options).tap { runs << args } }) do
        Dir.chdir(project) { cli("ruby-bench", "--jobs", "1", "--warm", "0", "--json", json, *argv, env:).run }
      end
    end
    [status, (JSON.parse(File.read(json)) if File.exist?(json))]
  end

  # The fake workers', whose names are the suite's.
  def faked(*names)
    with_fake_workers do |workers|
      names.each do |name|
        workers.benchmark(name) { |side, n, _| {"timed" => {"cpu" => n * ((side == "baseline") ? 200_000 : 100_000)}, "counted" => {}, "heap" => 0} }
      end
      yield workers
    end
  end

  def test_comparing
    faked("adds", "nested") do
      status, report = ruby_bench

      assert_equal 0, status, @err.string
      assert_operator @out.string, :start_with?, "ruby-bench: 2 of its 6 benchmarks need no gems and aren't micro (--micro)\nComparing 2 benchmarks"
      dir = File.join(File.realpath(tmpdir), "project", "tmp", "duel", "ruby-bench")

      assert_equal [[dir, {}]], @suites.map { |path, options| [File.realpath(path), options] }
      assert_equal ["a", "b", @upstream.last, dir], [report.dig("baseline", "name"), report.dig("runtimes", 0, "name"), report["commit"], File.realpath(report["root"])]
      config, settings = @runs.first

      assert_equal [dir, File.join(dir, ".duel.rb")], [config.root, settings.config_path].map { |path| File.realpath(path) }
      assert_nil config.library
      assert_equal 5, settings.processes
      assert_includes File.read(File.join(dir, "duel", "ruby_bench_duel.rb")), "check: true"
    end
  end

  def test_its_options
    faked("tiny") do
      status, = ruby_bench("--micro", "--cold", "--revision", "HEAD", "--processes", "6", "a", "b")

      assert_equal 0, status, @err.string
      assert_operator @out.string, :start_with?, "ruby-bench: 3 of its 6 benchmarks need no gems\n"
      assert_equal [{revision: "HEAD"}, 6], [@suites.first.last, @runs.first[1].processes]
      file = File.read(File.join(tmpdir, "project", "tmp", "duel", "ruby-bench", "duel", "ruby_bench_duel.rb"))

      assert_includes file, "check: false"
      assert_includes file, "tiny.rb"
    end
  end

  # The project's .duel.rb says how many workers, if it does.
  def test_the_projects_settings
    faked("adds") do
      ruby_bench(config: "Duel.configure { |c| c.processes = 7 }\n", env: {"DUEL_CANDIDATE" => "/nowhere", "DUEL_BASE" => "nowhere"})

      assert_equal "duel: no runtimes to compare: give two (duel runtimes +yjit +zjit, say), or name them in .duel.rb (c.runtime)\n", @err.string
      ruby_bench("a", "b", config: "Duel.configure { |c| c.runtime(:a) && c.runtime(:b) && c.processes = 7 }\n")

      assert_equal 7, @runs.first[1].processes
    end
  end

  def test_what_it_doesnt_take
    status, = ruby_bench("--candidate", "x")

    assert_equal [2, "duel: invalid option: --candidate (duel ruby-bench runs ruby-bench's code)\n"], [status, @err.string]
    status, = ruby_bench("--file", __FILE__)

    assert_equal [2, "duel: invalid option: --file (duel ruby-bench brings its own benchmarks: --filter picks among them)\n"], [status, @err.string]
    status, = ruby_bench("-e", "1")

    assert_equal [2, "duel: invalid option: -e (duel ruby-bench brings its own benchmarks: --filter picks among them)\n"], [status, @err.string]
    status, = ruby_bench("--base", "x")

    assert_equal 2, status
    assert_match(/--base/, @err.string)
  end

  def test_help
    help, = capture_io { assert_raises(SystemExit) { cli("ruby-bench", "--help").run } }

    assert_operator help, :start_with?, "Usage: duel ruby-bench [options] [RUNTIME...]\n\nCompares each RUNTIME"
    assert_match(/^ +--micro +Run the suite's/, help)
    assert_match(/^ +--revision REF .*\(#{Suite::REVISION[0, 7]} by default\)$/, help)
    assert_match(/^ +--cold /, help)
  end
end
