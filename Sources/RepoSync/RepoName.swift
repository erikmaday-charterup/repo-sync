import Foundation

// Mac folders are case-insensitive by default, so "Foo" on GitHub and a "foo" folder are the same repo.
enum RepoName {
    static func key(_ name: String) -> String {
        name.lowercased()
    }

    static func keys<Names: Sequence>(_ names: Names) -> Set<String> where Names.Element == String {
        Set(names.map(key))
    }
}

extension Set where Element == String {
    func containsRepo(_ name: String) -> Bool {
        contains(name) || contains { RepoName.key($0) == RepoName.key(name) }
    }
}
