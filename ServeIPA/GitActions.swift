import Foundation

/// Résultat d'une action git demandée par un client.
nonisolated struct GitActionResult: Sendable {
    let succeeded: Bool
    let message: String
    /// Un commit a été créé (même si le push a ensuite échoué).
    var committed = false
    /// Le push est impossible faute de dépôt distant : on peut proposer de le créer sur GitHub.
    var missingRemote = false
}

/// Indexe et valide les changements du dossier d'un projet, puis les pousse au besoin.
nonisolated enum GitActions {
    /// Au-delà, la commande est interrompue (push sans réseau, hook bloqué).
    private static let timeout: TimeInterval = 90

    /// Seul le dossier du projet est concerné, même quand le dépôt est plus large. Sans changement, un push est
    /// tout de même tenté : des commits peuvent attendre.
    static func commit(folder projectFolder: URL, message: String, push: Bool,
                       createRemote: RemoteVisibility? = nil) -> GitActionResult {
        guard run(["rev-parse", "--is-inside-work-tree"], in: projectFolder).status == 0 else {
            return GitActionResult(succeeded: false, message: "Ce projet n’est pas dans un dépôt git.")
        }
        let folder = trackedFolder(for: projectFolder)
        let added = run(["add", "-A", "--", "."], in: folder)
        guard added.status == 0 else { return failure("L’indexation a échoué.", added.output) }

        var done = "Aucune modification à valider."
        var created = false
        // Code 0 : rien n'est indexé dans ce dossier.
        if run(["diff", "--cached", "--quiet", "--", "."], in: folder).status != 0 {
            let committed = run(["commit", "-m", message, "--", "."], in: folder)
            guard committed.status == 0 else { return failure("Le commit a échoué.", committed.output) }
            let hash = run(["rev-parse", "--short", "HEAD"], in: folder).output
                .trimmingCharacters(in: .whitespacesAndNewlines)
            done = "Commit \(hash) créé."
            created = true
        }
        guard push else { return GitActionResult(succeeded: true, message: done, committed: created) }
        if !hasRemote(folder) {
            guard let createRemote else {
                var result = failure("\(done) Le push est impossible : ce dépôt n’a pas de remote.", "")
                result.committed = created
                result.missingRemote = true
                return result
            }
            return createGitHubRepository(folder: folder, visibility: createRemote, done: done, committed: created)
        }
        let pushed = run(["push"], in: folder)
        guard pushed.status == 0 else {
            var result = failure("\(done) Le push a échoué.", pushed.output)
            result.committed = created
            return result
        }
        return GitActionResult(succeeded: true, message: "\(done) Push effectué.", committed: created)
    }

    /// Dossier où indexer. Un projet généré (CMake : `build-xcode`) vit dans un dossier ignoré par git, où `git add`
    /// échoue : on indexe alors depuis la racine du dépôt.
    private static func trackedFolder(for folder: URL) -> URL {
        guard run(["check-ignore", "-q", "."], in: folder).status == 0 else { return folder }
        let top = run(["rev-parse", "--show-toplevel"], in: folder).output.trimmingCharacters(in: .whitespacesAndNewlines)
        return top.isEmpty ? folder : URL(fileURLWithPath: top, isDirectory: true)
    }

    /// Vrai si le dossier est dans un dépôt.
    static func isRepository(_ folder: URL) -> Bool {
        run(["rev-parse", "--is-inside-work-tree"], in: folder).status == 0
    }

    /// Visibilité du dépôt GitHub à créer.
    enum RemoteVisibility: String, Sendable { case `private`, `public` }

    /// Vrai si le dépôt a au moins un remote.
    static func hasRemote(_ folder: URL) -> Bool {
        !run(["remote"], in: folder).output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Crée le dépôt sur GitHub avec `gh`, en fait le remote « origin » et y pousse la branche courante.
    private static func createGitHubRepository(folder: URL, visibility: RemoteVisibility, done: String,
                                               committed: Bool) -> GitActionResult {
        let top = run(["rev-parse", "--show-toplevel"], in: folder).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = top.isEmpty ? folder : URL(fileURLWithPath: top, isDirectory: true)
        let created = run(gh: ["repo", "create", root.lastPathComponent, "--\(visibility.rawValue)",
                               "--source", root.path, "--remote", "origin", "--push"], in: root)
        guard created.status == 0 else {
            var result = failure("\(done) La création du dépôt GitHub a échoué (gh est-il installé et connecté ?).",
                                 created.output)
            result.committed = committed
            return result
        }
        return GitActionResult(succeeded: true,
                               message: "\(done) Dépôt GitHub (\(visibility == .private ? "privé" : "public")) créé et poussé.",
                               committed: committed)
    }

    /// Vrai si la branche courante suit une branche distante, où pousser.
    static func hasUpstream(_ folder: URL) -> Bool {
        run(["rev-parse", "--symbolic-full-name", "@{upstream}"], in: folder).status == 0
    }

    private static func failure(_ summary: String, _ output: String) -> GitActionResult {
        let details = String(output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600))
        return GitActionResult(succeeded: false, message: details.isEmpty ? summary : "\(summary)\n\(details)")
    }

    private static func run(_ arguments: [String], in folder: URL) -> (status: Int32, output: String) {
        run(executable: "/usr/bin/git", arguments: ["-C", folder.path] + arguments)
    }

    /// `gh` vient de Homebrew.
    private static func run(gh arguments: [String], in folder: URL) -> (status: Int32, output: String) {
        let path = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let path else { return (-1, "gh (GitHub CLI) est introuvable.") }
        return run(executable: path, arguments: arguments, directory: folder)
    }

    private static func run(executable: String, arguments: [String], directory: URL? = nil) -> (status: Int32, output: String) {
        let process = Process()
        // Un fichier plutôt qu'un tube : un ssh ou un hook resté en vie le garderait ouvert, et la lecture
        // attendrait sa fin bien après l'arrêt de git.
        let log = FileManager.default.temporaryDirectory.appending(path: "ServeIPA-git-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: log) }
        guard FileManager.default.createFile(atPath: log.path, contents: nil),
              let output = try? FileHandle(forWritingTo: log) else { return (-1, "Sortie de git impossible à écrire.") }
        defer { try? output.close() }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        // Personne ne peut répondre à une demande de mot de passe : la commande échoue au lieu d'attendre.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_SSH_COMMAND"] = environment["GIT_SSH_COMMAND"] ?? "ssh -oBatchMode=yes"
        // Les hooks et git-lfs peuvent venir de Homebrew.
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let deadline = DispatchWorkItem { process.terminate() }
        // Un git qui ignore la demande d'arrêt est tué.
        let kill = DispatchWorkItem { if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 10, execute: kill)
        process.waitUntilExit()
        deadline.cancel()
        kill.cancel()
        let data = (try? Data(contentsOf: log)) ?? Data()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
