# Maintained-branch security roll (r31)

r31 carries the complete r30 composition onto Chromium **158.0.8127.135**.
CEF stays on the ported 8127 fork, wrapper API 15600 and side API v19. The r21
Chromium/CEF unions, every r22/r23/r24/r26/r27 delta and the r30 directory picker
CEF delta remain required by the builder. No stock engine replacement or new fork
feature is involved.

Chrome 159 reached the stable channel with the
[desktop security announcement](https://chromereleases.googleblog.com/2026/12/stable-channel-update-for-desktop_01009249016.html)
of 8 December 2026. The 158 branch kept receiving security merges after 158.0.8127.108;
the [source delta](https://chromium.googlesource.com/chromium/src/+log/158.0.8127.108..158.0.8127.135)
and its ANGLE, Dawn, Skia, PDFium, V8, libvpx and DevTools rolls reference the bugs of
27 CVEs listed in that announcement, including critical CVE-2026-147970 (ShapeDetection)
and CVE-2026-147989 (Dawn). Restricted details prevent a claim of exploit reproduction or
a complete per-CVE reachability assessment, and fixes that were not merged to the 158
branch are not part of this roll.

These references identify source patches, not confirmed macOS exposure. The ShapeDetection
downscale feature is disabled by default on macOS; the Dawn workaround targets a
Vulkan PowerVR driver. Neither reference establishes a critical vulnerability in the
macOS product. Other fixes cover enabled cross-platform components; per-CVE runtime
reachability is not fully assessed.

On the r30 source tree, with no other writer:

```sh
python3 scripts/cef-engine-security-update.py --version 158.0.8127.135 --logs <new-backup-directory>
python3 scripts/cef-engine-r31-build.py --jobs 8
```

The source roll merges without conflicts and changes no CIPD package, toolchain or hook.
The builder holds the shared source lock through verification, compilation and export,
checks every existing union, delta and version marker, and refuses to replace an r31
distribution. Packaging and product qualification are separate steps; these pins do not
mean a shipped engine.
