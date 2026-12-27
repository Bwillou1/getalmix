import Foundation
import Photos

public struct FoundMediaItem: Sendable {
    public let source: String     // "Spotlight" | "Photos"
    public let pathOrID: String
    public let mediaType: String  // "video" | "image"
    public let createdAt: String
}

/// 100% Native Apple Media Finder combining:
/// 1. macOS Spotlight (`mdfind`) — instant zero-permission search across ~/Movies, ~/Pictures, ~/Downloads, and workspace
/// 2. Apple `PhotoKit` (`PHPhotoLibrary`) — searches the user's Photos library by date/type when Photos permission is granted
public enum MediaSearchEngine {

    public static func searchLocalSpotlight(query: String, mediaType: String = "video", limit: Int = 15) -> [FoundMediaItem] {
        let safeQuery = query
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let typeClause: String
        switch mediaType.lowercased() {
        case "image", "photo":
            typeClause = "kMDItemContentTypeTree == 'public.image'"
        case "all":
            typeClause = "(kMDItemContentTypeTree == 'public.movie' || kMDItemContentTypeTree == 'public.image')"
        default:
            typeClause = "kMDItemContentTypeTree == 'public.movie'"
        }

        let fullQuery = safeQuery.isEmpty
            ? typeClause
            : "(\(typeClause)) && (* == '*\(safeQuery)*'cd || kMDItemFSName == '*\(safeQuery)*'cd)"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        proc.arguments = [fullQuery]
        proc.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return []
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        let text = String(data: data, encoding: .utf8) ?? ""
        let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        let fm = FileManager.default
        let df = ISO8601DateFormatter()

        var results: [FoundMediaItem] = []
        for path in lines {
            if results.count >= max(1, limit) { break }
            guard fm.fileExists(atPath: path) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: path)
            let dateStr = (attrs?[.creationDate] as? Date).map { df.string(from: $0) } ?? "unknown"
            let ext = (path as NSString).pathExtension.lowercased()
            let mType = ["jpg", "jpeg", "png", "heic", "tiff", "webp"].contains(ext) ? "image" : "video"
            results.append(FoundMediaItem(source: "Spotlight", pathOrID: path, mediaType: mType, createdAt: dateStr))
        }
        return results
    }

    public static func searchPhotosLibrary(mediaType: String = "video", year: Int? = nil, limit: Int = 10) -> (items: [FoundMediaItem], statusMessage: String) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .denied || status == .restricted {
            return ([], "Photos permission denied. Enable in System Settings → Privacy & Security → Photos.")
        }
        if status == .notDetermined {
            let sem = DispatchSemaphore(value: 0)
            var newStatus: PHAuthorizationStatus = .notDetermined
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { st in
                newStatus = st
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 10)
            if newStatus != .authorized && newStatus != .limited {
                return ([], "Photos access not granted (\(newStatus.rawValue)).")
            }
        }

        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = max(1, limit)

        var predicates: [NSPredicate] = []
        if mediaType.lowercased() == "video" {
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue))
        } else if mediaType.lowercased() == "photo" || mediaType.lowercased() == "image" {
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
        }
        if let y = year {
            var cal = Calendar.current
            cal.timeZone = .current
            if let start = cal.date(from: DateComponents(year: y, month: 1, day: 1)),
               let end = cal.date(from: DateComponents(year: y + 1, month: 1, day: 1)) {
                predicates.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate))
            }
        }
        if !predicates.isEmpty {
            opts.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }

        let fetched = PHAsset.fetchAssets(with: opts)
        let df = ISO8601DateFormatter()
        var items: [FoundMediaItem] = []
        fetched.enumerateObjects { asset, _, _ in
            let typeStr = (asset.mediaType == .video) ? "video" : "image"
            let dStr = asset.creationDate.map { df.string(from: $0) } ?? "unknown"
            items.append(FoundMediaItem(source: "Photos", pathOrID: asset.localIdentifier, mediaType: typeStr, createdAt: dStr))
        }
        return (items, "OK (\(items.count) items)")
    }
}
