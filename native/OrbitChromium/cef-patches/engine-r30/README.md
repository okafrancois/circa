# Directory picker mode (r30)

r30 carries the complete r29 composition unchanged on Chromium **158.0.8127.108**
(CEF 8127 fork, wrapper API 15600, side API v19) and adds one CEF delta.

File System Access `showDirectoryPicker()` asks Chrome's `SelectFileDialog` for
`SELECT_FOLDER`. CEF translates dialog types for `CefDialogHandler::OnFileDialog`,
but had no case for it: the request fell through as `FILE_DIALOG_OPEN`, an empty
single-file chooser, so the shell showed a file panel and no directory could be
picked. `cef-delta.patch` maps `SELECT_FOLDER` to the fork's existing-directory mode
(`FILE_DIALOG_OPEN_EXISTING_FOLDER`), the mode already used for native directory
selection. It is not a folder upload: no file enumeration and no upload
confirmation; Chrome's File System Access permission and sensitive-directory checks
still run after the choice. Hosted folder uploads (`SELECT_UPLOAD_FOLDER`) are
unchanged.

No Chromium patch, exported function or side API change is involved.

On the r29 source tree (complete r27 composition applied), with no other writer:

```sh
python3 scripts/cef-engine-r30-build.py --apply --jobs 8
```

The builder verifies every earlier pin, union and delta under the shared source lock,
applies the delta, rebuilds incrementally at nice 10 and refuses to replace an r30
distribution. Packaging and product qualification are separate steps; these pins
do not mean a shipped engine. The product check is
`scripts/orbit-chromium-app.py smoke --file-system-access-only`.
