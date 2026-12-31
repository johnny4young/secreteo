import DictationAgents
import Foundation

let rawExecutable = CommandLine.arguments[0]
// Avoid turning a bare PATH-invoked name into a CWD-relative path.
let executable: URL = rawExecutable.contains("/")
    ? URL(fileURLWithPath: rawExecutable)
    : (Bundle.main.executableURL ?? URL(fileURLWithPath: rawExecutable))
let status = await DictationMCPCommand.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    executable: executable)
if status != 0 {
    exit(status)
}
