import Foundation

/// Rejects archive members that would write outside the destination, including later writes through a symlink.
enum ArchiveSafety {
    static func unsafeReason(member: String) -> String? {
        if member.isEmpty { return "empty archive member name" }
        if member.hasPrefix("/") || member.hasPrefix("\\") { return "archive member \(member) is an absolute path" }
        // Windows drive paths such as C:\Windows\...
        if member.count >= 2 {
            let chars = Array(member)
            if chars[0].isLetter && chars[1] == ":" {
                return "archive member \(member) is an absolute path"
            }
        }
        let parts = member.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            + member.split(separator: "\\", omittingEmptySubsequences: false).map(String.init)
        if parts.contains("..") { return "archive member \(member) contains .." }
        return nil
    }

    static func listMembers(archive: URL, tools: Tools) throws -> [String] {
        let name = archive.lastPathComponent.lowercased()
        if name.hasSuffix(".zip") {
            if let unzip = tools.path("unzip") {
                let listed = try capture(unzip, ["-Z", "-1", "--", archive.path])
                return listed.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
            }
            guard let tar = tools.path("tar") else { throw PlanError.missingTool("unzip") }
            let listed = try capture(tar, ["-tf", archive.path])
            return listed.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        }
        guard let tar = tools.path("tar") else { throw PlanError.missingTool("tar") }
        let listed = try capture(tar, ["-tf", archive.path])
        return listed.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    static func rejectUnsafeMembers(in archive: URL, tools: Tools) throws {
        for member in try listMembers(archive: archive, tools: tools) {
            if let why = unsafeReason(member: member) { throw PlanError.failed(why) }
        }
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
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PlanError.failed("could not list \( (tool as NSString).lastPathComponent): \(msg)")
        }
        return String(decoding: data, as: UTF8.self)
    }
}
