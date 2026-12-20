# frozen_string_literal: true

require_relative "test_helper"
require "duel/memory_watch"

class MemoryWatchTest < DuelTest
  cover "Duel::MemoryWatch*"

  GB = 1 << 30

  Worker = Struct.new(:label, :resident)

  def setup
    super
    @workers = [Worker.new("base-1", GB), Worker.new("head-1", 2 * GB)]
  end

  def watch(**options) = Duel::MemoryWatch.new(@workers, **options)

  def test_what_they_may_take
    assert_equal 5, watch(limit: 5).limit
    assert_equal 23 * GB, watch(available: -> { 20 * GB }).limit, "what they have, and what's available"
    assert_equal 13 * GB, watch(available: -> { 20 * GB }, jobs: 2).limit, "a lane's share of it"
    assert_equal 12 * GB, watch(available: -> { GB }).limit, "four times what they started with"
    assert_equal 12 * GB, watch(available: -> {}).limit, "where nothing says what's available"
    assert_equal 12 * GB, stub(Duel::Memory, :available, -> {}) { watch.limit }
    assert_equal 23 * GB, stub(Duel::Memory, :available, -> { 20 * GB }) { watch.limit }
    @workers.first.resident = nil

    assert_equal 8 * GB, watch(available: -> { 0 }).limit
    @workers.last.resident = nil

    assert_equal 0, watch(available: -> {}).limit
  end

  # Those killed for what they took are left out from then on.
  def test_goes_on_without_those_killed
    watch = watch(limit: 2 * GB)
    base, head = @workers

    assert_equal [GB, 2 * GB, 3 * GB, 0], [[base], [head], [base, head], []].map { |workers| watch.taken(workers) }
    assert_raises(Duel::TooMuchMemory) { watch.check(base) }
    watch.forget([head])

    assert_nil watch.over
    assert_nil watch.check(base)
    assert_nil watch.check(head), "no longer one of them"
    assert_equal GB, watch.taken([base])
  end

  # What's available is read once, when it's first needed.
  def test_reads_whats_available_once
    readings = [20 * GB, 0]
    watch = watch(available: -> { readings.shift })

    assert_equal 2, readings.size
    2.times { assert_equal 23 * GB, watch.limit }
    assert_equal [0], readings
  end

  def test_checks_them_together
    watch = watch(limit: 4 * GB)
    watch.check(@workers.first)
    @workers.each { |worker| worker.resident = 2 * GB }
    @workers.each { |worker| watch.check(worker) }

    assert_nil watch.over, "as much as they may"
    @workers.last.resident = 2 * GB + (GB / 4)
    watch.check(@workers.first)
    error = assert_raises(Duel::TooMuchMemory) { watch.check(@workers.last) }

    assert_equal "its workers take 4.2 GB, more than the 4.0 GB they may (head-1 alone takes 2.2 GB): it keeps what it makes, or the Ruby " \
      "doesn't collect its garbage. If it needs that much, raise the limit (--memory-limit), or run fewer workers (--processes, --jobs)", error.message
    assert_same error, watch.over
    assert_kind_of Duel::Failed, error
  end

  # Nor one that's not among them, nor one it can't tell of.
  def test_what_it_leaves_be
    watch = watch(limit: 4 * GB)
    watch.check(Worker.new("head-2", 9 * GB))
    @workers.first.resident = nil
    watch.check(@workers.first)
    @workers.last.resident = 3 * GB
    watch.check(@workers.last)

    assert_nil watch.over, "base-1 has what it had"
    @workers.last.resident = (3 * GB) + 1

    assert_raises(Duel::TooMuchMemory) { watch.check(@workers.last) }
  end
end
