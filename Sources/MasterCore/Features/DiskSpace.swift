import Foundation

public enum DiskSpace {
    /// Free bytes where `folder` is, or will be: a folder that does not exist yet counts as the nearest one above it.
    /// The same number the engine checks before it writes.
    public static func free(at folder: String) -> Int64? {
        var p = (folder as NSString).expandingTildeInPath
        while !FileManager.default.fileExists(atPath: p), p.count > 1 { p = (p as NSString).deletingLastPathComponent }
        return (try? FileManager.default.attributesOfFileSystem(forPath: p))?[.systemFreeSize] as? Int64
    }
}
