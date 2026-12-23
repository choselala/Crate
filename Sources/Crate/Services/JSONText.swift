import AdonisKit

extension JSONValue {
    /// A field as text, whatever shape archive.org gave it this time: string, number, true/false, or the first of a list.
    /// Use this, not `string`, which is nil for a list.
    var text: String? { strings.first }
}
