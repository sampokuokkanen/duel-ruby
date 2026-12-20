# frozen_string_literal: true

require_relative "test_helper"

# The copy of the suite, from a repository like it.
class SuiteTest < PluginTest
  cover "Duel::RubyBench::Suite*"

  Suite = Duel::RubyBench::Suite

  def suite(url, revision) = Suite.new(File.join(tmpdir, "made", "copy"), revision:, url:)

  def test_fetching
    url, first = upstream
    copy = suite(url, first)
    copy.fetch

    assert_equal first, git(copy.dir, "rev-parse", "HEAD").chomp
    File.write(File.join(url, "benchmarks", "more.rb"), "")
    second = commit(url)
    suite(url, second).fetch

    assert_equal second, git(copy.dir, "rev-parse", "HEAD").chomp
    assert_path_exists File.join(copy.dir, "benchmarks", "more.rb")
  end

  # Once it's there, nothing's fetched, and what was changed is put back.
  def test_one_fetched
    url, revision = upstream
    suite(url, revision).fetch
    path = File.join(tmpdir, "made", "copy", "benchmarks", "adds.rb")
    File.write(path, "oops")
    suite(File.join(tmpdir, "nowhere"), revision).fetch

    assert_equal SCRIPTS.fetch("adds.rb"), File.read(path)
  end

  # Each file is as the suite has it, though Git is to give Windows's line
  # endings, as it is there.
  def test_line_endings
    url, revision = upstream
    with_env("GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "core.autocrlf", "GIT_CONFIG_VALUE_0" => "true") { suite(url, revision).fetch }

    assert_equal SCRIPTS.fetch("adds.rb"), File.binread(File.join(tmpdir, "made", "copy", "benchmarks", "adds.rb"))
  end

  # A branch is fetched each time, as it may have moved.
  def test_a_branch
    url, = upstream
    git(url, "checkout", "-q", "-b", "newest")
    copy = suite(url, "newest")
    copy.fetch
    File.write(File.join(url, "benchmarks", "adds.rb"), "# Changed")
    commit(url)
    File.write(File.join(copy.dir, "benchmarks", "adds.rb"), "# Changed here")
    copy.fetch

    assert_equal "# Changed", File.read(File.join(copy.dir, "benchmarks", "adds.rb"))
  end

  # In another repository, as a project's is, whose commit isn't the
  # suite's.
  def test_in_a_repository
    url, revision = upstream
    git(tmpdir, "init", "-q")
    copy = suite(url, revision)
    FileUtils.mkdir_p(copy.dir)
    copy.fetch

    assert_path_exists File.join(copy.dir, ".git")
  end

  def test_one_that_cant_be_fetched
    url, = upstream
    error = assert_raises(Duel::Error) { suite(url, "nowhere").fetch }

    assert_match(/\Acouldn't get ruby-bench \(git fetch\): .*nowhere[^\n]*\z/m, error.message)
  end

  def test_benchmarks
    url, = upstream
    copy = Suite.new(url)
    scripts = {"adds" => File.join(url, "benchmarks", "adds.rb"), "nested" => File.join(url, "benchmarks", "nested", "benchmark.rb")}

    assert_equal scripts, copy.benchmarks
    assert_equal({**scripts, "tiny" => File.join(url, "benchmarks", "tiny.rb")}, copy.benchmarks(micro: true))
    assert_equal 6, copy.size
  end

  def test_the_project
    url, = upstream
    copy = Suite.new(url)
    config = copy.project({"a" => "/a.rb"})

    assert_equal [File.join(url, ".duel.rb"), "Duel.configure { |c| c.library = nil }\n"], [config, File.read(config)]
    file = File.join(url, "duel", "ruby_bench_duel.rb")

    assert_equal <<~RUBY, File.read(file)
      # (Written by duel-ruby-bench.)
      require #{File.expand_path("../lib/duel/ruby_bench/script.rb", __dir__).dump}

      #{{"a" => "/a.rb"}.inspect}.each do |name, path|
        duel(name) do
          once { @run = Duel::RubyBench::Script.load(path, check: true) }
          @run.call
        end
      end
    RUBY
    copy.project({}, cold: true)

    assert_includes File.read(file), "check: false"
  end

  def test_the_suites_own
    made = Suite.new("x")

    assert_equal [File.expand_path("x"), "https://github.com/ruby/ruby-bench"], [made.dir, made.instance_variable_get(:@url)]
    assert_match(/\A\h{40}\z/, made.instance_variable_get(:@revision))
  end
end
