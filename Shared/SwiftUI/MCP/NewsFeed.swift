import Foundation

/// One story from an RSS feed.
struct NewsItem: Sendable, Equatable {
    var title: String
    var publisher: String?
    var published: Date?
}

/// Reads the stories out of an RSS feed such as Google News publishes.
enum NewsFeed {
    nonisolated static func items(in data: Data) -> [NewsItem] {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.parse()
        return reader.items
    }

    /// RSS dates are RFC 822: "Tue, 23 Dec 2026 13:05:00 GMT".
    nonisolated static func date(from text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss zzz"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// Google News writes the publisher into the title, as "Headline - Publisher". The feed names
    /// the publisher separately too, so it can be taken off the headline.
    nonisolated static func headline(_ title: String, publisher: String?) -> String {
        if let publisher, !publisher.isEmpty, title.hasSuffix(" - " + publisher) {
            return String(title.dropLast(publisher.count + 3))
        }
        return title
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var items: [NewsItem] = []
        private var inItem = false
        private var text = ""
        private var title = "", source = "", pubDate = ""

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            if elementName == "item" {
                inItem = true
                title = ""
                source = ""
                pubDate = ""
            }
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?
        ) {
            guard inItem else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "title": title = value
            case "source": source = value
            case "pubDate": pubDate = value
            case "item":
                inItem = false
                guard !title.isEmpty else { return }
                let publisher = source.isEmpty ? nil : source
                items.append(NewsItem(
                    title: NewsFeed.headline(title, publisher: publisher),
                    publisher: publisher,
                    published: NewsFeed.date(from: pubDate)))
            default: break
            }
            text = ""
        }
    }
}
