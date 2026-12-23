import AppKit
import YomiCore

// The `yomi` command: asks the running app, starting it if need be. (It isn't
// built as `yomi`, which on most disks is the same file as `Yomi`.)

/// 1 if it couldn't be done, 2 if it wasn't typed right.
func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("yomi: \(message)\n".utf8))
    exit(code)
}

/// The app next to this program, also when that was reached by a link.
func appURL() -> URL? {
    if let path = ProcessInfo.processInfo.environment["YOMI_APP"] { return URL(fileURLWithPath: path) }
    let url = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("Yomi")
    return url.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
}

/// Starts the app, in the background and apart from this terminal.
func startApp() {
    guard let app = appURL() else { fail("Yomi isn\u{2019}t running, and wasn\u{2019}t found next to this command.") }
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
    var files: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&files)
    posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&files, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0)
    let environment = ProcessInfo.processInfo.environment.merging(["YOMI_BACKGROUND": "1"]) { $1 }.map { strdup("\($0)=\($1)") } + [nil]
    var process: pid_t = 0
    let error = posix_spawn(&process, app.path, &files, &attributes, [strdup(app.path), nil], environment)
    if error != 0 { fail("Yomi didn\u{2019}t start: \(String(cString: strerror(error))).") }
}

func ask(_ request: CommandRequest) throws -> CommandReply {
    do { return try CommandSocket.send(request) } catch CommandSocket.Failure.notRunning {
        // One from before there were commands, or that couldn't listen.
        if ProcessInfo.processInfo.environment["YOMI_SOCKET"] == nil, NSWorkspace.shared.runningApplications.contains(where: { $0.executableURL?.lastPathComponent == "Yomi" }) {
            fail("Yomi is running, but doesn\u{2019}t take commands. Quit it and open it again.")
        }
        guard request.command.startsApp else { fail("Yomi isn\u{2019}t running.") }
        startApp()
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            usleep(100_000)
            do { return try CommandSocket.send(request) } catch CommandSocket.Failure.notRunning {}
        }
        fail("Yomi was started, but doesn\u{2019}t answer.")
    }
}

let call: CommandLineCall
do { call = try CommandLineCall.parse(Array(CommandLine.arguments.dropFirst())) { String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) } } catch { fail("\(error)", code: 2) }
do {
    switch call {
    case .help(let command): print(CommandLineCall.help(for: command))
    case .skill: print(AgentSkill.guide)
    case .installSkill(let folder):
        let folders = folder.map { [URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)] }
            ?? AgentSkill.folders(home: FileManager.default.homeDirectoryForCurrentUser, environment: ProcessInfo.processInfo.environment)
        for folder in folders { print(try AgentSkill.install(in: folder).path) }
    case .run(let command, let asJSON):
        let reply = try ask(.init(command, asJSON: asJSON, directory: FileManager.default.currentDirectoryPath))
        if !reply.output.isEmpty { print(reply.output) }
        if let remark = reply.remark { FileHandle.standardError.write(Data("yomi: \(remark)\n".utf8)) }
        if let problem = reply.problem { fail(problem) }
    }
} catch CommandSocket.Failure.refused(let problem) { fail(problem) } catch { fail("\(error)") }
