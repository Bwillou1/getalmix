import Foundation
@preconcurrency import AVFoundation

public struct FetchResult: Sendable {
    public let outputPath: String
    public let bytesDownloaded: Int64
    public let elapsedSeconds: Double
    public let speedMBps: Double
    public let mode: String
}

/// 100% Native Apple URLSession (HTTP/2 & HTTP/3 QUIC) + TaskGroup Multi-Connection Downloader
/// + Native HLS (.m3u8) Variant Selector & Parallel Segment Assembler.
public enum NativeMediaFetchEngine {

    public static func fetch(
        urlString: String,
        outputPath: String,
        concurrency: Int = 8
    ) async throws -> FetchResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let url = URL(string: urlString) else {
            throw NSError(domain: "NativeFetch", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL: \(urlString)"])
        }

        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = max(concurrency, 8)
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        // Detect HLS playlist (.m3u8)
        if url.pathExtension.lowercased() == "m3u8" || urlString.lowercased().contains(".m3u8") {
            return try await fetchHLS(url: url, outputPath: outputPath, session: session, concurrency: concurrency, startTime: t0)
        }

        // Direct HTTP/HTTPS media: probe HEAD for Range support
        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        let (_, headResp) = try await session.data(for: headReq)
        let httpResp = headResp as? HTTPURLResponse
        let totalLength = httpResp?.expectedContentLength ?? -1
        let acceptRanges = (httpResp?.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")

        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        if acceptRanges && totalLength > 2 * 1024 * 1024 {
            // Multi-connection parallel byte-range download
            FileManager.default.createFile(atPath: outputPath, contents: nil)
            let fh = try FileHandle(forWritingTo: outURL)
            try fh.truncate(atOffset: UInt64(totalLength))
            try fh.close()

            let workers = max(2, min(concurrency, 16))
            let chunkSize = totalLength / Int64(workers)

            try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
                for i in 0..<workers {
                    let start = Int64(i) * chunkSize
                    let end = (i == workers - 1) ? (totalLength - 1) : (start + chunkSize - 1)
                    group.addTask {
                        var req = URLRequest(url: url)
                        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                        let (data, _) = try await session.data(for: req)
                        return (start, data)
                    }
                }
                let writeHandle = try FileHandle(forWritingTo: outURL)
                defer { try? writeHandle.close() }
                for try await (offset, data) in group {
                    try writeHandle.seek(toOffset: UInt64(offset))
                    writeHandle.write(data)
                }
            }

            let elapsed = CFAbsoluteTimeGetCurrent() - t0
            let mbps = (Double(totalLength) / (1024.0 * 1024.0)) / max(elapsed, 0.001)
            return FetchResult(
                outputPath: outputPath,
                bytesDownloaded: totalLength,
                elapsedSeconds: elapsed,
                speedMBps: mbps,
                mode: "Native HTTP/3 Parallel Range (\(workers) streams)"
            )
        } else {
            // Single high-speed URLSession download
            let (tmpURL, _) = try await session.download(from: url)
            try FileManager.default.moveItem(at: tmpURL, to: outURL)
            let attrs = try FileManager.default.attributesOfItem(atPath: outputPath)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let elapsed = CFAbsoluteTimeGetCurrent() - t0
            let mbps = (Double(size) / (1024.0 * 1024.0)) / max(elapsed, 0.001)
            return FetchResult(
                outputPath: outputPath,
                bytesDownloaded: size,
                elapsedSeconds: elapsed,
                speedMBps: mbps,
                mode: "Native URLSession Stream"
            )
        }
    }

    private static func fetchHLS(
        url: URL,
        outputPath: String,
        session: URLSession,
        concurrency: Int,
        startTime: Double
    ) async throws -> FetchResult {
        let (playlistData, _) = try await session.data(from: url)
        guard let text = String(data: playlistData, encoding: .utf8) else {
            throw NSError(domain: "NativeFetch", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid M3U8 UTF-8"])
        }

        var mediaURL = url
        var lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }

        // If master playlist, select highest-bandwidth variant automatically
        if text.contains("#EXT-X-STREAM-INF") {
            var bestBW = -1
            var bestVariant: String?
            for i in 0..<lines.count {
                if lines[i].hasPrefix("#EXT-X-STREAM-INF") {
                    var bw = 0
                    if let r = lines[i].range(of: "BANDWIDTH=") {
                        let tail = lines[i][r.upperBound...]
                        bw = Int(tail.prefix(while: { $0.isNumber })) ?? 0
                    }
                    if i + 1 < lines.count && !lines[i + 1].hasPrefix("#") && bw > bestBW {
                        bestBW = bw
                        bestVariant = lines[i + 1]
                    }
                }
            }
            if let v = bestVariant, let resolved = URL(string: v, relativeTo: url)?.absoluteURL {
                mediaURL = resolved
                let (vData, _) = try await session.data(from: mediaURL)
                let vText = String(data: vData, encoding: .utf8) ?? ""
                lines = vText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            }
        }

        // Collect segment URLs
        let segURLs: [URL] = lines.compactMap { line in
            guard !line.isEmpty && !line.hasPrefix("#") else { return nil }
            return URL(string: line, relativeTo: mediaURL)?.absoluteURL
        }
        guard !segURLs.isEmpty else {
            throw NSError(domain: "NativeFetch", code: 3, userInfo: [NSLocalizedDescriptionKey: "No HLS segments found"])
        }

        // Download all segments concurrently with bounded concurrency
        var results = Array<Data?>(repeating: nil, count: segURLs.count)
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var nextIdx = 0
            let maxInFlight = max(2, min(concurrency, 12))

            while nextIdx < min(maxInFlight, segURLs.count) {
                let idx = nextIdx
                let u = segURLs[idx]
                group.addTask {
                    let (d, _) = try await session.data(from: u)
                    return (idx, d)
                }
                nextIdx += 1
            }

            while let (idx, data) = try await group.next() {
                results[idx] = data
                if nextIdx < segURLs.count {
                    let n = nextIdx
                    let u = segURLs[n]
                    group.addTask {
                        let (d, _) = try await session.data(from: u)
                        return (n, d)
                    }
                    nextIdx += 1
                }
            }
        }

        // Write concatenated stream natively
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)
        FileManager.default.createFile(atPath: outputPath, contents: nil)
        let fh = try FileHandle(forWritingTo: outURL)
        var totalBytes: Int64 = 0
        for d in results.compactMap({ $0 }) {
            fh.write(d)
            totalBytes += Int64(d.count)
        }
        try fh.close()

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        let mbps = (Double(totalBytes) / (1024.0 * 1024.0)) / max(elapsed, 0.001)
        return FetchResult(
            outputPath: outputPath,
            bytesDownloaded: totalBytes,
            elapsedSeconds: elapsed,
            speedMBps: mbps,
            mode: "Native Parallel HLS (\(segURLs.count) segments, \(concurrency) workers)"
        )
    }
}
