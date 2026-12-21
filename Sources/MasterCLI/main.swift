import Foundation

// masterdl — command-line client and MCP server for Master Downloader.app.
// Foundation only: talks to the running app through its local HTTP API (docs/API.md).

let exitCode = await CLI.run(Array(CommandLine.arguments.dropFirst()))
exit(exitCode)
