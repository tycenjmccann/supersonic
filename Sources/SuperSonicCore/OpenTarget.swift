// Telling an app from a web address from a folder from a video file, for the open tool.
import Foundation

/// What `open` was asked for: a web page, a well-known folder or an app.
enum OpenTarget: Equatable {
    case web(URL)
    case folder(URL, String)
    case app(String)
    /// A video file, by its path. Other files do not open by path: a path can name a script.
    case video(URL)
    case refused(String)

    /// File endings that look like web addresses but are documents.
    private static let fileEndings: Set<String> = [
        "pdf", "txt", "doc", "docx", "png", "jpg", "jpeg", "gif", "zip", "md", "csv", "xls", "xlsx", "ppt", "pptx", "mov", "mp4",
        "mp3", "key", "pages", "numbers", "rtf", "json", "html", "swift", "py", "dmg", "pkg",
    ]

    init(_ name: String) {
        let lower = name.lowercased()
        if lower.contains("://") || lower.hasPrefix("mailto:") || lower.hasPrefix("tel:") || lower.hasPrefix("javascript:") || lower.hasPrefix("file:") {
            guard let url = URL(string: name), SafetyRules.mayOpen(url) else {
                self = .refused("SuperSonic opens apps and web addresses only, not that kind of link.")
                return
            }
            self = .web(url)
            return
        }
        if lower.hasSuffix(".app") {
            self = .app(String(name.dropLast(4)))
            return
        }
        // "example.com", "news.example.org/today": a host with a dot and no spaces.
        if lower.range(of: #"^(www\.)?[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}(:\d+)?(/\S*)?$"#, options: .regularExpression) != nil {
            let host = lower.split(separator: "/").first.map(String.init) ?? lower
            let ending = host.split(separator: ".").last.map(String.init) ?? ""
            if Self.fileEndings.contains(ending) {
                self = .refused("SuperSonic opens apps and web addresses, not files by name. Click the file instead.")
                return
            }
            if let url = URL(string: "https://" + name) {
                self = .web(url)
                return
            }
        }
        // The user's own well-known folders, wherever this Mac keeps them.
        let folders: [(String, FileManager.SearchPathDirectory)] = [
            ("downloads", .downloadsDirectory), ("documents", .documentDirectory), ("desktop", .desktopDirectory),
            ("applications", .applicationDirectory), ("pictures", .picturesDirectory), ("music", .musicDirectory), ("movies", .moviesDirectory),
        ]
        let bare = lower.replacingOccurrences(of: "my ", with: "").replacingOccurrences(of: "the ", with: "")
            .replacingOccurrences(of: " folder", with: "").trimmingCharacters(in: .whitespaces)
        for (word, directory) in folders where bare == word {
            let domain: FileManager.SearchPathDomainMask = directory == .applicationDirectory ? .localDomainMask : .userDomainMask
            if let url = FileManager.default.urls(for: directory, in: domain).first {
                self = .folder(url, word.capitalized)
                return
            }
        }
        if VideoWords.isPath(name) {
            let file = VideoWords.fileURL(name)
            if VideoWords.endings.contains(file.pathExtension.lowercased()) {
                self = .video(file)
                return
            }
            self = .refused("SuperSonic opens apps, web addresses and video files, not other files by their path.")
            return
        }
        self = .app(name)
    }
}
