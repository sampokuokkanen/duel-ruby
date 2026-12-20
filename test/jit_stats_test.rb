# frozen_string_literal: true

require_relative "test_helper"
require "duel/jit_stats"

# What a JIT's counters say, from what each names them.
class JITStatsTest < DuelTest
  cover "Duel::JITStats*"

  def stats(before, after, iterations = 100) = Duel::JITStats.new(before, after, iterations)

  YJIT = {"compiled_iseq_count" => 8, "compile_time_ns" => 3_500_000, "vm_insns_count" => 1500, "yjit_insns_count" => 5000, "side_exit_count" => 250,
          "exit_branchif" => 60, "exit_leave" => 40, "exit_send" => 2, "num_send" => 300, "num_send_dynamic" => 100, "ratio_in_yjit" => 97.1, "cfunc_calls" => {"a" => 1}}.freeze

  def test_yjits
    said = stats({"vm_insns_count" => 1000, "yjit_insns_count" => 3500, "side_exit_count" => 200, "exit_leave" => 5, "exit_branchif" => 50, "num_send" => 100,
                "num_send_dynamic" => 50}, YJIT)

    assert_equal [8, 0.0035, 0.75, 0.5, "leave", 0.2], [said.compiled, said.compile_seconds, said.ran_compiled, said.side_exits, said.exit_reason, said.unspecialized]
    assert_equal({"compiled_iseq_count" => 8, "compile_time_ns" => 3_500_000, "vm_insns_count" => 500, "yjit_insns_count" => 1500, "side_exit_count" => 50,
                  "exit_leave" => 35, "exit_branchif" => 10, "exit_send" => 2, "num_send" => 200, "num_send_dynamic" => 50}, said.gained, "whole numbers alone")
  end

  def test_zjits
    said = stats({"optimized_send_count" => 10}, {"compiled_iseq_count" => 2, "side_exit_count" => 300, "exit_compile_error" => 300, "exit_other" => 0, "optimized_send_count" => 60,
                                      "dynamic_send_count" => 50, "an_exit_of" => 900})

    assert_equal [2, nil, nil, 3.0, "compile_error", 0.5], [said.compiled, said.compile_seconds, said.ran_compiled, said.side_exits, said.exit_reason, said.unspecialized]
  end

  # What it doesn't count, or has none of.
  def test_what_it_doesnt_say
    none = stats({}, {})

    assert_equal [nil] * 6, [none.compiled, none.compile_seconds, none.ran_compiled, none.side_exits, none.exit_reason, none.unspecialized]
    idle = stats(YJIT, YJIT.merge("yjit_insns_count" => 5001))

    assert_equal [1.0, 0.0, nil, nil], [idle.ran_compiled, idle.side_exits, idle.exit_reason, idle.unspecialized]
  end

  def test_options
    assert_equal({"yjit" => "--yjit-stats=quiet", "zjit" => "--zjit-stats-quiet"}, Duel::JITStats::OPTIONS)
  end
end
