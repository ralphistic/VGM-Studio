import Foundation

enum VGZImport {
    private static let gzipMagic: [UInt8] = [0x1f, 0x8b]
    static let vgmMagic = Data("Vgm ".utf8)

    /// Normalize the command stream once so playback, extraction and projects
    /// all use the same original VGM bytes. No writes to the selected document.
    static func source(_ input: Data, fileExtension: String, outputLimit: Int = StudioProject.sourceLimit) throws -> Data {
        let expectsVGM = fileExtension.lowercased() == "vgz"
        if input.starts(with: vgmMagic) { return input }
        guard input.starts(with: gzipMagic) else {
            if expectsVGM { throw PlaybackError(message: "This VGZ file is not a valid gzip-compressed VGM") }
            return input
        }
        let expanded = try inflateGzip(input, outputLimit: outputLimit)
        guard expanded.starts(with: vgmMagic) || (!expectsVGM && expanded.starts(with: SPCAnalysis.signature)) else {
            throw PlaybackError(message: expectsVGM ? "The VGZ does not contain a VGM track" : "The compressed file does not contain a VGM or SPC track")
        }
        return expanded
    }

    private static func inflateGzip(_ input: Data, outputLimit: Int) throws -> Data {
        guard input.count <= StudioProject.sourceLimit, outputLimit > 0, outputLimit <= StudioProject.sourceLimit
        else { throw PlaybackError(message: "Invalid compressed music size") }
        var stream = z_stream()
        let initialized = inflateInit2_(&stream, 15 + 16, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
        guard initialized == Z_OK else { throw PlaybackError(message: "Unable to open the gzip decoder") }
        defer { inflateEnd(&stream) }
        var result = Data()
        var block = [UInt8](repeating: 0, count: 64*1024)
        return try input.withUnsafeBytes { bytes in
            stream.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(bytes.count)
            while true {
                try Task.checkCancellation()
                let room = min(64*1024, outputLimit - result.count + 1)
                let before = stream.avail_in
                let status = block.withUnsafeMutableBufferPointer { output in
                    stream.next_out = output.baseAddress
                    stream.avail_out = UInt32(room)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = room - Int(stream.avail_out)
                guard produced <= outputLimit - result.count else {
                    throw PlaybackError(message: "The compressed track expands beyond the allowed size")
                }
                if produced > 0 { result.append(contentsOf: block.prefix(produced)) }
                if status == Z_STREAM_END {
                    guard stream.avail_in == 0 else { throw PlaybackError(message: "Unexpected data after the gzip track") }
                    return result
                }
                guard status == Z_OK, produced > 0 || before != stream.avail_in else {
                    throw PlaybackError(message: "The gzip track is corrupt or incomplete")
                }
            }
        }
    }
}

struct StudioImport {
    let render: RenderResult
    let score: FMScore?
    let editorError: String?
    let source: Data
    let project: StudioProject?
    let title: String
    let profile: SPCPlaybackProfile?

    static func limit(for fileExtension: String) -> Int {
        fileExtension.lowercased() == "vgmstudio" ? StudioProject.fileLimit : StudioProject.sourceLimit
    }

    struct Opened {
        let score: FMScore?
        let editorError: String?
        let source: Data
        let project: StudioProject?
        let title: String
        let profile: SPCPlaybackProfile?
    }

    static func open(_ input: Data, fileExtension: String, title: String) throws -> Opened {
        let isProject = fileExtension.lowercased() == "vgmstudio"
        guard !input.isEmpty, input.count <= limit(for: fileExtension) else {
            throw PlaybackError(message: isProject ? "Empty or oversized project" : "Empty or oversized music file")
        }
        let project: StudioProject?
        let restoredScore: FMScore?
        if isProject { (project, restoredScore) = try StudioProject.openAny(input) }
        else { project = nil; restoredScore = nil }
        let source = try project?.source ?? VGZImport.source(input, fileExtension: fileExtension)
        let title = project?.title ?? title
        if source.starts(with: SPCAnalysis.signature) {
            return Opened(score: nil, editorError: nil, source: source, project: project,
                          title: title, profile: try SPCPlaybackProfile.read(source))
        }
        if let restoredScore {
            return Opened(score: restoredScore, editorError: nil, source: source, project: project, title: title, profile: nil)
        }
        do {
            return Opened(score: try FMScore.parse(source), editorError: nil, source: source, project: project, title: title, profile: nil)
        } catch {
            return Opened(score: nil, editorError: error.localizedDescription, source: source, project: project, title: title, profile: nil)
        }
    }

    static func original(_ opened: Opened, to out: URL) throws -> RenderResult {
        if let profile = opened.profile {
            return try SPCStreamingExport.render(opened.source, profile: profile, to: out)
        }
        return try renderWAV(opened.source, to: out)
    }

    static func prepare(_ input: Data, fileExtension: String, title: String, to out: URL) throws -> Self {
        let opened = try open(input, fileExtension: fileExtension, title: title)
        return Self(render: try original(opened, to: out), score: opened.score, editorError: opened.editorError,
                    source: opened.source, project: opened.project, title: opened.title, profile: opened.profile)
    }
}
