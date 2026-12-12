# Native context menu compatibility (r34)

r34 preserves the complete r33 CEF8195 / Chromium160.0.8195.39 union, API19 and wrapper15600. Native hosted windows do not have a Views anchor for Chrome toasts. Context menu commands now skip that toast controller when no Views browser window exists; the command itself still runs. This prevents a fatal missing-anchor assertion after copying an image.

The full source snapshots retain the r33 build and admission contracts. `views-toast.patch` is the only additional source delta. Build with `python3 scripts/cef-engine-r34-build.py --jobs 8`. Product startup, exact image-copy contents, extensions, private isolation, file access and signed update preservation remain mandatory qualification gates.
