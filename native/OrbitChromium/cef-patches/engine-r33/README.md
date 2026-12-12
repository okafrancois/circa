# Supported milestone engine (r33)

r33 ports the complete r32 maintained fork to CEF **8195** and Chromium
**160.0.8195.39**. The CEF branch is supported as Beta; 8127 is now listed as legacy.
The side API remains v19 and the application/wrapper API remains 15600.

The complete union includes native hosted windows, extension component loading,
multiple private contexts, legacy cookies, system passkeys, popup ownership and
leases, shutdown guards and directory selection. Working additions from earlier
engine deltas are included in `cef.patch`; the builder rejects untracked CEF sources.

The port preserves the upstream secure-input deactivation fix, password bubble
ownership checks, trusted-vault cleanup and weak/scoped dialog lifetime guards.
CEF's dialog, GTK, application menu and hosted folder patches are rebased onto the newer
source. Notification delivery now reports its outcome: the fork still asks macOS for
permission only when a site actually sends a notification, and passes the result through
on grant, denial, failure and service teardown.

- `cef.patch` is the complete fork against the pinned CEF branch head.
- `chromium.patch` records the complete applied Chromium composition, including
  CEF's patches. It is the builder's exact source admission snapshot.
- `chromium-direct.patch` applies the additional fork changes after CEF's own
  patch series. Do not apply `chromium.patch` over an already patched CEF source.
- The dependency patches record the CEF changes to the populated dependency
  repositories; their heads and exact working diffs are verified before and after
  compilation.

From a clean source with the CEF branch head and no other writer, apply `cef.patch`
to a separate CEF source repository and commit it on a prepared branch. Then run:

```sh
python3 scripts/cef-engine-milestone-migrate.py --version 160.0.8195.39 \
  --cef-source <prepared-cef-repository> --cef-ref <prepared-branch> \
  --cef-commit <prepared-commit> --logs <fresh-backup-directory>
# Hold source_tree_lock() while applying the additional Chromium delta:
git -C .tools/chromium-fork/chromium/src apply --intent-to-add \
  "$PWD/native/OrbitChromium/cef-patches/engine-r33/chromium-direct.patch"
python3 scripts/cef-engine-r33-build.py --jobs 8
```

The migration backs up working changes, uses the configured local tools, supports
shallow prepared repositories and retains the existing codec output directory.
The builder checks the release, dependencies, complete source composition and
native markers, runs Ninja at nice 10 / at most eight jobs, and refuses to replace
an existing distribution. Packaging, ABI, product and update-preservation gates
remain separate from the source build.
