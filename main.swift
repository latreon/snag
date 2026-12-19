import SwiftUI
import AppKit
import VideoToolbox

@main
struct SnagApp: App {
    var body: some Scene {
        // A single Window scene makes the app quit when its window closes.
        Window("Snag", id: "main") {
            ContentView()
                .frame(width: 540)
                .containerBackground(.thickMaterial, for: .window)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

// MARK: - Model

struct Quality: Identifiable, Hashable {
    let resolution: Int?   // nil means audio only
    let bytes: Int64?
    var formatId = ""
    var hasAudio = false

    var id: String { resolution.map(String.init) ?? "audio" }

    var title: String {
        switch resolution {
        case nil: return "Audio"
        case 2160?: return "4K"
        case 4320?: return "8K"
        case let value?: return "\(value)p"
        }
    }

    var detail: String {
        if resolution == nil { return "MP3" }
        guard let bytes else { return "MP4" }
        return "~" + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct VideoInfo {
    let title: String
    let channel: String
    let duration: Int
    var thumbnail: URL?
    let qualities: [Quality]
}

enum Stage: Equatable {
    case idle, loading, ready, downloading, finishing
    case done(URL)
    case failed(String)
}

@MainActor
final class Downloader: ObservableObject {
    @Published var link = ""
    @Published var info: VideoInfo?
    @Published var preview: VideoInfo?
    @Published var selected: Quality?
    @Published var stage = Stage.idle
    @Published var progress = 0.0
    @Published var speed = ""
    @Published var timeLeft = ""

    private var fetchedLink = ""
    private var fetchTask: Task<Void, Never>?
    private var process: Process?

    // The release build ships yt-dlp, ffmpeg and QuickJS inside the app. Source builds can use Homebrew.
    nonisolated private static let bundledTools = Bundle.main.resourceURL!.appendingPathComponent("bin").path

    private static let tool = [bundledTools, "/opt/homebrew/bin", "/usr/local/bin"]
        .map { $0 + "/yt-dlp" }
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    private static let lastLinkKey = "lastLink"

    private static let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]

    var isBusy: Bool { stage == .downloading || stage == .finishing }

    static func isYouTube(_ text: String) -> Bool {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased() else { return false }
        return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), Self.isYouTube(text) else { return }
        link = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Opening Snag again skips a link it already looked up. The Paste button still pastes it.
    func pasteNewLinkFromClipboard() {
        let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != UserDefaults.standard.string(forKey: Self.lastLinkKey) else { return }
        pasteFromClipboard()
    }

    func fetch() {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isYouTube(url), url != fetchedLink, !isBusy else { return }
        fetchedLink = url
        UserDefaults.standard.set(url, forKey: Self.lastLinkKey)
        fetchTask?.cancel()
        info = nil
        preview = nil
        stage = .loading
        fetchTask = Task {
            async let json = Self.run(["-J", "--no-playlist", "--no-warnings", "--", url])
            if let preview = try? await Self.preview(url), !Task.isCancelled { self.preview = preview }
            do {
                var info = try Self.parse(await json)
                guard !Task.isCancelled else { return }
                // The same thumbnail as the preview keeps the card from loading its image twice.
                info.thumbnail = preview?.thumbnail ?? info.thumbnail
                self.info = info
                selected = info.qualities.first
                stage = .ready
            } catch {
                guard !Task.isCancelled else { return }
                fetchedLink = ""
                preview = nil
                stage = .failed(error.localizedDescription)
            }
        }
    }

    func download() {
        guard let tool = Self.tool, let selected, !isBusy else { return }
        var arguments = ["--no-playlist", "--newline", "--no-simulate", "--progress",
                         "--print", "after_move:filepath",
                         "--progress-template", "download:PROG|%(info.format_id)s|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s",
                         "--progress-template", "postprocess:POST",
                         "-P", Self.downloads.path, "-P", "temp:" + NSTemporaryDirectory() + "Snag",
                         "-o", "%(title)s.%(ext)s"]
        if selected.hasAudio {
            arguments += ["-f", selected.formatId]
        } else if selected.resolution != nil {
            let id = selected.formatId
            arguments += ["-f", "\(id)+ba[ext=m4a]/\(id)+ba", "--merge-output-format", "mp4"]
        } else {
            arguments += ["-f", "ba", "-x", "--audio-format", "mp3", "--audio-quality", "0"]
        }
        arguments += ["--", fetchedLink]

        let streamCount = selected.resolution == nil || selected.hasAudio ? 1.0 : 2.0
        var formatIds: [String] = []
        var savedPath: String?
        var errorLine: String?

        let process = Self.makeProcess(tool, arguments)
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        Self.readLines(output) { line in
            Task { @MainActor in
                if line.hasPrefix("PROG|") {
                    let parts = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                    guard parts.count == 5 else { return }
                    if !formatIds.contains(parts[1]) { formatIds.append(parts[1]) }
                    let percent = (Double(parts[2].dropLast()) ?? 0) / 100
                    let total = max(streamCount, Double(formatIds.count))
                    self.progress = min(1, (Double(formatIds.count - 1) + percent) / total)
                    self.speed = parts[3].contains("Unknown") ? "" : parts[3]
                    self.timeLeft = parts[4].contains(":") ? parts[4] : ""
                } else if line == "POST" {
                    self.stage = .finishing
                } else if line.hasPrefix("/"),
                          URL(fileURLWithPath: line).resolvingSymlinksInPath().path.hasPrefix(Self.downloads.resolvingSymlinksInPath().path + "/") {
                    savedPath = line
                }
            }
        }
        Self.readLines(errors) { line in
            guard line.hasPrefix("ERROR:") else { return }
            Task { @MainActor in errorLine = String(line.dropFirst(7)) }
        }

        process.terminationHandler = { finished in
            Task { @MainActor in
                // Give the pipe readers a moment to flush their last lines.
                try? await Task.sleep(for: .milliseconds(200))
                self.process = nil
                if let savedPath, finished.terminationStatus == 0 {
                    self.stage = .done(URL(fileURLWithPath: savedPath))
                } else if finished.terminationReason == .uncaughtSignal {
                    self.stage = .ready
                } else {
                    self.stage = .failed(errorLine ?? "Download failed. Try again or pick another quality.")
                }
            }
        }

        progress = 0
        speed = ""
        timeLeft = ""
        stage = .downloading
        do {
            try process.run()
            self.process = process
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }

    func cancel() {
        process?.terminate()
    }

    func reset() {
        link = ""
        fetchedLink = ""
        info = nil
        preview = nil
        stage = .idle
    }

    // MARK: yt-dlp helpers

    nonisolated private static func makeProcess(_ tool: String, _ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        // Apps started from Finder get a short PATH, and yt-dlp needs ffmpeg and deno next to it.
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = bundledTools + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = environment
        return process
    }

    nonisolated private static func readLines(_ pipe: Pipe, _ handleLine: @escaping @Sendable (String) -> Void) {
        let buffer = LineBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            buffer.append(chunk).forEach(handleLine)
        }
    }

    private static func run(_ arguments: [String]) async throws -> Data {
        guard let tool else { throw AppError("yt-dlp is missing. Install it with: brew install yt-dlp") }
        let process = makeProcess(tool, arguments)
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        // A new link cancels the old lookup, and its yt-dlp should stop too.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        continuation.resume(returning: data)
                    } else {
                        let message = errorText.split(separator: "\n").last { $0.hasPrefix("ERROR:") }.map { String($0.dropFirst(7)) }
                        continuation.resume(throwing: AppError(message ?? "Could not read this video."))
                    }
                }
            }
        } onCancel: {
            process.terminate()
        }
    }

    // YouTube's oEmbed answers in a fraction of a second. It shows the video card while yt-dlp reads the qualities.
    private static func preview(_ url: String) async throws -> VideoInfo {
        var components = URLComponents(string: "https://www.youtube.com/oembed")!
        components.queryItems = [URLQueryItem(name: "url", value: url), URLQueryItem(name: "format", value: "json")]
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppError("Could not read this video.")
        }
        return VideoInfo(
            title: json["title"] as? String ?? "Untitled",
            channel: json["author_name"] as? String ?? "",
            duration: 0,
            thumbnail: (json["thumbnail_url"] as? String).flatMap(URL.init(string:)),
            qualities: []
        )
    }

    private static func parse(_ data: Data) throws -> VideoInfo {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppError("Could not read this video.")
        }
        let formats = json["formats"] as? [[String: Any]] ?? []
        func size(_ format: [String: Any]) -> Int64 {
            ((format["filesize"] ?? format["filesize_approx"]) as? NSNumber)?.int64Value ?? 0
        }
        func codec(_ format: [String: Any], _ key: String) -> String { format[key] as? String ?? "none" }
        // yt-dlp ranks resolution by the smaller side, which keeps vertical videos correct.
        func resolution(_ format: [String: Any]) -> Int {
            min(format["width"] as? Int ?? 0, format["height"] as? Int ?? 0)
        }

        // QuickTime plays H.264 everywhere and AV1 only with hardware support. YouTube has no H.264 above 1080p.
        let canPlayAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        func rank(_ format: [String: Any]) -> Int {
            let videoCodec = codec(format, "vcodec")
            if videoCodec.hasPrefix("avc1") { return 2 }
            return videoCodec.hasPrefix("av01") && canPlayAV1 ? 1 : 0
        }

        let audioBytes = formats.filter { codec($0, "vcodec") == "none" && codec($0, "acodec") != "none" }.map(size).max() ?? 0
        let videos = formats.filter { codec($0, "vcodec") != "none" && resolution($0) >= 144 }
        let qualities = Set(videos.map(resolution)).sorted(by: >).map { value in
            let best = videos.filter { resolution($0) == value }.max { (rank($0), size($0)) < (rank($1), size($1)) }!
            let hasAudio = codec(best, "acodec") != "none"
            let videoBytes = size(best)
            return Quality(resolution: value,
                           bytes: videoBytes > 0 ? videoBytes + (hasAudio ? 0 : audioBytes) : nil,
                           formatId: best["format_id"] as? String ?? "",
                           hasAudio: hasAudio)
        }

        return VideoInfo(
            title: json["title"] as? String ?? "Untitled",
            channel: json["channel"] as? String ?? json["uploader"] as? String ?? "",
            duration: json["duration"] as? Int ?? 0,
            thumbnail: (json["thumbnail"] as? String).flatMap(URL.init(string:)),
            qualities: qualities + [Quality(resolution: nil, bytes: nil)]
        )
    }
}

struct AppError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

final class LineBuffer: @unchecked Sendable {
    private var pending = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        pending.append(chunk)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...newline)
        }
        return lines
    }
}

// MARK: - Views

struct ContentView: View {
    @StateObject private var downloader = Downloader()
    @FocusState private var isLinkFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            linkField
            if let card = downloader.info ?? downloader.preview {
                VideoCard(info: card)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }
            if let info = downloader.info {
                QualityGrid(qualities: info.qualities, selected: $downloader.selected)
                    .disabled(downloader.isBusy)
                    .transition(.opacity.combined(with: .offset(y: 6)))
                actionArea
            } else if downloader.stage == .loading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(downloader.preview == nil ? "Looking up video…" : "Loading qualities…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
                .transition(.opacity)
            }
            if case .failed(let message) = downloader.stage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .textSelection(.enabled)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 36)
        .padding(.bottom, 28)
        .animation(.smooth(duration: 0.3), value: downloader.stage)
        .animation(.smooth(duration: 0.3), value: downloader.info?.title)
        .animation(.smooth(duration: 0.3), value: downloader.preview?.title)
        .onAppear {
            // A link from the website can arrive first. Keep it over the clipboard.
            if downloader.link.isEmpty { downloader.pasteNewLinkFromClipboard() }
            isLinkFocused = true
        }
        .onChange(of: downloader.link) { downloader.fetch() }
        // The website opens links like snag://open?url=https://youtu.be/...
        .onOpenURL { url in
            let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "url" }?.value ?? ""
            if Downloader.isYouTube(link), !downloader.isBusy { downloader.link = link }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in downloader.cancel() }
        .onChange(of: downloader.selected) {
            if case .done = downloader.stage { downloader.stage = .ready }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("Snag").font(.title3.weight(.semibold))
                Text("Save YouTube videos to your Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var linkField: some View {
        HStack(spacing: 8) {
            Image(systemName: "link").foregroundStyle(.secondary)
            TextField("https://www.youtube.com/watch?v=…", text: $downloader.link)
                .textFieldStyle(.plain)
                .focused($isLinkFocused)
                .onSubmit {
                    downloader.stage == .ready ? downloader.download() : downloader.fetch()
                }
                .disabled(downloader.isBusy)
            if downloader.link.isEmpty {
                Button("Paste", action: downloader.pasteFromClipboard)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if !downloader.isBusy {
                Button(action: downloader.reset) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(.background.opacity(0.6), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isLinkFocused ? Color.accentColor.opacity(0.6) : .primary.opacity(0.1)))
    }

    @ViewBuilder
    private var actionArea: some View {
        switch downloader.stage {
        case .downloading, .finishing:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: downloader.progress)
                    .tint(.red)
                    .animation(.linear(duration: 0.2), value: downloader.progress)
                HStack {
                    Text(statusText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", role: .cancel, action: downloader.cancel)
                        .controlSize(.small)
                        .disabled(downloader.stage == .finishing)
                }
                .font(.callout)
            }
            .frame(height: 44)
        case .done(let file):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .transition(.scale(scale: 0.25).combined(with: .opacity))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Saved to Downloads").fontWeight(.medium)
                    Text(file.lastPathComponent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                Button("Open") { NSWorkspace.shared.open(file) }
                    .keyboardShortcut(.defaultAction)
            }
            .frame(height: 44)
        default:
            Button(action: downloader.download) {
                Label("Download \(downloader.selected?.title ?? "")", systemImage: "arrow.down.circle.fill")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(downloader.selected == nil)
            .frame(height: 44)
        }
    }

    private var statusText: String {
        if downloader.stage == .finishing { return "Finishing up…" }
        var parts = ["\(Int(downloader.progress * 100))%"]
        if !downloader.speed.isEmpty { parts.append(downloader.speed) }
        if !downloader.timeLeft.isEmpty { parts.append("\(downloader.timeLeft) left") }
        return parts.joined(separator: "  ·  ")
    }
}

struct VideoCard: View {
    let info: VideoInfo

    var body: some View {
        HStack(spacing: 14) {
            AsyncImage(url: info.thumbnail) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Rectangle().fill(.quaternary)
            }
            .frame(width: 160, height: 90)
            .clipShape(.rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .labelColor).opacity(0.1)))
            .overlay(alignment: .bottomTrailing) {
                if info.duration > 0 {
                    Text(Duration.seconds(info.duration).formatted(.time(pattern: info.duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: .rect(cornerRadius: 4))
                        .padding(6)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(info.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(info.channel)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(.background.opacity(0.5), in: .rect(cornerRadius: 18))
    }
}

struct QualityGrid: View {
    let qualities: [Quality]
    @Binding var selected: Quality?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quality")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                ForEach(qualities) { quality in
                    Button { selected = quality } label: {
                        QualityChip(quality: quality, isSelected: selected == quality)
                    }
                    .buttonStyle(PressStyle())
                }
            }
        }
    }
}

struct QualityChip: View {
    let quality: Quality
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                if quality.resolution == nil {
                    Image(systemName: "music.note").font(.caption.weight(.semibold))
                }
                Text(quality.title).font(.body.weight(.semibold))
            }
            Text(quality.detail)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.red : .secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(isSelected ? Color.red.opacity(0.12) : Color.primary.opacity(0.05), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? Color.red.opacity(0.7) : .clear, lineWidth: 1.5))
        .contentShape(.rect)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
