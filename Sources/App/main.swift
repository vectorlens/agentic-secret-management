import AppKit
import Broker
import Shared
import os

signal(SIGPIPE, SIG_IGN)
let log = Logger(subsystem: Product.identifier, category: "app")
let folder = Folder.standard

func stop(_ message: String) -> Never {
    log.error("cannot start: \(message, privacy: .public)")
    let alert = NSAlert()
    alert.messageText = t("%@ cannot start", Product.name)
    alert.informativeText = message
    alert.runModal()
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// Only for checking how the window looks: draws it into files and shows nothing.
if let index = CommandLine.arguments.firstIndex(of: "--draw-windows"), index + 1 < CommandLine.arguments.count {
    drawWindows(into: CommandLine.arguments[index + 1])
    exit(0)
}

do {
    try FileManager.default.createDirectory(atPath: folder.path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
} catch { stop(error.localizedDescription) }

// Two copies would take the socket from each other and keep separate consents. Held until the process ends.
let only = open(folder.path + "/lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
if flock(only, LOCK_EX | LOCK_NB) != 0 { exit(0) }

final class Delegate: NSObject, NSApplicationDelegate {
    private var server: Server?
    private var menu: MenuBar?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let journal = try Journal(folder: folder.journal)
            let gate = Gate(approver: ApprovalWindow())
            let menu = MenuBar(journal: journal, gate: gate, changeAccount: Self.changeAccount)
            self.menu = menu
            if Settings.load().account == nil { Self.changeAccount() }
            guard let account = Settings.load().account else {
                menu.problem = t("Choose a 1Password account")
                return
            }
            let helpers = Bundle.main.bundleURL.appending(path: "Contents/Helpers").path
            guard let client = codeHash(ofFile: "\(helpers)/\(Product.command)") else { stop(t("The app is damaged. Install it again.")) }
            let server = Server(
                source: OnePassword(helper: "\(helpers)/\(Product.command)-1password", account: account), gate: gate, journal: journal,
                recogniser: Recogniser(), client: client, socket: folder.socket)
            self.server = server
            Thread.detachNewThread {
                do { try server.listen() } catch {
                    log.error("socket failed: \(error)")
                    DispatchQueue.main.async { menu.problem = t("Commands cannot reach the app. Quit it and open it again.") }
                }
            }
        } catch { stop(error.localizedDescription) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let server else { return .terminateNow }
        DispatchQueue.global().async {
            server.drain(for: 5)
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    /// Everything is built around one account, so a change starts the app again.
    private static func changeAccount() {
        var settings = Settings.load()
        guard let account = askForAccount(current: settings.account), account != settings.account else { return }
        let isFirst = settings.account == nil
        settings.account = account
        do { try settings.save() } catch { stop(error.localizedDescription) }
        if isFirst { return }
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/bin/sh")
        opener.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open -g \"$2\"", "sh", "\(getpid())", Bundle.main.bundlePath]
        try? opener.run()
        NSApp.terminate(nil)
    }
}

let terminated = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
signal(SIGTERM, SIG_IGN)
terminated.setEventHandler { NSApp.terminate(nil) }
terminated.resume()

let delegate = Delegate()
app.delegate = delegate
app.run()
