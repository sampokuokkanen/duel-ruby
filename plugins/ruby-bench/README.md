# duel-ruby-bench

[![duel-ruby-bench](https://github.com/sferik/duel-ruby/actions/workflows/plugin-ruby-bench.yml/badge.svg)](https://github.com/sferik/duel-ruby/actions/workflows/plugin-ruby-bench.yml)
[![Gem Version](https://badge.fury.io/rb/duel-ruby-bench.svg)](https://rubygems.org/gems/duel-ruby-bench)

A [Duel](https://github.com/sferik/duel-ruby) plugin: `duel ruby-bench`
compares Ruby runtimes on [ruby-bench](https://github.com/ruby/ruby-bench),
the suite that YJIT and ZJIT are measured on. Use it to see how a JIT, or
a whole Ruby, is doing, with no benchmarks of your own. To see how your
own code does on each, use
[`duel runtimes`](https://github.com/sferik/duel-ruby/blob/main/docs/runtimes.md).

## Installation

```sh
gem install duel-ruby-bench
```

It also needs Git, and network access the first time, to fetch the suite.

## Usage

Name the runtimes to compare, the first being what the others are
compared with. This works in any directory:

```sh
duel ruby-bench ruby-4.0.1+none ruby-4.0.1+yjit ruby-4.0.1+zjit
duel ruby-bench ruby-4.0.1 jruby-10.1.3.0
```

In a project whose `.duel.rb` names runtimes (`c.runtime`), it takes those
names too, and compares them all if you name none.

It ends with how each runtime did on every benchmark, and over them all:

```
yjit, next to interpreter: 2.62x faster (the geometric mean of its benchmarks: 0.381 [0.367, 0.396])
zjit, next to interpreter: 1.40x faster (the geometric mean of its benchmarks: 0.716 [0.707, 0.726])
zjit, next to yjit: 1.88x slower (the geometric mean of its benchmarks: 1.877 [1.811, 1.945])

CPU time, next to interpreter's:
  benchmark          yjit               zjit               zjit next to yjit
  binarytrees        2.68x faster       1.17x faster       2.29x slower
  blurhash           2.59x faster       1.48x faster       1.75x slower
  etanni             1.14x faster       1.07x faster       too close to call
  fannkuchredux      4.20x faster       same               4.20x slower
  knucleotide        too close to call  too close to call  too close to call
  matmul             2.75x faster       1.79x faster       1.54x slower
  nbody              2.40x faster       1.11x faster       2.16x slower
  nqueens            3.86x faster       2.04x faster       1.89x slower
  optcarrot          3.94x faster       1.20x faster       3.29x slower
  protoboeuf         5.55x faster       2.16x faster       2.56x slower
  protoboeuf-encode  4.74x faster       2.05x faster       2.31x slower
  ruby-json          1.28x faster       1.15x faster       1.11x slower
  rubykon            2.21x faster       1.38x faster       1.60x slower
  splay              1.99x faster       1.43x faster       1.40x slower
  sudoku             3.90x faster       1.68x faster       2.32x slower
  geometric mean     2.62x faster       1.40x faster       1.88x slower
```

(That's Ruby 4.0.10 on an Apple silicon Mac.) It also says how much
memory each took, and what each JIT compiled.

It writes the same report as `duel runtimes`, and takes the same options,
such as `--filter`, `--cold`, `--history`, `--markdown` and `--json`, but
not `--file`, `-e` or `--candidate`, as what it runs is the suite. Two more are
its own:

| Option | What it does |
|---|---|
| `--micro` | Runs the suite's microbenchmarks too, such as `fib` and `getivar`. Each measures one thing that Ruby does, so leave them out to see how whole programs do. |
| `--revision REF` | Runs another commit, branch or tag of ruby-bench. By default, it's the commit that this version of the plugin is tested with, so that two runs are of the same code. |

A run takes long: the one above took an hour, with `--jobs 1`. Use `--filter` for a few of
them, such as `--filter 'nbody|sudoku'`, and raise `--time-limit` (two
hours by default) for many runtimes.

## What it runs

The suite has some 90 benchmarks. Duel runs those that any Ruby could:

- **Those that need gems are left out**, such as `railsbench` and
  `liquid-render`. Many of those gems have native extensions, and each
  Ruby would need its own copy of them all.
- **So are those that have a harness of their own** in the suite, which
  measure Ractors or the garbage collector.

That leaves 15 programs, such as `optcarrot`, a NES emulator, `rubykon`,
which plays Go, and `sudoku`, and 29 microbenchmarks. One that a runtime
can't run is listed, and the others are still compared.

Keep these in mind:

- **The numbers aren't ruby-bench's own.** Its harness times each
  benchmark in one process, by the clock. Duel compares CPU time, over
  five processes of each runtime (or as `--processes` says), and gives
  an interval. What each runs is the same.
- **A benchmark's own checks run.** Many of the suite's scripts check what
  they made. Duel runs each once, untimed, before it measures, so a
  runtime that gets one wrong can't run it. With `--cold`, it doesn't, as
  that would warm it up.
- **Where the suite is kept**: in `tmp/duel/ruby-bench`, under the
  directory you run it in. The gem has none of the suite's code, which is
  under the MIT license, with parts under licenses of their own.
- **Some take hundreds of megabytes** in each process: `splay` takes 400MB
  on any of those three, and `protoboeuf` 700MB on ZJIT. If one fails as it
  takes more memory than it may, use `--jobs 1`, or `--filter` to leave it
  out.

## License

duel-ruby-bench is released under the [MIT license](LICENSE).
