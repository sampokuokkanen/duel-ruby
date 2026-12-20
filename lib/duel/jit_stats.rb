# frozen_string_literal: true

module Duel
  # What a runtime's JIT (YJIT or ZJIT) says it did for a benchmark (see
  # RuntimeLane#ask_jit): its counters, by name, once the benchmark was
  # warm (+before+) and some +iterations+ later (+after+), or why it
  # couldn't be asked (+error+). Each JIT has its own names, and more of
  # them with each Ruby, so what this one doesn't count is nil.
  # @api private
  JITStats = Struct.new(:before, :after, :iterations, :error)

  class JITStats
    # The options that have CRuby count, by JIT: quietly, or it prints them
    # all as it ends. They slow the code down. (To ZJIT, =quiet would be a
    # file to write them to.)
    OPTIONS = {"yjit" => "--yjit-stats=quiet", "zjit" => "--zjit-stats-quiet"}.freeze

    # The counters of the calls that each JIT specialized, and of those that
    # it couldn't, so that each looks its method up as it runs. Neither
    # counts the other's.
    CALLS = {"num_send" => "num_send_dynamic", "optimized_send_count" => "dynamic_send_count"}.freeze

    # What the counters of side exits by their reason start with.
    REASON = /\Aexit_/

    # How many methods and blocks it compiled, from the start.
    def compiled = after["compiled_iseq_count"]

    # The seconds it took to.
    def compile_seconds = after["compile_time_ns"]&.fdiv(1_000_000_000)

    # How much of the benchmark's bytecode ran compiled once it was warm,
    # from 0 to 1. (YJIT counts what the interpreter runs up to Ruby 3.4.)
    def ran_compiled
      interpreted = gained["vm_insns_count"] or return
      compiled = gained.fetch("yjit_insns_count")
      compiled.fdiv(compiled + interpreted)
    end

    # How many times an iteration left compiled code for the interpreter,
    # as the code met what it wasn't compiled for.
    def side_exits = gained["side_exit_count"]&.fdiv(iterations)

    # What most of them were for (ZJIT), or at (YJIT: a bytecode
    # instruction), or nil where there were none.
    def exit_reason
      reasons = gained.select { |name, count| name.match?(REASON) && count.positive? }
      reasons.key(reasons.values.max)&.sub(REASON, "")
    end

    # How many of its calls it couldn't specialize, from 0 to 1, or nil
    # where it made none.
    def unspecialized
      specialized = CALLS.keys.find { |name| gained.key?(name) } or return
      dynamic = gained.fetch(CALLS.fetch(specialized))
      calls = gained.fetch(specialized) + dynamic
      dynamic.fdiv(calls) if calls.positive?
    end

    # What each counter gained in those iterations.
    def gained
      @gained ||= after.filter_map { |name, count| [name, count - before.fetch(name, 0)] if count.instance_of?(Integer) }.to_h
    end
  end
end
