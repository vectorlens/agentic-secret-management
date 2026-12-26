/// Replaces secrets in a stream, also when one arrives split between two reads.
public struct Masker {
    public static let replacement = Array("<concealed>".utf8)
    private let secrets: [[UInt8]]
    private var held: [UInt8] = []

    public init(secrets: [String]) {
        // Shorter values would blot out ordinary text. A key with several lines is often printed line by line.
        let parts = secrets + secrets.flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) }.filter { $0.utf8.count >= 16 }
        self.secrets = Set(parts).filter { $0.utf8.count >= 4 }.map { Array($0.utf8) }.sorted { $0.count > $1.count }
    }

    public mutating func feed(_ bytes: [UInt8]) -> [UInt8] { process(held + bytes, final: false) }
    public mutating func finish() -> [UInt8] { process(held, final: true) }

    private mutating func process(_ input: [UInt8], final: Bool) -> [UInt8] {
        held = []
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var index = 0
        scan: while index < input.count {
            let rest = input[index...]
            // Longest first, and a longer one that may still arrive is waited for before a shorter one is replaced.
            for secret in secrets where rest.first == secret.first {
                if rest.starts(with: secret) {
                    output += Self.replacement
                    index += secret.count
                    continue scan
                }
                // Nothing is held back unless it could still become a secret, so prompts appear at once.
                if !final, rest.count < secret.count, secret.starts(with: rest) {
                    held = Array(rest)
                    return output
                }
            }
            output.append(input[index])
            index += 1
        }
        return output
    }
}
