# Chromium 160.0.8195.77 maintained roll (r38)

r38 moves the complete r37 fork from Chromium 160.0.8195.76 to **160.0.8195.77**
on CEF branch 8195, including the release's Skia and V8 Git rolls. The CEF tree,
side API v19, wrapper API 15600, native hooks and every fork change remain intact.

Applicable upstream changes include macOS drag handling and IOSurface validation,
Blink lifecycle and script reentrancy, navigation ownership and DevTools handling.
Individual CVE coverage is not inferred from version labels in other milestones.

`chromium.patch` preserves exactly the previous fork's changed lines. Unchanged
patches reference preceding compositions. The builder checks every dependency
revision against the pinned Chromium tag, the complete applied source snapshot
and preservation of each fork patch. DEPS changes contain the two recorded Git
rolls and an unpopulated conditional Windows-internal dependency; no toolchain
or hook changes are introduced.

```sh
python3 scripts/cef-engine-security-update.py --version 160.0.8195.77 --logs <fresh-backup-directory>
python3 scripts/cef-engine-r38-build.py --jobs 8
```

Packaging, startup, extension, private isolation, file access and signed update
preservation remain separate qualification gates.
