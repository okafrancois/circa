# CLI control — design note

## Goal

Let local coding agents drive Circa from the terminal with the user's existing Spaces, profiles and signed-in sessions (for example Google Play Console or App Store Connect). The agent never re-authenticates, never sees raw credentials, and Circa opens no network port.

## Architecture

```
circa (CLI) ──NDJSON JSON-RPC──▶ <dataRoot>/CircaControl.sock ──▶ Circa app
                                                                  ├─ Spaces / windows / tabs model
                                                                  └─ in-process CEF DevTools bridge
```

### Modules

- `CLIControlCore`: a lean module shared by the app and the CLI. It holds the wire protocol (`CLIControlProtocol`), discovery defaults, peer authentication helpers and the untrusted-content framing. It has no AppKit or engine dependency, so the `circa` binary stays small.
- `CircaCLICore`: the CLI's parser, client, formatter and runner, built on `CLIControlCore`.
- `Orbit/CLIControl`: the in-app socket server, router, method catalog, page scripts, session registry and the window indicator.

### Transport

- One authenticated Unix domain socket: `<dataRoot>/CircaControl.sock`.
- macOS limits `sun_path` to 104 bytes. When `<dataRoot>` is too long, the socket is bound under a short path in `NSTemporaryDirectory()` instead.
- Discovery metadata is written atomically, mode `0600`, to `<dataRoot>/CircaControl.json`. It records the effective socket path, the protocol version and the app PID, so the CLI finds the socket in both cases.

### Wire protocol

- Newline-delimited JSON (NDJSON), one JSON-RPC style message per line.
- Request: `{"id": 1, "method": "tabs.list", "params": {...}}`.
- Response: `{"id": 1, "result": {...}}` or `{"id": 1, "error": {"code": ..., "message": ...}}`.
- `hello` negotiates the protocol version. The CLI refuses to talk to a server with an incompatible major version.
- `methods` returns a self-describing catalog: each method's name, summary, JSON Schema for `params` and `result`, and a `mutates` flag. Agents use it to discover the API without reading source code.

### Page inspection and interaction

- Every page operation runs in-process through Circa's existing CEF DevTools bridge (`ACRExecuteDevToolsMethod`, wrapped by `ChromiumSurface.devToolsCall`).
- `--remote-debugging-port` stays forbidden. CLI control opens zero TCP ports.
- Trusted Chromium input (`Input.dispatchMouseEvent`, `Input.dispatchKeyEvent`, `Input.insertText`) is allowed through the bridge allowlist (`H-S7`) only for calls that come from the user-enabled CLI control path. Other bridge callers keep the previous allowlist.
- WebKit development builds have no DevTools bridge; they fall back to synthetic DOM events, which some sites ignore.

### Background tabs

- `tabs.open` opens in the background by default, and page operations on a tab in another Space or an unloaded tab create its surface off-screen. The window's visible Space and selected tab do not change, so the user never sees a Space-switch flash while an agent works.
- Only `tabs.activate`, `spaces.activate` and `open --foreground` change what the user sees.

### Element refs

- `tabs.snapshot` returns the page's interactive elements (links, buttons, inputs, selects, ARIA widgets) with a role, accessible name and a ref: `@e1`, `@e2`, …
- Refs are monotonic per tab and bound to the document generation and URL that produced them.
- After a navigation or document replacement, an old ref fails with a clear "stale ref, take a new snapshot" error instead of hitting the wrong element.

### Same-origin frame refs

- The snapshot walks into same-origin `<iframe>` and `<frame>` elements, up to 4 levels deep. Each frame document gets a frame number (`f1`, `f2`, …) and its elements get refs such as `@f1e1`. Main-document refs keep the `@e1` form.
- Frame elements are indented under an `iframe f1 "title"` line in the outline and carry `frame: "f1"` in the element list.
- Resolving a frame ref scrolls the element into view inside its frame and the host frame into view in its parent, then adds each host frame's content offset (border and padding included) so the click lands on the exact viewport pixel.
- A frame that is removed, or that loads another document, turns its refs stale. A new document in the frame gets a new frame number, so refs are never reused.
- Cross-origin frames are never entered. The outline notes them as `[iframe cross-origin src="https://host/path"]`, with the query and fragment dropped so tokens in the address do not leak.

### Session tab claims

Several agents can share one Circa without stepping on each other or on the user's tabs.

- A session is a caller-chosen name: 1 to 64 ASCII letters, digits, `.`, `_` or `-`. The CLI sends it from `--session` or `$CIRCA_SESSION`.
- `tabs.open` with a session claims the new tab for it. `tabs.claim` claims an existing tab (`force` takes it over from another session); `tabs.release` releases it.
- With a session, `tabs.navigate`, `tabs.reload`, `tabs.back`, `tabs.forward`, `tabs.click`, `tabs.fill`, `tabs.type`, `tabs.press` and `tabs.eval` refuse a tab claimed by another session, with error code `tabClaimed` naming the owner. Unclaimed tabs stay usable.
- With a session, `tabs.close` closes only a tab that session claimed, unless `force` is set. A session therefore never closes the user's tabs by accident.
- `tabs.list` reports each claimed tab's `session` and filters on `session`. `sessions.list` lists sessions and their tabs. `sessions.close` closes only the tabs the session claimed, then forgets the session.
- Claims live in memory in the app. They are dropped when their tab closes, including when the user closes it, and when Circa quits.
- Claims coordinate cooperating callers; they are not an access control. A caller that sends no session, or passes `force`, can still act on any non-private tab.

### Control indicator

- While a mutating request runs, every non-private window shows a top-center **Controlled by <caller>** pill. Read-only requests (`tabs.list`, `tabs.read`, `tabs.snapshot`, `tabs.screenshot`, …) do not raise it; the catalog's `mutates` flag decides.
- The pill stays a few seconds after the last mutation, so a burst of commands shows one steady pill.
- Its **Stop** button drops every connection and in-flight request at once, removes the socket, forgets session approvals and turns **Allow control from the command line** off.

## Security model

### Opt-in switch

- Off by default: `allowCommandLineControl = false` in `BrowserSettingsDocument`.
- Exposed in Settings › Advanced (**Allow control from the command line**) and in the Developer menu.
- Settings › Advanced also has an **Install circa Command** button. It links `~/.local/bin/circa` to the bundled binary (symlinks only; it never overwrites a regular file) and warns when `~/.local/bin` is not on `PATH`.
- The socket exists only while the setting is on. Turning it off closes the listener, drops open connections and removes the socket at once.
- No RPC method can change this setting. Only the user can turn it on.

### Filesystem hardening

- The socket is bound inside a fresh `0700` temporary directory, set to `0600`, then atomically renamed into place.
- A `flock` lockfile prevents two instances from serving the same data root.
- The parent directory is checked: a group- or world-writable parent without the sticky bit is refused.
- On exit, Circa removes the socket only if its `(st_dev, st_ino)` still match the one it created, so it never deletes a file someone else put there.

### Peer authentication (macOS)

Each connection goes through three layers:

1. `getpeereid`: the peer must run as the same UID as Circa.
2. `LOCAL_PEERTOKEN`: Circa reads the peer's audit token.
3. `SecCodeCopyGuestWithAttributes` with that token: Circa inspects the signing identifier, Team ID, cdhash and hardened runtime flag of the peer process.

Admission rules:

- **Signed builds** admit peers signed with Circa's own Team ID (the bundled `circa` binary) without a prompt.
- Any other local binary triggers a prompt: **Allow Once**, **Allow for Session**, **Deny**.
- Interpreters, shells and relays (`python`, `node`, `sh`, `zsh`, `bash`, `nc`, `socat`, and similar) are limited to **Allow Once**, because their identity says nothing about the script they run.
- **Ad-hoc and synthetic builds** have no stable Team ID. They check the same-UID peer identity and serve only their isolated synthetic data root.

### Data exposure

- Private (incognito) windows are excluded: never listed, never addressable by id.
- Navigation URLs are validated; internal and restricted schemes (for example `chrome:`, `devtools:`, `file:`, `javascript:`) are refused.
- Sensitive fields (`password`, credit-card and one-time-code inputs) appear as `••••` in snapshots.
- Raw cookie and password stores are never exposed by any method.

### Prompt-injection defense

Page content is untrusted. The CLI wraps every page-derived output (`read`, `snapshot`, `eval`) in randomized markers:

```
<<<UNTRUSTED_PAGE_CONTENT nonce=<16 hex>>>
...page-derived text...
<<<END_UNTRUSTED_PAGE_CONTENT nonce=<same 16 hex>>>
```

- The nonce is fresh for each output, so a page cannot forge the closing marker.
- Look-alike boundary markers inside the content are neutralized after confusable folding (Unicode look-alikes of `<`, `>` and the marker words).
- Chat template control tokens are stripped from the content.

## v1 scope

Included:

- Space, window and tab inventory.
- Open a tab in a given Space (in the background by default), activate and close tabs.
- Navigate, reload, back, forward, wait for load or selector.
- Readable text extraction.
- Interactive snapshots with `@e` refs, and `@f1e1` refs inside same-origin frames.
- Session tab claims (`--session`, `sessions`, `claim`, `release`).
- Background operation without changing the visible Space.
- A **Controlled by <caller>** indicator with a Stop button.
- A Settings button that installs `~/.local/bin/circa`.
- Click, fill, type, press.
- JavaScript evaluation.
- PNG screenshots.
- Generic `call` plus `methods` introspection.
- The `circa` CLI bundled at `Contents/MacOS/circa`.

## Known limits and future work

- No streaming event subscriptions (navigation, console, network); agents poll with `wait`.
- Session claims are advisory and in memory only: callers that send no session or pass `force` are not restricted, and claims do not survive a restart.
- No refs inside cross-origin frames (out-of-process frames would need their own DevTools session); they are only noted in the outline.
- Shadow DOM contents are not walked by the snapshot.
- No per-origin permission scoping; an admitted peer can act on any non-private tab.
