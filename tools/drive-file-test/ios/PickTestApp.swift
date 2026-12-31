//
//  The iPhone half of tools/drive-file-test: a one-screen Simulator app, not part of Nituva.
//  It asks the member to pick the owner's files in Google's mobile page, then reads them.
//
//  Launch arguments: -clientId <iOS client id> -iphone ID1,ID2 -android ID1,ID2
//  "Pick" picks the iphone files. "Read Android's files" reads files picked on Android before.
//

import AuthenticationServices
import SwiftUI

@main
struct PickTestApp: App {
    var body: some Scene { WindowGroup { PickTestView() } }
}

final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }
}

struct PickTestView: View {
    @State private var lines: [String] = []
    @State private var session: ASWebAuthenticationSession?
    private let anchor = Anchor()
    private let values = UserDefaults.standard

    private func ids(_ name: String) -> [String] {
        (values.string(forKey: name) ?? "").split(separator: ",").map(String.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Nituva Drive test").font(.title2.bold())
            Button("1. Pick all 8 files") { open(files: ids("iphone"), pick: true) }
            Button("2. Read Android's files (no pick)") { open(files: ids("android"), pick: false) }
            ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element).font(.callout.monospaced()) }
            Spacer()
        }
        .buttonStyle(.borderedProminent)
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func say(_ line: String) {
        NSLog("NituvaPickTest %@", line)
        DispatchQueue.main.async { lines.append(line) }
    }

    private func open(files: [String], pick: Bool) {
        guard let clientId = values.string(forKey: "clientId"), !files.isEmpty else { return say("FAIL no launch arguments") }
        let request = SignInRequest(clientId: clientId, pickFiles: pick ? files : [], loginHint: nil)
        let page = ASWebAuthenticationSession(url: request.url, callbackURLScheme: request.scheme) { url, error in
            guard let url else { return say("STOPPED \(error.map { "\($0)" } ?? "no reply")") }
            DispatchQueue.global().async {
                do {
                    let (code, picked) = try request.read(url)
                    let member = try redeem(code, request: request, label: "member")
                    if pick { say("picked \(picked.intersection(files).count) of \(files.count)") }
                    let answers = try files.map { try member.read($0).status }
                    say("\(answers.allSatisfy { $0 == 200 } ? "PASS" : "FAIL") read answers \(answers)")
                    // The iphone files are shared as View only: a change must be refused.
                    let change = try member.call("PATCH", "upload/drive/v3/files/\(ids("iphone")[0])",
                                                 query: ["uploadType": "media"], text: "must not work")
                    let errors = (object(change.body)["error"] as? [String: Any])?["errors"] as? [[String: Any]]
                    let reason = errors?.first?["reason"] as? String ?? "none"
                    // 403 alone is not enough: appNotAuthorizedToFile would only mean "not picked".
                    say("\(reason == "insufficientFilePermissions" ? "PASS" : "FAIL") View only: \(change.status) \(reason)")
                } catch { say("FAIL \(error)") }
            }
        }
        page.presentationContextProvider = anchor
        session = page
        if !page.start() { say("FAIL the page did not open") }
    }
}
