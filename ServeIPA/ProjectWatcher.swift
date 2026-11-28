import CoreServices
import Foundation

/// Ce qui a changé sous le dossier des projets depuis le dernier signalement.
nonisolated struct ProjectChanges: Sendable, Equatable {
    /// Fichiers dont dépendent les numéros de build.
    var sources: [String] = []
    /// L'état d'un dépôt git a changé (commit, push, changement de branche).
    var git = false
    /// macOS a perdu le détail des changements : tout est à reprendre.
    var everything = false

    var isEmpty: Bool { sources.isEmpty && !git && !everything }

    /// Dossiers dont les changements ne modifient pas les sources.
    private static let ignored: Set<String> = [
        "build", ".build", "DerivedData", "Pods", "node_modules", "SourcePackages", "xcuserdata", "old", ".DS_Store"
    ]

    /// Classe un chemin modifié. Le dossier des exports, souvent placé sous celui des projets, est ignoré.
    mutating func add(path: String, root: String, exports: String) {
        guard path.hasPrefix(root + "/"), path != exports, !path.hasPrefix(exports + "/") else { return }
        let components = path.dropFirst(root.count + 1).split(separator: "/").map(String.init)
        if let index = components.firstIndex(of: ".git") {
            // Les objets et verrous suivent chaque commande : seules les références et l'index comptent.
            let inside = components.dropFirst(index + 1)
            if let first = inside.first, ["HEAD", "index", "refs", "logs", "packed-refs"].contains(first),
               inside.last?.hasSuffix(".lock") != true {
                git = true
            }
        } else if !components.contains(where: Self.ignored.contains) {
            sources.append(path)
        }
    }
}

/// Surveille le dossier des projets (FSEvents) : macOS signale les changements, regroupés sur `latency` secondes,
/// au lieu que ServeIPA relise tous les projets à intervalle court.
nonisolated final class ProjectWatcher: @unchecked Sendable {
    let root: URL
    private let rootPath: String
    private let exportsPath: String
    private let onChange: @Sendable (ProjectChanges) -> Void
    private let queue = DispatchQueue(label: "ServeIPA.ProjectWatcher", qos: .utility)
    private var stream: FSEventStreamRef?

    /// Nil si macOS refuse la surveillance : la vérification périodique reste alors seule.
    init?(root: URL, exports: URL, latency: TimeInterval = 2,
          onChange: @escaping @Sendable (ProjectChanges) -> Void) {
        self.root = root
        // Les événements portent des chemins réels, sans lien symbolique.
        rootPath = Self.realPath(root)
        exportsPath = Self.realPath(exports)
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<ProjectWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            watcher.receive(paths: paths, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [rootPath] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            stop()
            return nil
        }
    }

    deinit { stop() }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        // Un signalement en cours se termine avant que l'objet puisse disparaître.
        queue.sync {}
    }

    private func receive(paths: [String], flags: [FSEventStreamEventFlags]) {
        var changes = ProjectChanges()
        let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
        for (path, flag) in zip(paths, flags) {
            if flag & lost != 0 { changes.everything = true }
            changes.add(path: path, root: rootPath, exports: exportsPath)
        }
        if !changes.isEmpty { onChange(changes) }
    }

    private static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
