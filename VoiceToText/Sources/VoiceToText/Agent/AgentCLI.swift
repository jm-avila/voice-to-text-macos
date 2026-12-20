import Foundation

/// The app binary is also its CLI. With a command after it, it sends that command to
/// the running app, prints the JSON reply, and exits; without one, it opens the app.
///   vtt help                         every command, with examples
///   vtt history list --limit 3       one JSON object on stdout
/// Exit codes: 0 ok, 1 error, 2 usage, 3 not found, 4 app not running.
enum AgentCLI {
    /// nil when the app should open normally.
    static func runIfRequested() -> Int32? {
        // --json is the only output: accepted and ignored, for older scripts.
        var words = CommandLine.arguments.dropFirst().filter { $0 != "--json" }
        // `vtt` alone, from a terminal, would run the app inside the terminal. Show help instead.
        if words.isEmpty, CommandLine.arguments[0].hasSuffix("vtt") { words = ["help"] }
        // macOS passes flags like -NSDocumentRevisionsDebugMode. Not ours.
        guard let first = words.first, !first.hasPrefix("-") || ["--help", "-h"].contains(first) else { return nil }
        do {
            if ["help", "--help", "-h"].contains(first) { return help(words.dropFirst().joined(separator: " ")) }
            return try run(words)
        } catch let error as AgentError {
            print(JSON.string(error.json))
            return error.exit
        } catch {
            print(JSON.string(AgentError.invalid(error.localizedDescription).json))
            return 1
        }
    }

    private static func run(_ words: [String]) throws -> Int32 {
        // The longest command name that matches the first words: "history list".
        guard let command = AgentCommands.all
            .filter({ words.starts(with: $0.name.split(separator: " ").map(String.init)) })
            .max(by: { $0.name.count < $1.name.count }) else {
            throw AgentError.usage("unknown command \"\(words.prefix(2).joined(separator: " "))\". Run `vtt help`")
        }
        let rest = Array(words.dropFirst(command.name.split(separator: " ").count))
        if rest.contains("--help") || rest.contains("-h") { return help(command.name) }
        let reply = try AgentSocket.send(JSON.data(["command": command.name, "args": try parse(rest, for: command)]))
        guard let object = try? JSONSerialization.jsonObject(with: reply) as? JSONObject else {
            throw AgentError.invalid("the app sent no answer")
        }
        if object["ok"] as? Bool == true {
            print(JSON.string(object["result"] ?? [:]))
            return 0
        }
        let error = object["error"] as? JSONObject ?? [:]
        let code = error["code"] as? String ?? "error"
        throw AgentError(code: code, message: error["message"] as? String ?? "unknown error",
                         exit: ["usage": 2, "not_found": 3, "app_unavailable": 4][code] ?? 1)
    }

    /// --name value, --flag, and positional values, checked against the params.
    static func parse(_ words: [String], for command: AgentCommand) throws -> [String: String] {
        var values: [String: String] = [:]
        var positional = command.params.filter(\.positional)
        var index = 0
        while index < words.count {
            let word = words[index]
            if word.hasPrefix("--") {
                let name = String(word.dropFirst(2))
                guard let param = command.params.first(where: { $0.name == name }) else {
                    throw AgentError.usage("\(command.name) has no option --\(name). Run `vtt help \(command.name)`")
                }
                let next = index + 1 < words.count ? words[index + 1] : nil
                if param.kind == .boolean, next == nil || !["true", "false", "yes", "no"].contains(next!.lowercased()) {
                    values[name] = "true"
                    index += 1
                } else {
                    guard let next else { throw AgentError.usage("--\(name) needs a value") }
                    values[name] = param.isPath ? absolute(next) : next
                    index += 2
                }
            } else {
                guard !positional.isEmpty else { throw AgentError.usage("unexpected \"\(word)\". Run `vtt help \(command.name)`") }
                let param = positional.removeFirst()
                values[param.name] = param.isPath ? absolute(word) : word
                index += 1
            }
        }
        for param in command.params where param.required && values[param.name] == nil {
            throw AgentError.usage("missing \(param.positional ? "<\(param.name)>" : "--\(param.name)"). Example: \(command.example)")
        }
        return values
    }

    /// The app runs in another folder: send paths it can open.
    static func absolute(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        guard !expanded.hasPrefix("/") else { return expanded }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: expanded).standardizedFileURL.path
    }

    /// Every command, or one command's options and example.
    private static func help(_ name: String) -> Int32 {
        if let command = AgentCommands.all.first(where: { $0.name == name }) {
            var lines = [command.summary, "", "  vtt \(command.name)" + command.params.map { param in
                let shown = param.positional ? "<\(param.name)>" : param.kind == .boolean ? "--\(param.name)" : "--\(param.name) <\(param.kind.rawValue)>"
                return " " + (param.required ? shown : "[\(shown)]")
            }.joined(), ""]
            lines += command.params.map { "  " + ($0.positional ? $0.name : "--" + $0.name).padding(toLength: 14, withPad: " ", startingAt: 0) + $0.help }
            print((lines + ["", "Example: \(command.example)"]).joined(separator: "\n"))
            return 0
        }
        let width = (AgentCommands.all.map(\.name.count).max() ?? 0) + 2
        print((["vtt: drive VoiceToText from the shell. Replies are JSON.", ""]
            + AgentCommands.all.map { "  " + $0.name.padding(toLength: width, withPad: " ", startingAt: 0) + $0.summary }
            + ["", "More: vtt help <command>. Exit codes: 0 ok, 1 error, 2 usage, 3 not found, 4 app not running."])
            .joined(separator: "\n"))
        return 0
    }
}
