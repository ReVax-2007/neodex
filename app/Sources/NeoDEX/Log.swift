import Foundation

/// A line on stderr (seen when run from a terminal; Console.app otherwise).
func log(_ message: String) {
    FileHandle.standardError.write(Data("neoDEX: \(message)\n".utf8))
}
