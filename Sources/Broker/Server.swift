import Darwin
import Foundation
import Shared
import os

/// Answers the command line, one thread a call.
public final class Server {
    private let source: SecretSource
    private let catalog: Catalog
    private let gate: Gate
    private let journal: Journal
    private let recogniser: Recogniser
    /// The code hash of the only program allowed to connect.
    private let client: Data
    private let socketPath: String
    private let state = NSLock()
    private var active = 0
    private let log = Logger(subsystem: Product.identifier, category: "server")

    private static let mostCalls = 64

    public init(source: SecretSource, gate: Gate, journal: Journal, recogniser: Recogniser, client: Data, socket: String) {
        (self.source, self.gate, self.journal) = (source, gate, journal)
        (self.recogniser, self.client, socketPath) = (recogniser, client, socket)
        catalog = Catalog(source: source)
    }

    /// Accepts calls until the socket fails.
    public func listen() throws {
        unlink(socketPath)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        let mask = umask(0o177)
        let bound = Wire.withAddress(socketPath) { bind(listener, $0, $1) }
        umask(mask)
        guard bound == 0, Darwin.listen(listener, 64) == 0 else { throw WireError.system(errno) }
        while true {
            let connection = accept(listener, nil, nil)
            if connection < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                // Too many open files passes as calls finish.
                if errno == EMFILE || errno == ENFILE { usleep(200_000); continue }
                throw WireError.system(errno)
            }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            _ = fcntl(connection, F_SETNOSIGPIPE, 1)
            let busy = count(1) > Self.mostCalls
            Thread.detachNewThread { [self] in
                defer {
                    close(connection)
                    _ = count(-1)
                }
                Wire.setTimeout(connection, seconds: 5)
                if busy { return refuse(connection, "too many calls at once; try again in a moment") }
                serve(connection)
            }
        }
    }

    /// Takes no new calls and lets those in progress finish.
    public func drain(for seconds: TimeInterval) {
        unlink(socketPath)
        let end = Date() + seconds
        while count(0) > 0, Date() < end { usleep(50_000) }
    }

    @discardableResult
    private func count(_ change: Int) -> Int {
        state.lock()
        defer { state.unlock() }
        active += change
        return active
    }

    private func refuse(_ connection: Int32, _ message: String) { try? Wire.send(Reply.refused(message), to: connection) }

    private func serve(_ connection: Int32) {
        // Before anything it says is read.
        guard let peer = Peer(of: connection), peer.codeHash == client else {
            return refuse(connection, "this is not the \(Product.command) that belongs to the running app; if the app was just updated, restart it")
        }
        guard let request = try? Wire.receive(Request.self, from: connection) else { return }
        guard let (caller, agent) = recogniser.caller(above: peer.pid) else {
            return refuse(connection, "only commands run by a supported AI agent are answered")
        }
        var entry = Entry(caller: caller, action: request.action)
        let reply: Reply
        do {
            if case .read = request, agent.hears(peer.pid, agentProcess: caller.process.pid) {
                throw Refusal(reason: .stopped, message: Self.keepOut)
            }
            reply = try answer(request, caller, &entry) { hasLeft(connection) }
        } catch let refusal as Refusal {
            entry.outcome =
                switch refusal.reason {
                case .denied: .denied
                case .unanswered, .callerLeft: .unanswered
                case .stopped: .stopped
                }
            reply = .refused(refusal.message)
        } catch let error as SourceError {
            entry.note = line(error.message, limit: 200)
            reply = .refused(error.message)
        } catch {
            log.error("call failed: \(error)")
            reply = .refused("something went wrong in the app; its log has the details")
        }
        // Dated when it ends: a call can wait minutes for an answer.
        entry.at = Date()
        journal.add(entry)
        try? Wire.send(reply, to: connection)
    }

    private static let keepOut = """
        The value would have gone straight into this conversation, so nothing was read. Pass it on instead: \
        \(Product.command) read op://vault/item/field | command, or \(Product.command) run --secret NAME=op://vault/item/field -- command
        """

    private func answer(_ request: Request, _ caller: Caller, _ entry: inout Entry, cancelled: @escaping () -> Bool) throws -> Reply {
        switch request {
        case .search(let words, let vault):
            let (found, unreadable) = try catalog.search(words, vault: vault)
            entry.outcome = .passed
            let shown = found.prefix(100).map { item, category in
                Found(title: item.title, vault: item.vault.name, category: category, reference: reference(item))
            }
            return .found(shown, more: found.count - shown.count, unreadable: unreadable)

        case .show(let query):
            let item = try catalog.find(query)
            entry.touch([item])
            let described = try source.describe(item)
            entry.outcome = .passed
            return .outline(outline(item, described))

        case .access(let queries, let reason):
            let items = try distinct(queries.map(catalog.find))
            guard !items.isEmpty else { throw SourceError("name at least one item") }
            var caller = caller
            if let reason { caller.step = line(reason, limit: 200) }
            entry.caller = caller
            let agreement = try authorise(Question(caller: caller, action: .access, items: items), &entry, cancelled)
            // The consent stands even if an item cannot be described right now.
            let outlines = items.compactMap { item in (try? source.describe(item)).map { outline(item, $0) } }
            return .granted("\(items.map(\.title).joined(separator: ", ")): " + (agreement?.text ?? "allowed earlier"), outlines)

        case .read(let reference):
            return .values(try secrets([reference], Question(caller: caller, action: .read, items: []), &entry, cancelled))

        case .run(let program, let variables):
            let name = line((program as NSString).lastPathComponent, limit: 60)
            entry.program = name
            return .values(try secrets(variables.map(\.reference), Question(caller: caller, action: .run, items: [], program: name), &entry, cancelled))
        }
    }

    private func secrets(_ references: [Reference], _ question: Question, _ entry: inout Entry, _ cancelled: @escaping () -> Bool) throws -> [String] {
        let wanted = try references.map { (item: try catalog.find(ItemQuery(vault: $0.vault, item: $0.item)), field: $0.field) }
        guard !wanted.isEmpty else { throw SourceError("name at least one secret") }
        var question = question
        question.items = distinct(wanted.map(\.item))
        try authorise(question, &entry, cancelled)
        do { return try source.resolve(wanted) } catch {
            entry.outcome = .failed
            throw error
        }
    }

    @discardableResult
    private func authorise(_ question: Question, _ entry: inout Entry, _ cancelled: @escaping () -> Bool) throws -> Agreement? {
        entry.touch(question.items)
        let agreement = try gate.check(question, cancelled: cancelled)
        entry.consent = agreement?.text
        entry.outcome = agreement == nil ? .passed : .approved
        return agreement
    }
}

extension Request {
    fileprivate var action: Action {
        switch self {
        case .search: .search
        case .show: .show
        case .access: .access
        case .read: .read
        case .run: .run
        }
    }
}

extension Entry {
    init(caller: Caller, action: Action) { (self.caller, self.action) = (caller, action) }

    fileprivate mutating func touch(_ items: [ItemName]) {
        self.items = items.prefix(40).map(\.title)
        vaults = distinct(items.map(\.vault.name))
    }
}

/// By ID, which stays right when something is renamed and has no spaces to quote.
private func reference(_ item: ItemName) -> String { "op://\(item.vault.id)/\(item.id)" }

func outline(_ item: ItemName, _ described: DescribedItem) -> Outline {
    Outline(
        title: item.title, vault: item.vault.name, category: described.category,
        websites: described.websites.compactMap { bareAddress($0.url) },
        fields: described.fields.map { field in
            // A label can repeat or hold a slash; the ID does not.
            let isPlain = !field.label.isEmpty && !field.label.contains("/") && described.fields.filter { $0.label == field.label }.count == 1
            return .init(label: line(field.label, limit: 80), type: field.type, reference: "\(reference(item))/\(isPlain ? field.label : field.id)")
        },
        files: described.files.map { line($0, limit: 80) })
}

private func distinct<T: Equatable>(_ list: [T]) -> [T] { list.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

/// The client sends nothing after its request, so anything readable means it has closed the connection.
private func hasLeft(_ connection: Int32) -> Bool {
    var state = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
    return poll(&state, 1, 0) > 0
}
