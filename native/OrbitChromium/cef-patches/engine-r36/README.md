# Chromium 160.0.8195.43 maintained roll (r36)

r36 moves the complete r35 fork from Chromium 160.0.8195.40 to **160.0.8195.43**
on CEF branch 8195, including the release's ANGLE, Dawn, Skia and V8 Git rolls.
The CEF tree, side API v19, wrapper API 15600 and every fork change remain intact.

Applicable upstream fixes include IndexedDB reentrancy, permission decisions,
WebRTC teardown, active blob buffers, canvas text measurement, layout tree mutation
and cross-document stylesheet state. The file chooser merge retains both the
upstream interception behavior and the existing CEF entry point.

`chromium.patch` and the rebased Dawn patch preserve exactly the previous fork's
changed lines. Other patches are referenced from the preceding compositions.
The builder checks every dependency revision against the pinned Chromium tag,
the complete applied source snapshot and preservation of each fork patch.

```sh
python3 scripts/cef-engine-security-update.py --version 160.0.8195.43 --logs <fresh-backup-directory>
python3 scripts/cef-engine-r36-build.py --jobs 8
```

Packaging, startup, extension, private isolation, file access and signed update
preservation remain separate qualification gates.
