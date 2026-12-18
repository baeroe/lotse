import Foundation

/// Eine Datei für ein multipart/form-data-Formular.
public struct MultipartFile: Equatable, Sendable {
    public var field: String
    public var filename: String
    public var contentType: String
    public var data: Data
    public init(field: String, filename: String, contentType: String, data: Data) {
        self.field = field; self.filename = filename; self.contentType = contentType; self.data = data
    }
}

/// multipart/form-data mit genau einer Datei und optional Textfeldern davor (RFC 7578).
public enum Multipart {
    public static func contentType(boundary: String) -> String { "multipart/form-data; boundary=\(boundary)" }

    /// `fields`: Name und Wert je Textfeld, in dieser Reihenfolge; Zeilenwechsel in Werten werden entfernt.
    public static func body(_ file: MultipartFile, fields: [(name: String, value: String)] = [], boundary: String) -> Data {
        var d = Data()
        for f in fields {
            d.append(Data("--\(boundary)\r\n".utf8))
            d.append(Data("Content-Disposition: form-data; name=\"\(quoted(f.name))\"\r\n\r\n".utf8))
            d.append(Data(f.value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: " ").utf8))
            d.append(Data("\r\n".utf8))
        }
        d.append(Data("--\(boundary)\r\n".utf8))
        d.append(Data("Content-Disposition: form-data; name=\"\(quoted(file.field))\"; filename=\"\(quoted(file.filename))\"\r\n".utf8))
        d.append(Data("Content-Type: \(file.contentType)\r\n\r\n".utf8))
        d.append(file.data)
        d.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return d
    }

    /// Anführungszeichen und Zeilenwechsel im Namen kodiert (wie Browser), damit er den Kopf nicht verlässt.
    private static func quoted(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
    }
}

/// Liefert eine Umleitung als Antwort statt ihr zu folgen.
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
