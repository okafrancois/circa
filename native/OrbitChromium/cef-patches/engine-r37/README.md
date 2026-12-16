# Chromium 160.0.8195.76 maintained roll (r37)

r37 moves the complete r36 fork from Chromium 160.0.8195.43 to **160.0.8195.76**
on CEF branch 8195, including the release's ANGLE, Dawn, DevTools, Skia and V8
Git rolls. The CEF tree, side API v19, wrapper API 15600 and every fork change
remain intact. The upstream CEF API 16000 declaration does not require changing
the product's frozen wrapper contract.

Applicable upstream changes cover Blink lifetime and origin isolation, network
cache validation, worker cancellation, WebCodecs buffers, macOS audio encoder
ownership and Mach IPC notifications. The upstream dependency rolls include
Maglev type handling, Tint operand cloning, Metal shader indexing and Skia
resource lifetime fixes.
Individual CVE coverage is not inferred from version labels in other milestones.

`chromium.patch` and any rebased dependency patches preserve exactly the previous
fork's changed lines. Unchanged patches reference the preceding compositions.
The builder checks every dependency revision against the pinned Chromium tag,
the complete applied source snapshot and preservation of each fork patch.
DEPS changes contain only the five recorded Git rolls; no new toolchain or hooks.

```sh
python3 scripts/cef-engine-security-update.py --version 160.0.8195.76 --logs <fresh-backup-directory>
python3 scripts/cef-engine-r37-build.py --jobs 8
```

Packaging, startup, extension, private isolation, file access and signed update
preservation remain separate qualification gates.
