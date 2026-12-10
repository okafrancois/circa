# Maintained-branch security roll (r32)

r32 carries the complete r31 composition onto Chromium **158.0.8127.136**,
commit `427d8cf372a32d7c599a031ce5e856be6f24ed1b`. CEF remains on the ported
8127 fork, side API v19 and wrapper API 15600. All r21 unions, r22-r27 deltas,
native hooks, legacy-cookie compatibility and the r30 directory picker delta remain required.

The [maintained-branch delta](https://chromium.googlesource.com/chromium/src/+log/158.0.8127.135..158.0.8127.136)
updates V8 and Dawn and includes fixes to document/resource lifetime, file access
validation and PDF message handling. This is a source-based security roll, not a
claim that every upstream bug is reachable on macOS or that all Chrome 159 fixes
are present. No new milestone, toolchain, CIPD package or hook is introduced.

The upstream modal-dialog lifetime refactor overlaps two existing changes:

- `chromium-union.patch` preserves every added and removed line of the r21 union;
  only the context of its `components/constrained_window/BUILD.gn` test additions changes.
  Both the existing AppKit-parent tests and the upstream dialog tests remain registered.
- `cef-dialog-compatibility.patch` ports CEF's null-host/windowless and same-root
  reparenting guards to the upstream single-widget implementation. The upstream
  scoped observations and weak lifetime check remain in place.

Start from the complete r31 source tree with no other writer. Run
`cef-engine-security-update.py --version 158.0.8127.136 --logs <new-backup-directory>`.
It backs up the source and stops at these two expected conflicts. With
`source_tree_lock()` held, verify that the conflict set is exactly the two paths
above and that Chromium HEAD equals the pinned commit. Resolve the build file by
retaining both test lists and the AppKit dependency; resolve `HostChanged` by
retaining the upstream weak-pointer guard around the CEF conditional reparenting.
The tracked union and compatibility patches specify the resulting changes against
upstream exactly. Clear the resolved index, then resume dependency synchronization:

```sh
python3 scripts/cef-engine-security-update.py --version 158.0.8127.136 \
  --dependency-baseline 9ae616dc5e330164a498e16e91fd12513d32d77f \
  --logs <another-new-backup-directory>
python3 scripts/cef-engine-r32-build.py --jobs 8
```

The builder verifies the pinned release/dependencies, complete composition and both
ported patches before and after compilation while holding the shared source lock.
It exports a new distribution and refuses to replace it. Engine packaging and
synthetic-product/update-preservation qualification are separate delivery gates.
