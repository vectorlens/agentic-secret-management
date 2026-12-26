import Broker
import Foundation
import Shared

/// The app with files in place of windows. `answer` in the test folder holds what the person says.
struct FileApprover: Approver {
    var folder: String

    func ask(_ question: Question, until deadline: Date, cancelled: @escaping () -> Bool) -> Answer {
        let text = "\(question.action.rawValue)|\(question.vaults.map(\.name).joined(separator: ","))|\(question.items.map(\.title).joined(separator: ","))|\(question.program ?? "")\n"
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
            default: usleep(20_000)
            }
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
let server = Server(
    source: OnePassword(helper: helper, account: "Test", patience: 3), gate: Gate(approver: FileApprover(folder: folder.path), answerTime: 2),
    journal: try Journal(folder: folder.journal), recogniser: Recogniser(agents: [agent]), client: codeHash(ofFile: cli)!, socket: folder.socket)
try server.listen()
