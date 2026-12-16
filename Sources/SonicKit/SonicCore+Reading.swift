// From the service to the app: one stream's frames become `VoiceEvent`s.
import Foundation
import SuperSonicTypes

struct MalformedFrame: Error {}

extension SonicCore {
    /// One model event as `VoiceEvent`s. Throws on a frame it cannot read;
    /// the reader skips that frame.
    func onEvent(_ kind: String, _ body: JSONValue) throws {
        let now = now()
        let block = body["contentId"]?.string ?? ""
        switch kind {
        case "contentStart":
            // `additionalModelFields` is JSON text (now and then an object).
            var extra = body["additionalModelFields"]
            if let text = extra?.string { extra = JSONValue(json: text) }
            let stage = extra?["generationStage"]?.string ?? ""
            blocks[block] = (body["type"]?.string ?? "", body["role"]?.string ?? "", stage)

        case "textOutput":
            let known = blocks[block]
            let role = known?.role ?? body["role"]?.string ?? ""
            guard let text = body["content"]?.string else { throw MalformedFrame() }
            if role == "USER" {
                // The service sends a transcript once per utterance, after it ends.
                lastInteractive = now
                owedAt = now
                memory.remember("USER", text)
                emit(.userTranscript(text))
            } else if known?.stage == "SPECULATIVE" {
                modelAt = now
                replyOpen = true
                emit(.assistantText(text))  // what it is about to say
            } else if text.replacingOccurrences(of: " ", with: "") != SonicWire.interruptedMark {
                memory.remember("ASSISTANT", text)  // FINAL: what was actually spoken, a copy of what was shown
            }

        case "audioOutput":
            guard let content = body["content"]?.string, let pcm = Data(base64Encoded: content) else { throw MalformedFrame() }
            if !pcm.isEmpty {
                modelAt = now
                replyOpen = true
                // Audio arrives faster than it plays: this is when what has been sent so far ends.
                speakUntil = max(now, speakUntil) + Double(pcm.count) / 2 / Double(SonicWire.rate)
                emit(.audio(pcm))
            }

        case "toolUse":
            guard let id = body["toolUseId"]?.string, !id.isEmpty, let name = body["toolName"]?.string, !name.isEmpty else {
                throw MalformedFrame()
            }
            let raw = body["content"] ?? .null
            var arguments: JSONValue = ["_raw": raw]  // the agent tells the model its arguments were bad
            if case .object = raw {
                arguments = raw
            } else if let text = raw.string, let parsed = JSONValue(json: text.isEmpty ? "{}" : text), case .object = parsed {
                arguments = parsed
            }
            modelAt = now
            pending.set(id, name: name, arguments: String(arguments.json.prefix(200)))
            emit(.toolCall(ToolCall(id: id, name: name, arguments: arguments)))

        case "contentEnd":
            let type = blocks.removeValue(forKey: block)?.type ?? body["type"]?.string ?? ""
            let reason = body["stopReason"]?.string
            if reason == "INTERRUPTED" {  // barge-in: the app drops what it has not played
                speakUntil = now
                owedAt = nil
                replyOpen = false
                emit(.interrupted)
                emit(.turnComplete)
            } else if type == "AUDIO", reason == "END_TURN" {
                owedAt = nil
                replyOpen = false
                emit(.turnComplete)
            }

        case "userSpeechStart":
            userSpeaking = true
            lastInteractive = now
            emit(.userSpeaking(true))

        case "userSpeechEnd":
            userSpeaking = false
            lastInteractive = now
            owedAt = now
            emit(.userSpeaking(false))

        case "usageEvent":
            let (input, output) = SonicWire.usage(body)
            emit(.usage(inputTokens: input, outputTokens: output))

        default:
            break  // completionStart and the like: nothing the app needs
        }
    }

    /// Frames of one stream, until it ends or is replaced. A frame that
    /// cannot be read is skipped and counted; the reader itself only ever
    /// ends in a replaced stream or a visible error.
    func read(_ link: SonicLink) async {
        var decoder = EventStreamDecoder()
        var why: SonicError?
        var data = link.first
        while why == nil {
            if data == nil {
                do {
                    data = try await link.socket.receive(timeout: nil)
                } catch {
                    if Task.isCancelled { return }
                    why = SonicError(.retry, SonicText.dropped)  // the socket closed: this stream is over
                    break
                }
            }
            if link !== self.link {
                // Replaced: whatever the old stream still says is ignored, except that it has finished.
                // Whoever is ending it waits for that, and may not have begun to read yet.
                if let messages = try? decoder.feed(data ?? Data()), messages.contains(where: { SonicWire.unpack($0).kind == "completionEnd" }) {
                    link.completed = true
                }
                return
            }
            do {
                for message in try decoder.feed(data ?? Data()) {
                    let (kind, body) = SonicWire.unpack(message)
                    if kind == "exception" {
                        why = SonicText.explain(
                            body["type"]?.string ?? "", body["message"]?.string ?? "", region: settings.region, model: model)
                        break
                    }
                    if kind == "completionEnd" { link.completed = true }
                    do {
                        if kind.isEmpty { throw MalformedFrame() }
                        try onEvent(kind, body)
                    } catch {
                        malformed += 1
                    }
                }
            } catch {
                why = SonicError(.retry, SonicText.dropped)  // its framing is lost: this stream is over too
            }
            data = nil
        }
        if link === self.link, !closing { await recover(link, why) }
    }
}
