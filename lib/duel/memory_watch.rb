# frozen_string_literal: true

require_relative "../duel"
require_relative "memory"

module Duel
  # Watches the memory a lane's workers take between their samples, and
  # fails with TooMuchMemory once they take more than the machine can
  # spare: a benchmark that keeps every object it makes, or a Ruby whose
  # garbage collector frees little yet, would take all there is, and the
  # machine would swap, or a CI job be lost.
  # @api private
  class MemoryWatch
    # With no limit set, how many times what the workers took as they
    # started they may take, however little the machine has available: what
    # it says is a guess (macOS's leaves out what it could compress), and
    # workers grow as a JIT compiles (see Runner::JIT_GROWTH), so fewer
    # would fail benchmarks that only just fit.
    GROWN = 4

    # What made #check fail, if it has.
    attr_reader :over

    # +workers+, just started, may take +limit+ bytes together, or with
    # none, what they've taken and a lane's share (one of +jobs+) of what's
    # still +available+, or GROWN times what they've taken, if that's more.
    def initialize(workers, limit: nil, jobs: 1, available: -> { Memory.available })
      @lock = Mutex.new
      @taken = workers.to_h { |worker| [worker.label, worker.resident || 0] }
      @started = @taken.values.sum
      @limit = limit
      @jobs = jobs
      @available = available
    end

    # The most bytes they may take, together. (What's available is read as
    # it's first asked for, with every worker started.)
    def limit = @limit ||= [@started + (@available.call.to_i / @jobs), @started * GROWN].max

    # Notes what +worker+ takes now, and fails if that makes it more than
    # they may take, together. (Read of one, each time: the others' is as
    # it was after their own last samples.) It's nothing to a worker that
    # isn't one of them (a fresh one, for peak memory), nor where what it
    # takes can't be told.
    def check(worker)
      return unless @taken.key?(worker.label)

      taken = worker.resident or return
      all = noted(worker, taken)
      raise @over = TooMuchMemory.new(said(all)) if all > limit
    end

    # What +workers+ took when each was last read, in all.
    def taken(workers) = @taken.fetch_values(*workers.map(&:label)).sum

    # Leaves +workers+ out from now on, as they've been killed for what
    # they took: the rest go on with what they may take.
    def forget(workers)
      workers.each { |worker| @taken.delete(worker.label) }
      @over = nil
    end

    private

    # What they all take, with +worker+ taking +taken+.
    # mutant:disable -- the lock is for workers' threads, which a test can't race
    def noted(worker, taken)
      @lock.synchronize do
        @taken[worker.label] = taken
        @taken.values.sum
      end
    end

    def said(all)
      label, most = @taken.max_by { |_, taken| taken } #: [String, Integer]
      "its workers take #{Memory.gigabytes(all)} GB, more than the #{Memory.gigabytes(limit)} GB they may (#{label} alone takes " \
        "#{Memory.gigabytes(most)} GB): it keeps what it makes, or the Ruby doesn't collect its garbage. If it needs that much, raise the " \
        "limit (--memory-limit), or run fewer workers (--processes, --jobs)"
    end
  end
end
