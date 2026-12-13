# Chromium 160.0.8195.40 maintained roll (r35)

r35 moves the complete r34 fork from Chromium 160.0.8195.39 to **160.0.8195.40** on the supported CEF 8195 branch. The CEF tree, every Git dependency, side API v19 and wrapper API 15600 are unchanged.

Upstream fixes in this range that reach the macOS product include DOM mutation detection across documents, focus events fired while internal shadow trees are removed, slot assignment for internal shadow roots, stale grid-lanes layout results, aborted Observable iterables and the storage identifier of origins on port 0.

- `chromium.patch` is the exact source admission snapshot. Its changed lines equal r34's; only hunk positions differ.
- `source.json` references the unchanged r34 CEF, direct and dependency patches instead of copying them.

```sh
python3 scripts/cef-engine-security-update.py --version 160.0.8195.40 --logs <fresh-backup-directory>
python3 scripts/cef-engine-r35-build.py --jobs 8
```

Packaging, startup, extension, private isolation, file access and signed update preservation remain separate qualification gates.
