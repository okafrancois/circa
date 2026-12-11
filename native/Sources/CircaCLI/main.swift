// Entry point of the `circa` command bundled at Contents/MacOS/circa.
// SwiftPM builds the core as the CircaCLICore module; CMake compiles both into one module.
#if canImport(CircaCLICore)
import CircaCLICore
#endif
import Darwin

exit(CircaCLIRunner().run(Array(CommandLine.arguments.dropFirst())))
