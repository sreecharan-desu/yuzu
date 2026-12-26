import Foundation

/// Rejects archive members that would write outside the destination, including later writes through a symlink.
enum ArchiveSafety {
    static func unsafeReason(member: String) -> String? {
        ArchiveRules.nameViolation(member)
    }

    static func rejectUnsafeMembers(in archive: URL, tools: Tools) throws {
        let limits = ArchiveRules.Limits(freeBytes: ArchiveRules.freeBytes(at: FileManager.default.temporaryDirectory.path))
        let why = try ArchiveRules.inspect(archive: archive.path, unzip: tools.path("unzip"), tar: tools.path("tar"),
                                           limits: limits, run: capture)
        if let why { throw PlanError.failed(why) }
    }

    /// After extraction, every path must stay inside `dest`, and no symlink may point outside it.
    static func verifyExtractedTree(at dest: URL) throws {
        let root = dest.resolvingSymlinksInPath().standardizedFileURL.path
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dest, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else { return }
        for case let url as URL in enumerator {
            if OutputNamer.isSymlink(url) {
                let target = url.resolvingSymlinksInPath().standardizedFileURL.path
                if !Platform.contains(root, target) {
                    throw PlanError.failed("extracted symlink \(url.lastPathComponent) points outside the destination")
                }
            } else {
                let resolved = url.standardizedFileURL.path
                if !Platform.contains(dest.standardizedFileURL.path, resolved) {
                    throw PlanError.failed("extracted path \(url.lastPathComponent) left the destination")
                }
            }
        }
    }

    private static func capture(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // Drain stderr on another thread so a noisy tool cannot fill the pipe and stall.
        let errBox = StderrBox()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: errBox.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PlanError.failed("could not list \( (tool as NSString).lastPathComponent): \(msg)")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private final class StderrBox: @unchecked Sendable {
    var data = Data()
}
