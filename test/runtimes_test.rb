# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/fake_workers"
require "duel/command/runtimes"
require "yaml"

# `duel runtimes` (Duel::Command::Runtimes), run as `duel` runs it, with
# its workers faked, and its run, comparisons and report.
class RuntimesTest < DuelTest
  cover "Duel::Command::Runtimes*"
  cover "Duel::RuntimeComparison*"
  cover "Duel::RuntimeReport*"
  cover "Duel::RuntimeRun*"

  def cli(*argv, env: {}) = Duel::CLI.new(argv, env: env, out: (@out = StringIO.new), err: (@err = StringIO.new))

  NAMED = <<~RUBY
    Duel.configure do |c|
      c.runtime :interpreter, jit: :none
      c.runtime :yjit, jit: :yjit
      c.runtime :plain, env: {"PLAIN" => "1"}
    end
  RUBY

  # `duel runtimes`, in a project of its own: its exit status, what it
  # printed (each time taken as none), and its reports.
  def runtimes(*argv, config: NAMED, env: {})
    dir = FileUtils.mkdir_p(File.join(tmpdir, "project")).first
    File.write(File.join(dir, ".duel.rb"), config)
    json, markdown = %w[r.json r.md].map { |name| File.join(tmpdir, name).tap { |path| FileUtils.rm_f(path) } }
    status = Dir.chdir(dir) { cli("runtimes", "--processes", "5", "--jobs", "1", "--warm", "0", "--json", json, "--markdown", markdown, *argv, env:).run }
    @root = File.realpath(dir)
    [status, @out.string.gsub(/ \d+\.\ds n=\d+ +/, " "), (JSON.parse(File.read(json)) if File.exist?(json)), (File.read(markdown) if File.exist?(markdown))]
  end

  # The engine's JITs are CRuby's, whatever the tests run on.
  def with_fake_workers
    stub(Duel::Rubies, :engine!, ->(*) { "ruby" }) { super }
  end

  # A benchmark whose CPU time on every other runtime is +ratio+ of the
  # first's.
  def timed(workers, name, ratio, **options)
    workers.benchmark(name, **options) do |side, n, _|
      {"timed" => {"cpu" => (n * 100_000 * ((side == "baseline") ? 1 : ratio)).to_i}, "counted" => {"allocations" => n}, "heap" => 0}
    end
  end

  # Each worker is told of the files, and it's said, once, which is a
  # script.
  def test_files_its_given
    bench, script = %w[a.rb s.rb].map { |name| File.join(File.realpath(tmpdir), name) }
    File.write(bench, "duel('a') { 1 }")
    File.write(script, "1")
    with_fake_workers do |workers|
      timed(workers, "a", 4)
      status, out, = runtimes("interpreter", "plain", "--file", bench, "--file", script, "--file", bench)

      assert_equal 0, status
      assert_equal "duel: #{script} defines no benchmark, so it's measured whole, in processes of its own, with the time its Ruby takes to start\n",
        out.lines.first
      assert_equal 1, out.scan("measured whole").size
      told = workers.made.map { |_, _, _, _, options| options.fetch(:env)["DUEL_FILES"] }

      assert_equal ["file:#{bench}\nscript:#{script}"], told.uniq
      runtimes("interpreter", "plain")

      refute workers.made.last.last.fetch(:env).key?("DUEL_FILES")
    end
  end

  def test_two_runtimes
    with_fake_workers do |workers|
      timed(workers, "a", 4)
      timed(workers, "b", 0.25)
      workers.rubies["candidate"] = "another"
      outputs = File.join(tmpdir, "outputs")
      status, out, json, markdown = runtimes("interpreter", "plain", env: {"GITHUB_OUTPUT" => outputs, "DUEL_BASE" => "x", "DUEL_FORCE" => "1",
                                                                           "DUEL_RUBY" => "/x", "DUEL_RUNTIME" => "x"})

      assert_equal 0, status
      assert_equal <<~OUT, out.gsub(/^  ([ab]) +/) { "  #{Regexp.last_match(1)} " }
        Comparing 2 benchmarks, 1 at a time, on plain with interpreter, in #{@root} (a 99.0% interval, over 5 worker processes of each version)
          interpreter: #{RUBY_DESCRIPTION}, jit: none
          plain: another
          a cpu 4.000 [4.000, 4.000] 4.00x slower
          b cpu 0.250 [0.250, 0.250] 4.00x faster

        plain, next to interpreter: too close to call (the geometric mean of its benchmarks: 1.000 [1.000, 1.000])
      OUT
      assert_equal <<~MARKDOWN, markdown
        ### 🟢 Duel: plain compared with interpreter

        CPU time, next to `interpreter`'s:

        | benchmark | plain |
        | --- | --- |
        | `a` | 4.00x slower |
        | `b` | 4.00x faster |
        | geometric mean | too close to call |

        - `interpreter`: `#{RUBY_DESCRIPTION}, jit: none`
        - `plain`: `another`
      MARKDOWN
      assert_equal ["runtimes", "passed", 0, @root, {"name" => "interpreter", "jit" => "none", "ruby" => RUBY_DESCRIPTION}],
        json.values_at("kind", "status", "exit", "root", "baseline")
      plain = json.fetch("runtimes").first

      assert_equal [1, ["plain", nil, "another"], {"interpreter" => [], "plain" => []}, nil],
        [json.fetch("runtimes").size, plain.values_at("name", "jit", "ruby"), plain.fetch("not_defined"), plain.fetch("cut_short")]
      assert_in_delta 1.0, plain.fetch("geometric_mean")
      plain.fetch("geometric_mean_interval").each { |bound| assert_in_delta 1.0, bound }
      assert_kind_of Float, plain.fetch("seconds")
      a = plain.fetch("benchmarks").first

      assert_equal({"ratio" => 4.0, "interval" => [4.0, 4.0], "verdict" => "slower", "baseline" => 100_000.0, "runtime" => 400_000.0, "unit" => "ns"},
        a.fetch("cpu"))
      assert_equal ["a", nil, nil, Integer, Float], [*a.values_at("name", "error", "cant_run_on"), a.fetch("iterations").class, a.fetch("seconds").class]
      refute_path_exists outputs, "it comments on nothing"
      assert_equal 10, workers.made.size, "measured once: no ratio is a regression"
      assert_equal [["base", "interpreter", nil], ["head", "plain", "1"]],
        workers.made.map { |label, *, options| [label[0, 4], *options.fetch(:env).values_at("DUEL_RUNTIME", "PLAIN")] }.uniq.sort
      assert_equal [@root], workers.made.map { |_, root| File.realpath(root) }.uniq, "one tree"
    end
  end

  # With more than one to compare with the first, a table of them all,
  # whose means are of the benchmarks that each was timed on.
  def test_every_runtime_named
    with_fake_workers do |workers|
      workers.per_iteration.update("candidate" => 50_000, "runtime 3" => 200_000)
      workers.benchmark("a")
      timed(workers, "just here", 0.1, only: "candidate")
      timed(workers, "just there", 0.1, only: "baseline")
      workers.jit = {"candidate" => "yjit"}
      status, out, json, markdown = runtimes(config: NAMED)

      assert_equal 0, status
      assert_includes out, " on yjit and plain with interpreter, in #{@root} "
      assert_equal <<~OUT, out[/^  not compared.*?(?=\n\w)/m].gsub(/^  a +/, "  a ")
        \x20 not compared: just here, which isn't defined on interpreter
          not compared: just there, which isn't defined on yjit
          not compared: just there, which isn't defined on plain
          not compared: just here, which isn't defined on plain
          a yjit 2.00x faster, plain 2.00x slower
      OUT
      assert_includes out, "\nCompared 1 of 3 benchmarks on yjit with interpreter\nCompared 1 of 2 benchmarks on plain with interpreter\n" \
        "Compared 1 of 2 benchmarks on plain with yjit\nyjit, next to interpreter: 2.00x faster (the geometric mean of its benchmarks: 0.500 [0.500, 0.500])\n" \
        "plain, next to interpreter: 2.00x slower (the geometric mean of its benchmarks: 2.000 [2.000, 2.000])\n" \
        "plain, next to yjit: 4.00x slower (the geometric mean of its benchmarks: 4.000 [4.000, 4.000])\n\nCPU time"
      assert_equal 16, workers.made.size, "each measured once, and YJIT asked"
      assert_equal <<~OUT, out[/^CPU time.*?\n(?=\n|\z)/m]
        CPU time, next to interpreter's:
          benchmark                yjit          plain         plain next to yjit
          a                        2.00x faster  2.00x slower  4.00x slower
          just there               not compared  not compared  not compared
          just here                not compared  not compared  not compared
          geometric mean (1 of 3)  2.00x faster  2.00x slower  4.00x slower
      OUT
      assert_equal [{"interpreter" => ["just here"], "yjit" => ["just there"]}, {"interpreter" => [], "plain" => ["just there"]}],
        json.fetch("runtimes").map { |runtime| runtime.fetch("not_defined") }
      assert_includes markdown, "### 🟢 Duel: yjit, plain compared with interpreter\n"
      assert_operator markdown, :end_with?, "\n- just here, which isn't defined on interpreter\n- just there, which isn't defined on yjit\n" \
        "- just there, which isn't defined on plain\n- just here, which isn't defined on plain\n"
      pair, = json.fetch("pairs")

      assert_equal [1, "yjit", "plain", 1, 2], [json.fetch("pairs").size, *pair.values_at("baseline", "name", "compared", "of")]
      assert_in_delta 4.0, pair.fetch("geometric_mean")
      assert_equal [["a", 4.0, 50_000.0, 200_000.0]],
        pair.fetch("benchmarks").map { |each| [each.fetch("name"), *each.fetch("cpu").values_at("ratio", "baseline", "runtime")] }
      _, out, json = runtimes("--filter", "a")

      refute_includes out, "just"
      assert_equal({"interpreter" => [], "yjit" => []}, json.fetch("runtimes").first.fetch("not_defined"))
    end
  end

  # One is compared with the runner's own Ruby.
  def test_one_runtime
    with_fake_workers do |workers|
      timed(workers, "a", 1.01)
      _, out, json = runtimes("plain")

      assert_includes out, " on plain with this Ruby, in "
      assert_match(/^  a .* same$/, out)
      assert_includes out, "plain, next to this Ruby: 1.01x slower (the geometric mean"
      assert_equal "this Ruby", json.fetch("baseline").fetch("name")
      runtimes("plain", config: "#{NAMED}Duel.configure { |c| c.ruby = #{fake_command(File.join(tmpdir, "other"), "").dump} }")
      ran = workers.made.last(10).to_h { |label, *, options| [label[0, 4], options.fetch(:ruby)] }

      assert_equal [RbConfig.ruby, true], [ran.fetch("base"), ran.fetch("head") != RbConfig.ruby], "whatever c.ruby says"
      refute_includes out, "CPU time, next to"
    end
  end

  def test_a_benchmark_that_fails
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      timed(workers, "b", 3)
      timed(workers, "new", 1)
      %w[head-1 base-1].each { |label| workers.fail(label, "setup", "a") }
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal 1, status
      assert_includes out, "\nERROR a, on interpreter: Duel::Failed: base-1: RuntimeError: oops\n"
      assert_includes out, "plain, next to interpreter: 1.73x slower"
      assert_includes out, "Compared 2 of 3 benchmarks\n"
      assert_match(/^  a +error$/, out)
      assert_equal ["failed", 1], json.values_at("status", "exit")
      assert_equal ["Duel::Failed: base-1: RuntimeError: oops", nil], json.fetch("runtimes").first.fetch("benchmarks").first.values_at("error", "cpu")
      assert_nil json.fetch("runtimes").first.fetch("benchmarks").first.fetch("cant_run_on")
      assert_equal "### 🔻 Duel: 1 benchmark failed\n", markdown.lines.first
      ["| `a` | error |\n", "| geometric mean (2 of 3) | 1.73x slower |\n", "\n- a, on interpreter: Duel::Failed: base-1: RuntimeError: oops\n"].each { |said| assert_includes markdown, said }
    end
  end

  # What's said of one that failed has the runtime it failed on first.
  def test_where_a_benchmark_failed
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      run = ran(%i[first other third])
      {"Duel::Failed: base-1: oops" => "first", "Duel::Failed: base-12 worker exited" => "first", "Duel::Failed: head-1: base-1" => "other",
       "Duel::TooMuchMemory: rt03-1: oops" => "third", "Duel::Failed: x\nDuel::Failed: base-1" => nil, "Duel::Failed: base-x" => nil,
       "RuntimeError: rt04-1: oops" => nil, "oops" => nil}.each do |error, name|
        run.send(:conclude, [Duel::RuntimeResult.new("a", broken: error)], [])

        assert_equal [["a", name, error, false]], run.failed
      end
    end
  end

  # One that only one of the two can't run is that runtime's gap, not a
  # failure: the rest are compared, and it's said why.
  def test_a_benchmark_that_one_runtime_cant_run
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      timed(workers, "b", 3)
      timed(workers, "c", 4)
      workers.fail("head-1", "setup", "a")
      workers.fail("base-1", "setup", "b", error: Duel::Failed.new("base-1 worker exited"))
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal [0, "passed"], [status, json.fetch("status")]
      assert_match(/^  a +can't run on plain\n  b +can't run on interpreter\n  c /, out)
      assert_operator out, :end_with?, "\na can't run on plain: RuntimeError: oops\nb can't run on interpreter: worker exited\n" \
        "Compared 1 of 3 benchmarks\nplain, next to interpreter: 4.00x slower (the geometric mean of its benchmarks: 4.000 [4.000, 4.000])\n"
      plain = json.fetch("runtimes").first

      assert_equal [1, 3], plain.values_at("compared", "of")
      assert_equal [["head-1: RuntimeError: oops", "plain"], ["base-1 worker exited", "interpreter"], [nil, nil]],
        plain.fetch("benchmarks").map { |each| each.values_at("error", "cant_run_on") }
      assert_equal "### 🟢 Duel: plain compared with interpreter\n", markdown.lines.first
      ["| `a` | can't run |\n| `b` | not compared |\n", "\n- a, on plain: RuntimeError: oops\n- b, on interpreter: worker exited\n"].each do |said|
        assert_includes markdown, said
      end
    end
  end

  # What one goes without, as it can't run Bundler.
  def test_the_gems_left_out
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      config = "Duel.configure { |c| [c.runtime(:first), c.runtime(:pure, bundle: :pure_ruby)] }"
      # (The project's, whichever tree is measured.)
      of = ->(root) { [["#{File.realpath(root)}/gem"], ["json", File.basename(root)]] }
      run = ->(*argv) { stub(Duel::BundledGems, :of, of) { with_env("BUNDLE_GEMFILE" => "/Gemfile") { runtimes(*argv, config:) } } }
      _, out, json, markdown = run.call("--candidate", tmpdir)

      assert_includes out, "  pure: #{RUBY_DESCRIPTION}\n  pure runs without the bundle's gems that aren't all Ruby: json, project\n  a "
      assert_equal({"first" => [], "pure" => %w[json project]}, json.fetch("runtimes").first.fetch("gems_left_out"))
      assert_operator markdown, :end_with?, "\n- pure runs without the bundle's gems that aren't all Ruby: json, project\n"
      assert_equal [["base", []], ["head", ["#{@root}/gem"]]], workers.made.map { |label, *, options| [label[0, 4], options.fetch(:gems)] }.uniq.sort
      assert_includes run.call("pure", "first")[1], "\n  pure runs without the bundle's gems", "the first, too"
    end
  end

  # A file that doesn't load on one of the two leaves out what only the
  # other defines.
  def test_a_file_that_one_runtime_cant_load
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      timed(workers, "logs", 2, only: "baseline")
      workers.broken["candidate"] = {"duel/logs_duel.rb" => "LoadError: no logger"}
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal 0, status
      assert_includes out, "\n  can't load on plain: duel/logs_duel.rb (LoadError: no logger)\n  not compared: logs, which isn't defined on plain\n"
      assert_includes out, "\nCompared 1 of 2 benchmarks\n"
      assert_equal({"interpreter" => {}, "plain" => {"duel/logs_duel.rb" => "LoadError: no logger"}}, json.fetch("runtimes").first.fetch("not_loaded"))
      assert_includes markdown, "\n- #{Duel::Report.escape("duel/logs_duel.rb, which can't load on plain: LoadError: no logger")}\n"
      assert_equal ["1"], workers.made.map { |*, options| options.fetch(:env)["DUEL_PARTIAL"] }.uniq
      workers.broken["baseline"] = {"duel/logs_duel.rb" => "LoadError: no", "duel/b.rb" => "no"}

      assert_equal 2, runtimes("interpreter", "plain").first
      assert_equal "duel: can't load on interpreter or plain: duel/logs_duel.rb (LoadError: no logger)\n", @err.string
      workers.broken["candidate"]["duel/b.rb"] = "why"

      runtimes("interpreter", "plain")

      assert_includes @err.string, "(LoadError: no logger), duel/b.rb (why)\n"
    end
  end

  def test_nothing_that_both_can_run
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      workers.fail("head-1", "setup", "a")
      status, out, _, markdown = runtimes("interpreter", "plain")

      assert_equal 1, status
      assert_includes out, "Compared 0 of 1 benchmark\n"
      assert_equal "### 🔻 Duel: plain compared with interpreter\n", markdown.lines.first
    end
  end

  def test_nothing_timed
    with_fake_workers do |workers|
      # (An iteration allocates all that a sample may, so there's only one
      # a sample, too quick to time. CPU time that never grew would be
      # calibrated for ever.)
      workers.benchmark("a") { |_, n, _| {"timed" => {"cpu" => n}, "counted" => {}, "heap" => n << 30} }
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal [1, nil, nil], [status, json.fetch("runtimes").first.fetch("geometric_mean"), json.fetch("runtimes").first.fetch("benchmarks").first.fetch("cpu")]
      refute_includes out, "next to"
      assert_includes out, "Compared 0 of 1 benchmark\n"
      assert_includes markdown, "| `a` | not timed |\n| geometric mean (0 of 1) | not timed |\n"
    end
  end

  # A mean whose interval has 1 in it is too close to call, at the run's
  # confidence, and one without an interval says what it is alone.
  def test_how_sure_a_mean_is
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      run = nil
      said = lambda do |interval, confidence = 0.99|
        run = ran(%i[first other], confidence:)
        result = Duel::RuntimeResult.new("a")
        result.n = 1
        result.pairs[%w[baseline candidate]] = {"median" => 1.1, "interval" => interval, "pairs" => 60, "verdict" => "slower", "baseline" => 10,
                                                "candidate" => 11, "unit" => "ns"}
        run.send(:conclude, [result], [])
        run.send(:report, [result], 1.0)
        @out.string.lines.last
      end

      assert_equal "other, next to first: too close to call (the geometric mean of its benchmarks: 1.100 [0.990, 1.222])\n", said.call([0.99, 1.1**2 / 0.99])
      assert_equal "other, next to first: 1.10x slower (the geometric mean of its benchmarks: 1.100 [1.050, 1.152])\n", said.call([1.05, 1.1**2 / 1.05])
      assert_equal "other, next to first: 1.10x slower (the geometric mean of its benchmarks: 1.100)\n", said.call(nil)
      assert_includes said.call([0.99, 1.1**2 / 0.99], 0.5), "too close to call"
      assert_operator report(run).to_h.fetch("runtimes").first.fetch("geometric_mean_interval").first, :<, 1.0
      assert_includes report(run).markdown, "\n| geometric mean | too close to call |\n"
    end
  end

  # What each takes, where that could be measured: a table of its own,
  # with the first runtime's too.
  def test_memory
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      timed(workers, "b|c", 2)
      timed(workers, "just here", 2, only: "candidate")
      workers.resident.default_proc = ->(_, label) { label.start_with?("base") ? 10 << 20 : 41.5 * (1 << 20) }
      workers.code["candidate"] = 50_000
      workers.fail("head-11", "stretch", "b|c", error: Duel::Failed.new("head-11: it crashed\nat"))
      _, out, json, markdown = stub(Duel::Footprint, :duels, ->(*, **) { 1 << 20 }) { runtimes("interpreter", "plain") }

      assert_operator out, :end_with?, <<~OUT

        Memory, once each has done the same work:
          benchmark  interpreter  plain
          a          9.0MB        40.5MB (48KB for code)
          b|c        9.0MB        not measured
      OUT
      assert_includes out, "\nthe memory of b|c on plain wasn't measured: it crashed\nCompared 2 of 3 benchmarks\n"
      assert_includes markdown, "| geometric mean (2 of 3) | 2.00x slower |\n\nMemory, once each has done the same work:\n\n" \
        "| benchmark | interpreter | plain |\n| --- | --- | --- |\n| `a` | 9.0MB | 40.5MB (48KB for code) |\n| `b\\|c` | 9.0MB | not measured |\n\n- `interpreter`"
      assert_includes markdown, "\n- the memory of b\\|c, on plain, wasn't measured: it crashed\n"
      first = {"resident" => 9 << 20, "jit_code" => nil, "unit" => "B", "error" => nil}

      assert_equal [{"name" => "a", "runtimes" => {"interpreter" => first, "plain" => {**first, "resident" => 40.5 * (1 << 20), "jit_code" => 50_000}}},
        {"name" => "b|c", "runtimes" => {"interpreter" => first, "plain" => {**first, "resident" => nil, "error" => "head-11: it crashed\nat"}}}], json.fetch("memory")
    end
  end

  # What --history keeps, and says of what it kept.
  def test_history
    with_fake_workers do |workers|
      kept = File.join(tmpdir, "kept")
      run = lambda do |ratio, at|
        timed(workers, "a", ratio)
        stub(Time, :now, -> { Time.new(2026, 12, at, 1, 2, 3, "+02:00") }) { runtimes("interpreter", "plain", "--history", kept) }
      end
      _, out, json, markdown = run.call(2, 5)

      assert_equal ["2026-12-04T23:02:03Z", nil], json.values_at("at", "commit")
      assert_operator out, :end_with?, "\n\nkept in #{kept}, which has no earlier run with the same interpreter to compare with\n"
      assert_includes markdown, "\n- kept in #{kept}, which"
      refute_includes markdown, "Over time"
      path = File.join(kept, "2026-12-04T230203Z.json")

      assert_equal json, JSON.parse(File.read(path))
      File.write(path, File.read(path).gsub(/("name":"plain","jit":null,"ruby":)"[^"]+"/, '\1"ruby 1.0"'))
      git = ->(*args) { Duel::Spawn.open3(:capture3, "git", "-C", @root, "-c", "user.name=x", "-c", "user.email=x@example.com", *args).first }
      git.call("init", "-q")
      git.call("-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "x")
      _, out, json, markdown = run.call(4, 12)

      assert_equal git.call("rev-parse", "HEAD").chomp, json.fetch("commit")
      assert_operator out, :end_with?, <<~OUT

        Over time, next to interpreter's CPU time:
          benchmark       runtime  2026-12-04    now           since the last
          a               plain    2.00x slower  4.00x slower  2.00x slower
          geometric mean  plain    2.00x slower  4.00x slower  2.00x slower
        plain was ruby 1.0 on 2026-12-04
      OUT
      assert_includes markdown, "\n\nOver time, next to interpreter's CPU time:\n\n| benchmark | runtime | 2026-12-04 | now | since the last |\n" \
        "| --- | --- | --- | --- | --- |\n| `a` | plain | 2.00x slower | 4.00x slower | 2.00x slower |\n" \
        "| geometric mean | plain | 2.00x slower | 4.00x slower | 2.00x slower |\n\n- `"
      assert_operator markdown, :end_with?, "\n- plain was ruby 1.0 on 2026-12-04\n"
      assert_equal 2, Dir.children(kept).size
    end
  end

  def test_history_of_three
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      workers.jit = {"candidate" => "yjit"}
      kept = File.join(tmpdir, "kept")
      _, _, json = runtimes("--history", kept)
      path = Dir[File.join(kept, "*")].first
      File.write(path, File.read(path).gsub(/("name":"(?:plain|yjit)","jit":[^,]+,"ruby":)"[^"]+"/, '\1"ruby 1.0"'))
      _, out, _, markdown = runtimes("--history", kept)
      on = json.fetch("at")[0, 10]

      assert_operator out, :end_with?, "\nyjit was ruby 1.0 on #{on}\nplain was ruby 1.0 on #{on}\n"
      assert_includes markdown, "| no clear change |\n| geometric mean | yjit | 2.00x slower | 2.00x slower | no clear change |\n" \
        "| geometric mean | plain | 2.00x slower | 2.00x slower | no clear change |\n\n- "
    end
  end

  # One that can't be used fails before anything's run, and nothing's kept
  # of a run that compared nothing.
  def test_history_of_nothing
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      File.write(file = File.join(tmpdir, "file"), "")

      assert_equal 2, runtimes("interpreter", "plain", "--history", file).first
      assert_empty workers.made
      assert_equal 0, runtimes("interpreter", "plain", "--history", File.join(tmpdir, "none"), "--filter", "zzz").tap { |_, _, json| assert_equal [nil, nil], json.fetch_values("at", "commit") }.first
      assert_empty Dir.children(File.join(tmpdir, "none"))
    end
  end

  # The guide's workflow runs the benchmarks where it can only read, and
  # writes where it runs none.
  def test_the_guides_workflow
    workflow = File.read(File.expand_path("../docs/runtimes.md", __dir__)).delete("\r")[/^```yaml\n# \.github\/workflows\/runtimes\.yml\n(.*?)^```$/m, 1]
    compare, keep = YAML.safe_load(workflow).fetch("jobs").fetch_values("compare", "keep")

    assert_equal [{"contents" => "read"}, {"contents" => "write"}], [compare, keep].map { |job| job.fetch("permissions") }
    assert_equal ["bundle exec duel runtimes --history tmp/runtimes fixed newest"], compare.fetch("steps").filter_map { |step| step["run"] }.grep(/duel/)
    assert_empty keep.fetch("steps").filter_map { |step| step["run"] }.grep(/ruby|bundle/)
    used = workflow.scan(/uses: (\S+)/).flatten.uniq

    assert_empty used - Dir[File.expand_path("../.github/workflows/*.yml", __dir__)].flat_map { |path| File.read(path).scan(/uses: (\S+)/) }.flatten, "as Duel's own"
  end

  # What the JITs say they did, of the runtimes with one.
  def test_jit_stats
    with_fake_workers do |workers|
      timed(workers, "a", 0.5)
      timed(workers, "b", 0.5)
      workers.jit = {"candidate" => "yjit"}
      after = {"compiled_iseq_count" => 8, "compile_time_ns" => 3_100_000, "vm_insns_count" => 25, "yjit_insns_count" => 975, "side_exit_count" => 2,
               "exit_leave" => 2, "num_send" => 8, "num_send_dynamic" => 1}
      workers.counters["candidate"] = [{"num_send" => 4}, after]
      workers.fail("head-11", "jit", "b", error: Duel::Failed.new("head-11: it crashed"))
      _, out, json, markdown = runtimes("interpreter", "yjit")

      assert_operator out, :end_with?, <<~OUT

        What each JIT compiled, and how its code ran once warm:
          benchmark  runtime  compiled      ran compiled  side exits an iteration  calls not specialized
          a          yjit     8 in 3.1ms    97.5%         2.00 (leave)             20.0%
          b          yjit     not measured
      OUT
      assert_includes out, "\nthe compiling of b on yjit wasn't measured: it crashed\n"
      assert_includes markdown, "\n\nWhat each JIT compiled, and how its code ran once warm:\n\n" \
        "| benchmark | runtime | compiled | ran compiled | side exits an iteration | calls not specialized |\n| --- | --- | --- | --- | --- | --- |\n" \
        "| `a` | yjit | 8 in 3.1ms | 97.5% | 2.00 (leave) | 20.0% |\n| `b` | yjit | not measured |  |  |  |\n\n- `"
      a, b = json.fetch("jit_stats")

      assert_equal({"name" => "a", "runtimes" => {"yjit" => {"compiled" => 8, "compile_seconds" => 0.0031, "ran_compiled" => 0.975, "side_exits" => 2.0,
                                                             "exit_reason" => "leave", "calls_not_specialized" => 0.2, "iterations" => 1,
                                                             "once_warm" => after.merge("num_send" => 4), "stats" => after, "error" => nil}}}, a)
      assert_equal ["b", nil, {}, "head-11: it crashed"], [b.fetch("name"), *b.dig("runtimes", "yjit").values_at("compiled", "stats", "error")]
    end
  end

  # A cell says nothing of what the JIT doesn't count.
  def test_what_a_jit_says
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      cells = ->(after, iterations = 1) { report(ran(%i[first other])).send(:jit_cells, Duel::JITStats.new({}, after, iterations)) }

      assert_equal ["2", "", "", ""], cells.call({"compiled_iseq_count" => 2})
      assert_equal ["2", "", "none", "0.0%"], cells.call({"compiled_iseq_count" => 2, "compile_time_ns" => 0, "side_exit_count" => 4, "exit_a" => 4, "optimized_send_count" => 5,
                                                          "dynamic_send_count" => 0}, 1000)
      assert_equal ["2 in 2.0s", "", "0.01", ""], cells.call({"compiled_iseq_count" => 2, "compile_time_ns" => 2_000_000_000, "side_exit_count" => 5}, 1000)
    end
  end

  # How each warms up, where --cold asks.
  def test_cold
    with_fake_workers do |workers|
      timed(workers, "a", 0.5)
      timed(workers, "b", 2)
      timed(workers, "c", 2)
      workers.laps.update("baseline" => [[4_000_000] * 300], "candidate" => [([9_000_000] * 10) + ([2_000_000] * 300)])
      workers.fail("head-11", "laps", "c", error: Duel::Failed.new("head-11: it crashed"))
      _, out, json, markdown = runtimes("interpreter", "plain", "--cold")

      assert_operator out, :end_with?, <<~OUT

        Warm-up, in new processes:
          benchmark  runtime      steady after  until then    ahead of interpreter after
          a          interpreter  at once
          a          plain        72.0ms        4.50x slower  140.0ms
          b          interpreter  at once
          b          plain        72.0ms        4.50x slower  not faster
          c          interpreter  at once
          c          plain        not measured
      OUT
      assert_includes out, "\nthe warm-up of c on plain wasn't measured: it crashed\n"
      assert_includes markdown, "| 2.00x slower |\n| geometric mean | 1.26x slower |\n\nWarm-up, in new processes:\n\n" \
        "| benchmark | runtime | steady after | until then | ahead of interpreter after |\n| --- | --- | --- | --- | --- |\n" \
        "| `a` | interpreter | at once |  |  |\n| `a` | plain | 72.0ms | 4.50x slower | 140.0ms |\n"
      assert_includes markdown, "\n- the warm-up of c, on plain, wasn't measured: it crashed\n"
      first = {"steady" => true, "seconds" => 0.0, "slowdown" => nil, "ahead_after" => nil, "error" => nil}
      plain = {**first, "seconds" => 0.072, "slowdown" => 4.5}

      assert_equal [["a", first, {**plain, "ahead_after" => 0.14}], ["b", first, plain],
        ["c", first, {"steady" => nil, "seconds" => nil, "slowdown" => nil, "ahead_after" => nil, "error" => "head-11: it crashed"}]],
        json.fetch("warm_up").map { |each| [each.fetch("name"), *each.fetch("runtimes").fetch_values("interpreter", "plain")] }
      assert_empty runtimes("interpreter", "plain")[2].fetch("warm_up")
    end
  end

  def test_what_a_warm_up_says
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      cells = ->(*summary) { report(ran(%i[first other])).send(:warm_up_cells, Duel::WarmUp::Summary.new(*summary), "candidate") }

      assert_equal ["not in 10.0s", "", "too close to call"], cells.call(10.0, false, nil, true, nil)
      assert_equal ["1.0s", "as fast", "at once"], cells.call(1.0, true, 1.001, true, 0.0)
      assert_equal ["999.0ms", "2.00x slower", "not faster"], cells.call(0.999, true, 2.0, false, nil)
      assert_equal ["not measured", "", ""], report(ran(%i[first other])).send(:warm_up_cells, nil, "candidate")
    end
  end

  # After the table of CPU time, where there's one, and a runtime that the
  # benchmark isn't defined on has none.
  def test_memory_of_three
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      workers.resident.default = 5 << 20
      workers.jit = {"candidate" => "yjit"}
      workers.fail("rt03-1", "setup", "a")
      _, out, json = stub(Duel::Footprint, :duels, ->(*, **) { 0 }) { runtimes }

      assert_match(/^  geometric mean .*\n\nMemory, once each has done the same work:\n  benchmark  interpreter  yjit   plain\n  a          5.0MB        5.0MB  not measured\n\nWhat each JIT compiled/, out)
      assert_equal [%w[interpreter yjit]], json.fetch("memory").map { |each| each.fetch("runtimes").keys }
    end
  end

  # One that timed nothing takes no other's mean away.
  def test_one_that_timed_nothing
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      workers.fail("head-1", "setup", "a")
      run = ran(%i[first none one])
      made = report(run).to_h

      assert_equal [nil, 2.0], made.fetch("runtimes").map { |runtime| runtime.fetch("geometric_mean")&.round(3) }
      assert_equal [nil, [2.0, 2.0]], made.fetch("runtimes").map { |runtime| runtime.fetch("geometric_mean_interval")&.map { |bound| bound.round(3) } }
      assert_equal "  geometric mean  not timed  2.00x slower  not timed\n", report(run).text.lines.last
      refute_predicate run, :passed?, "one was compared on nothing"
    end
  end

  # Only CPU time is measured: what a benchmark counts, and its peak
  # memory, aren't, and one that's judged on its counts alone isn't timed.
  def test_counts_and_memory
    with_fake_workers do |workers|
      timed(workers, "a", 2, judge: %w[timed counted peak_memory])
      timed(workers, "counts", 2, judge: %w[counted])
      status, out, json, markdown = runtimes("interpreter", "plain")

      assert_equal 0, status
      assert_empty workers.requests("memory")
      refute(workers.requests("sample").any? { |_, _, args| args.fetch(:count) })
      refute(workers.requests("sample").any? { |_, name, _| name == "counts" })
      assert_match(/^  counts +not timed$/, out)
      assert_includes out, "Compared 1 of 2 benchmarks\n"
      assert_includes markdown, "| `counts` | not timed |\n"
      assert_equal Duel::COUNTS_ONLY, json.fetch("runtimes").first.fetch("benchmarks").last.fetch("iterations")
    end
  end

  # One whose workers don't start keeps none of what the others measured,
  # and one whose Ruby can't be found fails before anything's measured.
  def test_a_runtime_that_doesnt_start
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      made = workers.method(:make)
      start = lambda do |label, *args, **options|
        raise Duel::Failed, "#{label} worker exited while loading\nmore" if options.fetch(:env)["DUEL_RUNTIME"] == "yjit"

        made.call(label, *args, **options)
      end
      stub(Duel::WorkerProcess, :new, start) do
        status, out, json, markdown = runtimes

        assert_equal [1, "failed", ["plain"]], [status, json.fetch("status"), json.fetch("runtimes").map { |each| each.fetch("name") }]
        assert_match(/^ERROR yjit wasn't compared: head-\d worker exited while loading/, out)
        assert_match(/\Ahead-\d worker exited while loading\nmore/, json.fetch("not_compared").fetch("yjit"))
        assert_match(/\n- yjit wasn't compared: head-\d worker exited while loading[^\n]*\n\z/, markdown)
        assert_includes markdown, "| `a` | 2.00x slower |\n"
        workers.made.clear

        assert_equal 2, runtimes("interpreter", "yjit").first
        assert_match(/\Aduel: head-\d worker exited while loading/, @err.string)
        status, _, json = runtimes("interpreter", "yjit", "plain", "--filter", "nope")

        assert_equal [1, {}], [status, json.fetch("not_compared").except("yjit")]
      end
      workers.made.clear

      assert_equal 2, runtimes("interpreter", "plain", "ruby-0.0.1").first
      assert_empty workers.made
      assert_includes @err.string, "the runtime ruby-0.0.1 asks for Ruby ruby-0.0.1"
      assert_empty JSON.parse(File.read(File.join(tmpdir, "r.json"))).fetch("not_compared")
    end
  end

  # One whose Ruby doesn't start is left out too, before any is measured,
  # whatever JIT it asks for.
  def test_a_runtime_whose_ruby_doesnt_start
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      config = "#{NAMED}Duel.configure { |c| c.runtime :jr, ruby: '/jruby', jit: :c1 }"
      stub(Duel::Rubies, :find, ->(ruby, *) { ruby || RbConfig.ruby }) do
        stub(Duel::Rubies, :engine!, ->(ruby, _) { (ruby == File.expand_path("/jruby")) ? raise(Duel::Failed, "no JVM") : "ruby" }) do
          status, out, json, = runtimes("interpreter", "jr", "plain", config: config)

          assert_equal [1, ["plain"], {"jr" => "the runtime jr: no JVM"}],
            [status, json.fetch("runtimes").map { |each| each.fetch("name") }, json.fetch("not_compared")]
          assert_operator out, :start_with?, "\nERROR jr wasn't compared: the runtime jr: no JVM\nComparing"
          workers.made.clear

          assert_equal 2, runtimes("jr", "plain", config: config).first
          assert_equal "duel: the runtime jr: no JVM\n", @err.string
          assert_empty workers.made
        end
      end
    end
  end

  # Where none can be compared, it fails as the first did, whatever was
  # raised, and reports it.
  def test_none_compared
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      config = "#{NAMED}Duel.configure { |c| c.prepare(:version) { |v| raise v.env.fetch('DUEL_RUNTIME') unless v.name == 'base'; {} } }"
      status, _, json = runtimes("interpreter", "plain", "yjit", config: config)

      assert_equal [2, "error", 2, "duel: RuntimeError: plain"], [status, *json.values_at("status", "exit", "message")]
      assert_equal "duel: RuntimeError: plain\n", @err.string
    end
  end

  # Nor does one whose prepare block raises, whatever it raises, lose what
  # the others measured.
  def test_a_runtime_that_isnt_prepared
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      {'raise "no bundle"' => "RuntimeError: no bundle", 'raise LoadError, "no file"' => "LoadError: no file", 'raise Duel::Error, "ours"' => "ours",
       'raise "caf\\xE9"' => "RuntimeError: caf\uFFFD", 'raise Duel::Error, "caf\\xE9"' => "caf\uFFFD"}.each do |raises, why|
        config = "#{NAMED}Duel.configure { |c| c.prepare(:version) { |v| #{raises} if v.env['DUEL_RUNTIME'] == 'yjit'; {} } }"
        status, out, json, = runtimes(config: config)

        assert_equal [1, ["plain"], {"yjit" => why}], [status, json.fetch("runtimes").map { |each| each.fetch("name") }, json.fetch("not_compared")]
        assert_includes out, "\nERROR yjit wasn't compared: #{why}\n"
      end
    end
  end

  # Names and JITs of any length leave both environments as long.
  def test_environments_as_long
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      runtimes("long", "plain", config: 'Duel.configure { |c| c.runtime(:long, jit: :none, options: "-W0") && c.runtime(:plain) }')
      envs = workers.made.map { |*, options| ENV.to_h.merge(options.fetch(:env)).compact }.uniq { |env| env.fetch("DUEL_RUNTIME") }

      assert_equal %w[long plain], envs.map { |env| env.fetch("DUEL_RUNTIME") }.sort
      assert_equal 1, envs.map { |env| [env.size, env.sum { |pair| pair.sum(&:bytesize) }] }.uniq.size
    end
  end

  def test_why
    said = ["head-12 worker exited", "base-1: X: oops\n  at", "Duel::Failed: head-1: oops"].map { |error| Duel::RuntimeComparison.why(error) }

    assert_equal ["worker exited", "X: oops", "Duel::Failed: head-1: oops"], said
  end

  def test_too_close_to_call
    result = Duel::Result.new("a")
    result.timed["cpu"] = {"verdict" => "unsettled", "median" => 1.5}

    assert_equal "too close to call", Duel::RuntimeComparison.verdict(result)
    assert_equal ["1.01x slower", "1.01x faster", "as fast", "as fast"], [1.006, 0.994, 1.004, 0.996].map { |ratio| Duel::RuntimeComparison.speed(ratio) }
  end

  def test_past_the_time_limit
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      status, out, json, markdown = runtimes("interpreter", "plain", "--time-limit", "0.000001")

      assert_equal 1, status
      assert_includes out, "\nTIME LIMIT: the run measured for longer than "
      assert_equal ["a"], json.fetch("runtimes").first.fetch("cut_short").fetch("unmeasured")
      assert_includes out, "\nERROR a: not measured: the run reached its time limit"
      assert_includes markdown, "\n- a: not measured: the run reached its time limit"
      assert_includes markdown, "\n- the run measured for longer than "
    end
  end

  # --list says which benchmarks it would compare, and which a runtime
  # doesn't have.
  def test_list
    with_fake_workers do |workers|
      timed(workers, "a", 2, file: File.join(File.realpath(tmpdir), "project", "duel", "a_duel.rb"))
      timed(workers, "only", 2, only: "candidate")
      argv = %w[runtimes --list interpreter plain]
      dir = FileUtils.mkdir_p(File.join(tmpdir, "project")).first
      File.write(File.join(dir, ".duel.rb"), NAMED)

      assert_equal 0, Dir.chdir(dir) { cli(*argv).run }
      assert_equal ["a\tduel/a_duel.rb\n", "  not compared: only, which isn't defined on interpreter\n"], [@out.string, @err.string]
      assert_equal 2, Dir.chdir(dir) { cli(*argv, "--history", "h").run }
      assert_equal "duel: invalid option: --history (--list measures nothing to keep)\n", @err.string
      assert_equal 2, workers.made.size
      workers.fail("rt03-1", "new", error: Duel::Failed.new("rt03-1 worker exited"))

      assert_equal 0, Dir.chdir(dir) { cli(*argv, "yjit").run }
      assert_equal "a\tduel/a_duel.rb\n", @out.string
      assert_match(/\A\nERROR yjit wasn't compared: rt03-1 worker exited/, @err.string)
    end
  end

  def test_nothing_to_compare
    with_fake_workers do |workers|
      outputs = File.join(tmpdir, "outputs")
      status, out, json, markdown = runtimes("interpreter", "plain", env: {"GITHUB_OUTPUT" => outputs})

      refute_path_exists outputs, "it comments on nothing"
      assert_equal [0, "duel: no benchmark to compare\n"], [status, out.lines.last]
      assert_equal ["runtimes", "nothing_to_compare", "duel: no benchmark to compare", nil, nil, []],
        json.values_at("kind", "status", "message", "root", "baseline", "runtimes")
      assert_equal [0, %w[kind root baseline runtimes]], [json.fetch("exit"), json.keys & %w[kind root baseline runtimes]]
      assert_equal [[], [], [], {}], json.values_at("runtimes", "pairs", "memory", "not_compared")
      assert_equal [[], []], json.values_at("warm_up", "jit_stats")
      assert_empty json.fetch("pairs")
      assert_equal "### ⬜ Duel: nothing to compare\n", markdown.lines.first
      timed(workers, "a", 2)

      assert_equal "duel: no benchmark to compare that matches --filter\n", runtimes("interpreter", "plain", "--filter", "nope")[1].lines.last
      timed(workers, "only", 2, only: "candidate")

      refute_includes runtimes("interpreter", "plain", "--filter", "only")[1], "no benchmark to compare"
      _, out, json = runtimes("interpreter", "plain", "--exclude", "only")

      refute_includes out, "only"
      assert_equal %w[a], json.fetch("runtimes").first.fetch("benchmarks").map { |benchmark| benchmark.fetch("name") }
      assert_equal "duel: no benchmark to compare that doesn't match --exclude\n", runtimes("interpreter", "plain", "--exclude", "a|only")[1].lines.last
    end
  end

  def test_what_it_cant_compare
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      {[] => "no runtimes to compare: give two (duel runtimes +yjit +zjit, say), or name them in .duel.rb (c.runtime)",
       %w[+yjit +yjit +zjit] => "+yjit given more than once",
       %w[+yjit +zjit +yjit +zjit] => "+yjit, +zjit given more than once"}.each do |argv, said|
        assert_equal 2, runtimes(*argv, config: "").first
        assert_equal "duel: #{said}\n", @err.string
        assert_equal [2, nil], JSON.parse(File.read(File.join(tmpdir, "r.json"))).values_at("exit", "root")
      end
      skipped = "Duel.configure { |c| c.measure(\"cpu\", skip: true) }"

      assert_equal 2, runtimes("+none", "+yjit", config: skipped).first
      assert_equal "duel: duel runtimes compares CPU time, which c.measure(\"cpu\", skip: true) leaves out\n", @err.string
      assert_empty workers.made
    end
  end

  def test_options_that_are_duels
    {%w[--base x] => "--base", ["--base", "."] => "--base", %w[--force --ruby x] => "--force, --ruby", %w[--runtime x] => "--runtime"}.each do |argv, said|
      assert_equal 2, cli("runtimes", *argv).run
      assert_equal "duel: invalid option: #{said} (duel runtimes compares one tree on the runtimes it's given)\n", @err.string
    end
  end

  # A runtime may be named as one of duel's own commands is.
  def test_a_runtime_named_as_a_command
    %w[init comment mark-passed badge clean base].each do |name|
      assert_equal 2, cli("runtimes", name, "--force").run
      assert_includes @err.string, "invalid option: --force (duel runtimes compares"
    end
  end

  def test_help
    help = Duel::Command::Runtimes.new([]).send(:parser, Duel::Settings.defaults).help

    assert_operator help, :start_with?, "Usage: duel runtimes [options] [RUNTIME...]\n"
    assert_match(/^ +--cold +Measure how/, help)
    assert_match(/^ +--history DIR +Keep the/, help)
    assert_includes help, "--memory-limit"
  end

  # A run on runtimes of those names (or those it's given), that ran.
  def ran(runtimes, config: Duel::Config.new(tmpdir), processes: 5, **set)
    runtimes = runtimes.map { |each| each.is_a?(Symbol) ? Duel::Runtime.new(each.to_s) : each }
    Duel::RuntimeRun.new(config, settings(processes:, **set), runtimes, out: (@out = StringIO.new)).tap(&:run)
  end

  def report(run) = Duel::RuntimeReport.new(run, exit: 0, at: Time.at(0))

  def test_its_tree
    config = Duel::Config.new(tmpdir)
    root = ->(dir) { Duel::RuntimeRun.new(config, settings(candidate_dir: dir), [], out: StringIO.new).root }

    assert_equal [tmpdir, File.expand_path("/other"), File.join(Dir.pwd, "lib")], [nil, "/other", "lib"].map(&root)
  end

  # With more than three, the pairs without the first are in the JSON
  # alone.
  def test_many_runtimes
    with_fake_workers do |workers|
      workers.per_iteration.update("candidate" => 50_000, "runtime 3" => 200_000, "runtime 4" => 400_000)
      workers.benchmark("a")
      workers.benchmark("b")
      run = ran(%i[first second third fourth])
      pairs = [%w[first second], %w[first third], %w[first fourth], %w[second third], %w[second fourth], %w[third fourth]]
      named = ->(comparisons) { comparisons.map { |each| [each.baseline.name, each.candidate.name] } }

      assert_equal [pairs, pairs.first(3), pairs.first(3), pairs.last(3)], [run.comparisons, run.with_first, run.shown, run.others].map(&named)
      assert_includes @out.string, " on second, third and fourth with first, in "
      assert_equal [["a", "2.00x faster", "2.00x slower", "4.00x slower"]], [report(run).text.lines[3].split(/  +/).drop(1).map(&:strip)]
      assert_equal "  benchmark       second        third         fourth\n", report(run).text.lines[2]
      assert_equal [["second", "third", 4.0], ["second", "fourth", 8.0], ["third", "fourth", 2.0]],
        report(run).to_h.fetch("pairs").map { |pair| [pair.fetch("baseline"), pair.fetch("name"), pair.fetch("geometric_mean").round(3)] }
      refute_includes @out.string, "next to second"
      assert_same run.runtimes.fetch("baseline"), run.first
    end
  end

  # What not every runtime has is said of those that don't, in each pair.
  def test_what_one_of_three_doesnt_have
    with_fake_workers do |workers|
      %w[a b c].each { |name| workers.benchmark(name) }
      workers.define_singleton_method(:benchmarks) { |side = nil| super(side).except(*{"candidate" => %w[c], "runtime 3" => %w[b]}[side]) }
      workers.broken["runtime 3"] = {"duel/b.rb" => "LoadError: no b"}
      workers.broken["candidate"] = {"duel/c.rb" => "LoadError: no c"}
      pure = Duel::Runtime.new("pure", bundle: :pure_ruby)
      run, hash = stub(Duel::BundledGems, :of, ->(_) { [[], ["json"]] }) do
        with_env("BUNDLE_GEMFILE" => "/Gemfile") { ran([Duel::Runtime.new("first"), Duel::Runtime.new("second"), pure]).then { |all| [all, report(all).to_h] } }
      end

      assert_equal [%w[a b], %w[a c], %w[a]], run.comparisons.map { |comparison| comparison.results.map(&:name) }
      assert_equal [[2, 3], [2, 3], [1, 3]], run.comparisons.map(&:coverage)
      assert_equal "  b                        same               not compared       not compared\n", report(run).text.lines[4]
      assert_equal [{"first" => {}, "second" => {"duel/c.rb" => "LoadError: no c"}}, {"first" => {}, "pure" => {"duel/b.rb" => "LoadError: no b"}}],
        hash.fetch("runtimes").map { |each| each.fetch("not_loaded") }
      assert_equal [{"first" => [], "second" => []}, {"first" => [], "pure" => ["json"]}], hash.fetch("runtimes").map { |each| each.fetch("gems_left_out") }
    end
  end

  # Means are of what's timed on every runtime.
  def test_means_of_the_same_benchmarks
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.benchmark("b") { |side, n, _| {"timed" => {"cpu" => n * ((side == "candidate") ? 900_000 : 100_000)}, "counted" => {}, "heap" => 0} }
      workers.fail("rt03-1", "setup", "b")
      run = ran(%i[first second third])

      assert_equal %w[a], run.timed_everywhere
      assert_equal [1.0, 1.0, 1.0], run.comparisons.map { |comparison| comparison.mean(%w[a]).ratio.round(3) }
      assert_in_delta 3.0, run.comparisons.first.mean(%w[a b]).ratio
    end
  end

  # A benchmark that fails on every one says so once on its line, and one
  # that fails on one at random is an error of its own.
  def test_failures_on_several
    with_fake_workers do |workers|
      %w[a b].each { |name| workers.benchmark(name) }
      %w[base-1 head-1 rt03-1].each { |label| workers.fail(label, "setup", "a") }
      run = ran(%i[first second third])

      assert_match(/^  a +error$/, @out.string)
      assert_includes report(run).markdown, "### 🟢 Duel: 1 benchmark failed\n"
      result = Duel::RuntimeResult.new("b")
      heading = lambda do |unable|
        result.failures["candidate"] = Duel::RuntimeResult::Failure.new("head-1: oops", unable)
        run.send(:conclude, [result], [])
        report(run).markdown.lines.first
      end

      assert_equal ["### 🟢 Duel: 1 benchmark failed\n", "### 🟢 Duel: second, third compared with first\n"], [false, true].map(&heading)
      assert_equal [["b", "second", "head-1: oops", true]], run.failed
    end
  end

  # A worker of each is started to see what they take, and one that
  # doesn't start is left out there and then.
  def test_fits_those_that_start
    with_fake_workers do |workers|
      workers.benchmark("a")
      workers.fail("rt03-1", "new", error: Duel::Failed.new("rt03-1 worker exited"))
      free = 17 << 30
      run = stub(Duel::Memory, :available, -> { free -= 1 << 30 }) { ran(%i[first second third], jobs: 2, processes: 8, fit: %i[jobs processes]) }

      assert_equal({"third" => "rt03-1 worker exited"}, run.left_out.transform_values { |why| why.partition(". ").first })
      assert_match(/\A\nERROR third wasn't compared: rt03-1 worker exited.*\nA worker of each version takes .*\nComparing /, @out.string)
      assert_equal %w[first second], run.runtimes.each_value.map(&:name)
    end
  end

  # Without the first, there's nothing to compare the rest with.
  def test_the_first_left_out
    with_fake_workers do |workers|
      workers.benchmark("a")
      config = Duel::Config.new(tmpdir)
      fails = %w[rt03 base]
      config.prepare(:version) { |version| fails.include?(version.name) ? raise(version.name) : {} }

      assert_equal "RuntimeError: base", assert_raises(Duel::Error) { ran(%i[first second third fourth], config:) }.message
      fails.replace(%w[head rt03])
      error = assert_raises(Duel::Error) { ran(%i[first second third], config:) }

      assert_equal ["RuntimeError: head", "\nERROR second wasn't compared: RuntimeError: head\n"], [error.message, @out.string]
      assert_empty workers.made
    end
  end

  # What nothing set is the default of the runtimes' Rubies.
  def test_defaults_by_the_runtimes_engines
    with_fake_workers do |workers|
      workers.benchmark("a")
      engines = %w[ruby ruby jruby]
      run = stub(Duel::Rubies, :engine!, ->(*) { engines.shift || "ruby" }) { ran(%i[first second third], timeout: 1.0, by_engine: %i[timeout]) }

      assert_in_delta 300.0, run.settings.timeout
    end
  end

  # One that a runtime can't run is compared on the others.
  def test_a_gap_in_one_of_three
    with_fake_workers do |workers|
      workers.per_iteration.update("candidate" => 50_000, "runtime 3" => 200_000)
      %w[a b].each { |name| workers.benchmark(name) }
      workers.fail("base-1", "setup", "a")
      run = ran(%i[first second third])
      hash = report(run).to_h

      assert_predicate run, :passed?
      assert_equal [["a", "first", "base-1: RuntimeError: oops", true]], run.failed
      assert_equal %w[b], run.timed_everywhere
      assert_match(/^  a .*s n=\d+ +second not compared, third not compared$/, @out.string)
      assert_equal "  a                        not compared  not compared  4.00x slower\n", report(run).text.lines[3]
      assert_equal [[1, 2], [1, 2], [2, 2]], run.comparisons.map(&:coverage)
      assert_equal %w[first first], hash.fetch("runtimes").map { |each| each.fetch("benchmarks").first.fetch("cant_run_on") }
      assert_nil hash.fetch("pairs").first.fetch("benchmarks").first.fetch("cant_run_on")
      assert_includes report(run).markdown, " compared with first\n"
    end
  end

  # Names and notes are as Markdown takes them.
  def test_a_report
    with_fake_workers do |workers|
      long = "a | benchmark whose name is longer than the mean's"
      timed(workers, long, 4)
      timed(workers, "fails", 1)
      %w[head-1 base-1 rt03-1].each { |label| workers.fail(label, "setup", "fails", error: Duel::Failed.new("#{label}: <b>one\ntwo")) }
      workers.jit = {"candidate" => "yjit", "runtime 3" => "zjit"}
      run = ran([Duel::Runtime.new("in_terpreter", jit: :none), Duel::Runtime.new("y_jit_", jit: :yjit), Duel::Runtime.new("z", jit: :zjit)])
      hash = report(run).to_h

      assert_equal ["none", "yjit", "zjit"], [hash.fetch("baseline"), *hash.fetch("runtimes")].map { |each| each.fetch("jit") }
      benchmarks = hash.fetch("runtimes").last.fetch("benchmarks").to_h { |each| [each.fetch("name"), each] }

      assert_equal [nil, "Duel::Failed: base-1: <b>one\ntwo"], benchmarks.fetch("fails").values_at("cpu", "error")
      assert_equal "  benchmark#{" " * (long.size - 9)}  y_jit_        z             z next to y_jit_\n", report(run).text.lines[2]
      markdown = report(run).markdown

      assert_includes markdown, "| #{Duel::Report.code(Duel::Report.cell(long))} | 4.00x slower | 4.00x slower | same |\n"
      assert_includes markdown, "\n- #{Duel::Report.escape("fails, on in_terpreter: Duel::Failed: base-1: <b>one")}\n"
      refute_includes markdown, "<b>"
      refute_match(/one\n\n/, markdown, "a list, unbroken")
      assert_equal "### 🟢 Duel: 1 benchmark failed\n", markdown.lines.first
      assert_includes @out.string, "  z: #{RUBY_DESCRIPTION}, jit: zjit\n"
      heading = report(ran([Duel::Runtime.new("in_terpreter"), Duel::Runtime.new("y_jit_")], filter: /\|/)).markdown.lines.first

      assert_equal "### 🟢 Duel: #{Duel::Report.escape("y_jit_ compared with in_terpreter")}\n", heading
    end
  end

  # --candidate's tree, in place of the project's.
  def test_another_tree
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      other = FileUtils.mkdir_p(File.join(tmpdir, "other")).first
      _, _, json = runtimes("interpreter", "plain", "--candidate", other)

      assert_equal other, json.fetch("root")
      assert_equal [other], workers.made.map { |_, root| root }.uniq
    end
  end

  def test_builds_the_tree
    with_fake_workers do |workers|
      timed(workers, "a", 2)
      built = []
      stub(Duel::Baseline, :build, ->(config, dir, what) { built << [config.class, File.realpath(dir), what] }) do
        runtimes("interpreter", "plain")
        runtimes("interpreter", "plain", "--candidate", tmpdir)
      end

      assert_equal [[Duel::Config, @root, "the tree"], [Duel::Config, File.realpath(tmpdir), "the tree"]], built
    end
  end
end
