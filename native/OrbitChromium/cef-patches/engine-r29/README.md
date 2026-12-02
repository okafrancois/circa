# Maintained-branch security roll (r29)

r29 carries the complete r28 composition onto Chromium **158.0.8127.108**.
CEF stays on the ported 8127 fork, wrapper API 15600 and side API v19. The r21
Chromium/CEF unions and every r22/r23/r24/r26/r27 delta remain required by the builder.
No stock engine replacement or new fork feature is involved.

The [desktop security announcement](https://chromereleases.googleblog.com/2026/12/stable-channel-update-for-desktop.html)
identifies fixes in ANGLE, GPU, Web Authentication, Blink and other components.
The [source delta](https://chromium.googlesource.com/chromium/src/+log/158.0.8127.90..158.0.8127.108)
includes the corresponding dependency rolls. Restricted details prevent a claim of exploit
reproduction or a complete per-CVE reachability assessment.

On the r28 source tree, with no other writer:

```sh
python3 scripts/cef-engine-security-update.py --version 158.0.8127.108 --logs <new-backup-directory>
python3 scripts/cef-engine-r29-build.py --jobs 8
```

The source roll needs one merge in `web_view_impl.h`: retain both the upstream
`is_closing_` guard and the existing `move_pip_enabled_` / `allow_pip_without_user_activation_`
flags. After resolving and staging the file, resume with a new backup directory and
`--dependency-baseline c1ff4094daf96842585398f5900fbe632f25e501` to finish Git rolls.
Inspect the backup ledger and DEPS delta; this roll has no CIPD/toolchain change.
The builder holds the shared source lock through verification, compilation and export,
checks all existing hooks/version markers and refuses to replace an r29 distribution.
Packaging and product qualification are separate steps. These pins do not mean a shipped engine.
