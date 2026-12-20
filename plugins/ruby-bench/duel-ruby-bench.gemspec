# frozen_string_literal: true

require_relative "lib/duel/ruby_bench/version"

Gem::Specification.new do |spec|
  spec.name = "duel-ruby-bench"
  spec.version = Duel::RubyBench::VERSION
  spec.authors = ["Erik Berlin"]
  spec.email = ["sferik@gmail.com"]
  spec.summary = "Compare Ruby runtimes and JITs on ruby-bench, with Duel: duel ruby-bench +yjit +zjit"
  spec.description = "A Duel plugin: `duel ruby-bench` fetches ruby-bench, the benchmark suite that YJIT and ZJIT " \
    "are measured on, and compares the runtimes it's given (CRuby's JITs, JRuby, TruffleRuby or any other Ruby) " \
    "on the benchmarks that need no gems, as surely as `duel runtimes` compares them on yours."
  spec.homepage = "https://github.com/sferik/duel-ruby/tree/main/plugins/ruby-bench"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"

  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "https://github.com/sferik/duel-ruby/blob/main/plugins/ruby-bench/CHANGELOG.md",
    "bug_tracker_uri" => "https://github.com/sferik/duel-ruby/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb", "sig/**/*.rbs", "LICENSE", "README.md", "CHANGELOG.md"]
  spec.require_paths = ["lib"]

  spec.add_dependency "duel", "~> 0.4.0"
end
