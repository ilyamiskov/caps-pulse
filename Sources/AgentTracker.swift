import Foundation

/// Follows one agent over time and remembers what the light should say about it.
@MainActor
final class AgentTracker {
    let agent: Agent
    private let watcher: AgentWatcher
    private let queue: DispatchQueue

    private(set) var working = false
    private(set) var asking = false
    private var ignoring = false         // you stopped the blinking for this request
    private var stopped: Date?           // when the Stop button went away
    private(set) var finished = false    // done, and you have not seen it yet

    private var checking = false
    private var lastCheck = Date.distantPast
    private var searchCost = 0.0
    private var generation = 0           // so a late answer can't undo a reset

    var thinking: Bool { working || stopped != nil }

    init(_ agent: Agent) {
        self.agent = agent
        watcher = AgentWatcher(agent)
        queue = DispatchQueue(label: "caps-pulse.\(agent.name)", qos: .utility)
    }

    /// Forgets everything and looks again right away.
    func reset() {
        generation += 1
        working = false
        asking = false
        ignoring = false
        stopped = nil
        finished = false
        checking = false
        lastCheck = .distantPast
        let watcher = self.watcher
        queue.async { watcher.release() }
    }

    /// For quitting: waits until the app is back to normal.
    func shutDown() {
        let watcher = self.watcher
        queue.sync { watcher.release() }
    }

    func markSeen() {
        finished = false
        guard asking else { return }
        asking = false
        working = false
        ignoring = true
    }

    func check(inFront: Bool, changed: @escaping @MainActor () -> Void) {
        guard !checking, Date().timeIntervalSince(lastCheck) >= interval(inFront) else { return }
        lastCheck = Date()
        checking = true
        let watcher = self.watcher, generation = self.generation
        queue.async {
            let state = watcher.state()
            let cost = watcher.searchCost
            DispatchQueue.main.async {
                guard generation == self.generation else { return }
                self.checking = false
                self.searchCost = cost
                self.update(state, inFront: inFront)
                changed()
            }
        }
    }

    /// Searching makes the agent's app do some work, so it gets at least ten
    /// times as long to rest as the last search took. Watching a known Stop
    /// button needs no search and costs next to nothing.
    private func interval(_ inFront: Bool) -> Double {
        thinking || inFront ? min(max(0.08, searchCost * 10), 0.75) : 0.75
    }

    private func update(_ state: AgentState, inFront: Bool) {
        if state != .asking { ignoring = false }
        if ignoring { return }
        asking = state == .asking
        if state != .idle {
            working = true
            stopped = nil
            finished = false
        } else if working {
            working = false
            stopped = Date()
        }
        // The button may vanish for a moment between steps, so the flicker carries
        // on briefly before the light says it is done.
        if let date = stopped, Date().timeIntervalSince(date) > 0.5 {
            stopped = nil
            finished = true
        }
        // Finished work counts as seen whenever its window is in front, so the
        // light never calls you over to something you are already looking at.
        if inFront || agent.running.isEmpty {
            stopped = nil
            finished = false
        }
    }
}
