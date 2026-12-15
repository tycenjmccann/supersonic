// Keeping one conversation alive across the service's limits: silence for a
// quiet microphone, a fresh stream before the old one runs out, and a new one
// after a network drop.
import Foundation
import SuperSonicTypes

/// The passing notes a session sends when it changes streams.
public enum SonicNotice {
    public static let renewed = "Voice session renewed"
    public static let reconnecting = "Reconnecting"
    public static let reconnected = "Reconnected"
}

extension SonicCore {
    /// The model has something to answer and has not finished: a user turn,
    /// a tool result or a note went in and the turn is not complete. A reply
    /// that never comes stops counting after `owedMax` without any sign of
    /// the model.
    func owed(_ now: Double? = nil) -> Bool {
        guard let owedAt else { return false }
        return (now ?? self.now()) - max(owedAt, modelAt) < options.owedMax
    }

    /// Nobody is talking and nothing is owed: a stream can be swapped unnoticed.
    func quiet(_ now: Double? = nil) -> Bool {
        let now = now ?? self.now()
        return !userSpeaking && pending.isEmpty && !owed(now) && now - lastVoice > 1.0 && now > speakUntil + 0.5
    }

    func keep(_ beat: Double) async {
        while !closing, !dead {
            let before = now()
            do { try await Task.sleep(nanoseconds: UInt64(beat * 1e9)) } catch { return }
            let after = now()
            await tick(after, late: after - before - beat)
        }
    }

    /// One beat of the keeper: silence for a quiet microphone, and a new
    /// stream when this one nears a limit. `late` is how overdue the beat is.
    func tick(_ now: Double, late: Double = 0) async {
        guard let link else { return }
        let seconds = mic.silence(now, late: late, busy: micSends > 0 || meter.waiting > 0)
        let samples = Int(seconds * Double(SonicWire.rate))
        if samples > 0 { await sendAudio(Data(count: samples * 2), on: link) }
        let age = now - link.openedAt
        let idle = now - lastInteractive
        let due = age >= options.renewAfter || idle >= options.quietAfter
        let must = age >= options.renewBy || idle >= options.quietBy
        if now >= retryAt, must || (due && quiet(now)) { await renew(link, force: must) }
        await sendNotes(self.now())  // on whichever stream is in use now
    }

    /// Open the next stream first, then switch, so no audio is lost.
    func renew(_ old: SonicLink, force: Bool) async {
        await swap.lock()
        defer { swap.unlock() }
        guard old === link, !closing else { return }
        let fresh: SonicLink
        do {
            fresh = try await open(history())
        } catch {
            retryAt = now() + 15  // keep the old one; if it ends, `recover` takes over
            return
        }
        guard old === link, !closing, force || quiet() else {
            retryAt = now() + 2  // someone started talking: try again later
            letGo(fresh)
            return
        }
        adopt(fresh)
        reconnects += 1
        letGo(old)
        emit(.notice(SonicNotice.renewed))
    }

    /// The stream ended on its own. Replace it without a `closed` event,
    /// unless the service keeps saying no or the network stays away.
    func recover(_ old: SonicLink, _ why: SonicError?) async {
        await swap.lock()
        defer { swap.unlock() }
        guard old === link, !closing else { return }
        link = nil
        streamEnded()
        letGo(old, politely: false)  // in the background: a dead socket can take seconds to close
        shortLives = now() - old.openedAt < 5 ? shortLives + 1 : 0
        var last = why ?? SonicError(.retry, SonicText.dropped)
        if last.action == .auth { internals.resolver.forget() }  // cached temporary credentials may have run out
        if last.action != .fatal, shortLives < 3 {
            emit(.notice(SonicNotice.reconnecting))
            tries: for delay in internals.recoverDelays {
                do { try await internals.sleep(delay) } catch { return }
                if closing { return }
                do {
                    let fresh = try await open(history())
                    adopt(fresh)
                    reconnects += 1
                    emit(.notice(SonicNotice.reconnected))
                    await flushBacklog(fresh)  // what was said while there was no stream
                    return
                } catch let refusal as SonicError {
                    last = refusal
                    if refusal.action == .fatal || refusal.action == .auth { break tries }  // `open` already tried fresh credentials
                } catch {
                    return  // cancelled: the session is being stopped
                }
            }
        }
        giveUp(last)
    }
}
