import Foundation

/// Ce qu'une baguette magique n'a pas pu faire. Conservé d'un lancement à l'autre : ServeIPA peut être mis à jour
/// entre-temps. Un élément n'est retiré qu'une fois son travail terminé.
///
/// La compilation et l'installation reprennent d'elles-mêmes. Le commit et le push, jamais : la fin d'un processus
/// rClaude ne dit pas que le travail est fini. Ils attendent d'être demandés.
nonisolated struct MaintenanceRemainder: Codable, Equatable, Sendable {
    /// Au-delà, l'attente est abandonnée.
    static let lifetime: TimeInterval = 86_400

    /// Apps (identifiants de bundle) dont la compilation attend la fin d'un prompt rClaude.
    var prompts: Set<String> = []
    /// Apps dont l'installation dans /Applications attend leur fermeture (ou, pour ServeIPA, la fin d'un prompt).
    var installs: Set<String> = []
    /// Apps dont le commit et le push restent à demander.
    var commits: Set<String> = []
    /// Dernier job à avoir laissé quelque chose à faire : les clients reconnaissent ainsi la suite de leur demande.
    var origin = ""
    var date = Date()

    var isEmpty: Bool { prompts.isEmpty && installs.isEmpty && commits.isEmpty }
    /// Vrai si une partie peut reprendre sans demande.
    var hasAutomaticWork: Bool { !prompts.isEmpty || !installs.isEmpty }
    /// Apps dont le commit peut être demandé : leur compilation n'attend plus.
    var commitsToRequest: Set<String> { commits.subtracting(prompts) }

    func isExpired(now: Date = Date()) -> Bool { now.timeIntervalSince(date) >= Self.lifetime }

    /// Partie qui peut reprendre maintenant, sans commit.
    func ready(promptEnded: (String) -> Bool, canInstall: (String) -> Bool) -> MaintenanceRemainder {
        var ready = self
        ready.prompts = prompts.filter(promptEnded)
        ready.installs = installs.filter(canInstall)
        ready.commits = []
        return ready
    }

    /// Ce qui attend encore une fois `done` pris en charge ; nil s'il ne reste rien.
    func removing(_ done: MaintenanceRemainder) -> MaintenanceRemainder? {
        var rest = self
        rest.prompts.subtract(done.prompts)
        rest.installs.subtract(done.installs)
        rest.commits.subtract(done.commits)
        return rest.isEmpty ? nil : rest
    }

    /// Attente après une baguette qui laisse `new`. Une baguette complète remplace ce qu'elle a repris à son compte :
    /// les compilations si elle compilait (`rebuilt`), les commits si elle commitait (`committed`), et toujours les
    /// installations. Une reprise (`isFollowUp`) s'ajoute à ce qui attendait.
    static func merging(_ old: MaintenanceRemainder?, with new: MaintenanceRemainder, rebuilt: Bool,
                        committed: Bool, isFollowUp: Bool) -> MaintenanceRemainder? {
        var result = new
        if let old {
            if isFollowUp || !rebuilt { result.prompts.formUnion(old.prompts) }
            if isFollowUp { result.installs.formUnion(old.installs) }
            if isFollowUp || !committed { result.commits.formUnion(old.commits) }
            // Sans nouvel élément, le délai d'abandon continue de courir.
            if new.isEmpty { result.date = old.date }
        }
        return result.isEmpty ? nil : result
    }
}
