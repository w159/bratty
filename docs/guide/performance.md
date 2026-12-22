# Performance

Bratty's rule is to stay light: a native Swift app on libghostty that does as little as it can while you are not looking.

## Why it stays light

- Native Swift on libghostty: no bundled browser engine, no Electron. Browser tabs use the system WebKit.
- Windows that are hidden, minimized or covered stop drawing. Nothing animates unless it means something, and what does animate runs on Core Animation, off the main thread.
- An unfocused pane that hasn't drawn for 3 seconds releases its GPU resources and rebuilds them when it's needed again.
- Agent state comes from hooks and from the agents' own reports, not from polling them.
- History's first index runs in a short-lived helper process, so indexing many sessions never grows the app's memory.

## Budgets in CI

CI fails any change that pushes idle cost over budget: under 1% CPU and 300 MB, with 1 pane and with 10 panes across 5 workspaces. Busy cases have budgets too: 20 idle workspaces, agents working in hidden panes, CPU per hook event, spinner titles, memory of hidden panes, restoring 120 workspaces and History's first index.

## Measure it yourself

No comparison numbers are published here. To measure on your own Mac, see [scripts/BENCH.md](https://github.com/w159/bratty/blob/main/scripts/BENCH.md).
