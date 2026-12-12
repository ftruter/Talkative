import Foundation

/// The body of a `multipart/form-data` upload.
struct MultipartForm {
    let boundary: String
    private var body = Data()

    init(boundary: String = "talkative-" + UUID().uuidString) {
        self.boundary = boundary
    }

    mutating func add(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func add(file name: String, filename: String, type: String, data: Data) {
        body.append(Data("""
            --\(boundary)\r\nContent-Disposition: form-data; name="\(name)"; filename="\(filename)"\r\n\
            Content-Type: \(type)\r\n\r\n
            """.utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    /// Makes `request` a POST of this form.
    func apply(to request: inout URLRequest) {
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body + Data("--\(boundary)--\r\n".utf8)
    }
}

extension STTLanguage {
    /// The language without its region: "en" for "en-GB".
    var languageCode: String {
        id.split(separator: "-").first.map(String.init) ?? id
    }
}
