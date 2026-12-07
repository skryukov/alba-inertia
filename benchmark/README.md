# Prop serialization benchmark

Compare the rewrite at `5167a57` with PR #16 at `912b7f1`. From the spike worktree, pass the path to a checkout of the baseline.

```sh
ROUNDS=8 bundle exec ruby benchmark/props.rb /path/to/pr-16-checkout
```

Each revision runs in a fresh Ruby process with the same bundle. The harness verifies the loaded checkout and compares resolved props and metadata. Each workload warms up and runs with GC enabled. Results are medians across eight alternating runs per revision on arm64 macOS with Ruby 4.0.9, Alba 4.0.3 and Inertia Rails 3.24.0.

“Build” measures `to_inertia`. “Resolve” includes both `to_inertia` and Inertia's props resolver. The fixtures use in-memory records. Timings exclude HTTP, database access and JSON encoding. Plain rows have five ordinary fields. Mixed rows add optional, deferred and merge props. Ordinary fields use the default lazy configuration except in the two eager workloads.

| Workload | PR #16, µs | Rewrite, µs | PR #16 objects | Rewrite objects |
| --- | ---: | ---: | ---: | ---: |
| Build 100 plain rows | 142.8 | 105.1 | 1,102 | 1,105 |
| Resolve 100 plain rows | 540.6 | 500.1 | 1,730 | 1,733 |
| Build 100 mixed rows | 546.0 | 480.7 | 4,202 | 4,205 |
| Resolve 100 mixed rows | 1,626.2 | 1,506.2 | 8,301 | 8,304 |
| Resolve only `rows.0.title` in 100 mixed rows | 668.8 | 597.8 | 4,655 | 4,658 |
| Resolve a single plain row | 7.0 | 6.6 | 37 | 37 |
| Resolve a scroll page | 9.6 | 9.9 | 65 | 63 |
| Resolve a full live page | 13.5 | 13.3 | 69 | 71 |
| Resolve a title-only visit skipping the live field | 7.5 | 6.1 | 61 | 50 |
| Build 100 eager plain rows | 215.9 | 102.4 | 1,102 | 105 |
| Resolve 100 eager mixed rows | 1,342.8 | 1,151.3 | 7,801 | 6,804 |

A separate eight-round comparison isolates the runtime changes since the previous spike (`ee7413e`). Resolving 100 mixed rows fell from 1,587 to 1,507 µs (5.0%), and selecting only `rows.0.title` fell from 672 to 606 µs (9.8%). Building 100 eager plain rows fell from 222 to 103 µs (53.5%). Reusing transformed field names costs three allocations per collection. Reading eager fields directly saves two allocations per ordinary field.

The harness also measures class definition separately. Declaring 16 deferred fields took 23.0 µs on PR #16 and 53.9 µs on the rewrite.

## Cost of honoring Alba field selection

A separate run compared the issue #12 fix with the preceding runtime spike (`1483f1e`) using the same eight-round protocol. The conditional fixture has five ordinary fields and one field with a passing record-level `if:` predicate. Both revisions produce identical output on that fixture. Regression specs cover rejected predicates and failing reads, where the output intentionally changes.

| Build and resolve | Before, µs | After, µs | Objects before | Objects after |
| --- | ---: | ---: | ---: | ---: |
| 100 plain rows | 522.4 | 533.4 | 1,733 | 1,739 |
| 100 conditional rows | 659.4 | 683.7 | 2,233 | 2,240 |
| 100 mixed rows | 1,617.5 | 1,640.9 | 8,304 | 8,313 |
| Only `rows.0.title` in 100 mixed rows | 653.3 | 654.0 | 4,658 | 4,667 |
| Single plain row | 6.9 | 8.0 | 37 | 37 |
| Scroll page | 10.6 | 11.1 | 63 | 63 |
| Full live page | 13.9 | 15.0 | 71 | 71 |
| Title-only live visit | 6.6 | 7.4 | 50 | 50 |
