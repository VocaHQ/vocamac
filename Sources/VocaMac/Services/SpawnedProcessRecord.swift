// SpawnedProcessRecord.swift
// VocaMac
//
// Remembers a long-running program VocaMac started, so a later run can still
// stop it after a crash or a force quit.

import Darwin
import Foundation

/// One process, told apart from a later one that was given the same number
/// by when it started.
struct SpawnedProcessRecord: Codable, Equatable, Sendable {
    let pid: pid_t
    let startSeconds: UInt64
    let startMicroseconds: UInt64

    /// The process running as `pid` now, or nil when there is none.
    init?(pid: pid_t) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_status != UInt32(SZOMB) else { return nil }
        self.pid = pid
        startSeconds = info.pbi_start_tvsec
        startMicroseconds = info.pbi_start_tvusec
    }

    var isRunning: Bool { Self(pid: pid) == self }

    /// Send `signal`, unless the process ended and its number was reused.
    func send(_ signal: Int32) {
        guard isRunning else { return }
        kill(pid, signal)
    }

    // MARK: - Stopping

    /// SIGTERM asks a server to finish its open requests, SIGINT after it
    /// makes one that is still waiting on them stop, and SIGKILL ends it.
    static let stopSignals = [SIGTERM, SIGINT, SIGKILL]

    /// Stop the process, blocking for at most `secondsPerSignal` after each
    /// signal. For app termination, where nothing can be awaited.
    func stopSynchronously(secondsPerSignal: TimeInterval) {
        for signal in Self.stopSignals {
            guard isRunning else { return }
            send(signal)
            let deadline = Date().addingTimeInterval(secondsPerSignal)
            while isRunning, Date() < deadline { usleep(20_000) }
        }
    }

    /// Stop the process without blocking. Returns whether it is gone.
    func stop(secondsPerSignal: TimeInterval) async -> Bool {
        for signal in Self.stopSignals {
            guard isRunning else { return true }
            send(signal)
            let deadline = Date().addingTimeInterval(secondsPerSignal)
            while isRunning, Date() < deadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        return !isRunning
    }

    // MARK: - Saving

    static func load(from defaults: UserDefaults, key: String) -> Self? {
        guard let data = defaults.data(forKey: key),
              let record = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        return record
    }

    func save(to defaults: UserDefaults, key: String) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
        // Handed over now: a force quit right after this must not lose it.
        defaults.synchronize()
    }

    /// Forget this process. A record another run saved since is left alone.
    func remove(from defaults: UserDefaults, key: String) {
        guard Self.load(from: defaults, key: key) == self else { return }
        defaults.removeObject(forKey: key)
    }
}
