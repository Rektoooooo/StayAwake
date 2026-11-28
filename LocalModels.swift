import Foundation
import IOKit

// Local model runtimes doing work that no Claude Code hook sees: a script
// calling Ollama, a batch left running in a background shell, a chat client,
// or a foreground Bash call that outlives a claim's 45-minute age-out.
//
// The runtime merely being up says nothing. Ollama keeps a model loaded for
// its keep_alive after the last request (5 minutes by default, forever if so
// configured), so neither `/api/ps` nor the runner process can tell working
// from loaded. Time actually spent computing can: the Metal driver accounts
// GPU time per process on each IOAccelerator user client, and the kernel
// accounts CPU time. Measured with gemma4:26b on Ollama's MLX runner: 57-86%
// GPU and 12-55% CPU while generating.
//
// The GPU figure comes from an undocumented registry key, so every missing
// piece reads as idle and CPU stands in when it is absent. The costly failure
// here is a held flag on a lid-shut Mac, not a missed hold.
final class LocalModelProbe {
    /// Exact process names. "ollama" covers `ollama serve` and its runners
    /// but not the Ollama.app menu bar process, which is "Ollama". Others can
    /// be added: `defaults write cz.sebastiankucera.stayawake
    /// localModelProcesses -array ollama llama-server`.
    static var processNames: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "localModelProcesses") ?? ["ollama"])
    }

    /// The controller samples this often; the verdict is over `window`.
    static let interval: TimeInterval = 5
    /// Long enough that a one-second blip (a title generated, an embedding)
    /// holds nothing, short enough to notice a job within a sample or two.
    /// Gaps longer than this are the grace period's job, not this one's.
    static let window: TimeInterval = 20
    /// Share of the window spent computing, on the GPU or a CPU core.
    static let threshold = 0.10

    private struct Counters {
        var cpu: UInt64?
        var gpu: UInt64?
    }

    private struct Sample {
        let at: UInt64
        let span: UInt64
        /// Nanoseconds of work per runtime label during this sample.
        let busy: [String: UInt64]
    }

    private var previous: [pid_t: Counters] = [:]
    private var previousAt: UInt64?
    private var history: [Sample] = []

    func reset() {
        previous = [:]
        previousAt = nil
        history = []
    }

    /// The runtimes busy over the last `window`, e.g. ["Ollama"].
    func sample() -> [String] {
        // Uptime, like the counters themselves: neither advances during sleep,
        // so a sample spanning one is not diluted by the hours asleep.
        let now = DispatchTime.now().uptimeNanoseconds
        let processes = Self.processes(named: Self.processNames)
        let gpu = processes.isEmpty ? [:] : Self.gpuTime(for: Set(processes.keys))

        var current: [pid_t: Counters] = [:]
        var cpuBusy: [String: UInt64] = [:]
        var gpuBusy: [String: UInt64] = [:]
        for (pid, name) in processes {
            let counters = Counters(cpu: Self.cpuTime(pid), gpu: gpu[pid])
            current[pid] = counters
            // A pid seen for the first time only sets a baseline. A counter
            // that went backwards is a reused pid: baseline again.
            guard let before = previous[pid] else { continue }
            let label = Self.label(name)
            if let after = counters.cpu, let earlier = before.cpu, after >= earlier {
                cpuBusy[label, default: 0] += after - earlier
            }
            if let after = counters.gpu, let earlier = before.gpu, after >= earlier {
                gpuBusy[label, default: 0] += after - earlier
            }
        }

        if let previousAt, now > previousAt {
            let busy = cpuBusy.merging(gpuBusy, uniquingKeysWith: max)
            history.append(Sample(at: now, span: now - previousAt, busy: busy))
        }
        previous = current
        previousAt = now

        let window = UInt64(Self.window * 1_000_000_000)
        history.removeAll { now - $0.at >= window }

        // Over a fixed window, not just the samples so far, so the first busy
        // sample after a quiet spell has to be substantial to count.
        let span = max(window, history.reduce(0) { $0 + $1.span })
        var totals: [String: UInt64] = [:]
        for sample in history {
            totals.merge(sample.busy, uniquingKeysWith: +)
        }
        return totals
            .filter { Double($0.value) / Double(span) >= Self.threshold }
            .map(\.key)
            .sorted()
    }

    private static func label(_ process: String) -> String {
        process == "ollama" ? "Ollama" : process
    }

    // MARK: - Readers

    private static func processes(named names: Set<String>) -> [pid_t: String] {
        guard !names.isEmpty else { return [:] }
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [:] }
        // Headroom for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        var found: [pid_t: String] = [:]
        var buffer = [CChar](repeating: 0, count: 64)
        for pid in pids.prefix(Int(max(0, filled))) where pid > 0 {
            guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            let name = String(cString: buffer)
            if names.contains(name) { found[pid] = name }
        }
        return found
    }

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(1, info.denom)))
    }()

    /// User plus system CPU time in nanoseconds. rusage reports it in mach
    /// ticks, which on Apple Silicon are not nanoseconds.
    private static func cpuTime(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard status == 0 else { return nil }
        return (info.ri_user_time + info.ri_system_time) * timebase.numer / timebase.denom
    }

    /// Accumulated GPU nanoseconds per pid, from the AppUsage entries the
    /// Metal driver keeps on each accelerator user client. Absent for a pid
    /// with no GPU client, and for every pid if the key ever goes away.
    private static func gpuTime(for wanted: Set<pid_t>) -> [pid_t: UInt64] {
        var result: [pid_t: UInt64] = [:]
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS
        else { return result }
        defer { IOObjectRelease(accelerators) }

        while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == KERN_SUCCESS
            else { continue }
            defer { IOObjectRelease(clients) }

            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                // "pid 19622, ollama"
                guard let creator = property(client, "IOUserClientCreator") as? String,
                      creator.hasPrefix("pid "),
                      let pid = pid_t(creator.dropFirst(4).prefix(while: \.isNumber)),
                      wanted.contains(pid),
                      let usage = property(client, "AppUsage") as? [[String: Any]]
                else { continue }
                let total = usage.compactMap {
                    ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value
                }.reduce(0, +)
                result[pid, default: 0] += total
            }
        }
        return result
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }
}
