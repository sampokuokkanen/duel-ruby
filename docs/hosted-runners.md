# Identical code on GitHub-hosted runners

In November 2026, Duel failed a project's push on code that hadn't
changed. This page records what four experiments on GitHub-hosted
runners found about why, and what Duel changed because of it. It's for
contributors: what Duel does about it is in
[How Duel works](how-it-works.md).

## The failure

A project's Perf run failed on the CRuby interpreter, on one benchmark:
"resp: parse a fetched job", which runs the project's C extension. It
measured 1.097 slower, and Duel's three measurements again, in fresh
processes right after, agreed: 1.114, 1.097 and 1.099. Nothing the
extension is built from had changed since the baseline. The pure-Ruby
version of the same benchmark measured 0.998 in the same run, the same
commit was even on YJIT, and the job passed when it was run again, on
another runner (0.995).

## The experiments

Each experiment was a workflow on a branch of that project's, a matrix
of jobs on `ubuntu-latest`. Each job built one commit in two trees whose
paths were as long as each other, as Duel's perf job does, and compared
the trees with Duel (`--base DIR --candidate DIR`) on the C parser's
benchmark. Every comparison was of identical code, so any ratio away
from 1 was the machine's.

### 1. Is it the build?

20 runners, each comparing the trees as built, twice, then with their
`.so` files swapped, then with each copied to a new file after dropping
the page cache, then with one tree's `.so` copied over the other's.

- The two builds' machine code (`.text`) was byte for byte the same in
  all 40 builds. The files differed only in the paths in their debug
  information.
- 99 of the 100 comparisons were within 0.98 and 1.02.
- The one that wasn't was runner 3's last: byte-identical files, each
  newly written, at 1.042, and 1.052, 1.060 and 1.057 measured again.

So identical bytes, in two files, could measure apart.

### 2. Does it go with the file?

12 runners, each with byte-identical files, writing one tree's anew and
dropping the page cache before each of 8 rounds, which measured twice.

- 191 of the 192 comparisons were within 0.967 and 1.019.
- Runner 6's round 5 measured 1.039 first (and 1.038, 1.036 and 1.055
  again), then 0.996 right after, with the same file, and nothing
  dropped in between.

So a slowdown could also come and go on its own, within some 20
seconds, with nothing changed.

### 3. Is it the CPUs a version runs on?

20 runners, each comparing byte-identical files 24 times back to back,
some ten minutes, while a sampler recorded every 50 ms which CPU each
worker's threads were on, and each CPU's steal time.

- Runner 2's candidate measured 0.936 to 0.946 in all 24 comparisons.
  In the first, the 12th and the 24th (the ones looked at), every one
  of its 12 workers was faster than every one of the baseline's, fresh
  workers each time.
- Both versions ran on each of the runner's 4 CPUs alike (23% to 27%
  of each one's CPU time on each), and no CPU had any steal time.
- Runner 16 leaned the same way, by 1%. The rest were within 0.98 and
  1.02.

So the scheduler wasn't putting one version on a slower CPU. Something
of one version's held for the whole job, in every process.

### 4. Is it where the file's pages are?

40 runners, each comparing byte-identical files twice as they were,
twice with the two trees' files swapped (each file, and its pages, moved
to the other tree), and twice with both written anew after dropping the
page cache. Before each pair, a script mapped each file and read its
pages' physical frames (`/proc/self/pagemap`) and flags
(`/proc/kpageflags`).

| Runner | As they were | Swapped | Written anew |
|---|---|---|---|
| 7 | 1.056, 1.057 | 0.951, 0.944 | 1.004, 0.994 |
| 16 | 0.982, 0.951 | 1.040, 1.042 | 0.989, 1.007 |
| 24 | 0.990, 1.001 | 0.999, 0.994 | 1.104, 1.093 |
| The other 37 | 0.97 to 1.02 | | |

- Swapped, runner 7's lean turned the other way by as much (1/1.056 is
  0.947), and so did runner 16's. The slowdown went with the file,
  whichever tree it was in.
- Written anew, both leans went, and runner 24, even before, leaned
  10%.
- The pages' layout didn't tell the slow files from the others. On
  every runner, both files began in large folios, in 3 or 4 physically
  contiguous runs, the parser's code in one folio, and both came back
  in single pages once written anew, in anything from 3 to 34 runs. Runner 3's files
  were laid out as runner 7's and compared even. The low bits of the
  code's physical frames didn't line up with the leans either.

About 3 placements in 80 made a version 4% to 10% slower.

## What it means

Two things on a hosted runner make identical code measure apart, both
for longer than one measurement:

- **Where a file is in memory.** The same machine code runs some
  percent faster or slower depending on the physical pages the file
  it's loaded from happens to be cached in, for every process that
  loads that file, for as long as it stays cached. Which placements are
  slow can't be told from the pages' layout: most likely it's how the
  code's physical addresses fall in the CPU's caches, which a hosted
  runner, without hardware counters, can't show.
- **A spell of some 20 seconds** in which one version's workers, fresh
  ones too, are slower, and then aren't.

Duel's interval over the workers allows for a placement that makes one
process slower, but each version's workers all loaded one file, so one
placement decided the whole version's speed. And Duel measured a
suspect again at once, inside the same spell.

## What Duel changed

- Each worker on CRuby loads copies of its own of the native extensions
  in its version's `lib/` (`Lane.copy_native`), so an unlucky placement
  is one worker's, which the interval allows for.
- A suspect is measured again half a minute or more after its last
  measurement (`Runner::CONFIRM_GAP`), past such a spell.
- The Bias workflow compares a small C extension with itself, so the
  copies are checked on hosted runners every night.

## Still open

- What in the hardware makes a placement slow.
- How long the spells can last: one was seen, of some 20 seconds, so
  the half minute's wait has some room, but not much evidence.
