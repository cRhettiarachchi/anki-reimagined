import Foundation
import Observation

@MainActor @Observable
final class Library {
    private let worker = CollectionWorker()
    private var started = false
    private var mediaUSN = 0
    private(set) var mediaDirectory: URL?
    private struct Move { let deck: Int64; let group: StudyGroup; let card: Int64 }
    private var moves: [Move] = []
    private(set) var account: Account?
    private(set) var decks: [DeckRow] = []
    private(set) var deck: Int64?
    private(set) var groups: Groups?
    private(set) var group: StudyGroup?
    private(set) var index = 0
    private(set) var face: Face?
    var answer = false
    var busy = false
    var problem: String?
    var syncSheet = false
    var needsLogin = false
    var direction: SyncReply.Change?
    var syncMessage: String?
    var canUndo: Bool { !moves.isEmpty }
    var cards: [Int64] { if let groups, let group { groups[group] } else { [] } }

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do { try await work() }
            catch {
                problem = error.localizedDescription
                if (error as? StudyError)?.authentication == true { needsLogin = true; syncSheet = true }
            }
        }
    }

    func start() {
        guard !started else { return }
        started = true
        run {
            if let saved = try AccountStore.load() {
                try await self.worker.open(name: saved.name)
                self.account = saved
                try await self.reloadDecks()
            }
        }
    }

    func signIn(name: String, password: String) {
        run {
            let saved = try await self.worker.login(name: name.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
            try await self.worker.open(name: saved.name)
            try AccountStore.save(saved)
            self.account = saved
            self.needsLogin = false
            self.moves.removeAll()
            self.toDecks()
            try await self.reloadDecks()
            try await self.synchronize()
        }
    }

    func signOut() {
        run {
            try AccountStore.remove()
            try await self.worker.close()
            self.mediaDirectory = nil
            self.account = nil
            self.needsLogin = false
            self.moves.removeAll()
            self.decks = []
            self.toDecks()
            self.syncMessage = nil
        }
    }

    func sync() { run { try await self.synchronize() } }

    private func synchronize() async throws {
        guard var saved = account else { return }
        syncMessage = nil
        let reply = try await worker.sync(saved)
        if let url = reply.endpoint {
            saved.endpoint = url
            try AccountStore.save(saved)
            account = saved
        }
        // Collection sync can clear the backend undo queue.
        moves.removeAll()
        mediaUSN = reply.mediaUSN
        toDecks()
        try await reloadDecks()
        switch reply.required {
        case .none, .normal:
            try await finishMediaSync(message: reply.message)
        default:
            direction = reply.required
        }
    }

    func fullSync(upload: Bool) {
        guard let account else { return }
        direction = nil
        run {
            try await self.worker.fullSync(account, upload: upload, mediaUSN: self.mediaUSN)
            self.moves.removeAll()
            self.toDecks()
            try await self.reloadDecks()
            try await self.finishMediaSync(message: "")
        }
    }

    private func finishMediaSync(message: String) async throws {
        syncMessage = "Syncing media…"
        while true {
            let status = try await worker.mediaStatus()
            guard status.active else { break }
            if let progress = status.progress, !progress.isEmpty { syncMessage = progress }
            try await Task.sleep(for: .milliseconds(350))
        }
        syncMessage = [message, "Cards and media synced."].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func comparison(_ field: TypedField, typed: String) async throws -> String {
        try await worker.comparison(field, typed: typed)
    }

    private func reloadDecks() async throws {
        mediaDirectory = await worker.mediaDirectory
        decks = try await worker.decks().flatMap { $0.rows() }
    }
    func toDecks() { deck = nil; groups = nil; group = nil; face = nil; answer = false }
    func open(_ id: Int64) {
        run {
            let groups = try await self.worker.groups(id)
            self.deck = id
            self.groups = groups
            self.group = nil
            self.face = nil
        }
    }

    private func show(_ position: Int) async throws {
        index = position
        answer = false
        face = nil
        if cards.indices.contains(position) { face = try await worker.card(cards[position]) }
    }

    func study(_ choice: StudyGroup) {
        run {
            self.group = choice
            self.face = nil
            try await self.show(0)
        }
    }

    func back() {
        if group != nil { group = nil; face = nil; answer = false }
        else { toDecks() }
    }

    func move(_ offset: Int) {
        let next = index + offset
        guard cards.indices.contains(next) else { return }
        run { try await self.show(next) }
    }

    func mark(_ target: StudyGroup) {
        guard let deck, let group, cards.indices.contains(index) else { return }
        let id = cards[index]
        run {
            let changed = try await self.worker.mark(deck: deck, id: id, from: group, to: target)
            if changed { self.moves.append(Move(deck: deck, group: group, card: id)) }
            self.face = nil
            self.groups = try await self.worker.groups(deck)
            try await self.show(min(self.index, max(0, self.cards.count - 1)))
            try await self.reloadDecks()
        }
    }

    func undo() {
        guard let move = moves.last else { return }
        run {
            try await self.worker.undo()
            self.moves.removeLast()
            self.face = nil
            self.groups = try await self.worker.groups(move.deck)
            self.deck = move.deck
            self.group = move.group
            try await self.show(self.cards.firstIndex(of: move.card) ?? 0)
            try await self.reloadDecks()
        }
    }
}
