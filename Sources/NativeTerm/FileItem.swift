import Foundation

struct FileItem: Equatable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?
    let permissions: String?
    let isSymlink: Bool

    var displayType: String {
        if isDirectory { return "Folder" }
        if isSymlink { return "Symlink" }
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "File" : ext.uppercased() + " file"
    }
}
