// Signature Version 4 against answers that do not come from this code: the
// worked example in the AWS documentation, the AWS test suite, openssl by
// hand, and the AWS SDK's own query signer.
import Foundation
import Testing

@testable import SonicKit

// Example credentials published in the AWS Signature V4 documentation.
let exampleKey = "AKIDEXAMPLE"
let exampleSecret = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
let exampleCredentials = AWSCredentials(accessKey: exampleKey, secretKey: exampleSecret)
/// 2015-08-30 12:36:00 UTC, the time of the documented examples.
let exampleTime = Date(timeIntervalSince1970: 1_440_938_160)

func signature(_ headers: [String: String]) -> String {
    headers["authorization"]?.components(separatedBy: "Signature=").last ?? ""
}

@Suite(.timeLimit(.minutes(1))) struct SigV4Tests {
    @Test func matchesTheDocumentedExample() {
        // The worked example in the AWS docs (IAM ListUsers).
        let out = SigV4.signHeaders(
            method: "GET", url: "https://iam.amazonaws.com/?Action=ListUsers&Version=2010-05-08",
            headers: ["Content-Type": "application/x-www-form-urlencoded; charset=utf-8"], body: Data(),
            credentials: exampleCredentials, region: "us-east-1", service: "iam", now: exampleTime)
        #expect(out["x-amz-date"] == "20150830T123600Z")
        #expect(out["authorization"]?.contains("SignedHeaders=content-type;host;x-amz-date") == true)
        #expect(out["authorization"]?.contains("Credential=\(exampleKey)/20150830/us-east-1/iam/aws4_request") == true)
        #expect(signature(out) == "5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7")
    }

    @Test func matchesTheAWSTestSuite() {
        // Requests of the AWS Signature Version 4 test suite, with the signatures it publishes.
        let cases: [(method: String, target: String, headers: [String: String], body: String, expected: String)] = [
            ("GET", "/", [:], "", "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"),
            // The query is signed sorted by name, and the values of one name sorted too.
            ("GET", "/?Param2=value2&Param1=value1", [:], "", "b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500"),
            ("GET", "/?Param1=value2&Param1=value1", [:], "", "5772eed61e12b33fae39ee5e7012498b51d56abc0abb7c60486157bd471c4694"),
            // Bytes outside the unreserved set are percent-encoded, in the path and in the query.
            ("GET", "/\u{1234}", [:], "", "8318018e0b0f223aa2bbf98705b62bb787dc9c0e678f255a891fd03141be5d85"),
            ("GET", "/?\u{1234}=bar", [:], "", "2cdec8eed098649ff3a119c94853b13c643bcf08f8b0a1d91e12c9027818dd04"),
            ("POST", "/?Param1=value1", [:], "", "28038455d6de14eafc1f9222cf5aa6f1a96197d7deb8263271d420d138af7f11"),
            // content-type is signed, and so is the body.
            (
                "POST", "/", ["Content-Type": "application/x-www-form-urlencoded; charset=utf8"], "Param1=value1",
                "1a72ec8f64bd914b0e42e42607c7fbce7fb2c7465f63e3092b3b0d39fa77a6fe"
            ),
        ]
        for item in cases {
            let out = SigV4.signHeaders(
                method: item.method, url: "https://example.amazonaws.com" + item.target, headers: item.headers,
                body: Data(item.body.utf8), credentials: exampleCredentials, region: "us-east-1", service: "service",
                now: exampleTime)
            #expect(signature(out) == item.expected, "\(item.method) \(item.target)")
            #expect(
                out["authorization"]?.hasPrefix("AWS4-HMAC-SHA256 Credential=\(exampleKey)/20150830/us-east-1/service/aws4_request, ")
                    == true)
        }
    }

    @Test func signsTheSessionTokenAndEncodesThePathTwice() {
        // Every service but S3 signs the path as sent, encoded once more: the
        // %3A of a Bedrock model id is signed as %253A. The expected signature
        // is openssl over this canonical request, written by hand:
        //
        //   POST
        //   /model/amazon.nova-lite-v1%253A0/converse-stream
        //   (empty query)
        //   content-type:application/json
        //   host:bedrock-runtime.us-east-1.amazonaws.com
        //   x-amz-date:20150830T123600Z
        //   x-amz-security-token:TOKEN
        //   (empty line)
        //   content-type;host;x-amz-date;x-amz-security-token
        //   sha256 of the body {}
        let credentials = AWSCredentials(accessKey: exampleKey, secretKey: exampleSecret, sessionToken: "TOKEN")
        let url = "https://bedrock-runtime.us-east-1.amazonaws.com/model/amazon.nova-lite-v1%3A0/converse-stream"
        func sign(_ body: String) -> [String: String] {
            SigV4.signHeaders(
                method: "POST", url: url, headers: ["content-type": "application/json"], body: Data(body.utf8),
                credentials: credentials, region: "us-east-1", service: "bedrock", now: exampleTime)
        }
        let out = sign("{}")
        #expect(signature(out) == "383b5f8957884190b9b0d4d24ca0d20045552e6b7337cde9d8035a7ef07e2302")
        #expect(out["x-amz-security-token"] == "TOKEN")
        #expect(out["authorization"]?.contains("SignedHeaders=content-type;host;x-amz-date;x-amz-security-token") == true)
        // A different body gives a different signature: the payload is covered.
        #expect(signature(out) != signature(sign("{ }")))
        #expect(out["host"] == nil)  // URLSession sets it; it is signed, not sent twice
    }

    @Test func signsTheCanonicalFormOfTheRequest() {
        // What AWS checks is the request after its own clean-up, so these pairs must sign alike.
        func sign(_ method: String, _ url: String, _ contentType: String) -> String {
            signature(
                SigV4.signHeaders(
                    method: method, url: url, headers: ["Content-Type": contentType], body: Data("{}".utf8),
                    credentials: exampleCredentials, region: "us-east-1", service: "bedrock", now: exampleTime))
        }
        let plain = sign("POST", "https://x.amazonaws.com/", "application/json; charset=utf-8")
        #expect(sign("post", "https://x.amazonaws.com/", "application/json; charset=utf-8") == plain)  // method in capitals
        #expect(sign("POST", "https://x.amazonaws.com", "application/json; charset=utf-8") == plain)  // no path is /
        #expect(sign("POST", "https://x.amazonaws.com/", "  application/json;   charset=utf-8 ") == plain)  // spaces trimmed
        #expect(sign("POST", "https://x.amazonaws.com/", "application/json") != plain)
        // A parameter without a value is still part of the request, and of what is signed.
        #expect(sign("POST", "https://x.amazonaws.com/?dry-run=", "application/json; charset=utf-8") != plain)
        let presigned = SigV4.presign(
            url: "wss://x.amazonaws.com/ws?dry-run=&session=1", credentials: exampleCredentials, region: "us-east-1",
            service: "transcribe", now: exampleTime)
        #expect(presigned.contains("&dry-run=&session=1&X-Amz-Signature="))
    }

    @Test func theSigningTimeIsUTCWhateverTheLocalTimeZone() {
        let before = ProcessInfo.processInfo.environment["TZ"]
        setenv("TZ", "Asia/Tokyo", 1)  // nine hours from UTC, no daylight saving
        tzset()
        let stamp = SigV4.stamp(exampleTime)
        if let before { setenv("TZ", before, 1) } else { unsetenv("TZ") }
        tzset()
        #expect(stamp.amzDate == "20150830T123600Z" && stamp.date == "20150830")
        // Just before midnight UTC is still the same day; a second later is the next.
        #expect(SigV4.stamp(unixSeconds: 1_440_979_199).amzDate == "20150830T235959Z")
        #expect(SigV4.stamp(unixSeconds: 1_440_979_200).date == "20150831")
    }

    @Test func presignedURLSortsTheQueryAndSignsTheSessionToken() {
        // The whole URL, for a query given out of order and temporary keys.
        // The signature is openssl over the canonical request with the token
        // in its query, not this code's own answer.
        let credentials = AWSCredentials(accessKey: exampleKey, secretKey: exampleSecret, sessionToken: "TOK/EN+")
        let url =
            "wss://transcribestreaming.us-east-1.amazonaws.com:8443/stream-transcription-websocket"
            + "?sample-rate=16000&language-code=en-US&media-encoding=pcm"
        let signed = SigV4.presign(url: url, credentials: credentials, region: "us-east-1", service: "transcribe", now: exampleTime)
        #expect(
            signed
                == "wss://transcribestreaming.us-east-1.amazonaws.com:8443/stream-transcription-websocket"
                + "?X-Amz-Algorithm=AWS4-HMAC-SHA256"
                + "&X-Amz-Credential=AKIDEXAMPLE%2F20150830%2Fus-east-1%2Ftranscribe%2Faws4_request"
                + "&X-Amz-Date=20150830T123600Z&X-Amz-Expires=300"
                + "&X-Amz-Security-Token=TOK%2FEN%2B&X-Amz-SignedHeaders=host"
                + "&language-code=en-US&media-encoding=pcm&sample-rate=16000"
                + "&X-Amz-Signature=57c1340b32bede0f43c950ee6105473c9e40023999dff198feea9d8ce1202d96")
    }

    @Test func presignedURLKnownAnswer() {
        // Same inputs through the AWS SDK's own query signer give this signature.
        let url =
            "wss://transcribestreaming.us-east-1.amazonaws.com:8443/stream-transcription-websocket"
            + "?language-code=en-US&media-encoding=pcm&sample-rate=16000"
        let signed = SigV4.presign(
            url: url, credentials: exampleCredentials, region: "us-east-1", service: "transcribe", now: exampleTime)
        #expect(signed.hasSuffix("X-Amz-Signature=0db9203a3b2901dd66d2a9542671dc1760207b2de6fb4c8ff9eec222bd938539"))
    }

    @Test func theSignedHostIsWhatTheClientSends() {
        // URLSession lower-cases the host and drops a default port; the signature must cover that form.
        func sign(_ url: String) -> String {
            signature(
                SigV4.signHeaders(
                    method: "POST", url: url, body: Data("{}".utf8), credentials: exampleCredentials, region: "us-east-1",
                    service: "bedrock", now: exampleTime))
        }
        let plain = sign("https://vpce-1.bedrock-runtime.us-east-1.vpce.amazonaws.com/model/m/converse")
        #expect(sign("https://VPCE-1.bedrock-runtime.us-east-1.vpce.amazonaws.com:443/model/m/converse") == plain)
        #expect(sign("https://vpce-1.bedrock-runtime.us-east-1.vpce.amazonaws.com:8443/model/m/converse") != plain)

        // The same for a WebSocket URL: 443 is the port a wss client leaves out.
        func presigned(_ url: String) -> String {
            SigV4.presign(url: url, credentials: exampleCredentials, region: "us-east-1", service: "transcribe", now: exampleTime)
                .components(separatedBy: "X-Amz-Signature=").last ?? ""
        }
        #expect(presigned("wss://Stream.example.amazonaws.com:443/ws") == presigned("wss://stream.example.amazonaws.com/ws"))
        #expect(presigned("wss://stream.example.amazonaws.com:8443/ws") != presigned("wss://stream.example.amazonaws.com/ws"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ScrubTests {
    @Test func errorTextIsScrubbed() {
        let body = Data(
            #"{"message": "User: arn:aws:iam::111122223333:user/someone with key AKIAIOSFODNN7EXAMPLE is not authorized"}"#.utf8)
        let text = Scrub.errorText(body)
        #expect(!text.contains("111122223333") && !text.contains("AKIAIOSFODNN7EXAMPLE") && text.contains("not authorized"))
        #expect(Scrub.errorText(Data("plain failure".utf8)) == "plain failure")
        #expect(Scrub.scrub(String(repeating: "x", count: 1000)).count == 400)
    }

    @Test func everyKindOfKeyIDIsMasked() {
        let secrets = [
            "AKIAIOSFODNN7EXAMPLE",  // long-term access key id
            "ASIAIOSFODNN7EXAMPLE",  // temporary access key id (SSO, assumed role)
            "AROAIOSFODNN7EXAMPLE",  // role id
            "AIDAIOSFODNN7EXAMPLE",  // user id
            "ABSKQmVkcm9ja0FQSUtleS1leGFtcGxlOm1hZGUrdXAvc2VjcmV0PT0=",  // Bedrock API key
        ]
        for secret in secrets {
            #expect(Scrub.scrub("The key \(secret) is not valid, said \(secret).") == "The key <key> is not valid, said <key>.")
        }
    }

    @Test func maskingComesBeforeCutting() {
        // Cut first, and the head of an id at the cut would stay readable.
        let cutInAnAccount = Scrub.scrub(String(repeating: "x", count: 390) + " 111122223333 is the account")
        let cutInAKey = Scrub.scrub(String(repeating: "x", count: 384) + " AKIAIOSFODNN7EXAMPLE is the key")
        #expect(cutInAnAccount.count == 400 && !cutInAnAccount.contains("1111"))
        #expect(cutInAKey.count == 400 && !cutInAKey.contains("AKIA"))
    }

    @Test func errorTextReadsTheMessageHoweverAWSSpellsIt() {
        #expect(
            Scrub.errorText(Data(#"{"Message": "User: arn:aws:iam::111122223333:user/x is not allowed"}"#.utf8))
                == "User: arn:aws:iam::<account>:user/x is not allowed")
        #expect(
            Scrub.errorText(Data(#"{"__type": "com.amazon.coral.service#UnrecognizedClientException"}"#.utf8))
                == "com.amazon.coral.service#UnrecognizedClientException")
        #expect(Scrub.errorText(Data(#"["not", "an", "object"]"#.utf8)) == #"["not", "an", "object"]"#)
        var odd = Data([0xFF, 0xFE])
        odd.append(Data(" gateway said no for account 111122223333".utf8))
        #expect(Scrub.errorText(odd).hasSuffix("gateway said no for account <account>"))
        let long = Data((#"{"message": ""# + String(repeating: "y", count: 500) + #""}"#).utf8)
        #expect(Scrub.errorText(long, limit: 300).count == 300)
    }
}
