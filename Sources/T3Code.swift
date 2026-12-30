import Foundation
import SQLite3

struct T3Code {
    static let bundleID = "com.t3tools.t3code"
    static let database = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".t3/userdata/statev2.sqlite")

    struct Snapshot {
        var active: Set<String> = []
        var requests: Set<String> = []
        var ended = false
    }

    var snapshot = Snapshot()
    var finished = false
    private var dismissed: Set<String> = []
    var asking: Bool { !snapshot.requests.isSubset(of: dismissed) }

    mutating func update(_ next: Snapshot, inFront: Bool) {
        snapshot = next
        dismissed.formIntersection(next.requests)
        finished = !inFront && (finished || next.ended)
    }

    mutating func markSeen() {
        dismissed = snapshot.requests
        finished = false
    }

    // Only track endings for runs observed in progress, so opening the app
    // never announces an old conversation.
    static func read(previous: Set<String>, at path: URL = database) -> Snapshot? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 100)
        let sql = """
            WITH observed AS (
                SELECT run_id, status FROM orchestration_v2_projection_runs
                WHERE status IN ('queued','preparing','starting','running','waiting')
                UNION
                SELECT run_id, status FROM orchestration_v2_projection_runs
                WHERE run_id IN (SELECT value FROM json_each(?))
            )
            SELECT r.run_id, r.status, q.runtime_request_id
            FROM observed r
            LEFT JOIN (
                SELECT n.run_id, p.runtime_request_id
                FROM orchestration_v2_projection_runtime_requests p
                JOIN orchestration_v2_projection_nodes n ON n.node_id = p.node_id
                WHERE p.status = 'pending'
            ) q ON q.run_id = r.run_id
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let data = try? JSONEncoder().encode(previous) else { return nil }
        let ids = String(decoding: data, as: UTF8.self)
        return ids.withCString { buffer in
            guard sqlite3_bind_text(statement, 1, buffer, -1, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_clear_bindings(statement) }
            var result = Snapshot()
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE: return result
                case SQLITE_ROW:
                    let id = String(cString: sqlite3_column_text(statement, 0))
                    switch String(cString: sqlite3_column_text(statement, 1)) {
                    case "completed", "failed": result.ended = true
                    case "queued", "preparing", "starting", "running", "waiting":
                        result.active.insert(id)
                        if let request = sqlite3_column_text(statement, 2) {
                            result.requests.insert(String(cString: request))
                        }
                    default: break
                    }
                default: return nil
                }
            }
        }
    }
}
