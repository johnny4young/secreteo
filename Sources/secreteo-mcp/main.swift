import DictationAgents
import Foundation

let status = await DictationMCPCommand.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    executable: URL(fileURLWithPath: CommandLine.arguments[0]))
if status != 0 {
    exit(status)
}
