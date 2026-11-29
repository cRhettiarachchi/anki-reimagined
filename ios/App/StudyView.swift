import SwiftUI

private let ink = Color(red: 0.067, green: 0.082, blue: 0.082)
private let panel = Color(red: 0.105, green: 0.128, blue: 0.119)
private let paper = Color(red: 0.995, green: 0.976, blue: 0.937)
private let accent = Color(red: 0.97, green: 0.64, blue: 0.49)

@main
struct AnkiReimaginedApp: App {
    @State private var library = Library()
    var body: some Scene {
        WindowGroup {
            StudyView(library: library)
                .preferredColorScheme(.dark)
                .tint(accent)
                .task { library.start() }
        }
    }
}

struct StudyView: View {
    @Bindable var library: Library
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let group = library.group {
                        review(group)
                    } else if let groups = library.groups {
                        ForEach(StudyGroup.allCases) { group in
                            Button { library.study(group) } label: {
                                LabelRow(name: group.name, symbol: group.symbol, count: groups[group].count)
                            }
                        }
                    } else if library.account != nil {
                        if library.decks.isEmpty {
                            ContentUnavailableView("No decks yet", systemImage: "rectangle.stack",
                                                   description: Text("Sync to download your Anki collection."))
                        }
                        ForEach(library.decks) { row in
                            Button { library.open(row.id) } label: {
                                LabelRow(name: row.deck.name, symbol: row.depth == 0 ? "rectangle.stack" : "rectangle",
                                         count: row.deck.unmarked)
                            }
                            .padding(.leading, CGFloat(min(row.depth, 4)) * 12)
                            .accessibilityLabel("\(row.deck.name), \(row.deck.unmarked) unmarked")
                        }
                    } else if !library.busy {
                        ContentUnavailableView {
                            Label("Your Anki decks", systemImage: "rectangle.stack")
                        } description: {
                            Text("Sign in to AnkiWeb to bring your cards here.")
                        } actions: {
                            Button("Sign in to AnkiWeb") { library.syncSheet = true }.buttonStyle(.borderedProminent)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding()
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .disabled(library.busy)
            }
            .background(ink.ignoresSafeArea())
            .navigationTitle(library.group?.name ?? library.groups?.name ?? "Your decks")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if library.deck != nil {
                        Button { library.back() } label: {
                            Label(library.group == nil ? "Decks" : "Groups", systemImage: "chevron.left")
                        }.disabled(library.busy)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if library.canUndo {
                        Button { library.undo() } label: { Label("Undo mark", systemImage: "arrow.uturn.backward") }
                            .disabled(library.busy)
                    }
                    if library.busy {
                        ProgressView().accessibilityLabel("Working")
                    } else if library.deck == nil {
                        Button { library.syncSheet = true } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                    }
                }
            }
        }
        .sheet(isPresented: $library.syncSheet) { SyncView(library: library) }
        .alert("Anki Reimagined", isPresented: Binding(
            get: { library.problem != nil && !library.syncSheet },
            set: { if !$0 { library.problem = nil } }
        )) { Button("OK") {} } message: { Text(library.problem ?? "") }
    }

    @ViewBuilder private func review(_ group: StudyGroup) -> some View {
        if let face = library.face, !library.cards.isEmpty {
            HStack {
                Text(library.groups?.name ?? "").lineLimit(2)
                Spacer()
                Text("\(library.index + 1) of \(library.cards.count)").monospacedDigit()
            }.font(.subheadline).foregroundStyle(.secondary)
            let side = library.answer ? face.back : face.front
            Group {
                if let html = side.rubyHTML, !side.text.isEmpty {
                    RubyCardView(html: html)
                        .id(html)
                } else {
                    Text(side.text.isEmpty ? "No text on this side." : side.text)
                        .font(.title2)
                        .foregroundStyle(ink)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .accessibilityLabel("\(library.answer ? "Answer" : "Question"). \(side.text)")
                }
            }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: 210)
                .background(paper, in: RoundedRectangle(cornerRadius: 18))
            ViewThatFits(in: .horizontal) {
                HStack { previous; Spacer(); flip; Spacer(); next }
                VStack { flip; HStack { previous; Spacer(); next } }
            }
            Divider()
            Text("Move to").font(.subheadline).foregroundStyle(.secondary)
            ForEach(StudyGroup.allCases.filter { $0 != group }) { target in
                Button { library.mark(target) } label: {
                    LabelRow(name: target.name, symbol: target.symbol)
                }
                .accessibilityLabel("Move to \(target.name)")
            }
        } else if !library.busy && !library.cards.isEmpty {
            ContentUnavailableView("Card unavailable", systemImage: "rectangle")
            HStack { previous; Spacer(); next }
        } else if !library.busy {
            ContentUnavailableView("No \(group.name.lowercased()) cards", systemImage: group.symbol,
                                   description: Text("Choose another group to keep studying."))
            Button("Back to groups") { library.back() }.buttonStyle(.bordered)
        }
    }

    private var previous: some View {
        Button { library.move(-1) } label: { Label("Previous", systemImage: "chevron.left").labelStyle(.iconOnly) }
            .frame(minWidth: 44, minHeight: 44).disabled(library.index == 0)
    }
    private var next: some View {
        Button { library.move(1) } label: { Label("Next", systemImage: "chevron.right").labelStyle(.iconOnly) }
            .frame(minWidth: 44, minHeight: 44).disabled(library.index + 1 >= library.cards.count)
    }
    private var flip: some View {
        Button(library.answer ? "Show question" : "Show answer") { library.answer.toggle() }
            .buttonStyle(.borderedProminent).controlSize(.large).foregroundStyle(ink)
    }
}

private struct LabelRow: View {
    let name, symbol: String
    var count: Int? = nil
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundStyle(accent).frame(width: 24)
            Text(name).font(.headline).multilineTextAlignment(.leading)
            Spacer()
            if let count { Text("\(count)").monospacedDigit().foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .padding().background(panel, in: RoundedRectangle(cornerRadius: 12)).contentShape(Rectangle())
    }
}

private struct SyncView: View {
    @Bindable var library: Library
    @State private var username = ""
    @State private var password = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if library.account == nil || library.needsLogin {
                    Section("AnkiWeb account") {
                        TextField("Email", text: $username).textContentType(.username)
                            .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(.password)
                        Button("Sign in and sync") {
                            library.signIn(name: username, password: password)
                            password = ""
                        }.disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                    }
                } else if let account = library.account {
                    Section {
                        Text(account.name)
                        Button("Sync collection") { library.sync() }
                        Button("Sign out") { library.signOut() }
                    } footer: {
                        Text("Sync sends card marks and downloads collection changes. You can study offline between syncs.")
                    }
                }
                if library.busy { ProgressView("Working…") }
                if let message = library.syncMessage { Text(message) }
                if let problem = library.problem { Text(problem).foregroundStyle(accent) }
            }
            .disabled(library.busy)
            .navigationTitle("AnkiWeb sync")
            .toolbar { Button("Done") { library.problem = nil; dismiss() }.disabled(library.busy) }
            .onAppear { username = library.account?.name ?? "" }
            .interactiveDismissDisabled(library.busy)
            .confirmationDialog("Choose the collection to keep", isPresented: Binding(
                get: { library.direction != nil },
                set: { if !$0 { library.direction = nil } }
            ), titleVisibility: .visible) {
                if library.direction != .upload {
                    Button("Download from AnkiWeb") { library.fullSync(upload: false) }
                }
                if library.direction != .download {
                    Button("Replace AnkiWeb with this device", role: .destructive) { library.fullSync(upload: true) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A full sync replaces one collection. Download keeps the AnkiWeb copy and backs up this device first. Upload replaces the collection on AnkiWeb.")
            }
        }
    }
}
