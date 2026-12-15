import Foundation

/// Signs the frames a client sends on a bidirectional event stream.
///
/// Each frame goes out inside an envelope frame that carries `:date` and
/// `:chunk-signature`. Signatures chain: the first covers the signature of
/// the request that opened the stream (`seed`, from the presigned URL), every
/// later one covers the one before it. So frames must be sent in the order
/// they were signed.
struct EventSigner: Sendable {
    let credentials: AWSCredentials
    let region: String
    let service: String
    /// The last signature, as hex.
    private(set) var prior: String

    init(credentials: AWSCredentials, region: String, service: String, seed: String) {
        self.credentials = credentials
        self.region = region
        self.service = service
        self.prior = seed
    }

    /// The signature (hex) of one message of an outgoing stream. It covers
    /// the previous signature, the encoded `:date` header and the payload.
    static func signature(
        credentials: AWSCredentials, region: String, service: String, prior: String, headers: Data, payload: Data,
        unixSeconds: Int64
    ) -> String {
        let (amzDate, date) = SigV4.stamp(unixSeconds: unixSeconds)
        let toSign = [
            "\(SigV4.algorithm)-PAYLOAD", amzDate, "\(date)/\(region)/\(service)/aws4_request", prior,
            SigV4.sha256Hex(headers), SigV4.sha256Hex(payload),
        ].joined(separator: "\n")
        let key = SigV4.signingKey(secret: credentials.secretKey, date: date, region: region, service: service)
        return SigV4.hmac(key, toSign).hex
    }

    /// `frame` inside its signed envelope.
    mutating func sign(_ frame: Data, now: Date = Date()) -> Data {
        // The service reads the signing time back out of `:date`, so the
        // second that is signed is derived from the very number that is sent.
        let milliseconds = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        let dateHeader = EventStream.encodeHeader(":date", .timestamp(milliseconds))
        prior = EventSigner.signature(
            credentials: credentials, region: region, service: service, prior: prior, headers: dateHeader, payload: frame,
            unixSeconds: milliseconds / 1000)
        return EventStream.encode(
            headers: [(":date", .timestamp(milliseconds)), (":chunk-signature", .bytes(Data(hex: prior) ?? Data()))],
            payload: frame)
    }
}
