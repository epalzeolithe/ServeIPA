import Foundation

/// Schémas d'URL que le client iOS déclare (`LSApplicationQueriesSchemes`) pour détecter et lancer les apps servies.
/// iOS les fige à la compilation : ServeIPA complète le fichier du projet, et le client est ensuite à recompiler.
nonisolated enum ClientSchemes {
    static let plistPath = "Configuration/Client-Info.plist"
    /// iOS ne tient compte que des 50 premiers.
    static let maximum = 50
    private static let key = "LSApplicationQueriesSchemes"

    /// Schémas d'une app qui servent à la lancer. Mêmes règles que `RemoteApp.launchURL` côté client : les schémas
    /// du système et de connexion sont écartés, ainsi que celui des liens de ServeIPA.
    static func launchable(_ schemes: [String]) -> [String] {
        let excluded: Set<String> = ["http", "https", "file", "itms-services", "tel", "mailto", "sms", "shortcuts",
                                     "prefs", "app-settings", "tailscale", "serveipa"]
        return schemes.filter {
            let name = $0.lowercased()
            return !excluded.contains(name) && !name.hasPrefix("com.googleusercontent.")
                && $0.wholeMatch(of: #/[A-Za-z][A-Za-z0-9+.\-]*/#) != nil
        }
    }

    /// Ajoute au texte du plist les schémas absents, sans rien retirer ni reformater. Nil s'il n'y a rien à ajouter
    /// ou si le fichier n'a pas la forme attendue.
    static func adding(_ schemes: [String], to text: String) -> (text: String, added: [String])? {
        guard let declared = declared(in: text) else { return nil }
        var known = Set(declared.map { $0.lowercased() })
        // Ordre stable : le fichier ne dépend pas de l'ordre des apps.
        let missing = schemes.sorted().filter { known.insert($0.lowercased()).inserted }
        let added = Array(missing.prefix(max(0, maximum - declared.count)))
        guard !added.isEmpty,
              let keyRange = text.range(of: "<key>\(key)</key>"),
              let opening = text.range(of: "<array>", range: keyRange.upperBound..<text.endIndex),
              text[keyRange.upperBound..<opening.lowerBound].allSatisfy(\.isWhitespace),
              let closing = text.range(of: "</array>", range: opening.upperBound..<text.endIndex) else { return nil }
        // Début de la ligne de `</array>`, et son retrait : les éléments en ont un de plus.
        let lineStart = text[..<closing.lowerBound].lastIndex(of: "\n").map(text.index(after:)) ?? closing.lowerBound
        let indent = text[lineStart..<closing.lowerBound]
        let lines = added.map { "\(indent)\t<string>\($0)</string>\n" }.joined()
        var result = text
        result.insert(contentsOf: lines, at: lineStart)
        // Le résultat doit rester un plist déclarant exactement les anciens et les nouveaux schémas.
        guard self.declared(in: result) == declared + added else { return nil }
        return (result, added)
    }

    private static func declared(in text: String) -> [String]? {
        let plist = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil)
        return (plist as? [String: Any])?[key] as? [String]
    }
}
