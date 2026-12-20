import Darwin
import Foundation
import ImageIO
import History
import UniformTypeIdentifiers

enum FinderImage {
    // A group stays a single paste action. Don't present a mixed selection as just pictures.
    static func accepts(_ paths: [URL]) -> Bool {
        !paths.isEmpty && paths.allSatisfy {
            $0.isFileURL && ($0.host ?? "").isEmpty &&
                UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true
        }
    }

    static func index(_ paths: [URL], filtering: Bool, imageText: ImageText) async -> ClipInspection {
        guard accepts(paths) else { return .original }
        var thumbnail: Data?
        var lines = ""
        var incomplete = false
        for path in paths {
            guard !Task.isCancelled else { return .original }
            guard let data = readLocal(path), let preview = makeThumbnail(data) else {
                incomplete = true
                continue
            }
            if thumbnail == nil { thumbnail = preview }
            guard let scan = await imageText.scan(data) else {
                incomplete = true
                continue
            }
            if scan.incomplete { incomplete = true }
            let text = scan.text
            if !text.isEmpty {
                // Check the whole selection, even after the search index is full.
                if filtering && SensitiveContent.matches(text) { return .sensitive }
                if lines.count < 4096 {
                    if !lines.isEmpty { lines.append("\n") }
                    lines.append(contentsOf: text.prefix(4096 - lines.count))
                }
                if !filtering && lines.count >= 4096 { break }
            }
        }
        guard !Task.isCancelled else { return .original }
        guard let thumbnail else { return .unavailable }
        return .indexed(lines, thumbnail, incomplete: incomplete)
    }

    static func eligible(_ info: stat, volumeFlags: UInt32) -> Bool {
        volumeFlags & UInt32(MNT_LOCAL) != 0 && info.st_flags & UInt32(SF_DATALESS) == 0 &&
            info.st_mode & S_IFMT == S_IFREG && info.st_size > 0 && info.st_size <= Board.maxSize
    }

    // Keep this scope synchronous. TN3150's per-thread policy also covers eviction
    // between the metadata checks and the read. Never follow links to other files.
    private static func readLocal(_ url: URL) -> Data? {
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(policy, IOPOL_SCOPE_THREAD)
        guard previous >= 0,
              setiopolicy_np(policy, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return nil }
        defer { _ = setiopolicy_np(policy, IOPOL_SCOPE_THREAD, previous) }

        return url.withUnsafeFileSystemRepresentation { path -> Data? in
            var info = stat()
            var volume = statfs()
            guard let path, fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                  statfs(path, &volume) == 0, eligible(info, volumeFlags: volume.f_flags) else { return nil }
            let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
                  eligible(opened, volumeFlags: volume.f_flags),
                  let data = try? file.read(upToCount: Int(opened.st_size) + 1),
                  data.count == opened.st_size else { return nil }
            return data
        }
    }

    private static func makeThumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 160
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(target), output.length <= 32768 else { return nil }
        return output as Data
    }
}
