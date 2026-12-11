# CLI control — design note

## Goal

Let local coding agents drive Circa from the terminal with the user's existing Spaces, profiles and signed-in sessions (for example Google Play Console or App Store Connect). The agent never re-authenticates, never sees raw credentials, and Circa opens no network port.

## Architecture

```
circa (CLI) ──NDJSON JSON-RPC──▶ <dataRoot>/CircaControl.sock ──▶ Circa app
                                                                  ├─ Spaces / windows / tabs model
                                                                  └─ in-process CEF DevTools bridge
```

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

### Element refs

- `tabs.snapshot` returns the page's interactive elements (links, buttons, inputs, selects, ARIA widgets) with a role, accessible name and a ref: `@e1`, `@e2`, …
- Refs are monotonic per tab and bound to the document generation and URL that produced them.
- After a navigation or document replacement, an old ref fails with a clear "stale ref, take a new snapshot" error instead of hitting the wrong element.

## Security model

### Opt-in switch

- Off by default: `allowCommandLineControl = false` in `BrowserSettingsDocument`.
- Exposed in Settings › Advanced (**Allow control from the command line**) and in the Developer menu.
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
- Interactive snapshots with `@e` refs.
- Click, fill, type, press.
- JavaScript evaluation.
- PNG screenshots.
- Generic `call` plus `methods` introspection.
- The `circa` CLI bundled at `Contents/MacOS/circa`.

## Known limits and future work

- No streaming event subscriptions (navigation, console, network); agents poll with `wait`.
- No multi-session background daemon with tab claims; concurrent agents can act on the same tab.
- No refs inside cross-origin iframes.
- No visible "under control" indicator with a Stop button.
- No per-origin permission scoping; an admitted peer can act on any non-private tab.
