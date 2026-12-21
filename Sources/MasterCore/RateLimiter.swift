import Foundation

/// Token bucket. rate 0 = unlimited. Tokens may go negative; the taker then sleeps off the debt.
public final class RateLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var rate: Double
    private var tokens: Double
    private var last = Date()

    public init(bytesPerSecond: Int64) {
        rate = Double(bytesPerSecond)
        tokens = Double(bytesPerSecond)
    }

    public func setRate(_ bps: Int64) {
        lock.lock()
        rate = Double(bps)
        tokens = min(tokens, rate)
        lock.unlock()
    }

    public var isUnlimited: Bool { lock.lock(); defer { lock.unlock() }; return rate <= 0 }

    private func reserve(_ n: Int) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard rate > 0 else { return 0 }
        let now = Date()
        tokens = min(rate, tokens + now.timeIntervalSince(last) * rate)
        last = now
        tokens -= Double(n)
        return tokens < 0 ? -tokens / rate : 0
    }

    public func take(_ n: Int) async {
        let wait = reserve(n)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(min(wait, 5) * 1_000_000_000)) }
    }
}

public enum Limiters {
    public static let global = RateLimiter(bytesPerSecond: SettingsStore.shared.current.globalSpeedLimit)
    private static let perNetwork = Locked<[String: RateLimiter]>([:])

    /// Extra total-speed cap while on battery (0 = none). Set by EngineExtras.
    private static let batteryCap = Locked<Int64>(0)

    public static func setBatteryCap(_ bps: Int64) {
        batteryCap.set(bps)
        reload()
    }

    /// The tighter of the two caps (0 = unlimited).
    static func combine(_ a: Int64, _ b: Int64) -> Int64 {
        if a <= 0 { return max(b, 0) }
        if b <= 0 { return a }
        return min(a, b)
    }

    public static func network(_ name: String) -> RateLimiter {
        perNetwork.mutate { map in
            if let l = map[name] { return l }
            let l = RateLimiter(bytesPerSecond: SettingsStore.shared.current.networkLimit[name] ?? 0)
            map[name] = l
            return l
        }
    }

    public static func reload() {
        let s = SettingsStore.shared.current
        global.setRate(combine(s.globalSpeedLimit, batteryCap.get()))
        perNetwork.mutate { map in for (k, l) in map { l.setRate(s.networkLimit[k] ?? 0) } }
    }
}
