import SwiftUI

#if canImport(UIKit)
import UIKit
private typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
private typealias PlatformImage = NSImage
#endif

struct ContentView: View {
    #if os(macOS)
    @State private var store = ClientAppDelegate.store
    #else
    @State private var store = ClientStore()
    #endif
    @State private var searchText = ""
    @State private var showsSettings = false
    /// Affichage en mosaïque (cartes) plutôt qu'en liste.
    @AppStorage("mosaicMode") private var isMosaic = false
    /// Mode sombre forcé ; sinon l'apparence suit le système (voir `ServeIPAClientApp`).
    @AppStorage("forcesDarkMode") private var forcesDarkMode = false
    #if os(macOS)
    @State private var showsUpdateAll = false
    #endif
    @State private var showsPendingCommit = false
    @State private var showsAddProject = false
    @State private var logJob: RebuildJob?
    @State private var appToDelete: RemoteApp?
    @State private var gitRequest: (app: RemoteApp, push: Bool)?
    @State private var commitMessage = ""
    /// Commit dont le push a échoué faute de remote : propose de créer le dépôt GitHub.
    @State private var remoteRequest: RebuildJob?
    @Environment(\.scenePhase) private var scenePhase

    private var filteredApps: [RemoteApp] {
        guard !searchText.isEmpty else { return store.apps }
        return store.apps.filter {
            [$0.name, $0.displayName, $0.bundleIdentifier, $0.version, $0.build]
                .contains { $0.localizedStandardContains(searchText) }
        }
    }

    #if os(macOS)
    /// Barre de statut : versions du client et du serveur.
    private var versionBar: some View {
        HStack(spacing: 4) {
            Text("Client \(AppBuildInfo.current.summary)")
            Spacer()
            buildMismatchIcon
            Text(store.serverInfo.map { "Serveur \($0.summary)" } ?? "Serveur non connecté")
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
    #endif

    /// Petite alerte quand le client et le serveur connecté n'ont pas le même numéro de build.
    @ViewBuilder
    private var buildMismatchIcon: some View {
        if let server = store.serverInfo, server.build != AppBuildInfo.current.build {
            let detail = "Builds différents : client \(AppBuildInfo.current.build), serveur \(server.build)"
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .help(detail)
                .accessibilityLabel(detail)
        }
    }

    /// L'installation part aussitôt : iOS demande lui-même confirmation ; sur Mac, l'app ouverte est quittée,
    /// remplacée puis relancée sans question.
    private func requestInstall(_ app: RemoteApp) {
        Task { await store.installCompilingIfNeeded(app) }
    }

    /// Vrai pendant l'installation de cette release du client.
    private func isUpdatingClient(_ app: RemoteApp) -> Bool {
        // Compilation préalable à l'installation en cours.
        if store.isAwaitingCompiledInstall(app) { return true }
        #if os(macOS)
        return store.isInstalling
        #else
        return store.pending?.app.bundleIdentifier == app.bundleIdentifier
        #endif
    }

    /// Couleur imposée, pour ne pas dépendre du style que le système donne à un bouton de liste : bleu quand on peut
    /// réessayer, gris avec une roue pendant la tentative.
    private var retryButton: some View {
        Button {
            Task { await store.refresh() }
        } label: {
            HStack(spacing: 6) {
                if store.isLoading {
                    ProgressView().controlSize(.small)
                    Text("Connexion…")
                } else {
                    Label("Réessayer", systemImage: "arrow.clockwise")
                }
            }
            .foregroundStyle(store.isLoading ? Color.secondary : Color.blue)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(store.isLoading)
    }

    /// Raison affichée sous un bouton de mise à jour grisé.
    private var promptNotice: some View {
        Label("Prompt rClaude en cours sur le projet", systemImage: "sparkles")
            .font(.caption)
            .foregroundStyle(.orange)
    }

    private func jobRow(_ job: RebuildJob) -> some View {
        RebuildStatusRow(job: job, macName: store.serverMacName,
                         createRemote: job.needsRemote == true ? { remoteRequest = job } : nil,
                         cancel: { Task { await store.cancel(job) } },
                         showLog: { logJob = job },
                         dismiss: { store.dismiss(job) })
    }

    private var isInstallingOnMac: Bool {
        #if os(macOS)
        store.isInstalling
        #else
        false
        #endif
    }

    #if os(macOS)
    /// Contenu de la confirmation de mise à jour : releases prêtes et projets à compiler.
    private var updateSummary: String {
        var lines: [String] = []
        let ready = store.outdatedInstalledApps
        if !ready.isEmpty {
            lines.append("Releases prêtes : \(ready.map { "\($0.name) (\($0.build))" }.formatted()).")
        }
        let projects = store.compilableInstalledApps
        if !projects.isEmpty {
            lines.append("Projets plus récents, à compiler : \(projects.map { "\($0.name) (\($0.projectBuild ?? 0))" }.formatted()).")
        }
        lines.append("Les apps ouvertes seront quittées avant l’installation puis relancées. rClaude est reporté s’il exécute un prompt.")
        return lines.joined(separator: "\n")
    }
    #endif

    /// Nom de l'app, suivi d'un bouclier vert quand le serveur est accessible, avec le nom du Mac serveur dessous.
    private var titleWithShield: some View {
        HStack(spacing: 6) {
            VStack(alignment: Platform.isMac ? .leading : .center, spacing: 0) {
                Text("ServeIPA Client")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if store.isConnected, let name = store.knownServerMacName {
                    Text(name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel("Serveur : \(name)")
                }
            }
            if store.isConnected { ConnectionShield(store: store) }
        }
    }

    private var groups: [AppGroup] {
        searchText.isEmpty ? store.appGroups : AppGroup.grouping(filteredApps)
    }

    @State private var expandedGroups: Set<String> = []

    private func expansionBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expandedGroups.contains(id) || !searchText.isEmpty },
            set: { if $0 { expandedGroups.insert(id) } else { expandedGroups.remove(id) } }
        )
    }

    @State private var flashingAppID: String?
    @State private var flashOn = false

    /// Ouvre l'app en faisant clignoter sa ligne, comme accusé de réception visuel.
    private func openWithFeedback(_ app: RemoteApp) {
        Task { await store.openApp(app) }
        flashingAppID = app.id
        Task {
            for _ in 0..<2 {
                withAnimation(.easeOut(duration: 0.12)) { flashOn = true }
                try? await Task.sleep(for: .milliseconds(140))
                withAnimation(.easeIn(duration: 0.18)) { flashOn = false }
                try? await Task.sleep(for: .milliseconds(200))
            }
            if flashingAppID == app.id { flashingAppID = nil }
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Petit bouton « × » de fin de ligne (fermer ou annuler).
    private func dismissButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").imageScale(.large)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel(label)
    }

    private func row(for app: RemoteApp, isLatest: Bool, olderCount: Int = 0, tile: Bool = false) -> some View {
        #if os(macOS)
        let record = store.installedApp(app)?.record
        #else
        let record = store.installHistory[app.bundleIdentifier]
        #endif
        return AppRow(app: app,
                      iconURL: isLatest ? store.iconURL(for: app) : nil,
                      isLatest: isLatest,
                      olderCount: olderCount,
                      lastInstall: record,
                      projectBuild: isLatest ? app.projectBuild : nil,
                      isRunningPrompt: isLatest && store.isRunningPrompt(app),
                      isWorking: store.isDownloading(app) || store.committingAppIDs.contains(app.id)
                          || isLatest && (store.isCompiling(app) || store.isAwaitingCompiledInstall(app)),
                      isPresent: isLatest && store.isOpenable(app),
                      downloading: store.downloadingAppID == app.id,
                      downloadDisabled: Platform.isMac ? isInstallingOnMac : store.downloadingAppID != nil,
                      isFlashing: flashingAppID == app.id && flashOn,
                      isUpdateBlocked: store.isUpdateBlocked(app),
                      isWaitingForServer: store.isWaitingForServerUpdate(app),
                      install: { requestInstall(app) },
                      download: { store.download(app) },
                      open: { openWithFeedback(app) },
                      reveal: { store.revealInFinder(app) },
                      rebuild: { Task { await store.rebuild(app) } },
                      rebuildDisabled: !store.isConnected || store.isCompilationBlocked(app),
                      commit: { push in
                          commitMessage = "Build \(app.projectBuild ?? Int(app.build) ?? 0)"
                          gitRequest = (app, push)
                      },
                      commitDisabled: !store.isConnected || store.committingAppIDs.contains(app.id),
                      delete: { appToDelete = app },
                      isTile: tile)
            #if os(macOS)
            // Double-clic : ouvre l'app installée dans Applications (pas le build du serveur).
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if store.isOpenable(app) { openWithFeedback(app) }
            })
            #endif
            .swipeActions(edge: .trailing) {
                Button("Supprimer", systemImage: "trash", role: .destructive) { appToDelete = app }
            }
    }

    private var appsSection: some View {
        let groups = groups
        return Section {
            if isMosaic && !groups.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Platform.isMac ? 210 : 165), spacing: 12, alignment: .top)],
                          spacing: 12) {
                    ForEach(groups) { group in
                        row(for: group.latest, isLatest: true, olderCount: group.older.count, tile: true)
                            .padding(12)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(.regularMaterial)
                                    .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.separator.opacity(0.6)) }
                            )
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            ForEach(isMosaic ? [] : groups) { group in
                Group {
                    if group.older.isEmpty {
                        row(for: group.latest, isLatest: true)
                    } else {
                        DisclosureGroup(isExpanded: expansionBinding(for: group.id)) {
                            ForEach(group.older) { app in row(for: app, isLatest: false) }
                        } label: {
                            row(for: group.latest, isLatest: true, olderCount: group.older.count)
                        }
                    }
                }
                // Chaque app est une carte : plus d'air, pas de filet entre les lignes.
                .padding(.vertical, 4)
                .listRowSeparator(.hidden)
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.separator.opacity(0.6)) }
                        .padding(.vertical, 3)
                        .padding(.horizontal, Platform.isMac ? 0 : 2)
                )
            }
            if groups.isEmpty && store.isConnected {
                ContentUnavailableView(searchText.isEmpty ? (Platform.isMac ? "Aucune app macOS" : "Aucun IPA disponible") : "Aucun résultat",
                                       systemImage: "shippingbox",
                                       description: Text(Platform.isMac
                                           ? "Aucune app macOS n’est exportée sur le serveur. Recompilez-en une depuis ServeIPA, ou mettez-le à jour."
                                           : "Ajoutez des IPA dans les sous-dossiers du dossier choisi sur le Mac."))
            }
        } header: {
            Text("Applications · \(groups.count)")
        } footer: {
            #if !os(macOS)
            // Comme sur Mac : client à gauche, serveur à droite, chacun sur une ligne
            // (le texte rétrécit sur les écrans étroits).
            HStack(spacing: 8) {
                Text("Client \(AppBuildInfo.current.summary)")
                Spacer(minLength: 0)
                buildMismatchIcon
                Text(store.serverInfo.map { "Serveur \($0.summary)" } ?? "Serveur non connecté")
            }
            .font(.caption2.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            #endif
        }
    }

    var body: some View {
        NavigationStack {
            List {
                // Serveur accessible : seul le bouclier à côté du titre le signale.
                if !store.isConnected {
                    Section {
                        Label(store.connectionMessage, systemImage: "network.slash")
                            .foregroundStyle(.secondary)
                        retryButton
                        if let helpURL = URL(string: "https://tailscale.com/docs/install/ios") {
                            Link("Configurer Tailscale", destination: helpURL)
                        }
                    }
                }
                if let detail = store.serverUpdateMessage, store.isConnected, !store.isUpdatingServer {
                    Section {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mise à jour du serveur disponible").font(.subheadline.weight(.semibold))
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                                if store.isSelfUpdateBlocked { promptNotice }
                            }
                            Spacer(minLength: 4)
                            Button("Mettre à jour") { Task { await store.updateServer() } }
                                .buttonStyle(.bordered)
                                .disabled(store.isSelfUpdateBlocked)
                        }
                    }
                }
                if let update = store.clientUpdate, store.isConnected, !isUpdatingClient(update) {
                    Section {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mise à jour du client disponible").font(.subheadline.weight(.semibold))
                                // Le projet peut être en avance sur la release : c'est lui qui sera compilé.
                                Text("Build \(max(Int(update.build) ?? 0, update.projectBuild ?? 0)) disponible, build \(AppBuildInfo.current.build) en cours.")
                                    .font(.caption).foregroundStyle(.secondary)
                                if store.isSelfUpdateBlocked { promptNotice }
                                if store.isWaitingForServerUpdate(update) {
                                    Label("Mise à jour du serveur en cours", systemImage: "clock")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer(minLength: 4)
                            // Sans autre confirmation : iOS demande la sienne, le Mac relance le client.
                            Button("Mettre à jour") { Task { await store.installCompilingIfNeeded(update) } }
                                .buttonStyle(.bordered)
                                .disabled(store.installBlockedMessage(update) != nil)
                        }
                    }
                }
                if let message = store.linkMessage {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 2) {
                                Text(store.linkTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 4)
                            dismissButton("Annuler") { store.cancelLink() }
                        }
                    }
                }
                // Indépendant des bilans : présent tant qu'un commit reste à demander au Mac.
                if !store.pendingCommits.isEmpty && store.isConnected {
                    Section {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Commit et push à demander").font(.subheadline.weight(.semibold))
                                Text(store.pendingCommits.formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button("Commiter et pousser…") { showsPendingCommit = true }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                if !store.visibleJobs.isEmpty {
                    Section("Compilations sur \(store.serverMacName)") {
                        ForEach(store.visibleJobs) { jobRow($0) }
                    }
                }
                #if os(iOS)
                if !store.deviceUpdates.isEmpty {
                    Section {
                        ForEach(store.deviceUpdates) { app in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).font(.subheadline.weight(.semibold))
                                    Text("Build \(app.build)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                Button("Installer") { requestInstall(app) }
                                    .buttonStyle(.bordered)
                                    .disabled(store.installBlockedMessage(app) != nil)
                            }
                        }
                        Button("Masquer") { store.showsDeviceUpdates = false }
                            .buttonStyle(.borderless)
                    } header: {
                        Text("À installer sur cet appareil")
                    }
                }
                #endif
                if let pending = store.pending {
                    Section {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(pending.app.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Spacer(minLength: 4)
                                    if let transfer = store.transfer, transfer.total > 0 {
                                        Text("\(Self.size(transfer.sent)) / \(Self.size(transfer.total))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                if let transfer = store.transfer, transfer.total > 0 {
                                    ProgressView(value: Double(transfer.sent), total: Double(transfer.total))
                                }
                                Text((store.installMessage ?? "Suivi de l’installation…")
                                     + (pending.detectionSupported && pending.wasDetectable ? " App déjà présente : fin non détectable." : ""))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            dismissButton("Fermer le suivi") { store.clearPending() }
                        }
                    }
                }
                #if os(macOS)
                if let message = store.downloadMessage {
                    let working = store.isInstalling
                    Section {
                        StatusCard(
                            state: working ? .working
                                : store.downloadedFile != nil || store.successMessage == message ? .success : .failure,
                            title: store.updateBatch.map { "Mise à jour \($0.index + 1) sur \($0.total)" }
                                ?? (working ? "Installation" : "Installation terminée"),
                            detail: message,
                            badge: nil,
                            dismiss: working ? nil : { store.downloadMessage = nil }
                        )
                    }
                }
                #else
                if let message = store.downloadMessage {
                    Section {
                        HStack(spacing: 10) {
                            if store.downloadingAppID != nil { ProgressView() }
                            Text(message).font(.subheadline).lineLimit(2)
                            Spacer(minLength: 4)
                            if let file = store.downloadedFile {
                                ShareLink(item: file) {
                                    Label("Partager ou enregistrer dans Fichiers", systemImage: "square.and.arrow.up")
                                        .labelStyle(.iconOnly)
                                }
                                .buttonStyle(.borderless)
                            }
                            if store.downloadingAppID != nil {
                                dismissButton("Annuler le téléchargement") { store.cancelDownload() }
                            } else {
                                dismissButton("Fermer") { store.downloadMessage = nil }
                            }
                        }
                    }
                }
                #endif
                appsSection
            }
            // Fond doux teinté par la couleur d'accent, sous les sections.
            .scrollContentBackground(.hidden)
            .background {
                LinearGradient(colors: [Color.accentColor.opacity(0.14), Color.accentColor.opacity(0.03)],
                               startPoint: .top, endPoint: .bottom)
                    .background(.background)
                    .ignoresSafeArea()
            }
            .navigationTitle("ServeIPA Client")
            #if os(iOS)
            // Titre en ligne, remplacé par le nom suivi du bouclier.
            .navigationBarTitleDisplayMode(.inline)
            #else
            .toolbar(removing: .title)
            #endif
            .searchable(text: $searchText, prompt: "App, version ou identifiant")
            .refreshable { await store.refresh() }
            #if os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    versionBar
                }
                .background(.bar)
            }
            #endif
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .navigation) { titleWithShield }
                    // Sans le fond en capsule que la barre d'outils dessine autour d'un élément.
                    .sharedBackgroundVisibility(.hidden)
                #else
                ToolbarItem(placement: .principal) { titleWithShield }
                #endif
                #if os(macOS)
                ToolbarItem(placement: .primaryAction) {
                    Button("Mettre à jour les apps installées", systemImage: "arrow.down.app") {
                        showsUpdateAll = true
                    }
                    .help("Télécharger et installer toutes les versions plus récentes du serveur")
                    .disabled((store.outdatedInstalledApps.isEmpty && store.compilableInstalledApps.isEmpty) || store.isInstalling)
                }
                #endif
                ToolbarItem(placement: .primaryAction) {
                    Button("Baguette magique sur le Mac", systemImage: "wand.and.stars") {
                        Task { await store.runServerMaintenance() }
                    }
                    .help("Recompiler sur le Mac les apps dont le projet est plus récent, nettoyer les anciennes versions, mettre à jour les apps dans /Applications du Mac serveur, puis commiter et pousser les projets")
                    .disabled(!store.isConnected)
                }
                if #available(iOS 26, macOS 26, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                #if os(macOS)
                ToolbarItem(placement: .primaryAction) {
                    Button("Rafraîchir", systemImage: "arrow.clockwise") {
                        Task { await store.refresh() }
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(store.isLoading)
                }
                #endif
                ToolbarItem(placement: .primaryAction) {
                    Button("Ajouter un projet depuis le Mac", systemImage: "magnifyingglass") {
                        showsAddProject = true
                    }
                    .help("Scanner les projets Xcode du Mac et en compiler un nouveau")
                    .disabled(!store.isConnected)
                }
                ToolbarItem(placement: .primaryAction) {
                    Toggle("Mosaïque", systemImage: isMosaic ? "square.grid.2x2.fill" : "square.grid.2x2", isOn: $isMosaic)
                        .help("Afficher les apps en mosaïque")
                }
                ToolbarItem(placement: .primaryAction) {
                    Toggle("Mode sombre", systemImage: forcesDarkMode ? "moon.fill" : "moon", isOn: $forcesDarkMode)
                        .help("Forcer le mode sombre")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Réglages", systemImage: "gear") { showsSettings = true }
                }
            }
            .sheet(isPresented: $showsSettings) { ClientSettings(store: store) }
            .sheet(isPresented: $showsAddProject) { AddProjectSheet(store: store) }
            .sheet(item: $logJob) { BuildLogSheet(store: store, job: $0) }
            #if os(macOS)
            .confirmationDialog("Mettre à jour les apps installées ?", isPresented: $showsUpdateAll,
                                titleVisibility: .visible) {
                if !store.compilableInstalledApps.isEmpty {
                    Button("Compiler puis mettre à jour") {
                        Task { await store.compileThenUpdate() }
                    }
                }
                if !store.outdatedInstalledApps.isEmpty {
                    Button("Installer \(store.outdatedInstalledApps.count) release(s) disponible(s)") {
                        Task { await store.updateInstalledApps() }
                    }
                }
            } message: {
                Text(updateSummary)
            }
            // Seuls les boutons répondent : la fermeture de la feuille ne doit pas devancer le choix.
            .confirmationDialog("Forcer l’app à quitter ?", isPresented: Binding(
                get: { store.quitRequest != nil }, set: { _ in }
            ), titleVisibility: .visible, presenting: store.quitRequest) { request in
                Button("Forcer \(request.name) à quitter et installer", role: .destructive) {
                    store.answerQuitRequest(request.id, force: true)
                }
                Button("Plus tard", role: .cancel) {
                    store.answerQuitRequest(request.id, force: false)
                }
            } message: { request in
                Text("\(request.name) n’a pas quitté. La forcer fait perdre le travail non enregistré. Avec « Plus tard », rien n’est modifié.")
            }
            #endif
            .alert(gitRequest?.push == true ? "Stage, commit et push" : "Stage et commit", isPresented: Binding(
                get: { gitRequest != nil }, set: { if !$0 { gitRequest = nil } }
            ), presenting: gitRequest) { request in
                TextField("Message du commit", text: $commitMessage)
                Button(request.push ? "Commit et push" : "Commit") {
                    let message = commitMessage
                    gitRequest = nil
                    Task { await store.commit(request.app, message: message, push: request.push) }
                }
                Button("Annuler", role: .cancel) { gitRequest = nil }
            } message: { request in
                Text("Tous les fichiers modifiés ou nouveaux du projet « \(request.app.name) » seront ajoutés au commit sur le Mac serveur\(request.push ? ", puis poussés vers le dépôt distant" : ""). Si le Mac est occupé ou qu’un prompt rClaude tourne sur ce projet, la demande attend son tour et inclut les changements faits entre-temps.")
            }
            .confirmationDialog("Créer le dépôt GitHub ?", isPresented: Binding(
                get: { remoteRequest != nil }, set: { if !$0 { remoteRequest = nil } }
            ), titleVisibility: .visible, presenting: remoteRequest) { job in
                ForEach([("Créer un dépôt privé", "private"), ("Créer un dépôt public", "public")], id: \.1) { label, visibility in
                    Button(label) {
                        remoteRequest = nil
                        guard let app = store.latestApps.first(where: { $0.name == job.app && $0.platform == job.platform }) else {
                            store.errorMessage = "App introuvable : actualisez la liste."
                            return
                        }
                        store.dismiss(job)
                        Task { await store.commit(app, message: "Mise à jour", push: true, createRemote: visibility) }
                    }
                }
                Button("Annuler", role: .cancel) { remoteRequest = nil }
            } message: { job in
                Text("Le projet « \(job.app) » n’a pas de dépôt distant. Le Mac serveur peut en créer un sur GitHub (avec gh), y pousser le projet et l’enregistrer comme remote « origin ».")
            }
            .confirmationDialog("Commiter et pousser ?", isPresented: $showsPendingCommit, titleVisibility: .visible) {
                Button("Commiter et pousser") { Task { await store.commitPendingMaintenance() } }
            } message: {
                Text("Sur le Mac serveur, tous les fichiers modifiés ou nouveaux de \(store.pendingCommits.formatted()) seront commités puis poussés.")
            }
            .confirmationDialog("Supprimer cet IPA du serveur ?", isPresented: Binding(
                get: { appToDelete != nil }, set: { if !$0 { appToDelete = nil } }
            ), titleVisibility: .visible, presenting: appToDelete) { app in
                Button("Supprimer \(app.name) (\(app.build))", role: .destructive) {
                    appToDelete = nil
                    Task { await store.delete(app) }
                }
            } message: { app in
                Text("Le dossier « \(app.displayName) » et son contenu seront supprimés du Mac. Cette action est définitive.")
            }
            .alert("ServeIPA", isPresented: Binding(
                get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } }
            )) {
                Button("OK") { store.errorMessage = nil }
            } message: { Text(store.errorMessage ?? "") }
            // Mac : le suivi est lancé par l'app, indépendamment de la fenêtre (voir `ClientAppDelegate`).
            #if !os(macOS)
            .task(id: scenePhase) {
                if scenePhase == .active { await store.monitor() }
            }
            .onChange(of: scenePhase) {
                if scenePhase == .background, store.needsBackgroundCheck { JobRefresh.schedule() }
            }
            #endif
            .onOpenURL { store.handle($0) }
        }
    }
}

private struct AppRow: View {
    let app: RemoteApp
    /// Icône du build ; nil pour les builds précédents d'un groupe (affichés sans icône).
    let iconURL: URL?
    /// Build le plus récent de son app (ligne principale du groupe).
    let isLatest: Bool
    let olderCount: Int
    /// Dernière installation de cette app lancée depuis ce client.
    let lastInstall: InstallRecord?
    /// Build du projet Xcode, s'il est plus récent que celui du serveur (le serveur ne le publie que dans ce cas).
    var projectBuild: Int?
    /// rClaude exécute un prompt sur le projet de cette app.
    var isRunningPrompt = false
    /// Compilation ou téléchargement en cours pour cette ligne.
    let isWorking: Bool
    /// Une app ouvrable via le schéma d'URL de ce build est présente sur l'appareil (version inconnue).
    let isPresent: Bool
    let downloading: Bool
    let downloadDisabled: Bool
    /// Clignotement de confirmation après une demande d'ouverture.
    let isFlashing: Bool
    /// Client ou serveur pendant un prompt sur leur projet : installation impossible.
    let isUpdateBlocked: Bool
    /// Ce client pendant la mise à jour du serveur : installation à faire ensuite.
    let isWaitingForServer: Bool
    let install: () -> Void
    let download: () -> Void
    let open: () -> Void
    /// Mac : montre l'app installée dans le Finder.
    let reveal: () -> Void
    let rebuild: () -> Void
    let rebuildDisabled: Bool
    /// Stage et commit du projet, avec push si vrai.
    let commit: (Bool) -> Void
    let commitDisabled: Bool
    let delete: () -> Void
    /// Disposition en carte (mode mosaïque).
    var isTile = false

    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    /// La ligne de détails (date, taille, commit, push) est omise sur iPhone en portrait, faute de place.
    private var showsDetails: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom != .phone || verticalSizeClass == .compact
        #else
        true
        #endif
    }

    /// Compiler et Lancer encadrent le bouton d'installation sur Mac, et sur iPad quand la largeur le permet.
    private var showsAllButtons: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
        #else
        true
        #endif
    }

    /// iPhone en portrait : numéros en petits caractères sur une seule ligne, « Nouveau » réduit à une pastille.
    private var isCompact: Bool { !showsDetails }

    private var showsLaunch: Bool { isLatest && (Platform.isMac || isPresent) }

    /// La version installée est celle du serveur : coche verte.
    private var isInstalledRelease: Bool { lastInstall?.matches(app) == true }
    /// Le serveur a une version plus récente que celle installée.
    private var isNewer: Bool { isLatest && lastInstall?.isOlder(than: app) == true }

    /// Badge « Nouveau » : serveur plus récent que la version installée, ou projet à compiler plus récent que le
    /// serveur ou que la version installée.
    private var showsNewBadge: Bool {
        guard isLatest else { return false }
        if isNewer { return true }
        guard let projectBuild else { return false }
        if let server = Int(app.build), projectBuild > server { return true }
        guard let installed = lastInstall.flatMap({ Int($0.build) }) else { return false }
        return projectBuild > installed
    }

    var body: some View {
        Group {
            if isTile { tileContent } else { rowContent }
        }
        .padding(.vertical, 1)
        // Toucher la ligne : « Lancer » si l'app peut l'être ; sur iOS, sinon « Installer ». Les boutons gardent la priorité.
        .contentShape(.rect)
        .onTapGesture {
            guard isLatest else { return }
            if isPresent {
                open()
            } else if !Platform.isMac && !isUpdateBlocked && !isWaitingForServer {
                install()
            }
        }
        .accessibilityAddTraits(isLatest ? .isButton : [])
        .accessibilityHint(isLatest ? (isPresent ? "Lancer l’app" : (Platform.isMac ? "" : "Installer")) : "")
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(isFlashing ? 0.35 : 0))
                .padding(.horizontal, -6)
                .padding(.vertical, -3)
        )
    }

    private var rowContent: some View {
        HStack(spacing: 10) {
            if isLatest {
                AppIconView(url: iconURL)
                    .overlay(alignment: .topTrailing) {
                        if isCompact && showsNewBadge { newDot }
                    }
            } else {
                Color.clear.frame(width: AppIconView.size, height: 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                // Une seule ligne si tout tient (Mac, iPhone en paysage) ; sinon les badges passent sur leur
                // propre ligne ; en dernier recours (iPhone en portrait), le nom occupe seul toute la largeur
                // (sur deux lignes au besoin) et la version passe dessous avec les badges.
                titleLines
                if showsDetails {
                    detailsText
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(Platform.isMac ? 1 : 2)
                }
            }
            Spacer(minLength: 0)
            #if os(macOS)
            // Un seul rendu de verre pour les boutons de la ligne ; espacement nul : ils ne fusionnent pas.
            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 6) { actionButtons }
            }
            #else
            HStack(spacing: 8) { actionButtons }
            #endif
            optionsMenu
        }
    }

    private var optionsMenu: some View {
        Menu {
            // En tête du menu : le nom de l’app (plus parlant que son identifiant de bundle).
            Section(app.name) {
                if !Platform.isMac {
                    Button(downloading ? "Téléchargement…" : "Télécharger le fichier IPA",
                           systemImage: "arrow.down.doc", action: download)
                        .disabled(downloadDisabled)
                }
                // Sur iOS, l'ouverture par schéma d'URL n'est pas proposée ; sur Mac, ouvre l'app installée.
                if Platform.isMac && isPresent {
                    Button("Ouvrir l’app", systemImage: "arrow.up.forward.app", action: open)
                    Button("Afficher dans le Finder", systemImage: "folder", action: reveal)
                }
            }
            // Toujours proposé : permet de forcer une compilation quand le bouton de la ligne est grisé.
            Button("Forcer la recompilation", systemImage: "hammer", action: rebuild)
                .disabled(rebuildDisabled)
            // Le projet est commun à tous les builds : proposé sur la ligne principale seulement.
            if isLatest {
                Section("Git") {
                    Button("Stage et commit…", systemImage: "checkmark.circle") { commit(false) }
                    Button("Stage, commit et push…", systemImage: "arrow.up.circle") { commit(true) }
                }
                .disabled(commitDisabled)
                if let repository = app.repositoryLink {
                    Button(repository.host?.lowercased() == "github.com" ? "Ouvrir le dépôt GitHub" : "Ouvrir le dépôt Git",
                           systemImage: "safari") { openURL(repository) }
                }
            }
            Button("Supprimer du serveur", systemImage: "trash", role: .destructive, action: delete)
        } label: {
            Label("Options", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .imageScale(.large)
        }
        .buttonStyle(.borderless)
    }

    /// Mosaïque : une carte verticale par app (icône, nom, numéros, boutons). Les builds précédents n'y figurent pas.
    private var tileContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                AppIconView(url: iconURL)
                    .overlay(alignment: .topTrailing) { if showsNewBadge { newDot } }
                Spacer(minLength: 0)
                optionsMenu
            }
            Text(app.name)
                .font(.system(.headline, design: .rounded))
                .lineLimit(2)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { versionNumbers(font: .caption) }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                activityItems
            }
            Spacer(minLength: 0)
            #if os(macOS)
            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 6) { actionButtons }
            }
            #else
            HStack(spacing: 8) { actionButtons }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Compiler, Installer et Lancer.
    @ViewBuilder
    private var actionButtons: some View {
        if showsAllButtons {
            Button("Compiler sur le Mac serveur", systemImage: "hammer.fill", action: rebuild)
                .modifier(RowActionButton(tint: .orange))
                // Grisé tant que le projet n'est pas plus récent que la release (`projectBuild` absent).
                .disabled(rebuildDisabled || projectBuild == nil)
                .help(rebuildDisabled && (isRunningPrompt || isUpdateBlocked)
                      ? "Prompt rClaude en cours : compilation indisponible"
                      : projectBuild == nil ? "Pas de version plus récente du projet (recompilation possible par le menu …)"
                      : "Compiler sur le Mac serveur")
        }
        Button(Platform.isMac ? "Installer dans Applications" : "Installer",
               systemImage: "arrow.down", action: install)
            // Plein seulement quand il y a une version à installer.
            .modifier(RowActionButton(tint: .blue, isProminent: showsNewBadge))
            .disabled((Platform.isMac && downloadDisabled) || isUpdateBlocked || isWaitingForServer)
            .help(isUpdateBlocked ? ClientStore.selfUpdateBlockedMessage
                  : isWaitingForServer ? ClientStore.serverUpdatingMessage
                  : Platform.isMac ? "Télécharger et installer dans Applications" : "Installer")
        if showsAllButtons {
            // Mac : grisé si l'app n'est pas installée. iPad : affiché seulement si son schéma de lancement est
            // détecté (déclaré dans ce client et pris en charge par une app). Absent des builds précédents.
            Button("Lancer l’app", systemImage: "play.fill", action: open)
                .modifier(RowActionButton(tint: .green))
                .disabled(!isPresent)
                // Masqué sans libérer sa place, pour garder les boutons alignés d'une ligne à l'autre. Une simple
                // opacité nulle ne suffit pas toujours à effacer un effet de verre.
                .modifier(HiddenKeepingSpace(isHidden: !showsLaunch))
                .help(!Platform.isMac ? "Lancer l’app"
                      : isPresent ? "Lancer l’app installée dans Applications" : "App non installée dans Applications")
        }
    }

    /// Nom, numéros et badges. Mac : deux dispositions suffisent, la fenêtre ayant une largeur minimale.
    @ViewBuilder
    private var titleLines: some View {
        #if os(macOS)
        ViewThatFits(in: .horizontal) {
            singleLine
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) { nameItem }
                HStack(alignment: .firstTextBaseline, spacing: 6) { versionItems; badgeItems }
            }
        }
        #else
        if isCompact {
            compactLines
        } else {
            wideLines
        }
        #endif
    }

    #if os(iOS)
    /// iPhone en portrait : le nom, puis tous les numéros sur une ligne, resserrés encore si la largeur manque.
    private var compactLines: some View {
        VStack(alignment: .leading, spacing: 3) {
            if isLatest {
                Text(app.name)
                    .font(.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                compactVersions(font: .caption, spacing: 7)
                compactVersions(font: .caption2, spacing: 4)
            }
        }
    }

    private func compactVersions(font: Font, spacing: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
            versionNumbers(font: font)
            activityItems
        }
        .lineLimit(1)
    }

    /// iPhone en paysage et iPad : une seule ligne si tout tient ; sinon les badges passent dessous.
    private var wideLines: some View {
        ViewThatFits(in: .horizontal) {
            singleLine
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) { nameItem; versionItems }
                if hasBadges {
                    HStack(spacing: 6) { badgeItems }
                }
            }
            // En dernier recours (iPad étroit) : le nom occupe seul la largeur, les numéros passent dessous.
            VStack(alignment: .leading, spacing: 3) {
                if isLatest { Text(app.name).font(.headline).lineLimit(2) }
                HStack(alignment: .firstTextBaseline, spacing: 6) { versionItems; badgeItems }
            }
        }
    }
    #endif

    /// Équivalent compact du badge « Nouveau » : une pastille au coin de l'icône, qui ne prend aucune largeur.
    private var newDot: some View {
        Circle()
            .fill(.tint)
            .stroke(.background, lineWidth: 2)
            .frame(width: 11, height: 11)
            .offset(x: 4, y: -4)
            .accessibilityLabel("Version plus récente disponible")
    }

    private var singleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            nameItem
            versionItems
            badgeItems
        }
    }

    private var hasBadges: Bool { showsNewBadge }

    /// Version installée, connue pour la ligne principale seulement (sur iOS, d'après les installations faites d'ici).
    private var installed: InstallRecord? { isLatest ? lastInstall : nil }

    /// Nom de l'app, sur la ligne principale du groupe seulement.
    @ViewBuilder
    private var nameItem: some View {
        if isLatest { Text(app.name).font(.system(.headline, design: .rounded)).lineLimit(1) }
    }

    /// Petite icône animée tant que rClaude travaille sur ce projet.
    @ViewBuilder
    private var promptIndicator: some View {
        if isRunningPrompt {
            PulsingSparkles()
                .help("rClaude exécute un prompt sur ce projet")
                .accessibilityLabel("rClaude exécute un prompt sur ce projet")
        }
    }

    /// Les numéros côte à côte, dans l'ordre : installé, disponible sur le serveur, projet à compiler.
    /// La roue d'activité puis l'indicateur de prompt les suivent sur la même ligne, quelle que soit la largeur.
    private var versionItems: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) { versionNumbers(font: .subheadline) }
            activityItems
        }
        .layoutPriority(1)
    }

    @ViewBuilder
    private var activityItems: some View {
        if isWorking {
            ActivityBadge()
                .help("Compilation ou téléchargement en cours")
                .accessibilityLabel("Compilation ou téléchargement en cours")
        }
        promptIndicator
    }

    @ViewBuilder
    private func versionNumbers(font: Font) -> some View {
        if let installed {
            number(installed.build, font: font,
                   symbol: Platform.isMac ? "desktopcomputer" : "iphone", color: .secondary,
                   label: Platform.isMac ? "Version installée" : "Dernière version installée via ServeIPA")
        }
        HStack(spacing: 4) {
            // Les builds précédents d'un groupe n'ont que leur numéro, sans icône.
            number(app.build, font: font, symbol: isLatest ? "server.rack" : nil,
                   color: isNewer ? .accentColor : .secondary, label: "Version disponible sur le serveur")
            if isLatest && isInstalledRelease {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .accessibilityLabel("Version installée à jour")
            }
            // iOS : app détectée sur l'appareil sans qu'on connaisse sa version.
            if isPresent && installed == nil && !Platform.isMac {
                Image(systemName: "iphone")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("App présente sur cet appareil")
            }
        }
        if let projectBuild {
            number("\(projectBuild)", font: font, symbol: "hammer", color: .orange,
                   label: "Build du projet Xcode, à compiler sur le Mac serveur")
        }
    }

    private func number(_ text: String, font: Font, symbol: String?, color: Color, label: String) -> some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol).font(.caption2)
            }
            Text(text).font(font.monospacedDigit())
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .fixedSize()
        .help("\(label) : \(text)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) : \(text)")
    }

    @ViewBuilder
    private var badgeItems: some View {
        if showsNewBadge {
            Text("Nouveau")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(LinearGradient(colors: [.accentColor, .accentColor.opacity(0.7)],
                                           startPoint: .top, endPoint: .bottom), in: .capsule)
                .foregroundStyle(.white)
                .fixedSize()
                .accessibilityLabel("Version plus récente disponible")
        }
    }

    /// En tête de ligne : l'icône du serveur et le numéro de build qui y est disponible, avant sa date. Puis la taille,
    /// le dernier commit et le dernier push du projet, et le nom du dossier s’il diffère du nom de l’app.
    private var detailsText: Text {
        var head: [String] = []
        if let date = app.date { head.append(DisplayText.cached("date \(date)") { Self.shortDate(date) }) }
        head.append(DisplayText.cached("size \(app.size)") {
            ByteCountFormatter.string(fromByteCount: app.size, countStyle: .file)
        })
        var text = Text("\(Image(systemName: "server.rack")) (\(app.build)) \(head.joined(separator: " · "))")
        if isLatest {
            if let commit = app.lastCommit {
                text = Text("\(text) · \(gitEvent("commit", app.lastCommitBuild, commit))")
            }
            if let push = app.lastPush {
                text = Text("\(text) · \(gitEvent("push", app.lastPushBuild, push))")
            }
        }
        var tail: [String] = []
        if olderCount > 0 { tail.append(olderCount == 1 ? "1 ancien" : "\(olderCount) anciens") }
        // Nom du dossier d'export (souvent le scheme Xcode) : utile sur Mac seulement.
        if app.isMac, app.displayName != app.name { tail.append(app.displayName) }
        return tail.isEmpty ? text : Text("\(text) · \(tail.joined(separator: " · "))")
    }

    /// Numéro le plus avancé connu pour cette app : release, projet, commit ou push.
    private var mostRecentBuild: Int {
        [Int(app.build), app.projectBuild, app.lastCommitBuild, app.lastPushBuild].compactMap { $0 }.max() ?? 0
    }

    /// « commit (53) 22 nov 14:48 » : le numéro de build précède la date, quand il est connu. Une petite horloge
    /// orange le suit s'il est en retard sur le plus récent.
    private func gitEvent(_ name: String, _ build: Int?, _ seconds: Double) -> Text {
        let date = DisplayText.cached("time \(seconds)") { Self.shortDate(Date(timeIntervalSince1970: seconds)) }
        guard let build else { return Text("\(name) \(date)") }
        guard build < mostRecentBuild else { return Text("\(name) (\(String(build))) \(date)") }
        let mark = Text(Image(systemName: "clock.badge.exclamationmark")).foregroundStyle(.orange)
            .accessibilityLabel("En retard sur le build \(mostRecentBuild)")
        return Text("\(name) (\(String(build))) \(mark) \(date)")
    }

    private static let inputFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static func shortDate(_ text: String) -> String {
        guard let date = inputFormat.date(from: text) else { return text }
        return shortDate(date)
    }

    private static func shortDate(_ date: Date) -> String {
        AppDate.short(date)
    }
}

/// Textes de ligne coûteux à formater (dates, tailles), gardés d'un rendu à l'autre. Oubliés à chaque changement
/// d'heure : l'affichage d'une date dépend de l'année en cours et du fuseau.
private enum DisplayText {
    private static var texts: [String: String] = [:]
    private static var hour = 0

    static func cached(_ key: String, _ make: () -> String) -> String {
        let now = Int(Date().timeIntervalSince1970 / 3600)
        if now != hour || texts.count >= 2000 {
            texts.removeAll()
            hour = now
        }
        if let text = texts[key] { return text }
        let text = make()
        texts[key] = text
        return text
    }
}

/// Bouton d'action d'une ligne : rond, aux styles natifs du système. Verre neutre à symbole coloré ; verre teinté
/// plein pour l'action à faire ; symbole estompé si désactivé. Avant iOS 26, les styles bordés les remplacent.
/// Sur iPad, les boutons de ligne (compiler, installer, lancer) sont plus gros.
private enum RowActionMetrics {
    @MainActor static var isPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
}

private struct RowActionButton: ViewModifier {
    let tint: Color
    var isProminent = false
    @Environment(\.isEnabled) private var isEnabled

    private var isFilled: Bool { isProminent && isEnabled }

    func body(content: Content) -> some View {
        styled(content.labelStyle(RowActionLabelStyle(color: color)))
            .buttonBorderShape(.circle)
            .controlSize(Platform.isMac || RowActionMetrics.isPad ? .large : .regular)
    }

    private var color: AnyShapeStyle {
        if !isEnabled { return AnyShapeStyle(.tertiary) }
        return isFilled ? AnyShapeStyle(.white) : AnyShapeStyle(tint)
    }

    @ViewBuilder
    private func styled(_ content: some View) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            if isFilled {
                content.buttonStyle(.glassProminent).tint(tint)
            } else {
                content.buttonStyle(.glass)
            }
        } else if isFilled {
            content.buttonStyle(.borderedProminent).tint(tint)
        } else {
            // Dans une liste, un style explicite évite que toucher la ligne déclenche tous ses boutons.
            content.buttonStyle(.bordered).tint(.secondary)
        }
    }
}

/// Symbole seul dans un carré de taille fixe : les boutons restent ronds et identiques quel que soit le symbole.
/// Le titre reste lu par VoiceOver.
private struct RowActionLabelStyle: LabelStyle {
    let color: AnyShapeStyle

    private var side: CGFloat { Platform.isMac ? 14 : RowActionMetrics.isPad ? 28 : 20 }

    func makeBody(configuration: Configuration) -> some View {
        configuration.icon
            .font(.system(size: Platform.isMac ? 12 : RowActionMetrics.isPad ? 21 : 15, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: side, height: side)
            .accessibilityRepresentation { configuration.title }
    }
}

/// Petite roue d'activité alignée sur une ligne de texte. Seule, elle n'a pas de ligne de base : dans une rangée
/// alignée sur le texte, elle se pose dessus et paraît trop haute. Elle est donc centrée sur un texte invisible.
private struct ActivityBadge: View {
    var body: some View {
        Text(verbatim: "0")
            .font(.subheadline)
            .hidden()
            .frame(width: 16)
            .overlay { ProgressView().controlSize(.mini) }
    }
}

/// Étoiles orange qui signalent un prompt en cours.
private struct PulsingSparkles: View {
    private var symbol: some View {
        Image(systemName: "sparkles")
            .font(.subheadline)
            .foregroundStyle(.orange)
    }

    var body: some View {
        #if os(macOS)
        // `symbolEffect(.pulse)` redessine la fenêtre en continu sur Mac (plus d'un quart d'un cœur) : un
        // clignotement par paliers ne coûte presque rien.
        TimelineView(.periodic(from: .now, by: 0.8)) { context in
            symbol.opacity(Int(context.date.timeIntervalSinceReferenceDate / 0.8).isMultiple(of: 2) ? 1 : 0.35)
        }
        #else
        symbol.symbolEffect(.pulse)
        #endif
    }
}

/// Efface une vue en gardant sa place.
private struct HiddenKeepingSpace: ViewModifier {
    let isHidden: Bool

    func body(content: Content) -> some View {
        if isHidden { content.hidden() } else { content }
    }
}

/// Bouclier vert : le toucher affiche les informations de connexion au serveur.
private struct ConnectionShield: View {
    let store: ClientStore
    @State private var showsDetails = false

    var body: some View {
        Button { showsDetails = true } label: {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(.green)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(store.connectionMessage)
        .help(store.connectionMessage)
        .popover(isPresented: $showsDetails) {
            details
                .padding()
                .frame(minWidth: 300, idealWidth: 340)
                // iPhone : une petite bulle sous le bouclier plutôt qu'une feuille.
                .presentationCompactAdaptation(.popover)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(store.connectionMessage, systemImage: "checkmark.shield.fill")
                .font(.headline)
                .foregroundStyle(.green)
            Divider()
            row("Adresse", store.address)
            if let host = store.serverHostName { row("Mac", host) }
            row("Serveur", store.serverInfo?.summary ?? "Version non communiquée")
            row("Apps", "\(store.appGroups.count)")
            if let date = store.lastContact {
                row("Actualisé", date.formatted(date: .omitted, time: .standard))
            }
            Button("Actualiser", systemImage: "arrow.clockwise") {
                Task { await store.refresh() }
            }
            .disabled(store.isLoading)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Compilation sur le Mac : en file, en cours (annulable), réussie, annulée ou en échec.
private struct RebuildStatusRow: View {
    let job: RebuildJob
    let macName: String
    /// Renseigné quand le push a échoué faute de remote.
    var createRemote: (() -> Void)?
    let cancel: () -> Void
    let showLog: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            switch job.state {
            case "succeeded" where job.hasRemaining:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).font(.title3)
            case "succeeded":
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
            case "failed":
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.title3)
            case "cancelled":
                Image(systemName: "slash.circle").foregroundStyle(.secondary).font(.title3)
            case "queued":
                Image(systemName: "clock").foregroundStyle(.secondary).font(.title3)
            default:
                ProgressView()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title(on: macName))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let remaining = job.remainingText {
                    // Affiché en entier : c'est ce qui reste à faire.
                    Text(remaining)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(job.detail)
                    .font(.caption)
                    .foregroundStyle(job.state == "failed" ? Color.red : Color.secondary)
                    .lineLimit(job.isMaintenance && job.isFinished ? nil : Platform.isMac ? 2 : 4)
                    .help(job.detail)
            }
            Spacer(minLength: 0)
            // Une demande en file n'a pas encore de journal.
            if job.state != "queued" {
                button("Voir le journal", systemImage: "doc.text", action: showLog)
            }
            if let createRemote {
                button("Créer le dépôt GitHub…", systemImage: "plus.circle", action: createRemote)
            }
            if job.isFinished {
                button("Fermer", systemImage: "xmark.circle.fill", action: dismiss)
            } else if !job.isGit || job.state == "queued" {
                button(job.isGit ? "Annuler la demande" : "Annuler la compilation", systemImage: "stop.circle",
                       action: cancel)
            }
        }
        .animation(.smooth, value: job)
    }

    private func button(_ label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(label, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(label)
    }
}

/// Fin du journal de compilation conservé sur le Mac, actualisée tant que le job tourne.
private struct BuildLogSheet: View {
    let store: ClientStore
    let job: RebuildJob
    @State private var text = ""
    /// Dernières lignes affichées, découpées une fois à la réception.
    @State private var tail = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let error, text.isEmpty {
                    ContentUnavailableView("Journal indisponible", systemImage: "doc.questionmark",
                                           description: Text(error))
                } else if text.isEmpty {
                    ProgressView()
                } else {
                    ScrollView {
                        // Seules les dernières lignes sont affichées ; le partage transmet tout le texte reçu.
                        Text(tail)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .defaultScrollAnchor(.bottom)
                }
            }
            .navigationTitle("Journal · \(job.app)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: text).disabled(text.isEmpty)
                }
            }
            .task {
                repeat {
                    await load()
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                } while store.job(job.id)?.isFinished == false
                await load()
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 440)
        #endif
    }

    private func load() async {
        do {
            let received = try await store.buildLog(job.id)
            if received != text {
                text = received
                tail = received.split(separator: "\n", omittingEmptySubsequences: false).suffix(400)
                    .joined(separator: "\n")
            }
            error = nil
        } catch ClientError.http(404) {
            error = "Aucun journal pour ce travail sur le Mac."
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Icône d'app chargée depuis le serveur, gardée en mémoire pour la session.
private struct AppIconView: View {
    let url: URL?
    @State private var image: PlatformImage?

    private static let cache = NSCache<NSURL, PlatformImage>()
    /// Côté de l'icône ; les lignes des builds précédents s'alignent dessus.
    static let size: CGFloat = 46

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.size * 0.225, style: .continuous)
        Group {
            if let image {
                Image(platformImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "app.dashed")
                    .resizable().scaledToFit()
                    .padding(10)
                    .foregroundStyle(.tertiary)
                    .background(.quaternary.opacity(0.5))
            }
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(shape)
        // Liseré fin et ombre douce : l'icône se détache du fond, en clair comme en sombre.
        .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
        .accessibilityHidden(true)
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { image = nil; return }
        if let cached = Self.cache.object(forKey: url as NSURL) { image = cached; return }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.scheme == "https",
              let loaded = PlatformImage(data: data) else { return }
        Self.cache.setObject(loaded, forKey: url as NSURL)
        image = loaded
    }
}

/// Interrupteur d'une famille de notifications.
private struct NotificationToggle: View {
    let kind: NotificationKind
    @AppStorage private var isOn: Bool

    init(kind: NotificationKind) {
        self.kind = kind
        _isOn = AppStorage(wrappedValue: kind.enabledByDefault, kind.key)
    }

    var body: some View {
        Toggle(kind.title, isOn: $isOn)
    }
}

private struct ClientSettings: View {
    @Bindable var store: ClientStore
    @State private var address = ""
    @State private var isSaving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Serveur") {
                    TextField("https://serveur.ts.net", text: $address)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .accessibilityLabel("Adresse HTTPS du serveur")
                    Text("Connectez cet appareil au même réseau Tailscale que le Mac. Le diagnostic vérifie l’accès réel au serveur.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Installation") {
                    Toggle("Ouvrir automatiquement si détectable", isOn: $store.autoOpen)
                    Text("Fonctionne au premier plan pour une nouvelle app dont le schéma d’URL est déclaré dans ce client. Une app déjà présente ou sans schéma détectable doit être ouverte manuellement. La version installée n’est pas vérifiable.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Notifications") {
                    ForEach(NotificationKind.available, id: \.self) { kind in
                        NotificationToggle(kind: kind)
                    }
                    Text(Platform.isMac
                         ? "Envoyées tant que la fenêtre de ServeIPAClient est ouverte. Autorisez-les aussi dans les Réglages Système."
                         : "En arrière-plan, iOS choisit le moment des vérifications : une notification peut arriver tard. Autorisez-les aussi dans l’app Réglages.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("À propos") {
                    LabeledContent("Client", value: AppBuildInfo.current.summary)
                    LabeledContent("Serveur", value: store.serverInfo?.summary ?? "Non communiqué")
                    if let detail = store.serverUpdateMessage {
                        Text("Mise à jour disponible. \(detail)").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Mettre à jour le serveur", systemImage: "arrow.triangle.2.circlepath") {
                        Task {
                            await store.updateServer()
                            // Le suivi (ou l'erreur) s'affiche dans la fenêtre principale.
                            dismiss()
                        }
                    }
                    .disabled(!store.isConnected || store.isUpdatingServer || store.isSelfUpdateBlocked)
                    if store.isSelfUpdateBlocked {
                        Text(ClientStore.selfUpdateBlockedMessage).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Réglages")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        isSaving = true
                        Task {
                            if await store.saveAddress(address) { dismiss() }
                            isSaving = false
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .onAppear { address = store.address }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 620)
        #endif
    }
}

/// Feuille « Ajouter un projet » : le Mac scanne son dossier de projets Xcode, on choisit l'app à compiler.
private struct AddProjectSheet: View {
    @Bindable var store: ClientStore
    @Environment(\.dismiss) private var dismiss
    @State private var starting: Set<String> = []
    @State private var addError: String?
    /// Mot clé : seuls les projets qui le contiennent sont listés.
    @State private var filter = ""

    /// Projets dont le nom, le scheme, l'identifiant ou le dossier contient le mot clé (casse et accents ignorés).
    private func filtered(_ projects: [RemoteProject]) -> [RemoteProject] {
        let word = filter.trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else { return projects }
        return projects.filter { project in
            [project.name, project.scheme, project.bundleIdentifier, project.folder]
                .contains { $0?.localizedStandardContains(word) == true }
        }
    }

    private var addable: [RemoteProject] {
        store.remoteProjects.filter { $0.problem == nil && $0.platforms.contains { !$0.served } }
    }
    private var served: [RemoteProject] {
        store.remoteProjects.filter { $0.problem == nil && !$0.platforms.isEmpty && !$0.platforms.contains { !$0.served } }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.isScanningRemote {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Le Mac scanne ses projets Xcode…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = store.remoteScanError {
                    ContentUnavailableView("Scan impossible", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if addable.isEmpty && served.isEmpty {
                    ContentUnavailableView("Aucun projet", systemImage: "magnifyingglass",
                                           description: Text("Le Mac n’a trouvé aucun projet Xcode compilable."))
                } else {
                    List {
                        if let addError {
                            Label(addError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        }
                        if !filtered(addable).isEmpty {
                            Section("À ajouter") { ForEach(filtered(addable)) { row($0) } }
                        }
                        if !filtered(served).isEmpty {
                            Section("Déjà servies") { ForEach(filtered(served)) { row($0) } }
                        }
                        if filtered(addable).isEmpty && filtered(served).isEmpty {
                            Text("Aucun projet ne contient « \(filter) ».").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                TextField("Filtrer les projets", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.bar)
            }
            .navigationTitle("Ajouter un projet")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Scanner", systemImage: "arrow.clockwise") {
                        Task { await store.scanRemoteProjects() }
                    }
                    .disabled(store.isScanningRemote)
                }
            }
            .task { if store.remoteProjects.isEmpty { await store.scanRemoteProjects() } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }

    private func row(_ project: RemoteProject) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(project.name).font(.headline)
            Text([project.bundleIdentifier, project.folder].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            HStack {
                ForEach(project.platforms, id: \.name) { platform in
                    if platform.served {
                        Label(platform.name, systemImage: "checkmark.seal").font(.caption).foregroundStyle(.secondary)
                    } else {
                        control(project, platform.name)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// Bouton d'ajout, ou état de la demande déjà faite.
    @ViewBuilder
    private func control(_ project: RemoteProject, _ platform: String) -> some View {
        let key = store.projectKey(project, platform: platform)
        let job = store.requestedProjects[key].flatMap { store.job($0) }
        switch job?.state {
        case "queued":
            Label("\(platform) en file", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
        case "running":
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("\(platform) en compilation").font(.caption)
            }
        case "succeeded":
            Label("\(platform) ajoutée", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
        default:
            Button(job?.state == "failed" ? "Réessayer \(platform)" : "Ajouter \(platform)", systemImage: "plus") {
                start(project, platform)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(starting.contains(key) || store.isCompilationBlocked(project))
            .help(store.isCompilationBlocked(project) ? ClientStore.compilationBlockedMessage(project.name) : "")
        }
    }

    private func start(_ project: RemoteProject, _ platform: String) {
        let key = store.projectKey(project, platform: platform)
        starting.insert(key)
        Task {
            addError = await store.addRemoteProject(project, platform: platform)
            starting.remove(key)
        }
    }
}

private extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

#if os(macOS)
/// Carte d'état de l'installation, au-dessus de la liste des apps : étape en cours, succès ou échec.
private struct StatusCard: View {
    enum State { case working, success, failure }

    let state: State
    let title: String
    let detail: String
    let badge: String?
    let dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            switch state {
            case .working:
                ProgressView().controlSize(.small)
            case .success:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
            case .failure:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.title3)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(state == .failure ? Color.red : Color.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            if let badge {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.15), in: .capsule)
                    .foregroundStyle(.tint)
            }
            if let dismiss {
                Button("Fermer", systemImage: "xmark.circle.fill", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.separator)
        }
        .animation(.smooth, value: detail)
    }
}
#endif
