import Foundation

public enum Product {
    public static let name = "Keychaperone"
    public static let command = "keychaperone"
    public static let identifier = "dev.keychaperone"
    public static let version = "0.1.0"
}

public struct Folder {
    public let path: String
    public init(_ path: String) { self.path = path }

    public static let standard = Folder(NSHomeDirectory() + "/Library/Application Support/" + Product.name)
    public var socket: String { path + "/socket" }
    public var journal: String { path + "/journal" }
    public var settings: String { path + "/settings.json" }
}
