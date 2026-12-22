# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/2.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.0] - 2026-12-22

The first release. duel-ruby-bench is a Duel plugin, open source under
the MIT license. It needs Ruby 3.3 or later, and the release of Duel that
adds `duel runtimes`.

### Added

- `duel ruby-bench`, which fetches
  [ruby-bench](https://github.com/ruby/ruby-bench), and compares the Ruby
  runtimes it's given on those of its benchmarks that need no gems, as
  `duel runtimes` does on a project's own. `--micro` adds the suite's
  microbenchmarks, and `--revision` picks another commit of it.
- Mutation tested: mutant kills every change to the plugin's code, in
  CI.
- RBS signatures in sig/, checked with Steep.

[Unreleased]: https://github.com/sferik/duel-ruby/compare/duel-ruby-bench-v0.5.0...HEAD
[0.5.0]: https://github.com/sferik/duel-ruby/releases/tag/duel-ruby-bench-v0.5.0
