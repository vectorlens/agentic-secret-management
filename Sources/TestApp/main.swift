import Broker
import Foundation
import Shared

/// The app with files in place of windows. `answer` in the test folder holds what the person says.
struct FileApprover: Approver {
    var folder: String

    func ask(_ question: Question, until deadline: Date, cancelled: @escaping () -> Bool) -> Answer {
        let warning = if case .doubt(let why) = question.review { "|warning: \(why)" } else { "" }
        let text = "\(question.action.rawValue)|\(question.vaults.map(\.name).joined(separator: ","))|\(question.items.map(\.title).joined(separator: ","))|\(question.program ?? "")\(warning)\n"
        let log = open(folder + "/questions", O_WRONLY | O_APPEND | O_CREAT, 0o600)
        try? Wire.write(Array(text.utf8), to: log)
        close(log)
        while Date() < deadline, !cancelled() {
            switch (try? String(contentsOfFile: folder + "/answer", encoding: .utf8)) ?? "" {
            case "session": return .allowed(.items, .session)
            case "once": return .allowed(.items, .once)
            case "vault": return .allowed(.vaults, .session)
            case "everything": return .allowed(.everything, .hours(1))
            case "no": return .denied
            // Allowed, but the agent was disconnected while the window was open. Another answer connects it again.
            case "disconnect":
                server.disconnect(agent.name)
                Thread.detachNewThread {
                    while (try? String(contentsOfFile: folder + "/answer", encoding: .utf8)) == "disconnect" { usleep(20_000) }
                    admission.admit(agent.name)
                }
                return .allowed(.items, .session)
            default: usleep(20_000)
            }
        }
        return .none
    }

    /// `site` in the test folder holds the ID to choose, or "no".
    func choose(_ question: SiteQuestion, until deadline: Date, cancelled: @escaping () -> Bool) -> SiteAnswer {
        let choices = question.choices.map { "\($0.id)=\($0.label)@\($0.vault)" }.joined(separator: ",")
        let log = open(folder + "/questions", O_WRONLY | O_APPEND | O_CREAT, 0o600)
        try? Wire.write(Array("\(question.kind)|\(question.address)|\(choices)|\(question.details)\n".utf8), to: log)
        close(log)
        while Date() < deadline, !cancelled() {
            let answer = (try? String(contentsOfFile: folder + "/site", encoding: .utf8)) ?? ""
            if answer == "no" { return .denied }
            if answer == "suggested", let id = question.suggested { return .chosen(id) }
            if !answer.isEmpty { return .chosen(answer) }
            usleep(20_000)
        }
        return .none
    }
}

signal(SIGPIPE, SIG_IGN)
let folder = Folder(CommandLine.arguments[1])
let cli = CommandLine.arguments[2]
let helper = CommandLine.arguments[3]
/// Processes listed in the file `agents` pass for agents.
let agent = Agent(name: "Test agent") { pid in
    ((try? String(contentsOfFile: folder.path + "/agents", encoding: .utf8)) ?? "").split(separator: "\n").contains(Substring("\(pid)"))
}
/// Long enough for a busy machine. A test of the wait itself writes a shorter one.
let patience = (try? String(contentsOfFile: folder.path + "/patience", encoding: .utf8)).flatMap(TimeInterval.init) ?? 25
let source = OnePassword(helper: helper, account: "Test", patience: patience)
/// A file `reviewer` in the test folder takes the place of Claude Code.
let reviewer = ModelReviewer(
    isOn: { FileManager.default.fileExists(atPath: folder.path + "/reviewer") }, models: [agent.name: .haiku(program: { folder.path + "/reviewer" })], folder: folder.path, language: "en")
let gate = Gate(approver: FileApprover(folder: folder.path), reviewer: reviewer, answerTime: 2)
let journal = try Journal(folder: folder.journal)
let sites = Sites(source: source, gate: gate, journal: journal, vaultMemory: .init(load: { nil }, save: { _ in }), patience: 5, connecting: 5, wakeBrowser: {})
if CommandLine.arguments.count > 4 {
    // Which browser started the relay is not checked: tests use one of their own.
    let relay = codeHash(ofFile: CommandLine.arguments[4])!
    let port = BrowserPort(sites: sites, socket: folder.browserSocket, extensionVersion: nil) { _, hash in hash == relay ? nil : "not the relay" }
    Thread.detachNewThread { try? port.listen() }
}
/// With `strangers` in the folder, nobody has connected the agent.
let admission = Admission(FileManager.default.fileExists(atPath: folder.path + "/strangers") ? [] : [agent.name])
let server = Server(source: source, gate: gate, journal: journal, sites: sites, recogniser: Recogniser(agents: [agent]), admission: admission, client: codeHash(ofFile: cli)!, socket: folder.socket)
try server.listen()
