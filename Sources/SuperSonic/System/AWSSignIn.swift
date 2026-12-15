// What the app needs to know about AWS on this Mac: which profiles exist
// and whether a sign-in can be found for one. SonicKit does the real work;
// the app codes against this protocol and the composition root adapts.
import Foundation
import SuperSonicTypes

struct SignInReport: Equatable, Sendable {
    /// True when keys were found. Whether AWS accepts them is only known once a session starts.
    let found: Bool
    /// One plain sentence: where the sign-in came from, or what to run to get one (commands in backticks).
    let message: String
}

protocol AWSSignInChecking: Sendable {
    /// Profile names found on this Mac. Names only.
    func profileNames() -> [String]
    /// Looks for a sign-in without calling AWS. May take a second: it can run the AWS CLI.
    func check(_ settings: AWSSettings) async -> SignInReport
}

/// Fixed answers, for pictures, the smoke run and tests. The names are made up.
struct FixedSignIn: AWSSignInChecking {
    var names = ["default", "demo", "sandbox"]
    var found = true

    func profileNames() -> [String] { names }

    func check(_ settings: AWSSettings) async -> SignInReport { report(settings) }

    func report(_ settings: AWSSettings) -> SignInReport {
        let profile = settings.profile ?? "default"
        if found {
            return SignInReport(found: true, message: "AWS sign-in found: the AWS CLI, profile \(profile), good for another 52 minutes.")
        }
        let flag = profile == "default" ? "" : " --profile \(profile)"
        return SignInReport(
            found: false,
            message: "No AWS sign-in was found for the profile \(profile). In Terminal, run `aws sso login\(flag)` "
                + "(IAM Identity Center) or `aws configure\(flag)` (access keys), then try again.")
    }
}
