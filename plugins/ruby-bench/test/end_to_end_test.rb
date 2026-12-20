# frozen_string_literal: true

require_relative "test_helper"

# `duel ruby-bench`, with real workers, on a suite like ruby-bench.
class EndToEndTest < PluginTest
  def test_comparing
    url, revision = upstream
    copy = Duel::RubyBench::Suite.new(File.join(tmpdir, "copy"), revision:, url:)
    copy.fetch
    path = copy.project(copy.benchmarks)
    settings = Duel::Settings.defaults
    settings.jobs = 1
    settings.processes = 2
    settings.warm = 0.1
    settings.config_path = path
    runtimes = %w[one other].map { |name| Duel::Runtime.new(name) }
    run = Duel::RuntimeRun.new(Duel.load_config(path), settings, runtimes, out: StringIO.new)
    run.run

    assert_predicate run, :passed?
    assert_equal [["adds", nil], ["nested", nil]], run.results.map { |result| [result.name, result.error] }.sort
  end
end
