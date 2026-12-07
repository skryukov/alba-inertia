# Prop declaration benchmark

Compare the declaration rewrite at `7d5377f` with PR #16 at `912b7f1`. From the spike worktree, use a checkout of the baseline as the argument.

```sh
ROUNDS=8 bundle exec ruby benchmark/props.rb /path/to/pr-16-checkout
```

Each revision runs in a fresh Ruby process with the same bundle. The harness verifies that each checkout supplied the gem code and that the resolved fixture props and metadata agree. Each workload warms up and runs with GC enabled. The table shows medians across eight runs per revision with alternating execution order. Time and allocation counts are per operation, excluding process startup. Resolution uses the real Inertia resolver with in-memory records. HTTP, database access and JSON encoding are outside the timed workloads.

Measured on arm64 macOS with Ruby 4.0.9, Alba 4.0.3 and Inertia Rails 3.24.0.

| Workload | PR #16, µs | Spike, µs | PR #16 objects | Spike objects |
| --- | ---: | ---: | ---: | ---: |
| Declare a resource with 16 deferred fields | 24.0 | 58.1 | 221 | 442 |
| Build 100 rows with five ordinary fields | 148.9 | 157.1 | 1,102 | 1,102 |
| Build 100 rows with five ordinary and three wrapped fields | 579.8 | 567.4 | 4,202 | 4,202 |
| Build and resolve those 100 mixed rows | 1,715.9 | 1,607.4 | 8,301 | 8,301 |
| Build and resolve a scroll page | 9.8 | 10.3 | 65 | 63 |
| Build and resolve a full live page | 13.6 | 13.7 | 69 | 71 |
| Build and resolve a title-only visit skipping the live field | 7.5 | 6.1 | 61 | 50 |

Compared with PR #16, validating and compiling the 16 declarations added 34 µs when defining the class. The title-only visit saved 11 allocations even with a stream source that only reads a hash key.

A separate eight-round comparison measured the validation cleanup against the previous spike (`e07d43a`). Defining the 16 fields went from 65.9 to 53.6 µs (19% faster) and from 491 to 442 allocations. Request workloads kept the same allocation counts, with median times within 1.2% of the previous spike.
