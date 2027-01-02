import Darwin
import Foundation
import Shared
import os

/// 1Password through its official SDK, which runs in a helper process of its own.
public final class OnePassword: LoginSource {
    private struct Call: Encodable {
        var id: UInt64
        var method: String
        var vault: String?
        var item: String?
        var references: [String]?
        var kind: String?
        var title: String?
        var username: String?
        var website: String?
        var field: String?
        var label: String?
        var value: String?
        var overwrite: Bool?
        var edit: ItemEdit?

        init(_ method: String, _ item: ItemName? = nil) { (id, self.method, vault, self.item) = (0, method, item?.vault.id, item?.id) }
        func with<T>(_ key: WritableKeyPath<Call, T?>, _ value: T) -> Call {
            var changed = self
            changed[keyPath: key] = value
            return changed
        }
    }
    private struct Head: Decodable {
        var id: UInt64
        var error: String?
        var denied: Bool?
        var unsure: Bool?
    }
    private struct Answer<T: Decodable>: Decodable { var result: T }
    private struct Vault: Decodable {
        var id: String
        var name: String
        var version: Int
        var personal: Bool
    }
    private struct Stored: Decodable { var reference: String }
    private struct Resolved: Decodable {
        var value: String?
        var error: String?
    }

    private final class Waiting {
        let done = DispatchSemaphore(value: 0)
        var frame: Result<Data, SourceError> = .failure(SourceError("no answer"))
    }

    private final class Helper {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        var waiting: [UInt64: Waiting] = [:]
    }

    private let path: String
    private let account: String
    private let patience: TimeInterval
    private let lock = NSLock()
    private var helper: Helper?
    private var last: UInt64 = 0
    private let log = Logger(subsystem: Product.identifier, category: "1password")

    /// `patience` covers the person answering 1Password's own question.
    public init(helper path: String, account: String, patience: TimeInterval = 100) {
        (self.path, self.account, self.patience) = (path, account, patience)
    }

    deinit { helper?.process.terminate() }

    public func vaults() throws -> [ListedVault] {
        try ask([Vault].self, Call("vaults")).map { ListedVault(vault: VaultName(id: $0.id, name: $0.name), version: $0.version, isPersonal: $0.personal) }
    }

    public func items(in vault: VaultName) throws -> [ListedItem] { try ask([ListedItem].self, Call("items").with(\.vault, vault.id)) }

    public func describe(_ item: ItemName) throws -> DescribedItem { try ask(DescribedItem.self, Call("item", item)) }

    /// Asks by ID, so what is read is what was approved, whatever has been renamed since.
    public func resolve(_ secrets: [(item: ItemName, field: String)]) throws -> [String] {
        let references = secrets.map { "op://\($0.item.vault.id)/\($0.item.id)/\($0.field)" }
        let answers = try ask([Resolved].self, Call("resolve").with(\.references, references))
        guard answers.count == secrets.count else { throw SourceError("1Password answered only in part") }
        return try zip(answers, secrets).map { answer, secret in
            if let value = answer.value { return value }
            throw SourceError("\(secret.item.title)/\(secret.field): \(answer.error ?? "empty")")
        }
    }

    public func login(_ item: ItemName) throws -> LoginDetails { try ask(LoginDetails.self, Call("login", item)) }

    public func value(_ kind: SignInValue, of item: ItemName) throws -> String? {
        nonEmpty(try ask(String.self, Call("signInValue", item).with(\.kind, kind.rawValue)))
    }

    public func createLogin(in vault: VaultName, title: String, username: String, website: String) throws -> ItemName {
        let call = Call("createLogin").with(\.vault, vault.id).with(\.title, title).with(\.username, username).with(\.website, website)
        return ItemName(id: try ask(String.self, call), title: title, vault: vault)
    }

    public func confirmLogin(_ item: ItemName) throws { _ = try ask(Bool.self, Call("confirmLogin", item)) }

    public func wouldOverwrite(_ field: String, in item: ItemName) throws -> Bool { try ask(Bool.self, Call("checkSecret", item).with(\.label, field)) }

    public func store(_ value: String, as field: String, in item: ItemName, overwriting: Bool) throws -> String {
        try ask(Stored.self, Call("storeSecret", item).with(\.label, field).with(\.value, value).with(\.overwrite, overwriting)).reference
    }

    public func addCode(_ address: String, to item: ItemName) throws -> String { try ask(String.self, Call("addCode", item).with(\.value, address)) }

    public func code(_ field: String, of item: ItemName) throws -> String? { nonEmpty(try ask(String.self, Call("code", item).with(\.field, field))) }

    public func confirmCode(_ field: String, of item: ItemName) throws { _ = try ask(Bool.self, Call("confirmCode", item).with(\.field, field)) }

    public func preview(_ edit: ItemEdit, of item: ItemName) throws -> ItemEdit {
        var seen = try ask(ItemEdit.self, Call("previewEdit", item).with(\.edit, edit))
        (seen.title, seen.website) = (edit.title, edit.website)
        return seen
    }

    public func apply(_ edit: ItemEdit, to item: ItemName) throws { _ = try ask(Bool.self, Call("editItem", item).with(\.edit, edit)) }

    private func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }

    private func ask<T: Decodable>(_ type: T.Type, _ call: Call) throws -> T {
        let waiting = Waiting()
        lock.lock()
        let helper: Helper
        do { helper = try running() } catch {
            lock.unlock()
            throw SourceError("cannot start the 1Password helper: \(error.localizedDescription)")
        }
        last += 1
        var call = call
        call.id = last
        helper.waiting[last] = waiting
        do {
            try Wire.send(call, to: helper.input.fileHandleForWriting.fileDescriptor)
        } catch {
            lock.unlock()
            stop(helper, "the 1Password helper stopped")
            throw SourceError("the 1Password helper stopped; try again", isUnsure: true)
        }
        lock.unlock()
        if waiting.done.wait(timeout: .now() + patience) == .timedOut {
            // Without this its question would stay on the screen and later calls would queue behind it.
            stop(helper, "1Password did not answer in time")
            throw SourceError("1Password did not answer in time; it may be waiting for approval on this Mac", isUnsure: true)
        }
        return try JSONDecoder().decode(Answer<T>.self, from: try waiting.frame.get()).result
    }

    private func running() throws -> Helper {
        if let helper, helper.process.isRunning { return helper }
        let new = Helper()
        new.process.executableURL = URL(fileURLWithPath: path)
        new.process.arguments = ["-account", account]
        new.process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        new.process.standardInput = new.input
        new.process.standardOutput = new.output
        new.process.standardError = FileHandle.nullDevice
        try new.process.run()
        // A helper that died must fail the write, not end the app.
        _ = fcntl(new.input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        helper = new
        Thread.detachNewThread { [weak self, new] in
            let descriptor = new.output.fileHandleForReading.fileDescriptor
            while let frame = try? Wire.frame(from: descriptor, limit: 64 << 20), let head = try? JSONDecoder().decode(Head.self, from: frame) {
                self?.deliver(frame, head, new)
            }
            self?.stop(new, "the 1Password helper stopped; try again")
        }
        return new
    }

    private func deliver(_ frame: Data, _ head: Head, _ helper: Helper) {
        lock.lock()
        let waiting = helper.waiting.removeValue(forKey: head.id)
        lock.unlock()
        waiting?.frame = head.error.map { .failure(SourceError("1Password: \(line($0, limit: 300))", isDenied: head.denied ?? false, isUnsure: head.unsure ?? false)) } ?? .success(frame)
        waiting?.done.signal()
    }

    private func stop(_ helper: Helper, _ reason: String) {
        lock.lock()
        let left = helper.waiting.values
        helper.waiting = [:]
        if self.helper === helper { self.helper = nil }
        lock.unlock()
        if helper.process.isRunning { helper.process.terminate() }
        for waiting in left {
            waiting.frame = .failure(SourceError(reason, isUnsure: true))
            waiting.done.signal()
        }
        log.notice("helper stopped, calls waiting: \(left.count)")
    }
}
