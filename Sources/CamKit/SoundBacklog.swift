/// The bookkeeping that keeps sound from falling behind: how much is waiting for the speakers, and whether a piece
/// that has just arrived should join the queue or be let go. Plain numbers only, so it can be tested anywhere; the
/// player keeps one under its own lock.
public struct SoundBacklog {
    /// Sample frames handed to the speakers and not yet played.
    public private(set) var pending = 0
    /// Sample frames let go so far for being late.
    public private(set) var late = 0
    /// True for a live camera. The picture is shown the moment it arrives, so live sound is kept close behind it.
    /// Recorded footage comes in larger helpings and is only ever held to a second.
    public var live = false {
        didSet { if live != oldValue { forgetJudgement() } }
    }
    // How far behind live sound really is shows in the least that was ever waiting when a piece arrived, over a couple
    // of seconds: sound that comes in bursts (through a relay, over a slow link) fills the queue and empties it again,
    // and only what never empties is lateness. Judging by the fullest moment instead chops such sound to pieces.
    private var lowest = Int.max               // the least waiting at any arrival in this stretch
    private var heard = 0                      // sample frames that have arrived in this stretch
    private var toDrop = 0                     // sample frames still to be let go to catch up

    public init(live: Bool = false) { self.live = live }

    /// Whether a piece of `n` sample frames may join what is waiting for the speakers; counted as waiting if so.
    public mutating func admit(_ n: Int, rate: Int) -> Bool {
        // nothing, live or recorded, is played more than a second late
        if pending > rate { late += n; return false }
        if live {
            lowest = min(lowest, pending); heard += n
            if heard >= rate * 2 {
                // never less than 0.15 s waiting for two seconds: that much is lateness; all but 0.05 s of it goes
                if lowest > rate * 15 / 100 { toDrop = lowest - rate * 5 / 100 }
                lowest = .max; heard = 0
            }
            if toDrop > 0 { toDrop -= n; late += n; return false }
        }
        pending += n
        return true
    }

    /// A piece of `n` sample frames has finished playing.
    public mutating func played(_ n: Int) { pending = max(0, pending - n) }

    /// Nothing is waiting any more (the speakers were restarted).
    public mutating func emptied() { pending = 0 }

    /// Nothing is waiting and the judging starts afresh (a seek, the speaker switched off).
    public mutating func clear() { pending = 0; forgetJudgement() }

    private mutating func forgetJudgement() { lowest = .max; heard = 0; toDrop = 0 }
}
