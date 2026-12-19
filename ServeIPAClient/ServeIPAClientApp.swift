//
//  ServeIPAClientApp.swift
//  ServeIPAClient
//
//  Created by Arnaud CAPDEPON on 03/11/2026.
//

import SwiftUI

#if os(macOS)
/// Fermer la fenêtre ne quitte pas l'app : le suivi des compilations continue (notifications) et un clic sur
/// l'icône du Dock rouvre la fenêtre.
final class ClientAppDelegate: NSObject, NSApplicationDelegate {
    /// Magasin commun à toutes les fenêtres : il survit à leur fermeture, et deux fenêtres ne doublent ni le suivi
    /// ni les notifications.
    @MainActor static let store = ClientStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Suivi lancé une fois, indépendamment des fenêtres.
        Task { @MainActor in await Self.store.monitor() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
#endif

@main
struct ServeIPAClientApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(ClientAppDelegate.self) private var appDelegate
    #endif

    @AppStorage("forcesDarkMode") private var forcesDarkMode = false

    init() {
        ClientNotifications.shared.activate()
    }

    var body: some Scene {
        WindowGroup("ServeIPA Client") {
            ContentView()
                .preferredColorScheme(forcesDarkMode ? .dark : nil)
                #if os(macOS)
                // Largeur sous laquelle les numéros d'une ligne ne tiendraient plus.
                .frame(minWidth: 520)
                // Un lien serveipa:// va à la fenêtre déjà ouverte, au lieu d'en ouvrir une seconde.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
        }
        #if os(macOS)
        // Sans fenêtre ouverte, le lien en crée une.
        .handlesExternalEvents(matching: ["*"])
        #endif
        #if os(iOS)
        .backgroundTask(.appRefresh(JobRefresh.identifier)) {
            if await ClientStore().checkJobsInBackground() { JobRefresh.schedule() }
        }
        #endif
    }
}
