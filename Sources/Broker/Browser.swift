import Darwin
import Foundation
import Shared
import os

/// Takes connections from the browser extension, which come through the relay that the browser starts.
public final class BrowserPort {
    /// Says who may connect. Returns what is wrong, or nil.
    public typealias Doorman = (_ relay: pid_t, _ codeHash: Data?) -> String?

    private static let hello: JSON = ["type": "hello", "protocol": 1]
    private static let largestFrame = 1 << 20

    private let sites: Sites
    private let path: String
    private let mayEnter: Doorman
    /// Version of the extension that the browser loads from disk.
    private let extensionVersion: String?
    private let lock = NSLock()
    private var reloaded = false
    private let log = Logger(subsystem: Product.identifier, category: "browser")

    public init(sites: Sites, socket: String, extensionVersion: String?, mayEnter: @escaping Doorman) {
        (self.sites, path, self.extensionVersion, self.mayEnter) = (sites, socket, extensionVersion, mayEnter)
    }

    /// Accepts connections until the socket fails.
    public func listen() throws {
        try acceptConnections(at: path) { [self] connection in
            defer { close(connection) }
            guard let peer = Peer(of: connection) else { return }
            let problem = mayEnter(peer.pid, peer.codeHash)
            sites.turnedAway(problem)
            if let problem { return log.error("turned away: \(problem, privacy: .public)") }
            serve(connection)
        }
    }

    private func serve(_ connection: Int32) {
        Wire.setTimeout(connection, seconds: 5)
        guard let hello = try? Wire.receive(JSON.self, from: connection, limit: Self.largestFrame), hello["type"] == "hello" else { return }
        let link = Link(connection)
        defer { link.end() }
        guard hello["protocol"] == 1 else { return link.send(["type": "refused", "reason": "version"]) }
        if let extensionVersion, let version = hello["version"]?.string, version != extensionVersion, lock.withLock({ defer { reloaded = true }; return !reloaded }) {
            // Tasks wait for the new version, which connects by itself.
            link.send(Self.hello)
            link.send(["type": "reload"])
            while (try? Wire.receive(JSON.self, from: connection, limit: Self.largestFrame)) != nil {}
            return
        }
        // The previous connection may be about to end, for example when the extension restarts.
        let deadline = Date() + 3
        while !sites.attach(link, greeting: Self.hello) {
            if Date() > deadline { return link.send(["type": "refused", "reason": "busy"]) }
            usleep(100_000)
        }
        defer { sites.detach(link) }
        Wire.setTimeout(connection, seconds: 0)
        var time = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        while let message = try? Wire.receive(JSON.self, from: connection, limit: Self.largestFrame) { sites.receive(message, from: link) }
    }

    private final class Link: SiteLink {
        private let connection: Int32
        private let lock = NSLock()
        private var isOver = false
        init(_ connection: Int32) { self.connection = connection }

        /// Before the connection is closed: its number then goes to the next file, which a late answer must not reach.
        func end() { lock.withLock { isOver = true } }

        func send(_ message: JSON) {
            lock.withLock {
                guard !isOver else { return }
                // Ends the reading side too, which ends the tasks.
                if (try? Wire.send(message, to: connection)) == nil { shutdown(connection, SHUT_RDWR) }
            }
        }
    }
}

/// A browser the extension may run in.
public struct Browser {
    public var name: String
    public var bundle: String
    /// Under the person's Application Support.
    var hosts: String
    var requirement: String

    public static let chrome = Browser(
        name: "Chrome", bundle: "com.google.Chrome", hosts: "Google/Chrome/NativeMessagingHosts",
        requirement: "anchor apple generic and certificate leaf[subject.OU] = \"EQHXZ8M8AV\" and identifier \"com.google.Chrome\"")

    /// Lets the browser start the relay for our extension and nobody else's.
    public func register(relay: String, extensionID: String) throws {
        let folder = NSHomeDirectory() + "/Library/Application Support/" + hosts
        let manifest: JSON = [
            "name": .string(Product.identifier), "description": .string(Product.name), "type": "stdio",
            "path": .string(relay), "allowed_origins": [.string("chrome-extension://\(extensionID)/")],
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        let path = "\(folder)/\(Product.identifier).json"
        if FileManager.default.contents(atPath: path) == data { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// Any program can start a genuine browser that writes down its traffic, trusts any server or can be steered from
    /// outside. There are too many such switches to name, so only those that Chrome gives itself are fine.
    private static let harmless: Set = [
        "restart", "restore-last-session", "no-startup-window", "hide-crash-restore-bubble", "no-first-run", "no-default-browser-check", "new-window",
        "profile-directory", "origin-trial-disabled-features", "enable-features", "disable-features", "flag-switches-begin", "flag-switches-end",
        "variations-seed-version", "enable-crashpad", "relauncher",
    ]

    /// The first switch that is not one of those. Chrome takes them with one dash as well.
    static func suspiciousSwitch(in arguments: [String]) -> String? {
        arguments.first { argument in
            guard argument.hasPrefix("-") else { return false }
            let name = argument.drop { $0 == "-" }.prefix { $0 != "=" }
            return !harmless.contains(String(name)) && !name.hasPrefix("psn_")
        }
    }

    /// Lets in only our own relay, started by this browser for our extension.
    public func doorman(relay: Data, extensionID: String) -> BrowserPort.Doorman {
        { pid, codeHash in
            guard codeHash == relay else { return "not the relay of this app" }
            guard let info = information(pid), let parent = ProcessName(pid_t(info.pbi_ppid)), let child = ProcessName(pid) else { return "the browser is gone" }
            guard parent.started <= child.started, isSigned(parent.pid, requirement) else { return "not started by \(name)" }
            let arguments = arguments(of: parent.pid)
            guard !arguments.isEmpty else { return "it is not known how \(name) was started" }
            if let found = Self.suspiciousSwitch(in: Array(arguments.dropFirst())) {
                return "\(name) was started with \(line(found, limit: 60)). Quit it and open it the usual way"
            }
            guard Broker.arguments(of: pid).dropFirst().first == "chrome-extension://\(extensionID)/" else { return "started for another extension" }
            // Its number may have been given to another process while it was being checked.
            return information(pid)?.pbi_ppid == info.pbi_ppid && parent.isRunning ? nil : "the browser is gone"
        }
    }
}

private func arguments(of pid: pid_t) -> [String] {
    // The path comes first and is padded with zeros, then the arguments, the first of which is the path again.
    argumentBytes(pid).split(separator: 0).dropFirst().map { String(decoding: $0, as: UTF8.self) }
}
