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
            if let problem = mayEnter(peer.pid, peer.codeHash) { return log.error("turned away: \(problem, privacy: .public)") }
            serve(connection)
        }
    }

    private func serve(_ connection: Int32) {
        Wire.setTimeout(connection, seconds: 5)
        guard let hello = try? Wire.receive(JSON.self, from: connection, limit: Self.largestFrame), hello["type"] == "hello" else { return }
        let link = Link(connection)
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
        init(_ connection: Int32) { self.connection = connection }

        func send(_ message: JSON) {
            lock.withLock {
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

    /// Any program can start a genuine browser with its own copy of the extension; these are the ways to do it.
    private static let suspicious = ["--user-data-dir", "--load-extension", "--disable-extensions-except", "--remote-debugging-", "--extensions-on-chrome-urls"]

    /// Lets in only our own relay, started by this browser for our extension.
    public func doorman(relay: Data, extensionID: String) -> BrowserPort.Doorman {
        { pid, codeHash in
            guard codeHash == relay else { return "not the relay of this app" }
            guard let info = information(pid), let parent = ProcessName(pid_t(info.pbi_ppid)), let child = ProcessName(pid) else { return "the browser is gone" }
            guard parent.started <= child.started, isSigned(parent.pid, requirement) else { return "not started by \(name)" }
            let arguments = arguments(of: parent.pid)
            if let flag = arguments.first(where: { argument in Self.suspicious.contains { argument.hasPrefix($0) } }) { return "\(name) runs with \(flag)" }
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
