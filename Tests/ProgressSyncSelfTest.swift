import Foundation

/// A shared in-memory cloud. Exercise the real upload queue, serialized payloads,
/// account history reads and resume selection without touching a real account.
@main @MainActor
struct ProgressSyncSelfTest {
    @MainActor final class Cloud {
        var row: [String: Any] = ["book_id": "701", "item_id": "1093", "vid_index": 93,
                                  "read_timestamp_ms": 1700000000000, "current_play_time": 8000]
        var writes = [Int]()
        var holdWrite = false
        var refuse = false
        var offline = false
        var recordsOverride: [String: Any]?
        var failProgress = false
        var failRecords = false
        var holdMetadata = false
        var fetchingMetadata = false
        var inflight = 0

        func request(_ path: String, _ data: Data?) async throws -> [String: Any] {
            switch path {
            case "/reading/bookapi/read_progress/upload/v1/":
                let body = try ProtocolJSON.object(data!)
                let books = body["books"] as! [[String: Any]]
                precondition(books.count == 1 && ProtocolJSON.integer(body["write_mode"]) == 1)
                inflight += 1
                defer { inflight -= 1 }
                precondition(inflight == 1)
                writes.append(ProtocolJSON.integer(books[0]["vid_index"]))
                while holdWrite { try await Task.sleep(for: .milliseconds(5)) }
                if offline { throw URLError(.notConnectedToInternet) }
                if refuse { return ["code": 101144] }
                row = books[0]
                return ["code": 0]
            case "/reading/bookapi/read_progress/list/v1/":
                if failProgress { throw URLError(.timedOut) }
                return ["code": 0, "video_data": [row]]
            case "/reading/bookapi/read_history/list/v1/":
                if failRecords { throw URLError(.timedOut) }
                return ["code": 0, "data_list": [recordsOverride ?? row]]
            case "/reading/bookapi/multi-detail/v1/":
                fetchingMetadata = true
                while holdMetadata { try await Task.sleep(for: .milliseconds(5)) }
                fetchingMetadata = false
                return ["code": 0, "data": [["book_id": "701", "book_name": "示例", "thumb_url": "https://example.org/a.jpg"]]]
            default: preconditionFailure("Unexpected request")
            }
        }
    }

    static func wait(_ check: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(3))
        while !check() {
            guard ContinuousClock.now < end else { throw HGError.message("Timeout waiting for sync") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func main() async throws {
        let cloud = Cloud()
        let a = AccountService(testRequest: cloud.request)
        let b = AccountService(testRequest: cloud.request)
        let drama = Drama(id: "701", title: "示例", coverURL: "", summary: "", episodeCount: 210)
        let episodes = (1...210).map { Episode(id: String(1000 + $0), index: $0, title: "") }
        func observe(_ index: Int, _ seconds: Double, force: Bool) {
            a.observePlayback(drama: drama, episode: episodes[index - 1], position: seconds, duration: 90,
                              token: a.playbackToken, force: force)
        }

        cloud.holdMetadata = true
        b.requestSync([.history])
        try await wait { cloud.fetchingMetadata }
        precondition(b.history.first?.episodeIndex == 93)
        try await b.waitForHistory(until: .now.advanced(by: .seconds(1)))
        precondition(cloud.fetchingMetadata && b.lastHistoryRefreshAt != nil)
        cloud.holdWrite = true
        observe(199, 90, force: true)
        try await wait { cloud.writes == [199] }
        observe(200, 1, force: false)
        observe(200, 6, force: false)
        observe(200, 11.25, force: true)
        precondition(a.pendingProgressCount == 1)
        cloud.holdWrite = false
        try await wait { a.pendingProgressCount == 0 }
        precondition(cloud.writes == [199, 200] && a.lastProgressUpload?.episodeIndex == 200)
        await b.refreshHistory()
        precondition(cloud.fetchingMetadata && b.history.first?.episodeIndex == 200)
        cloud.holdMetadata = false
        try await wait { b.history.first?.drama.title == "示例" }
        let latest = b.history.first!
        precondition(latest.resumeIndex(in: episodes) == 199 && latest.position == 11.25)
        print("PASS two clients: 93 -> 200 at 11.25s, single writer, stale acknowledgement, early history before posters")

        observe(200, 16, force: false)
        observe(200, 21, force: false)
        try await Task.sleep(for: .milliseconds(50))
        precondition(cloud.writes.count == 2)
        a.finishUploadsInBackground()
        try await wait { a.pendingProgressCount == 0 }
        precondition(cloud.writes.count == 3 && ProtocolJSON.integer(cloud.row["current_play_time"]) == 21000)

        let current = cloud.row
        cloud.row = ["book_id": "701", "item_id": "1093", "vid_index": 93, "last_watch_time": 1700000000]
        await b.refreshHistory()
        precondition(b.history.first?.episodeIndex == 200)
        cloud.row = current
        cloud.failProgress = true
        await b.refreshHistory()
        precondition(b.history.first?.position == 21)
        cloud.failRecords = true
        await b.refreshHistory()
        precondition(b.history.first?.position == 21 && !b.listErrors.isEmpty)
        cloud.failProgress = false
        cloud.failRecords = false
        observe(91, 3, force: true)
        try await wait { a.pendingProgressCount == 0 }
        await b.refreshHistory()
        precondition(b.history.first?.episodeIndex == 91 && b.listErrors.isEmpty)
        print("PASS coalescing, background flush, stale replica, fallback feed, offline cache, deliberate rewatch")

        cloud.refuse = true
        observe(201, 10, force: true)
        try await wait { a.message != nil }
        let count = cloud.writes.count
        observe(201, 12, force: true)
        a.flushPendingUploads()
        try await Task.sleep(for: .milliseconds(50))
        precondition(a.pendingProgressCount == 1 && cloud.writes.count == count)
        cloud.refuse = false
        a.flushPendingUploads(manual: true)
        try await wait { a.pendingProgressCount == 0 }
        precondition(a.message == nil && cloud.writes.count == count + 1 && ProtocolJSON.integer(cloud.row["current_play_time"]) == 12000)
        print("PASS refused progress waits for manual recovery, latest position only")

        cloud.offline = true
        observe(93, 7, force: true)
        try await wait { cloud.writes.count == count + 2 && cloud.inflight == 0 }
        precondition(a.pendingProgressCount == 1)
        cloud.offline = false
        cloud.recordsOverride = ["book_id": "701", "item_id": "1200", "vid_index": 200,
                                 "read_timestamp_ms": Int64(Date().timeIntervalSince1970 * 1000) + 1000]
        a.flushPendingUploads(manual: true)
        try await wait { a.pendingProgressCount == 0 && a.history.first?.episodeIndex == 200 }
        precondition(cloud.writes.count == count + 2, "queued episode 93 overwrote a newer watch on another device")
        print("PASS reconnect checks both history feeds before replaying an offline position")
    }
}
