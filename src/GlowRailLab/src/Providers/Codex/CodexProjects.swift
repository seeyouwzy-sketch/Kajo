import Foundation

/// Only an assigned thread has a project. Keep absent and negative evidence
/// distinguishable when reconciling the two native sources.
struct CodexProjects: Equatable {
    enum Link: Equatable { case unspecified, ordinary, assigned(ProjectRoot) }
    var assignments = [String:ProjectRoot]()
    var projectless = Set<String>()
    private var assignmentIDs = [String:String]()
    private var aliases = [String:String]()
    private var roots = [String:ProjectRoot]()
    private var trusted = true

    static var unavailable: Self {
        var value = Self()
        value.trusted = false
        return value
    }

    init() {}

    private static func valid(_ id:String) -> Bool {
        !id.isEmpty && id.utf8.count < 160 && !id.contains("/") &&
        id.rangeOfCharacter(from:.controlCharacters) == nil && id == id.trimmingCharacters(in:.whitespaces)
    }

    init(settings: ProjectStore.Object, host: String) throws {
        typealias Object = ProjectStore.Object
        func values(_ key:String) throws -> Object {
            guard let value = settings[key] else { return [:] }
            guard let dict = value as? Object else { throw SourceIssue.incompatible }
            return dict
        }
        if let value = settings["projectless-thread-ids"] {
            guard let ids = value as? [String] else { throw SourceIssue.incompatible }
            projectless.formUnion(ids.map { $0.lowercased() })
        }
        for (thread, value) in try values("thread-project-membership-host-ids") where value as? String != "local" {
            projectless.insert(thread.lowercased())
        }
        if let map = try values("app-server-project-id-by-legacy-project-id-by-host")[host] {
            guard let pairs = map as? [String:String] else { throw SourceIssue.incompatible }
            aliases = pairs
        }
        // A legacy ID and its server ID are equivalent only under this host's
        // explicit mapping. Never infer an alias from names or directory paths.
        var invalid = Set<String>()
        for (key, value) in try values("local-projects") {
            let id = aliases[key] ?? key
            guard Self.valid(key), Self.valid(id), let project = value as? Object,
                  project["id"] == nil || project["id"] as? String == key,
                  project["hostId"] == nil || project["hostId"] as? String == "local",
                  let paths = project["rootPaths"] as? [String], paths.count == 1,
                  let root = ProjectRoot(paths.first,name:project["name"] as? String),
                  roots[id] == nil || roots[id] == root else {
                invalid.insert(id)
                continue
            }
            roots[id] = root
        }
        for key in invalid { roots[key] = nil }

        for (thread, value) in try values("thread-project-assignments") {
            let id = thread.lowercased()
            guard !projectless.contains(id), let item = value as? Object,
                  item["projectKind"] as? String == "local",
                  item["hostId"] == nil || item["hostId"] as? String == "local",
                  let key = item["projectId"] as? String, Self.valid(key),
                  let root = roots[aliases[key] ?? key],
                  assignmentIDs[id] == nil || assignmentIDs[id] == (aliases[key] ?? key) else {
                assignments[id] = nil
                assignmentIDs[id] = nil
                projectless.insert(id)
                continue
            }
            assignmentIDs[id] = aliases[key] ?? key
            assignments[id] = root
        }
    }

    mutating func exclude(_ hidden: Set<String>) {
        assignments = assignments.filter { !hidden.contains($0.key) }
        assignmentIDs = assignmentIDs.filter { !hidden.contains($0.key) }
        projectless.subtract(hidden)
    }

    func contradicts(_ id:String, native:String?, server:ProjectRoot) -> Bool {
        if projectless.contains(id) {return true}
        if let assigned=assignments[id],assigned != server {return true}
        if let native {
            let key=aliases[native] ?? native
            if let expected=assignmentIDs[id],expected != key {return true}
            if let named=roots[key],named != server {return true}
        }
        return false
    }

    func project(_ id: String, native: String?) -> ProjectRoot? {
        guard case let .assigned(root) = link(id, native: native) else { return nil }
        return root
    }

    func link(_ id: String, native: String?) -> Link {
        guard trusted, !projectless.contains(id) else { return .ordinary }
        if let native, !native.isEmpty {
            let key = aliases[native] ?? native
            guard Self.valid(native), let root = roots[key],
                  assignmentIDs[id] == nil || assignmentIDs[id] == key else { return .ordinary }
            return .assigned(root)
        }
        return assignments[id].map(Link.assigned) ?? .unspecified
    }
}
