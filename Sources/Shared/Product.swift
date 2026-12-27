import Foundation

public enum Product {
    public static let name = "Agentic Secret Management"
    public static let command = "agentic-secret-management"
    public static let identifier = "ai.vectorlens.agenticsecretmanagement"
    public static let version = "0.6.0"
}

public struct Folder {
    public let path: String
    public init(_ path: String) { self.path = path }

    public static let standard = Folder(NSHomeDirectory() + "/Library/Application Support/" + Product.name)
    public var socket: String { path + "/socket" }
    public var browserSocket: String { path + "/browser.sock" }
    /// Where Chrome loads the extension from. A copy, because Chrome may write into it and that would break the app's signature.
    public var browserExtension: String { path + "/Extension" }
    public var journal: String { path + "/journal" }
    public var settings: String { path + "/settings.json" }
}
