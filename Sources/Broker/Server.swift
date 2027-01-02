import Darwin
import Foundation
import Shared
import os

/// Answers the command line, one thread a call.
public final class Server {
    private let source: LoginSource
    private let catalog: Catalog
    private let gate: Gate
    private let journal: Journal
    private let sites: Sites?
    private let recogniser: Recogniser
    private let admission: Admission
    /// The code hash of the only program allowed to connect.
    private let client: Data
    private let socketPath: String
    private let state = NSLock()
    private var active = 0
    private let log = Logger(subsystem: Product.identifier, category: "server")

    private static let mostCalls = 64

    /// Without `sites`, nothing is done in a browser.
    public init(source: LoginSource, gate: Gate, journal: Journal, sites: Sites? = nil, recogniser: Recogniser, admission: Admission, client: Data, socket: String) {
        (self.sites, self.admission) = (sites, admission)
        (self.source, self.gate, self.journal) = (source, gate, journal)
        (self.recogniser, self.client, socketPath) = (recogniser, client, socket)
        catalog = sites?.catalog ?? Catalog(source: source)
    }

    /// Accepts calls until the socket fails.
    public func listen() throws {
        try acceptConnections(at: socketPath) { [self] connection in
            let busy = count(1) > Self.mostCalls
            defer {
                close(connection)
                _ = count(-1)
            }
            Wire.setTimeout(connection, seconds: 5)
            if busy { return refuse(connection, "too many calls at once; try again in a moment") }
            serve(connection)
        }
    }

    /// Takes no new calls and lets those in progress finish.
    public func drain(for seconds: TimeInterval) {
        unlink(socketPath)
        let end = Date() + seconds
        while count(0) > 0, Date() < end { usleep(50_000) }
    }

    /// Takes effect at once: also takes back what the person had allowed the agent and ends its tasks on websites.
    public func disconnect(_ agent: String) {
        admission.remove(agent)
        gate.revoke(agent)
        sites?.endTasks(of: agent)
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
            return refuse(connection, "this is not the \(Product.command) that belongs to the running app; if the app was just updated, try again, and if that does not help, restart it")
        }
        guard let request = try? Wire.receive(Request.self, from: connection) else { return }
        guard let (caller, agent) = recogniser.caller(above: peer.pid) else {
            return refuse(connection, "only commands run by a supported AI agent are answered")
        }
        var entry = Entry(caller: caller, action: request.action)
        guard admission.admits(agent.name) else {
            (entry.outcome, entry.note) = (.stopped, "not connected")
            journal.add(entry)
            return refuse(connection, Self.notConnected(agent.name))
        }
        if case .site(let request) = request { return serve(request, caller, connection) }
        let reply: Reply
        do {
            if case .read = request, agent.hears(peer.pid, agentProcess: caller.process.pid) {
                throw Refusal(reason: .stopped, message: Self.keepOut)
            }
            let answered = try answer(request, caller, &entry) { [admission] in hasLeft(connection) || !admission.admits(agent.name) }
            // Disconnected while the person or 1Password was answering: a consent given since then must not wait for a reconnection.
            guard admission.admits(agent.name) else {
                gate.revoke(agent.name)
                throw Refusal(reason: .stopped, message: Self.notConnected(agent.name))
            }
            reply = answered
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

    /// Tasks on websites outlive the call and write their own entries in the journal.
    private func serve(_ request: SiteRequest, _ caller: Caller, _ connection: Int32) {
        guard let sites else { return refuse(connection, "this app has no browser") }
        let reply: Reply
        do {
            let answered = try sites.answer(request, caller) { [admission] in admission.admits(caller.agent) }
            reply = admission.admits(caller.agent) ? answered : .refused(Self.notConnected(caller.agent))
        } catch {
            reply = .refused((error as? SourceError)?.message ?? "something went wrong in the app; its log has the details")
        }
        try? Wire.send(reply, to: connection)
    }

    private static func notConnected(_ agent: String) -> String {
        """
        \(agent) is not connected to \(Product.name). Only the person can connect it: the key in the menu bar > Setup. \
        Tell them, and do not look for another way.
        """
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

        case .change(let query, let change, let reason):
            let item = try catalog.find(query)
            entry.touch([item])
            return .changed(try self.change(item, change, reason, caller, &entry, cancelled))

        case .site: throw SourceError("not here")

        case .run(let program, let variables):
            let name = line((program as NSString).lastPathComponent, limit: 60)
            entry.program = name
            return .values(try secrets(variables.map(\.reference), Question(caller: caller, action: .run, items: [], program: name), &entry, cancelled))
        }
    }

    private func change(
        _ item: ItemName, _ change: ItemChange, _ reason: String?, _ caller: Caller, _ entry: inout Entry, _ cancelled: @escaping () -> Bool
    ) throws -> Outline {
        // The window shows all of it, so nothing may be too long or hidden in it.
        for text in change.fields.flatMap({ [$0.label, $0.value] }) + [change.title].compactMap({ $0 }) where text.isEmpty || text != line(text, limit: 200) {
            throw SourceError("names and values need 1 to 200 characters on one line, without spaces around them")
        }
        guard Set(change.fields.map { $0.label.lowercased() }).count == change.fields.count else { throw SourceError("name each field once") }
        let website = try change.website.map { text in
            guard let address = Address(text), address.isFillable else { throw SourceError("the website needs an https address") }
            return address
        }
        guard !change.fields.isEmpty || change.title != nil || website != nil else { throw SourceError("name something to change") }
        if let website, website.mayShowForm(of: try source.describe(item).websites) { throw SourceError("the item already has \(website.hostAndPort)") }
        let edit = try source.preview(
            ItemEdit(title: change.title, website: website?.origin, fields: change.fields.map { .init(label: $0.label, value: $0.value) }), of: item)

        let question = SiteQuestion(
            kind: .changeItem, caller: caller, address: "", reason: reason.map { line($0, limit: 200) },
            details: edit.fields.map { .edit($0) } + (edit.title.map { [.newTitle($0)] } ?? []) + (website.map { [.newWebsite($0.hostAndPort)] } ?? []),
            choices: [.init(id: item.id, label: item.title, vault: item.vault.name)], suggested: item.id)
        entry.caller.step = question.reason
        var notes = ["changes " + (edit.fields.map(\.label) + (edit.title == nil ? [] : ["title"]) + (website.map { ["website \($0.hostAndPort)"] } ?? [])).joined(separator: ", ")]
        let answer = gate.choose(question, cancelled: cancelled) { notes.append(Entry.warned) }
        entry.note = line(notes.joined(separator: "; "), limit: 300)
        switch answer {
        case .denied: throw gate.refused
        case .none: throw cancelled() ? Refusal(reason: .callerLeft) : gate.unanswered
        case .chosen: break
        }
        defer { catalog.forget() }
        do { try source.apply(edit, to: item) } catch {
            entry.outcome = .failed
            throw error
        }
        entry.outcome = .approved
        var changed = item
        if let title = edit.title { changed.title = title }
        return outline(changed, try source.describe(item))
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
        let agreement = try gate.check(question, cancelled: cancelled, warned: { entry.note = Entry.warned })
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
        case .change: .changeItem
        case .site: .login
        }
    }
}

extension Entry {
    init(caller: Caller, action: Action) { (self.caller, self.action) = (caller, action) }

    mutating func touch(_ items: [ItemName]) {
        self.items = items.prefix(40).map(\.title)
        vaults = distinct(items.map(\.vault.name))
    }
}

/// By ID, which stays right when something is renamed and has no spaces to quote.
private func reference(_ item: ItemName) -> String { "op://\(item.vault.id)/\(item.id)" }

func outline(_ item: ItemName, _ described: DescribedItem) -> Outline {
    Outline(
        title: item.title, vault: item.vault.name, category: described.category,
        websites: described.websites.compactMap { site(ofAddress: $0.url) },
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
