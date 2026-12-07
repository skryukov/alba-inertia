# Prop declaration benchmark

Compare the declaration rewrite at `34cbbb8` with PR #16 at `912b7f1`. From the spike worktree, use a checkout of the baseline as the argument.

```sh
ROUNDS=8 bundle exec ruby benchmark/props.rb /path/to/pr-16-checkout
```

Each revision runs in a fresh Ruby process with the same bundle. The harness verifies that each checkout supplied the gem code and that the resolved fixture props and metadata agree. Each workload warms up and runs with GC enabled. The table shows medians across eight runs per revision with alternating execution order. Time and allocation counts are per operation, excluding process startup. Resolution uses the real Inertia resolver with in-memory records. HTTP, database access and JSON encoding are outside the timed workloads.

Measured on arm64 macOS with Ruby 4.0.9, Alba 4.0.3 and Inertia Rails 3.24.0.

| Workload | PR #16, µs | Spike, µs | PR #16 objects | Spike objects |
| --- | ---: | ---: | ---: | ---: |
| Declare a resource with 16 deferred fields | 24.9 | 73.2 | 221 | 491 |
| Build 100 rows with five ordinary fields | 150.7 | 156.1 | 1,102 | 1,102 |
| Build 100 rows with five ordinary and three wrapped fields | 573.5 | 580.9 | 4,202 | 4,202 |
| Build and resolve those 100 mixed rows | 1,669.3 | 1,642.4 | 8,301 | 8,301 |
| Build and resolve a scroll page | 10.0 | 10.1 | 65 | 63 |
| Build and resolve a full live page | 14.3 | 14.1 | 69 | 71 |
| Build and resolve a title-only visit skipping the live field | 7.9 | 6.3 | 61 | 50 |

Validation and compilation added about 48 µs at class definition for this 16-field resource. Row construction and resolution had identical allocation counts across revisions. The title-only visit saved 11 allocations and about 21% of its time, even with a stream source that only reads a hash key.
