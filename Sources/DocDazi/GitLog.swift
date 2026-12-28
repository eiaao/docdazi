import Foundation

/// What the helper tells of Git's history (git_log.rs): commits, what they changed and what files held. It is only looked at.
enum GitLog {
    struct Commit: Decodable, Equatable {
        let id: String
        let parents: [String]
        let subject: String
        let message: String
        let author: String
        /// In seconds since 1970.
        let time: Int
        let tags: [String]
        /// In the history of a file: what it was called then.
        let path: String?
        var isMerge: Bool { parents.count > 1 }
        var short: String { String(id.prefix(7)) }
    }

    struct Branch: Decodable, Equatable {
        let name: String
        let remote: Bool
        let id: String
        /// Of its latest commit, in seconds since 1970.
        let time: Int
    }

    struct Repository: Decodable, Equatable {
        /// The branch that is checked out; none when a commit is.
        let branch: String?
        /// None while there is no commit.
        let head: String?
        let branches: [Branch]
    }

    /// Where the next stretch of a line begins.
    struct Next: Decodable, Equatable { let from: String, path: String? }
    struct Line: Decodable { let commits: [Commit], next: Next?, cut: Bool }
    /// `next`: how many commits were gone through; none when that were all.
    struct Part: Decodable { var commits: [Commit], next: Int? }

    enum State: String, Decodable { case added, deleted, modified, renamed }
    enum Kind: String, Decodable { case file, link, submodule }

    struct Entry: Decodable, Equatable {
        /// Inside the folder.
        let path: String
        let from: String?
        let state: State
        let kind: Kind
        let old: String?
        /// None also for a file as it is on the disk.
        let new: String?
        var name: String { (path as NSString).lastPathComponent }
    }

    /// `cut`: what came before the commit is not in this repository.
    struct Changed: Decodable { let files: [Entry], cut: Bool }
    /// `apart`: the two have no common beginning.
    struct Compared: Decodable { let files: [Entry], base: String?, apart: Bool }

    struct Versions: Decodable {
        enum Why: String, Decodable { case binary, large }
        let why: Why?
        let old: String
        let new: String
        let changes: [DocDazi.Compared.Change]
        let rewritten: Bool
    }

    /// The fields of all requests. `turn`: a later one of the same name ends the programs of an earlier one, which answers "stale".
    struct Asked: Encodable {
        struct Turn: Encodable { let of: String, no: Int }
        var folder: String?
        var turn: Turn?
        var of: String?
        var from: String?
        var until: String?
        var to: String?
        var commit: String?
        var object: String?
        var path: String?
        var query: String?
        var old: String?
        var new: String?
        var skip: Int?
        var count: Int?
        var own: Bool?
        var disk: Bool?
    }
}
