# Test on Ruby runtimes

The same code can be fast on one Ruby and slow on another, and a change
that's faster with YJIT can be slower with ZJIT. A *runtime* is what your
benchmarks run on: a Ruby, the JIT that it runs with, and the options
and environment that it starts with. With runtimes, Duel answers two
questions:

- **Did this change make the code slower on that runtime?**
  `duel --runtime NAME` compares two versions of the code on one runtime,
  and fails if the new one is slower.
- **How does the code compare between runtimes?** `duel runtimes`
  compares one version of the code on each, and reports how much slower
  or faster each one is.

## Name your runtimes

Name the runtimes that your project cares about in `.duel.rb`:

```ruby
Duel.configure do |c|
  c.runtime :interpreter, jit: :none
  c.runtime :yjit, jit: :yjit
  c.runtime :zjit, jit: :zjit
  c.runtime :jruby, ruby: "jruby-10.1.3.0"
  c.runtime :jruby_c1, ruby: "jruby-10.1.3.0", jit: :c1
  c.runtime :java21, ruby: "jruby-10.1.3.0", java_home: "/usr/lib/jvm/java-21"
  c.runtime :zruby, ruby: "zruby-dev", bundle: :pure_ruby
end
```

| Option | What it is |
|---|---|
| `ruby:` | The Ruby: a version, as a `.ruby-version` file names it, installed with rbenv, chruby, mise, or asdf, or the path of any executable that runs Ruby, from the project's root. By default, the Ruby that the benchmarks would run on anyway (see [Run each version on its own Ruby](configuration.md#run-each-version-on-its-own-ruby)). |
| `jit:` | The JIT (see [Choose a JIT](#choose-a-jit)). By default, whatever the Ruby does as it's started. |
| `options:` | More options for the Ruby, as a String or a list of them, such as `"--yjit-call-threshold=10"` or `"-J-Xmx2g"`. They're added to `RUBYOPT`, `JRUBY_OPTS`, or `TRUFFLERUBYOPT`, whichever the Ruby reads. Duel fails for a Ruby that reads none of them, such as ZRuby. They're for the workers alone, and not for what `c.prepare` runs. |
| `env:` | Environment variables, as a Hash. `nil` unsets one. |
| `java_home:` | The JVM that JRuby runs on (`JAVA_HOME`). |
| `bundle:` | `:pure_ruby` to load the gems of your bundle that are all Ruby, on a Ruby that can't run Bundler, or `false` to run outside your bundle (see [Give each Ruby its gems](#give-each-ruby-its-gems)). |

You can also type a runtime that you haven't named: a Ruby's version or
path, then `+` and a JIT if you want one, such as `jruby-10.1.3.0`,
`ruby-4.0.1+zjit`, or `jruby-10.1.3.0+c1`. `+zjit` alone is the Ruby
that runs Duel, with ZJIT, whatever `c.ruby` says.

## Choose a JIT

| Ruby | `jit:` | What it does |
|---|---|---|
| CRuby | `:none` | Runs no JIT: the interpreter. |
| | `:yjit` | Runs YJIT. |
| | `:zjit` | Runs ZJIT, on Ruby 4.0 or later. |
| JRuby | `:none` | Turns off JRuby's own compiler, which compiles Ruby to the JVM's bytecode. The JVM still compiles JRuby's interpreter. |
| | `:c1` | Leaves the JVM only C1, its quick compiler. |
| | `:c2` | Leaves the JVM only C2, its optimizing compiler, without the tiers below it. |
| TruffleRuby | `:none` | Turns off its compiler. |

Duel fails, and says which JITs there are, when a Ruby doesn't have the
one that you ask for. On CRuby, it also checks that every worker runs
the JIT that you chose, so a Ruby built without ZJIT, or an app that
turns on YJIT as it boots, can't quietly give you the wrong numbers.

For a JIT that isn't in the table, use a JVM that has it
(`java_home:`), or the JVM's own options (`options:`).

## Catch a regression on a runtime

```sh
duel --runtime zjit
duel --runtime jruby-10.1.3.0
```

Both versions run on that runtime, and everything else is as for `duel`,
including what fails. In CI, run Duel once for each runtime, and set
`DUEL_RUNTIME` where you can't pass an option:

```yaml
strategy:
  fail-fast: false
  matrix:
    runtime: [interpreter, yjit, zjit]
steps:
  # ... (check out the code and set up Ruby)
  - run: bundle exec duel
    env:
      DUEL_RUNTIME: ${{ matrix.runtime }}
```

With [`c.push_base = :last_passed`](configuration.md#compare-a-push-with-the-last-commit-that-passed),
each runtime has a branch of its own that marks the last commit it
passed, such as `duel/passed.zjit/main`, so a commit that passed on one
runtime never hides a regression on another. To accept a regression,
move the branch of the runtime that found it. (In a runtime's name, any
character but a letter, a digit, `_` or `-` becomes `-` there, so
`java-21` and `java.21` can't both be named.)

A matrix job can't mark them all: GitHub keeps one `passed` output for
the whole matrix, the last one set. So give each runtime jobs of its own
there, which Duel's
[reusable workflows](ci.md#call-duels-reusable-workflows) make short:

```yaml
jobs:
  zjit:
    uses: sferik/duel-ruby/.github/workflows/duel.yml@v0.4.0
    permissions:
      contents: read
      pull-requests: read
    with:
      report: zjit
      setup: echo "DUEL_RUNTIME=zjit" >> "$GITHUB_ENV"
  zjit-push:
    needs: zjit
    if: ${{ !cancelled() && github.event_name == 'push' }}
    uses: sferik/duel-ruby/.github/workflows/duel-push.yml@v0.4.0
    permissions:
      contents: write
    with:
      comment: ${{ needs.zjit.outputs.comment }}
      status: ${{ needs.zjit.outputs.status }}
      passed: ${{ needs.zjit.outputs.passed }}
      result: ${{ needs.zjit.result }}
      report: zjit
  # ... (and the same two jobs for each other runtime)
```

## Compare runtimes

```sh
duel runtimes                    # every one that .duel.rb names
duel runtimes yjit zjit          # these two
duel runtimes +yjit              # YJIT, with the Ruby that runs Duel as it is
```

Each is compared with the first, and with more than two, a table shows
them all. With three, it has the other pair too:

```
CPU time, next to interpreter's:
  benchmark       yjit           zjit          zjit next to yjit
  loop            15.17x faster  7.25x faster  2.09x slower
  strings         same           1.04x faster  1.04x faster
  geometric mean  3.90x faster   2.75x faster  1.42x slower
```

- **They're all measured together.** The workers of every runtime take
  turns, so whatever slows your machine for a while slows each alike, and
  each benchmark is measured once, however many runtimes there are. Every
  pair of them is judged on the same samples, until the closest is
  settled. With more than three runtimes, the JSON report has the pairs
  without the first (see `pairs` in
  [its reference](json.md#the-report-of-duel-runtimes)).
- **It compares CPU time alone.** Rubies count objects and instructions
  differently, so those counts can't be compared. Process benchmarks are
  compared on their process's CPU time. A benchmark that's judged on its
  counts alone (`judge: :counted`) is run, but not timed.
- **The geometric mean has an interval too**, at the same confidence as
  each benchmark's. Where the interval has 1 in it, the mean is too close
  to call. Each benchmark counts as much as another in it, even one
  that's too close to call itself, as leaving those out would favor
  whatever differs most. It's the mean of your benchmarks, and says
  nothing sure about code that they don't run.
- **It reports memory too** (see [Compare memory](#compare-memory)).
- **No ratio fails it.** It fails when a benchmark doesn't work on any
  runtime, when the run reaches its time limit, or when nothing could be
  timed on both the first and another. It also fails when a runtime
  doesn't start, but still reports the others. Without the first, though,
  there's nothing to compare the others with.
- **`--time-limit` is for the whole run**, however many runtimes there
  are. Raise it for many of them, and list those that matter most first.
- **It runs one tree:** yours as it is, or `--candidate`'s. You need no
  copy of it.
- **Native extensions aren't built for each Ruby.** Duel builds the tree
  once, with the Ruby that runs Duel, and an extension built for one Ruby
  doesn't load on another. Compare JITs on one Ruby, or use a library
  that loads the build for the Ruby that it's on.

It takes `--cold` (see
[Compare how they warm up](#compare-how-they-warm-up)), and `duel`'s
options, such as `--filter`, `--warm`, `--markdown`,
and `--json` (see
[The report of `duel runtimes`](json.md#the-report-of-duel-runtimes)).

Where any runtime is JRuby or TruffleRuby, Duel warms each up for up
to a minute, until they're steady. JRuby's timings vary more between
processes than CRuby's do, so small differences are more often too close
to call there.

### Compare memory

A faster JIT may not be worth the memory that it takes, so a second
table shows how much each runtime takes for each benchmark:

```
Memory, once each has done the same work:
  benchmark  interpreter  yjit                    zjit                    zruby
  loop       27.0MB       26.7MB (48KB for code)  28.2MB (32KB for code)  16.0MB
  strings    27.7MB       27.8MB (48KB for code)  28.7MB (48KB for code)  216.1MB
```

Once a benchmark is timed, Duel starts a new process on each runtime,
which runs nothing but that benchmark, as many times on each, with the
garbage collector working as usual. JRuby starts there with your options
and its own defaults, without those that Duel's other workers add. Then Duel reads the process's
resident memory. It's what your system has given the process, with the
Ruby itself and your code in it. Duel takes off what Duel itself takes:
the memory of one of its workers with nothing loaded, less that of the
same Ruby doing nothing.

Keep these in mind:

- **Duel gives no verdict on memory**, and no interval. Each number is
  from one process, and on CRuby, another is within a few percent of it.
- **JRuby's says more about the JVM than about your code.** The JVM takes
  memory for its heap ahead of time, and returns little of it. To see how
  little your code can run in, limit the heap with
  `options: "-J-Xmx256m"`, say.
- **The memory for code** is what YJIT or ZJIT has for the machine code
  that it makes, and is part of the total. Other JITs don't say.
- **A process benchmark's** is the most that its own process took, with
  nothing taken off.

### See what YJIT and ZJIT did

A time says that ZJIT is slower than YJIT at a benchmark, and not why. So
Duel also asks CRuby's JITs what they did for it:

```
What each JIT compiled, and how its code ran once warm:
  benchmark       runtime  compiled     ran compiled  side exits an iteration  calls not specialized
  parse integers  yjit     24 in 3.5ms  95.6%         none                     1.3%
  parse integers  zjit     20 in 6.3ms                2.00 (compile_error)     2.2%
```

This benchmark parses four strings, two of which aren't numbers, and
rescues the error. ZJIT doesn't compile that rescue on Ruby 4.0, so it's
back in the interpreter twice in each iteration.

- **Compiled** is how many methods and blocks the JIT compiled, the
  benchmark's and what little of Duel's own runs them, and how long that
  took.
- **Ran compiled** is how much of the Ruby code ran in what it compiled,
  by bytecode instructions, rather than in the interpreter. Only YJIT
  says, on some versions of Ruby.
- **Side exits** are how often compiled code met what it wasn't compiled
  for, and went back to the interpreter, in each iteration, with what
  most of them were for (ZJIT) or the instruction they were at (YJIT).
  They're costly: start here where a JIT is slow.
- **Calls not specialized** look their method up each time, as the JIT
  didn't know which one it would be, or couldn't compile it.

All but the first are of the benchmark once it's warm. An empty cell is
what that JIT doesn't count. [The JSON report](json.md) has every counter
that the JIT keeps, under the names that Ruby gives them, which change
with Ruby's version.

To count all this slows the code down, so Duel asks in a process of its
own, after the benchmark is timed, which it starts with
`--yjit-stats=quiet` or `--zjit-stats=quiet`. No time in the report is
from it. Other runtimes' JITs aren't asked, nor is a process benchmark's.

### Compare how they warm up

Every timing above is of code that's warm: Duel runs a benchmark until a
JIT has compiled what it will, and only then measures. That's what counts
for a server that runs for days. A command-line tool, a test suite, or an
app that's deployed ten times a day spends much of its time getting there.
With `--cold`, Duel measures that too:

```sh
duel runtimes --cold interpreter jruby
```

```
Warm-up, in new processes:
  benchmark  runtime      steady after  until then     ahead of interpreter after
  loop       interpreter  at once
  loop       jruby        46.4ms        50.16x slower  134.8ms
  strings    interpreter  2.0ms         1.38x slower
  strings    jruby        240.6ms       2.91x slower   218.6ms
```

Here, JRuby is over twice as fast at `loop` once it's warm, but a process
that runs it for less than 135 ms is better off with the interpreter.

- **Steady after** is how long the benchmark ran until it was as fast as it
  gets, within 5%. One that never got there says how long it was given: 10
  seconds, up to 60 on JRuby and TruffleRuby, or what `--warm` says, if
  that's more.
- **Until then** is how many times slower it was on the way.
- **Ahead after** is how long it ran until it had done as much as the
  first runtime does in as long. A runtime that isn't faster once it's
  warm never is. Where its new processes don't agree that it's faster,
  it's too close to call.

Each benchmark runs in three new processes on each runtime, which run
nothing else, from its first iteration on, and each number is the median
of the three. They're timed by the clock, as some JITs compile on threads
of their own, and with the garbage collector working as usual. JRuby
starts there with your options and its own defaults.

Keep these in mind:

- **It takes longer**: a benchmark takes two seconds at least in each of
  those processes, and more on JRuby.
- **The time that Ruby takes to start isn't in it**, nor the time that
  your code takes to load. To compare those, write a
  [process benchmark](benchmarks.md), which always runs in a new process. (`--cold` has nothing to add to those.)
- **Small numbers are rough.** The time is taken every millisecond or so,
  so a JIT that compiles a small method in less is steady at once.

## See what a runtime can't run

When a file of benchmarks doesn't load on one of them (it raises,
exits, or runs out of stack), or a benchmark raises an error, crashes or
hangs there, `duel runtimes` compares the rest, and says what's missing
and why. It leaves out every benchmark of a file that doesn't load, even
those above the line that fails, as they may need what comes after it:

```
  can't load on zruby: duel/logger_duel.rb (LoadError: cannot load such file -- logger)
  not compared: logs, which isn't defined on zruby
  counts objects                                   can't run on zruby
  loop                                               0.8s n=5      cpu 3.023 [2.926, 3.090] 3.02x slower

counts objects can't run on zruby: NoMethodError: undefined method 'stat' for module GC
Compared 1 of 3 benchmarks
```

When a benchmark fails on one of several runtimes, Duel measures it
again on the rest, as the first try was in turns with the one that
failed. When it fails on all but one, Duel has that one do all that the
last to fail had done of it (or as much as it can in the time of a warm-up, or 10
seconds if that's longer). Where it fails there too, the benchmark is
broken, and so the run fails. So is a process benchmark that then runs
where it had failed, as it fails at random. (Another that fails at
random may still pass on another, and be listed as a gap.) A file that
loads on none is an error too. And `duel`, with `--runtime` or
without, stays strict: there, a file that doesn't load may be a
regression.

To leave a benchmark out yourself, ask what it's running on. A file of
benchmarks is Ruby, and `Duel.runtime` is the runtime's name, as a
String, or `nil` without one:

```ruby
duel("parse: coerced") { MyLib.coerce(INPUT) } unless RUBY_ENGINE == "zruby"
duel("parse: natively") { MyLib.native_parse(INPUT) } unless Duel.runtime == "jruby_c1"
```

`duel runtimes` lists the benchmarks that some of the runtimes don't
define, compares each on those that do, and leaves them out of the
geometric mean.

## Give each Ruby its gems

Under `bundle exec`, every runtime loads your bundle, so install it for
each Ruby.

For a Ruby that can't run Bundler, use `bundle: :pure_ruby`. The Ruby
that runs Duel has already found your bundle's gems, so Duel puts the
directories of those that are all Ruby on the load path of the runtime's
workers (with `-I`), and you install nothing for it. A gem with a native
extension is left out, as it was built for the Ruby that runs Duel, and
the report names it. If your benchmarks need one, they can't run there.
`Gem` and `Bundler` don't know of the gems loaded this way, so code that
asks them for a gem doesn't find it. And a process benchmark that runs a
command, not Ruby code, doesn't get them.

With `bundle: false`, a runtime runs outside the bundle: its
Ruby starts without Bundler, and loads the gems installed for it as
`require` finds them. Use that for a Ruby that can't run Bundler, or for
a library that needs no gems. Your `.duel.rb` runs there too, so the
plugins that it uses must load without the bundle.

## Test on a Ruby that's still being written

A new Ruby may not run Bundler, or everything that your library uses.
ZRuby, for one, reads neither `RUBYOPT` nor `RUBYLIB`, and as of December
2026 it has no `logger` and can't load Bundler. With
[`bundle: :pure_ruby`](#give-each-ruby-its-gems) and `gem "logger"` in
your Gemfile, it has both `logger` and the rest of your bundle that's all
Ruby. For anything else, give `ruby:` the path of a script that starts it
with what it needs:

```sh
#!/bin/sh
exec "$HOME/.rbenv/versions/zruby-dev/bin/ruby" -r/path/to/compat.rb "$@"
```

```ruby
c.runtime :zruby, ruby: "script/zruby", bundle: :pure_ruby
```

Duel starts the script as it starts any Ruby, with the same arguments. A
process benchmark that runs `ruby` runs the script too, so the few
milliseconds of CPU time that its shell takes count. Keep these in mind:

- **Have the script start its Ruby by its path**, as this one does. If it
  starts `ruby` by name, so does a process benchmark: it runs whichever
  `ruby` is on the `PATH`, without what the script adds. On Windows,
  `ruby` is always the one on the `PATH`.
- **Duel's workers load on it too**, so it must run `Marshal`,
  `socket`, and RubyGems. A worker that can't load prints why.
- **Watch its memory.** If its garbage collector doesn't free much yet,
  a worker grows for as long as it measures. Duel gives a benchmark new
  workers once they take more memory than the machine can spare, and
  fails it if new ones do too (see [Its workers take more memory than they
  may](troubleshooting.md#its-workers-take-more-memory-than-they-may)). Use
  `--jobs 1` to give each benchmark more, or `--memory-limit` to set how
  much.
