import Foundation

/// Text for the person. The English original is the key; translations are in Resources.
func t(_ key: String, _ values: CVarArg...) -> String {
    String(format: Bundle.main.localizedString(forKey: key, value: key, table: nil), arguments: values)
}
