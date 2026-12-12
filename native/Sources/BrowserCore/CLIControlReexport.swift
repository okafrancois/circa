// The control protocol lives in the lean CLIControlCore module so the `circa` command does not
// link the whole browser core; re-export it for every module that imports BrowserCore.
@_exported import CLIControlCore
