# frozen_string_literal: true

require_relative "test_helper"

# One of the suite's scripts, loaded for its block.
class ScriptTest < PluginTest
  cover "Duel::RubyBench::Script*"

  Script = Duel::RubyBench::Script

  # What a script did, and what the tests' scripts add to.
  RAN = [] #: Array[untyped]

  def setup
    super
    RAN.clear
  end

  # What the block returns, with Ruby's warnings off.
  def quietly
    verbose, $VERBOSE = $VERBOSE, nil
    yield
  ensure
    $VERBOSE = verbose
  end

  def script(body, name = "a.rb") = File.join(tmpdir, name).tap { |path| File.write(path, body) }

  def test_a_script
    run = Script.load(script("run_benchmark(3) { ScriptTest::RAN << 1 }\nScriptTest::RAN << 2\n"))

    assert_equal [1, 2], RAN, "its block once, and then what checks it"
    run.call

    assert_equal [1, 2, 1], RAN
  end

  def test_one_left_cold
    run = Script.load(script("ScriptTest::RAN << 0\nrun_benchmark(3) { ScriptTest::RAN << 1 }\nScriptTest::RAN << 2\n"), check: false)

    assert_equal [0], RAN
    run.call

    assert_equal [0, 1], RAN
  end

  # One's constants and methods aren't another's.
  def test_two_alike
    one, another = %w[a b].map { |name| Script.load(script("N = #{name.dump}\ndef work = N\nrun_benchmark(1) { ScriptTest::RAN << work }\n", "#{name}.rb")) }
    [one, another, one].each(&:call)

    assert_equal %w[a b a b a], RAN
    refute Object.const_defined?(:N)
  end

  # As one it's loaded as would be: in its file, which may name those next
  # to it, with a self that has no singleton class, which would slow YJIT.
  def test_where_its_run
    File.write(File.join(tmpdir, "beside.rb"), "ScriptTest::RAN << :beside\n")
    path = script("# frozen_string_literal: true\nrequire_relative 'beside'\nScriptTest::RAN << __FILE__ << __dir__ << __LINE__ << self << 'é'\n" \
                  "run_benchmark(1) { }\n")
    Script.load(path)
    beside, file, dir, line, its, text = RAN

    assert_equal [:beside, path, 3, "é"], [beside, file, line, text]
    assert_equal File.realpath(tmpdir), File.realpath(dir)
    assert_predicate text, :frozen?
    assert_empty its.singleton_methods
    assert_same Object, its.class.superclass
    refute_predicate its.class, :singleton_class?
  end

  # Whatever the locale, or the code page, says.
  def test_one_in_utf8
    was = Encoding.default_external
    quietly { Encoding.default_external = Encoding::US_ASCII }
    Script.load(script("ScriptTest::RAN << 'é'.length\nrun_benchmark(1) { }\n"))

    assert_equal [1], RAN
  ensure
    quietly { Encoding.default_external = was }
  end

  # Two that require files which define the same constant, say, with the
  # warnings as they were after each, even one that fails.
  def test_no_warnings
    was, $VERBOSE = $VERBOSE, true
    path = script("Object.const_set(:ScriptTestTwice, 1)\nrun_benchmark(1) { ScriptTest::RAN << $VERBOSE }\n")

    assert_silent { 2.times { Script.load(path) } }
    assert_equal [nil, nil, true], [*RAN, $VERBOSE]
    assert_raises(ZeroDivisionError) { Script.load(script("1 / 0")) }
    assert $VERBOSE
  ensure
    $VERBOSE = was
    Object.send(:remove_const, :ScriptTestTwice)
  end

  # As main does, unlike any other object.
  def test_one_that_defines_a_method
    Script.load(script("define_method(:twice) { |n| n * 2 }\nrun_benchmark(1) { ScriptTest::RAN << twice(2) << self }\n"))

    assert_equal 4, RAN.first
    assert_raises(NoMethodError) { RAN.last.define_method(:a) { nil } }
    refute_respond_to self, :twice
  end

  # Each is run from where it was, with the same random numbers, and no
  # arguments, and leaves all that but the numbers as it was.
  def test_what_its_run_with
    Dir.chdir(tmpdir) do
      here = Dir.pwd
      ARGV.replace(%w[x y])
      Dir.mkdir("in")
      2.times { Script.load(script("ScriptTest::RAN << [ARGV.dup, rand(1 << 40), Dir.pwd]\nARGV << 'z'\nDir.chdir 'in'\nrun_benchmark(1) { }\n")) }

      assert_equal [[[], Random.new(1337).rand(1 << 40), here]], RAN.uniq
      assert_equal [%w[x y], here], [ARGV, Dir.pwd]
      assert_raises(ZeroDivisionError) { Script.load(script("ARGV << 'z'\nDir.chdir 'in'\n1 / 0")) }
      assert_equal [%w[x y], here], [ARGV, Dir.pwd]
    ensure
      ARGV.clear
    end
  end

  def test_one_that_runs_none
    Script.load(script("run_benchmark(1) { }"))
    path = script("1 + 1")

    assert_equal "#{path} runs no benchmark", assert_raises(Duel::Error) { Script.load(path) }.message
  end

  # As the suite's: frozen, all through, where there are Ractors.
  def test_make_shareable
    Script.load(script(<<~RUBY))
      made = [+"a"]
      copied = make_shareable([+"b"], copy: true)
      ScriptTest::RAN << make_shareable(made).equal?(made) << made.first.frozen? << copied
      run_benchmark(1) { }
    RUBY

    assert_equal [true, defined?(Ractor.make_shareable) ? true : false, ["b"]], RAN
    original = [+"c"]
    Object.new.send(:make_shareable, original, copy: true)

    refute_predicate original, :frozen?, "a copy is"
  end

  # And as it is, where there are none (JRuby, say).
  def test_without_ractors
    ractor = Object.send(:remove_const, :Ractor) if defined?(Ractor)
    made = [+"a"]

    assert_same made, Object.new.send(:make_shareable, made)
    refute_predicate made, :frozen?
  ensure
    Object.const_set(:Ractor, ractor) if ractor
  end

  def test_private = assert_raises(NoMethodError) { 1.run_benchmark(1) { nil } }
end
