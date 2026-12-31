import DictationAgents
import Foundation

// The first argument is only a name when a shell finds the helper through PATH.
exit(await DictationMCPCommand.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])))
