import Foundation

/// What changed in the database, coarsely (Plan P Task 5, POL-1; spec §5.5). Each mapped table's triggers bump one topic's
/// counter (`changeTopic.seq`) in the same transaction as the write, so a topic moves for a write made by any process: the
/// engine, the CLI, an agent's `brahma mcp`, the app. A reader reloads what depends on the topics that moved. The raw values
/// are the database's `changeTopic.topic` keys: never rename one (add a case instead).
public enum Topic: String, CaseIterable, Codable, Sendable {
    case companies, agents, turns, messages, work, inbox, preview, releases, resources, handbook, memory, usage, engine, events
}

/// The change counters as of one read (Plan P Task 6, POL-2): the database's epoch, which changes when the database is
/// replaced (a restore) and then makes every reader reload everything, and one sequence number per topic. It carries topic
/// ids and counters only, never data (DB decision 3): what `ServiceEvent.changed` pushes and what `Store.changeSeqs()` reads.
///
/// On the wire the counters are an object keyed by the topic's raw value; a key this build does not know (a newer service's
/// topic) is dropped when read, so either side may add a topic without breaking the other.
public struct ChangedEvent: Codable, Equatable, Sendable {
    public var epoch: String
    public var seqs: [Topic: Int64]

    public init(epoch: String, seqs: [Topic: Int64]) {
        self.epoch = epoch
        self.seqs = seqs
    }

    /// The topics whose counter differs from `previous`'s (every topic when there is no previous reading or the epoch
    /// changed: the database was replaced, so nothing read before it can be trusted).
    public func moved(since previous: ChangedEvent?) -> Set<Topic> {
        guard let previous, previous.epoch == epoch else { return Set(Topic.allCases) }
        return Set(Topic.allCases.filter { seqs[$0] != previous.seqs[$0] })
    }

    /// Whether the database was replaced since `previous` (a restore), or there is no previous reading.
    public func epochChanged(since previous: ChangedEvent?) -> Bool { previous?.epoch != epoch }

    private enum CodingKeys: String, CodingKey { case epoch, seqs }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try c.decode(String.self, forKey: .epoch)
        let raw = try c.decode([String: Int64].self, forKey: .seqs)
        var seqs: [Topic: Int64] = [:]
        for (key, value) in raw { if let topic = Topic(rawValue: key) { seqs[topic] = value } }
        self.seqs = seqs
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(epoch, forKey: .epoch)
        try c.encode(Dictionary(uniqueKeysWithValues: seqs.map { ($0.key.rawValue, $0.value) }), forKey: .seqs)
    }
}
