import CoreML
import ImageIO
import Metal
import Vision

struct ImageText {
    typealias Reader = (Data) async throws -> String?
    struct Scan {
        let text: String
        let incomplete: Bool
    }
    let primary: Reader
    var fallback: Reader?

    static let live = ImageText(primary: recognize, fallback: { try await read($0, level: .fast) })

    func scan(_ data: Data) async -> Scan? {
        guard !Task.isCancelled else { return nil }
        do {
            guard let text = try await primary(data), !Task.isCancelled else { return nil }
            return Scan(text: text, incomplete: false)
        } catch is CancellationError {
            return nil
        } catch {
            // Fast Vision can still read some text when the accurate model is unavailable.
            // It supports fewer languages, so keep the warning even when it finds a match.
            guard let fallback, !Task.isCancelled, let text = try? await fallback(data),
                  !Task.isCancelled else { return nil }
            return Scan(text: text, incomplete: true)
        }
    }

    // This nonisolated async entry point keeps decoding and Vision off the UI actor.
    static func recognize(_ data: Data) async throws -> String? {
        try await read(data, level: .accurate)
    }

    private static func read(_ data: Data, level: VNRequestTextRecognitionLevel) async throws -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.automaticallyDetectsLanguage = level == .accurate
        request.usesLanguageCorrection = level == .accurate
        if let supported = try? request.supportedRecognitionLanguages() {
            let languages = Bundle.preferredLocalizations(from: supported) + ["ko-KR", "en-US"]
            var seen = Set<String>()
            let selected = languages.filter { supported.contains($0) && seen.insert($0).inserted }
            if !selected.isEmpty { request.recognitionLanguages = selected }
        }

        // On hosts without Metal, explicitly use the CPU for stages that support it.
        if MTLCreateSystemDefaultDevice() == nil, let stages = try? request.supportedComputeStageDevices {
            for (stage, devices) in stages {
                for case let .cpu(cpu) in devices { request.setComputeDevice(.cpu(cpu), for: stage) }
            }
        }
        return try await withTaskCancellationHandler {
            try autoreleasepool {
                guard !Task.isCancelled,
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: 3072
                      ] as CFDictionary), !Task.isCancelled else { return nil }
                try VNImageRequestHandler(cgImage: image).perform([request])
                return request.results?.compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n") ?? ""
            }
        } onCancel: {
            request.cancel()
        }
    }
}
