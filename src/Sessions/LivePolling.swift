import Foundation

/// Scans run independently. Only the delivery queue touches scheduling state,
/// joins immutable results, and forwards changes to the monitor.
final class LivePolling {
    typealias Receive = (MultiAgentSnapshot, ProjectLinks, Set<String>) -> Void

    private final class Worker {
        let adapter: AgentAdapter
        let queue: DispatchQueue
        var running = false
        var requested = false
        var superseded = false

        init(_ adapter: AgentAdapter) {
            self.adapter = adapter
            queue = DispatchQueue(label: "Kajo.Scan." + adapter.provider.rawValue, qos: .utility)
        }
    }

    private let delivery: DispatchQueue
    private let receive: Receive
    private let workers: [AgentProvider: Worker]
    private var samples: SessionSamples
    private var excluded = Set<String>()
    private let projects: ProjectIndexes?
    private var reading = Set<ProjectManager>()
    private var readingLegacy = false
    private var links = ProjectLinks()

    init(adapters: [AgentAdapter], delivery: DispatchQueue, projects: ProjectIndexes? = nil,
         receive: @escaping Receive) {
        self.delivery = delivery
        self.receive = receive
        self.projects = projects
        workers = Dictionary(uniqueKeysWithValues: adapters.map { ($0.provider, Worker($0)) })
        samples = SessionSamples(providers: adapters.map(\.provider))
    }

    func poll(only: Set<AgentProvider>? = nil) {
        delivery.async { [weak self] in
            guard let self else { return }
            for (provider, worker) in self.workers where only?.contains(provider) ?? true {
                self.schedule(worker)
            }
            if only == nil { self.refreshManagers() }
        }
    }

    // A scan started before a new turn must not commit after that turn's
    // event. Schedule one catch-up, regardless of the number of overlapping ticks.
    func received(_ events: [HookPulse], at now: Date) {
        dispatchPrecondition(condition: .onQueue(delivery))
        for provider in Set(events.compactMap(\.provider)) {
            guard let worker = workers[provider] else { continue }
            if let grok = worker.adapter as? GrokAdapter {
                worker.queue.async { grok.receive(events, now: now) }
            }
            if worker.running && events.contains(where: { $0.provider == provider && $0.content?.starts == true }) {
                worker.superseded = true
                worker.requested = true
            }
        }
    }

    func updateCodex(_ update: @escaping (CodexAdapter) -> Void) {
        guard let worker = workers[.codex], let codex = worker.adapter as? CodexAdapter else { return }
        worker.queue.async { update(codex) }
    }

    private func schedule(_ worker: Worker) {
        if worker.running { worker.requested = true; return }
        worker.running = true
        let provider = worker.adapter.provider
        let scope = provider == .codex ? links.codexManagers : [:]
        let delivery = self.delivery
        worker.queue.async { [weak self] in
            guard self != nil else { return }
            let codex = worker.adapter as? CodexAdapter
            codex?.projectManagers = scope
            let sample = ProviderSample(worker.adapter, now: Date())
            let hidden = codex?.excludedIDs ?? []
            if let codex {
                let view = MultiAgentSnapshot(sessions: sample.sessions, statuses: [sample.status])
                codex.watchAnswers(in: view, on: worker.queue) { [weak self] in self?.poll(only: [.codex]) }
            }
            delivery.async { [weak self] in
                guard let self else { return }
                worker.running = false
                if !worker.superseded {
                    self.samples.latest[provider] = sample
                    if provider == .codex { self.excluded = hidden }
                    self.publish([provider])
                    if provider == .codex { self.refreshLegacyProjects(sample) }
                }
                worker.superseded = false
                if worker.requested {
                    worker.requested = false
                    self.schedule(worker)
                }
            }
        }
    }

    private func publish(_ sampled: Set<AgentProvider>) {
        receive(samples.snapshot(sampled: sampled), links.excludingCodex(excluded), excluded)
    }

    // Project membership is a separate enrichment. A slow manager cannot
    // delay an Agent, another manager or the first visible session.
    private func refreshManagers() {
        guard let projects else { return }
        let delivery = self.delivery
        for source in projects.sources where reading.insert(source.manager).inserted {
            DispatchQueue.global(qos: .utility).async {
                let bindings = source.read()
                delivery.async { [weak self] in
                    guard let self else { return }
                    self.reading.remove(source.manager)
                    if self.links.managed.filter({ $0.manager == source.manager }) == bindings { return }
                    let before = self.links.codexManagers
                    self.links.managed.removeAll { $0.manager == source.manager }
                    self.links.managed += bindings
                    self.links.managed.sort { $0.manager.rawValue < $1.manager.rawValue }
                    self.publish([])
                    if before != self.links.codexManagers, let worker = self.workers[.codex] {
                        if worker.running { worker.superseded = true }
                        self.schedule(worker)
                    }
                }
            }
        }
    }

    private func refreshLegacyProjects(_ sample: ProviderSample) {
        guard let projects, !readingLegacy, sample.sessions.contains(where: { $0.registeredProject == nil })
        else { return }
        readingLegacy = true
        let delivery = self.delivery
        DispatchQueue.global(qos: .utility).async {
            let codex = projects.legacyProjects()
            delivery.async { [weak self] in
                guard let self else { return }
                self.readingLegacy = false
                if self.links.codex != codex {
                    self.links.codex = codex
                    self.publish([])
                }
            }
        }
    }
}
