# CLI control — design note

## Goal

Let local coding agents drive Circa from the terminal with the user's existing Spaces, profiles and signed-in sessions (for example Google Play Console or App Store Connect). Circa reuses the active browser profiles and opens no network port. An admitted agent can access sensitive page data.

## Architecture

```
circa (CLI) ──NDJSON JSON-RPC──▶ <dataRoot>/CircaControl.sock ──▶ Circa app
                                                                  ├─ Spaces / windows / tabs model
                                                                  └─ in-process CEF DevTools bridge
```

### Modules

- `CLIControlCore`: a lean module shared by the app and the CLI. It holds the wire protocol (`CLIControlProtocol`), typed method catalog, discovery defaults, peer authentication helpers and the untrusted-content framing. It has no AppKit or engine dependency, so the `circa` binary stays small.
- `CircaCLICore`: the CLI's parser, client, formatter and runner, built on `CLIControlCore`.
- `Orbit/CLIControl`: the in-app socket server, router, access policy, page scripts, session registry and the window indicator.

### Transport

- One authenticated Unix domain socket: `<dataRoot>/CircaControl.sock`.
- macOS limits `sun_path` to 104 bytes. When `<dataRoot>` is too long, the socket is bound under a short path in `NSTemporaryDirectory()` instead.
- Discovery metadata is written atomically, mode `0600`, to `<dataRoot>/CircaControl.json`. It records the effective socket path, the protocol version and the app PID, so the CLI finds the socket in both cases.

### Wire protocol

- Newline-delimited JSON (NDJSON), one JSON-RPC style message per line.
- Request: `{"id": 1, "method": "tabs.list", "params": {...}}`.
- Response: `{"id": 1, "result": {...}}` or `{"id": 1, "error": {"code": ..., "message": ...}}`.
- `hello` negotiates the protocol version. The CLI refuses to talk to a server with an incompatible major version.
- `methods` returns a self-describing catalog: each method's name, summary, a JSON Schema for `params`, the legacy result description, `resultSchema`, `usage`, `pageData`, `raisesIndicator` and `mutates`. Agents use it to discover the API without reading source code.
- Older v1 browsers ignore unknown parameters. The CLI checks the running catalog before sending `search`, `state`, `diff` or `strict` so unsupported conditions fail explicitly.
- A client that closes its connection cancels the request it was waiting for.

### Page inspection and interaction

- Scripted page operations run in-process through Circa's existing CEF DevTools bridge (`ACRExecuteDevToolsMethod`, wrapped by `ChromiumSurface.devToolsCall`).
- `--remote-debugging-port` stays forbidden. CLI control opens zero TCP ports.
- Trusted Chromium input (`Input.dispatchMouseEvent`, `Input.dispatchKeyEvent`, `Input.insertText`) is on the bridge's DevTools allowlist (`H-S7`). That allowlist is per method, not per caller: every native caller inside Circa may use these methods, and only CLI control does. Web pages and extensions cannot reach the bridge at all.
- WebKit development builds have no DevTools bridge; they fall back to synthetic DOM events, which some sites ignore.

### Background tabs

- `tabs.open` opens in the background by default, and page operations on a tab in another Space or an unloaded tab create its surface off-screen. The window's visible Space and selected tab do not change, so the user never sees a Space-switch flash while an agent works.
- A tab that was never loaded, or was put to sleep to save memory, is brought back first. Page operations wait for it to finish loading, within the request's timeout; the blank document a new surface starts with never counts as the page.
- Selection commands including `tabs.activate`, `spaces.activate`, `isolate --foreground` and `open --foreground` change what the user sees.

### Element refs

- `tabs.snapshot` returns the page's interactive elements (links, buttons, inputs, selects, ARIA widgets) with a role, accessible name and a ref: `@e1`, `@e2`, …
- The router reserves a separate range of element numbers for each snapshot before evaluation. Each range has room for `maxElements` new refs per frame. Existing elements keep their refs. Replacing a document resets its registry and does not recycle earlier numbers while the controller lives. A same-document URL change can retain refs.
- After a document replacement, an old ref fails with a clear "stale ref, take a new snapshot" error instead of hitting the wrong element.

Chromium `find` requests the accessibility tree of the main frame and eligible same-origin descendants. Only role/name matches are resolved into DOM objects. The renderer verifies document ownership, open roots, frame ancestry and visibility before registering the node. Temporary DevTools handles are released. Role clicks use the mutating `tabs.click` method. Two consecutive probes must agree on ref, generation and geometry before the action is dispatched.

### Same-origin frame refs

- The snapshot walks into same-origin `<iframe>` and `<frame>` elements, up to 4 levels deep. Each frame document gets a frame number (`f1`, `f2`, …) and its elements get refs such as `@f1e1`. Main-document refs keep the `@e1` form.
- Frame elements are indented under an `iframe f1 "title"` line in the outline and carry `frame: "f1"` in the element list.
- Resolving a frame ref scrolls the element into view inside its frame and the host frame into view in its parent, then adds each host frame's content offset (border and padding included) so the click lands on the exact viewport pixel.
- A frame that is removed, or that loads another document, turns its refs stale. A new document in the frame gets a new frame number, so refs are never reused.
- The default snapshot does not enter cross-origin frames. The outline notes them as `[iframe cross-origin src="https://host/path"]`, with the query and fragment dropped so tokens in the address do not leak.

### Explicit subframe operations

`tabs.frame` accepts only snapshot, click and fill. It requires a tab and an HTTP(S) origin and is denied under all access limits. The Chromium bridge selects exactly one live child of that browser by origin and optional name. A private CEF message reaches the selected frame even when its renderer is separate. The renderer accepts only messages from the browser process, checks the origin and name again and evaluates a browser-generated operation. There is no page binding or peer-supplied script parameter. A one-shot reply is matched by browser, frame identity and request nonce, expires after five seconds and is treated as untrusted page data. Frame snapshots use the same ref allocator and masking rules as top-level snapshots.

### Session tab claims

Several agents can share one Circa without stepping on each other or on the user's tabs.

- A session is a caller-chosen name: 1 to 64 ASCII letters, digits, `.`, `_` or `-`. The CLI sends it from `--session` or `$CIRCA_SESSION`.
- `tabs.open` with a session claims the new tab for it. `tabs.claim` claims an existing tab (`force` takes it over from another session); `tabs.release` releases it.
- With a session, `tabs.navigate`, `tabs.reload`, `tabs.back`, `tabs.forward`, `tabs.click`, `tabs.fill`, `tabs.type`, `tabs.press`, `tabs.dialog` and `tabs.eval` refuse a tab claimed by another session, with error code `tabClaimed` naming the owner. Unclaimed tabs stay usable.
- With a session, `tabs.close` closes only a tab that session claimed, unless `force` is set. A session therefore never closes the user's tabs by accident.
- `tabs.list` reports each claimed tab's `session` and filters on `session`. `sessions.list` lists sessions and their tabs. `sessions.close` closes only the tabs the session claimed, then forgets the session.
- By default claims live in memory. They are dropped when their tab closes, including when the user closes it, and when Circa quits.
- `sessions.create` accepts exactly one of `temporary` and `persistent`. Both use a new isolated Space. Persistent bindings and tab UUIDs are written atomically to a private file under `CLIIsolations`. Recovery checks the creation record against the restored model and discards missing tab IDs, standalone windows and tabs outside the original Space. Invalid bindings stay unavailable until explicitly closed. Session close leaves persistent Spaces intact. No stored session can grant access.
- Claims coordinate cooperating callers; they are not an access control. A caller that sends no session, or passes `force`, can still act on any non-private tab.

### Control indicator

- While a request changes something or looks into a page, every non-private window shows a top-center **Controlled by <caller>** pill. Page reads count: `tabs.read`, `tabs.snapshot`, `tabs.screenshot` and `tabs.wait`. Inventory calls (`status`, `spaces.list`, `windows.list`, `tabs.list`, `sessions.list`, …) do not. `CLIControlRouter.raisesIndicator` decides; the catalog's `mutates` flag only says whether a method changes state.
- The pill stays a few seconds after the last such request, so a burst of commands shows one steady pill.
- Its **Stop** button drops every connection and in-flight request at once, removes the socket, forgets session approvals and turns **Allow control from the command line** off. Work in progress ends at its next step: cancellation is checked after every wait and before every effect, so a stopped `sessions.close` leaves its remaining tabs open. A script that `tabs.eval` already started belongs to the page and may keep running there; its result is dropped.

## Security model

### Opt-in switch

- Off by default: `allowCommandLineControl = false` in `BrowserSettingsDocument`.
- Exposed in Settings › Advanced (**Allow control from the command line**) and in the Developer menu.
- Settings › Advanced also has an **Install circa Command** button. It links `~/.local/bin/circa` to the bundled binary (symlinks only; it never overwrites a regular file) and warns, with a line to copy, when the login shell's `PATH` lacks `~/.local/bin`. The app's own `PATH` is not used: an app opened from the Dock does not get the shell's.
- The socket exists only while the setting is on. Turning it off closes the listener, drops open connections and removes the socket at once.
- No RPC method can change this setting. Only the user can turn it on.

### Filesystem hardening

- The socket is bound inside a fresh `0700` temporary directory, set to `0600`, then atomically renamed into place.
- A `flock` lockfile prevents two instances from serving the same data root. The file is never removed: deleting it would let another process lock a new file at the same path while the old one is still held.
- The parent directory is checked: a group- or world-writable parent without the sticky bit is refused.
- On exit, Circa removes the socket only if its `(st_dev, st_ino)` still match the one it created, so it never deletes a file someone else put there.

### Peer authentication (macOS)

Each connection goes through three layers:

1. `getpeereid`: the peer must run as the same UID as Circa.
2. `LOCAL_PEERTOKEN`: Circa reads the peer's audit token.
3. `SecCodeCopyGuestWithAttributes` with that token: Circa inspects the signing identifier, Team ID, cdhash and hardened runtime flag of the peer process. A Team ID counts only when the running code also satisfies `anchor apple generic and certificate leaf[subject.OU] = "<team>"`.

Admission rules:

- **Signed builds** admit the bundled `circa` without a prompt: Circa's own verified Team ID, hardened runtime, and the signing identifier the release gives it, `<app bundle id>.circa`. Other programs of the same team are asked about.
- Any other local binary triggers a prompt: **Deny**, **Allow for Session**, **Allow Once**, **Deny and Turn Off**. Return denies, and so does no answer within 60 seconds.
- Interpreters, shells and relays (`python`, `node`, `sh`, `zsh`, `bash`, `nc`, `socat`, and similar) are limited to **Allow Once**, because their identity says nothing about the script they run.
- **Synthetic runs** without a Team ID admit any program of the same user; they serve only their isolated synthetic data root. Any other build without a Team ID asks, like for an unknown program.
- A session approval is remembered by verified team and signing identifier, or else by cdhash, so it never covers another program.

What this admission means: the bundled `circa` is admitted whoever runs it. Once the setting is on, **any program running under the user's account can control signed-in tabs** by running that command. The prompt names programs that speak to the socket directly; it is not a barrier against local malware. This is a deliberate choice, and the setting's description says so.

Prompt limits:

- The prompt is a floating panel, not a modal session: windows, other requests and the Stop button keep working while it waits. It shows even when Circa has no window.
- One program has at most one prompt, at most 3 prompts wait at once, and a denied program is refused for 30 seconds without asking. Programs over a limit are refused at once.
- A program that disconnects before its turn is never asked about; its open prompt closes.
- Connections that are not admitted yet have their own limit (16), apart from admitted ones (32), and each connection buffers a bounded amount of input.
- Synthetic runs accept `--orbit-cli-control-require-approval`, which turns off every automatic admission so the prompt can be exercised. Other launches ignore it.

### Data exposure

- Private (incognito) windows are excluded: never listed, never addressable by id. While one is in front, a command that names no tab or window is refused instead of acting on another window.
- Only `http` and `https` addresses can be opened.
- Page operations act only on documents whose address is `http`, `https` or `about:blank` (`BrowserCLIControlPolicy`). This is an allowlist: browser pages, extensions, local files, developer tools, `view-source:`, `data:`, `blob:` and any other scheme are **restricted**, also when the user opened them. The address about to be loaded counts as well as the one shown.
  - The check runs on the stored address before a tab is loaded, on the live page, and inside the surface right before and after each DevTools call. A result from a page that became restricted in between is dropped. Two processes are involved, so a page the user switches to a restricted one at the very moment of a call is caught by the second check, not the first.
  - The engine's main frame is asked as well, so Chromium's error page for a failed `http` address is refused.
  - Refused: reading, evaluating, acting, capturing, waiting, and navigating, reloading or moving in the history of a restricted tab. A history step whose destination is restricted is refused before the tab moves. Allowed: `tabs.activate` and `tabs.close`.
  - `tabs.list` keeps these tabs, with `restricted: true` and an empty title and URL. `windows.list` does the same for a window showing one.
- Sensitive fields (passwords, card numbers and codes, one-time codes) appear as `••••` in snapshots. This is a courtesy against accidents, based on field names. `tabs.eval` and `tabs.screenshot` are **not** redacted: a script can read any value of the page, and a picture shows what the page shows.
- Raw cookie and password stores are never exposed by any method.

### Prompt-injection defense

Page content is untrusted. The CLI wraps page text (`read`, `snapshot`, `eval`, exceptions thrown by the page, and `call` for every method that returns page data, `tabs.list` included) in randomized markers:

```
<<<UNTRUSTED_PAGE_CONTENT nonce=<16 hex>>>
...page-derived text...
<<<END_UNTRUSTED_PAGE_CONTENT nonce=<same 16 hex>>>
```

- The nonce is fresh for each output, so a page cannot forge the closing marker.
- Look-alike boundary markers inside the content are neutralized after confusable folding (Unicode look-alikes of `<`, `>` and the marker words).
- Chat template control tokens are stripped from the content.
- Control characters (escape sequences included) other than line feed and tab, and bidirectional override characters are stripped.
- Titles and URLs in tables and one-line results are reduced to one sanitized line.
- `--json` output cannot be framed. It is sanitized the same way, and results that hold page data carry `"untrustedPageContent": true`.
- Errors the app words itself never repeat page text; what a page throws has its own error code, `pageException`.

### Access limits and observations

The shared catalog validates request types, keys, bounds, enums and target combinations on the server before dispatch. An exhaustive method switch handles the request. The client also uses the catalog for command help, completion, sensitive output framing and schema discovery.

`access.limit` is one-way for all admitted clients. The router requires exclusive access when installing it, resolves occurrence and Space identifiers, and tracks expiry with a monotonic clock. The browser writes a marker with no page or scope data. A restart with this marker denies tab access until control is reset in Settings. Scoped operations pin the occurrence. The engine receives a task-local URL check for pending and committed documents and the Chromium main frame. Session names never widen access. The policy governs API requests, including raw calls. It cannot revoke effects already dispatched, constrain unrelated local processes or isolate subresources.

`tabs.watch` sends intermediate result envelopes without a request ID followed by a normal correlated response. Writes are awaited with a two-second deadline. There is no unbounded event queue. Live Chromium surfaces deliver navigation and load transitions, console severity and network metadata through a subscriber registry. By default the bridge projects only resource type, phase, status and a correlation key. Detailed subscriptions require an unrestricted connection and the current page’s exact HTTP(S) origin. The bridge emits reduced metadata without credentials, headers, query strings, fragments or bodies. The engine removes the extra fields for ordinary subscribers. Each detailed stream matches the request origin at every start and redirect, then joins phase data by key. Unmatched requests never expose paths. The stream discards correlation state after an overflow and on completion. Only an explicit network consumer enables the DevTools Network domain. The last consumer disables it even on cancellation. The download coordinator provides transfer changes. Per-reader streams keep the newest 64 updates and count discarded items. Periodic inventory checks catch closure, replacement and expired scopes. Development surfaces without native events retain a sampled fallback. The first event has sequence 1. The client can cancel by disconnecting. Snapshot differences keep up to 16 baselines of up to 256 KiB each in memory and discard them on Stop or access restriction.

`spaces.isolate` records a fresh Space and profile pair under the data root before publishing it. Neither the name nor the fact that a profile is empty proves ownership. Durable records identify pairs after restart. `spaces.destroyIsolation` requires both full IDs and rejects every access limit. The store checks the captured identities and contents at removal. Profile deletion uses the Settings removal journal. Temporary session bindings live in memory and opt in to the same cleanup at session close.

`trace` projects the existing watch stream onto a fixed diagnostic field list. The MCP stdio adapter exposes a subset of the shared catalog, validates every call and injects the launch-time session. Single-tab mode also injects the launch-time tab. The explicit multi-tab mode instead requires a target from the same fixed list of full IDs on every tool call. Both schema and runtime enforce that list. The receiving router still applies the current access policy. Uploads use bounded inline bytes so no browser API can be used to read arbitrary local paths.

`tabs.pdf` uses CEF printing into a random private temporary directory. The browser checks the document before and after printing and removes the temporary output. Only the CLI writes the caller-selected destination.

## v1 scope

Included:

- Space, window and tab inventory with title and URL search after masking and scope filters.
- Open a tab in a given Space (in the background by default), activate and close tabs.
- Navigate, reload, back, forward, wait for load, text or selector state (attached, detached, visible, hidden).
- Readable text extraction.
- Interactive snapshots with `@e` refs, and `@f1e1` refs inside same-origin frames.
- Session tab claims (`--session`, `sessions`, `claim`, `release`).
- Background operation without changing the visible Space.
- A **Controlled by <caller>** indicator with a Stop button.
- A Settings button that installs `~/.local/bin/circa`.
- Click, fill, type, press. The CLI accepts standard input for fill, type, prompt replies and evaluation.
- JavaScript evaluation with a renderer-side execution budget. The browser passes `timeout` to `Runtime.evaluate` as well as bounding the Swift wait. This interrupts synchronous loops without terminating unrelated work when a client disconnects.
- JavaScript dialog status and replies. The shell checks the active dialog on the specified surface and only answers alerts, confirmations, prompts and before-unload requests. A pending dialog releases CLI waiters with `dialogOpen`. Permission, authentication, upload and other native prompts cannot be answered through this method.
- Background links preserve selection. A newly adopted tab inherits a session claim only if the opener still holds it on publication.
- PNG screenshots with compositor-side scaling for tall pages, and PDF export.
- Role/name targeting, unique CSS checks, open shadow roots, field inspection and predicates.
- Browser-wide limits, isolated persistent profiles, snapshot deltas and tab watches with optional resource and download summaries.
- Generic `call` plus `methods` introspection.
- The `circa` CLI bundled at `Contents/MacOS/circa`.

## Known limits and future work

- Event subscriptions report console severity and network metadata. Full console text and complete network traces are unavailable.
- Session claims are advisory. Callers that send no session or pass `force` can still act on a tab. Only persistent sessions recover claims after a restart.
- Explicit subframe actions check targets inside the frame only. They use synthetic DOM events and require an unconstrained connection.
- Closed shadow roots are inaccessible.
- Access is broad until limited. An origin limit is read-only and applies to the main document.
- The bundled `circa` speaks for whichever program runs it; Circa does not identify that program.
