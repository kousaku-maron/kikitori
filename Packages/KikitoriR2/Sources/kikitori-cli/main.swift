import Foundation
import KikitoriR2

@main
struct KikitoriCLIMain {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let output = await R2CLICommand.run(arguments: args)
        if !output.stdout.isEmpty {
            FileHandle.standardOutput.write(Data(output.stdout.utf8))
        }
        if !output.stderr.isEmpty {
            FileHandle.standardError.write(Data(output.stderr.utf8))
        }
        exit(output.exitCode)
    }
}
