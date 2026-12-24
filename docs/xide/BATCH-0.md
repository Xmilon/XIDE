# Batch 0: does Ycode build and run on this PC?

Measured on 2026-12-24 with a release build of Ycode `c0d78a7`, on Arch Linux x86-64, 16 threads, 1x scale.
Test project: a copy of `frameworks/contacts` plus a generated `Long.swift` (10,333 lines).
Result: it builds, opens a Swift package and is usable. Continue.

| Measure | Result | Target |
|---|---|---|
| Clean release build, 8 jobs | 12 min 46 s | none |
| Start to window (two runs) | 0.80 and 0.86 s | under 1.5 s |
| Memory with the project open, IDE process only | 268 MB | under 400 MB |
| CPU when idle, after indexing | near 0 | near 0 |
| Select a file, click to first frame, median | 255 ms | under 100 ms |
| Hide the inspector | 9 frames per second | not set |
| Split Editor, first frame | 169 to 191 ms | under 100 ms |
| Open Quickly, first frame | 28 to 70 ms | under 100 ms |
| Scroll a 10,333-line file, per frame | median 8.5 ms, 95th percentile 10.5 ms | under 8 ms |
| Open that file, first frame | 497 ms | under 100 ms |

These were measured in a 917x1030 window on Wayland. Later runs are headless and use a larger window, so compare
headless runs only with headless runs. Headless baselines: select a file 267 ms, scroll 26.1 ms median.

## Where the time goes when a file is selected

Two sampled headless frames of about 235 ms: rebuilding views 172 to 174 ms, layout 26 to 30 ms,
preferences 9 to 11 ms, presenting (which includes painting) 23 to 24 ms.
A faster painter cannot fix this. The view updates come first; the painter matters for scrolling.

## Not measured yet

- 2x scale, and typing (that run was stopped early).
- Memory of SourceKit-LSP, which runs as its own process.

## After "Rebuild only what changed when a file is selected" (f265bc7)

Release build, headless, same project and PC, one run of eight files:

| Measure | Before | After | Target |
|---|---|---|---|
| Select a file, click to first frame, median | 267 ms | 141 ms | under 100 ms |
| Split Editor, first frame | not measured headless | 90 to 105 ms | under 100 ms |
| Open Quickly, first frame | not measured headless | 37 to 45 ms | under 100 ms |

Terminal with endless output (`yes`, `seq`): 115 to 119% of a core, of which the main thread uses 15 to 22%.
The rest is SwiftTerm's parser, which runs as fast as the program writes. Remembering text layouts between
frames helped only debug builds (release: no difference), so that change was taken out again.
