import Foundation

/// "Focus Modes" -> "focus-modes". Used for file and folder names.
func slugify(_ name: String) -> String {
    let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    var out = ""
    var lastWasDash = false
    for scalar in folded.unicodeScalars {
        if scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) {
            out.unicodeScalars.append(scalar)
            lastWasDash = false
        } else if !out.isEmpty && !lastWasDash {
            out.append("-")
            lastWasDash = true
        }
    }
    while out.hasSuffix("-") { out.removeLast() }
    return out.isEmpty ? "clip" : out
}
