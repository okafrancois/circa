# Circa application identity

`Orbit.icns` is the Day default, copied unchanged from
`native/Sources/BrowserShell/AppIcons/stage.icns`. Run
`python3 scripts/orbit-app-icon.py` to synchronize it. CMake, synthetic packaging,
release packaging and the notification helper all use this same file and
`CFBundleIconFile = Orbit.icns`. The release DMG contains the packaged application;
it has no separate icon artwork or background image.

Day and Night use the shoreline artwork. The settings picker also shows a
previously chosen classic icon until its owner chooses another. The old resource
names and preferences remain valid across application updates.

The running app and the Dock tile plug-in read the same selection. Restore
Default removes the preference. Finder uses the bundle icon. The application
does not install a custom Finder icon inside its signed bundle.

The displayed product name is Circa. `Orbit.app`, its executable and module names,
bundle identifiers, update identity, data directories and secure-storage names remain
stable for existing installations. `CFBundleName` is Circa. The raw
`CFBundleDisplayName` deliberately remains Orbit: macOS compares that value with
the bundle filename before accepting a localized display name. Both localized
InfoPlist names are Circa, with `LSHasLocalizedDisplayName` enabled. This metadata
exception lets Finder, LaunchServices, Dock and the app switcher display Circa
while updates continue replacing Orbit.app in place. The notification helper uses
the visible product name rather than the raw compatibility display name.

See [Apple's display-name rule](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/CoreFoundationKeys.html#//apple_ref/doc/uid/TP40009249-SW13).
