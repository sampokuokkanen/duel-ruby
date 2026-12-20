# frozen_string_literal: true

require_relative "test_helper"
require "duel/runtime_history"

# The reports that `duel runtimes --history` keeps, and what changed over
# them.
class RuntimeHistoryTest < DuelTest
  cover "Duel::RuntimeHistory*"

  FIXED = {"name" => "fixed", "jit" => "zjit", "ruby" => "ruby 4.0.1"}.freeze

  # A report of a run on +day+, of what each runtime measured: {name =>
  # {benchmark => [ratio, low, high], nil => its geometric mean}}.
  def ran(day, ruby: "ruby 4.1.0dev", baseline: FIXED, **runtimes)
    each = runtimes.map do |name, measured|
      mean, *interval = measured[nil]
      benchmarks = measured.compact.except(nil).map do |benchmark, (ratio, *between)|
        {"name" => benchmark, "cpu" => ({"ratio" => ratio, "interval" => between} if ratio)}
      end
      {"name" => name.to_s, "ruby" => ruby, "geometric_mean" => mean, "geometric_mean_interval" => (interval if interval.any?), "benchmarks" => benchmarks}
    end
    {"kind" => "runtimes", "at" => "2026-12-#{day}Z", "baseline" => baseline.merge("seen" => day), "runtimes" => each, "jit_stats" => []}
  end

  def history = Duel::RuntimeHistory.new(File.join(tmpdir, "kept", "here"))

  def kept(*reports) = reports.each { |report| history.keep(report) }

  def test_a_table
    kept(ran("12T05:00:00", newest: {"b" => [2.0, 1.9, 2.1], nil => [2.0, 1.9, 2.1]}),
      ran("05T05:00:00", newest: {"a" => [0.5, 0.4, 0.6], "b" => [4.0, 3.9, 4.1], nil => [1.4, 1.3, 1.5]}, other: {"a" => [1.0, 0.9, 1.1], "b" => [1.0, 0.9, 1.1]}))
    now = ran("19T05:00:00", newest: {"a" => [0.25, 0.2, 0.3], "b" => [2.2, 2.0, 2.3], nil => [0.7, 0.6, 0.8]}, other: {"a" => [1.0, 0.9, 1.1], "b" => [1.0, 0.9, 1.1]})

    assert_equal [%w[benchmark runtime 2026-12-05 2026-12-12 now] + ["since the last"],
      [["a", "newest", "2.00x faster", "", "4.00x faster", "2.00x faster"], ["a", "other", "as fast", "", "as fast", "no clear change"],
        ["b", "newest", "4.00x slower", "2.00x slower", "2.20x slower", "no clear change"], ["b", "other", "as fast", "", "as fast", "no clear change"]],
      [["geometric mean", "newest", "1.40x slower", "", "1.43x faster", "2.00x faster"]]], history.table(now)
  end

  # Nor is a mean compared with one of other benchmarks.
  def test_new_ones
    kept(ran("12T05:00:00", newest: {"a" => [0.5, 0.4, 0.6], nil => [0.5, 0.4, 0.6]}))
    _, benchmarks, means = history.table(ran("19T05:00:00", newest: {"a" => [0.5, 0.4, 0.6], "b" => [2.0, 1.9, 2.1], nil => [1.0, 0.9, 1.1]}))

    assert_equal [["b", "newest", "", "2.00x slower", "new"], ["geometric mean", "newest", "", "as fast", "new"]], [benchmarks.last, *means]
  end

  def test_the_last_few
    kept(*(10..15).map { |day| ran("#{day}T05:00:00", newest: {"a" => [day / 10.0, 1, 2]}) })
    head, rows = history.table(ran("19T05:00:00", newest: {"a" => [1.0, 1, 2]}))

    assert_equal %w[2026-12-12 2026-12-13 2026-12-14 2026-12-15], head[2..-3]
    assert_equal ["1.20x slower", "1.50x slower"], rows.first.values_at(2, 5)
  end

  # Only a run next to the same build is compared, and files of others' are
  # left alone.
  def test_another_first_runtime
    now = ran("19T05:00:00", newest: {"a" => [1.0, 0.9, 1.1]})
    none = ["kept in #{File.join(tmpdir, "kept", "here")}, which has no earlier run with the same fixed to compare with"]

    assert_equal [nil, none], [history.table(now), history.notes(now)]
    kept(*%w[name jit ruby].each_with_index.map { |key, i| ran("1#{i}T05:00:00", baseline: FIXED.merge(key => "another"), newest: {"a" => [2.0, 1.9, 2.1]}) },
      now.merge("at" => "2026-12-13T", "kind" => "other"), now.merge("at" => "2026-12-14T", "baseline" => nil), {"at" => "2026-12-15T", "jit_stats" => []},
      {"at" => "2026-12-16T", "kind" => "runtimes", "jit_stats" => []})
    File.write(File.join(tmpdir, "kept", "here", "README.md"), "# Ours")
    File.write(File.join(tmpdir, "kept", "here", "a.json.bak"), "# Ours")

    assert_equal [nil, none], [history.table(now), history.notes(now)]
  end

  # Which build it was, for one that's been built since.
  def test_notes
    kept(ran("05T05:00:00", ruby: "older", newest: {}), ran("12T05:00:00", ruby: "old", newest: {}, same: {}))
    now = ran("19T05:00:00", ruby: "new", newest: {}, same: {}, added: {})
    now.fetch("runtimes")[1]["ruby"] = "old"

    assert_equal ["newest was old on 2026-12-12"], history.notes(now)
  end

  def test_keeping_one
    stats = {"compiled" => 2, "stats" => {"a" => 1}, "once_warm" => {"a" => 1}, "error" => nil}
    report = ran("19T05:06:07", newest: {}).merge("jit_stats" => [{"name" => "a", "runtimes" => {"newest" => stats}}])
    kept(report)
    written = File.read(File.join(tmpdir, "kept", "here", "2026-12-19T050607Z.json"))

    assert_equal 1, written.lines.size
    assert_operator written, :end_with?, "}\n"
    assert_equal report.merge("jit_stats" => [{"name" => "a", "runtimes" => {"newest" => {"compiled" => 2, "error" => nil}}}]), JSON.parse(written)
  end

  def test_one_it_cant_use
    history
    path = File.join(tmpdir, "kept", "here", "x.json")
    File.write(path, "{")

    assert_equal "--history: #{path} isn't JSON", assert_raises(Duel::Error) { history }.message
    File.write(file = File.join(tmpdir, "file"), "")
    error = assert_raises(Duel::Error) { Duel::RuntimeHistory.new(file) }

    assert_match(/\A--history #{Regexp.escape(file)}: .*exist/i, error.message)
  end

  def test_dates
    assert_equal %w[2026-12-12 2026-12-13], Duel::RuntimeHistory.dates(%w[2026-12-12T05:06:07Z 2026-12-13T05:06:07Z])
    assert_equal ["2026-12-12 05:06", "2026-12-12 07:08"], Duel::RuntimeHistory.dates(%w[2026-12-12T05:06:07Z 2026-12-12T07:08:07Z])
  end

  # Apart is past where the other ends.
  def test_a_change
    change = ->(last, now) { Duel::RuntimeHistory.change(*[last, now].map { |ratio, *interval| {"ratio" => ratio, "interval" => (interval if interval.any?)} }) }

    assert_equal ["1.50x slower", "no clear change"], [1.21, 1.2].map { |low| change.call([1.0, 0.9, 1.2], [1.5, low, 1.6]) }
    assert_equal ["2.00x faster", "no clear change"], [0.89, 0.9].map { |high| change.call([1.0, 0.9, 1.2], [0.5, 0.4, high]) }
    assert_equal ["no clear change"] * 2, [change.call([1.0], [0.5, 0.4, 0.6]), change.call([1.0, 0.9, 1.1], [0.5])]
  end

  # A mean is of the benchmarks that every runtime ran, but for one that ran
  # none.
  def test_whose_mean_it_is
    report = ran("19T", newest: {"b" => [1.0, 1, 1], "a" => [1.0, 1, 1], "c" => [1.0, 1, 1], "d" => [nil], nil => [0.9, 0.8, 1.0]},
      other: {"a" => [1.0, 1, 1], "b" => [1.0, 1, 1]}, none: {"a" => [nil]})

    assert_equal [["b", "newest"], ["a", "newest"], ["c", "newest"], [%w[a b], "newest"], ["a", "other"], ["b", "other"]], Duel::RuntimeHistory.measures(report).keys
    assert_empty Duel::RuntimeHistory.measures(ran("19T", none: {}))
  end
end
