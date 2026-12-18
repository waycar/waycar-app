import SwiftUI

/// A connected Host's live transport: an accent-violet MOSH once a probe proved mosh,
/// grey SSH while SSH is the backbone, a spinner while a forced re-probe
/// runs. Shown in the Hosts list row and on the Host's details page.
struct MoshTransportBadge: View {
    let state: ConsoleStore.MoshHostCapsuleState

    var body: some View {
        Group {
            switch state {
            case .testing:
                ProgressView()
                    .controlSize(.mini)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
            case .available:
                HostRowBadge(text: "MOSH", tint: Color.accentColor)
            case .unavailable, .untested, .userChoseSSH:
                HostRowBadge(text: "SSH", tint: .secondary, style: .muted)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        switch state {
        case .testing: "Testing mosh"
        case .available: "Connected over mosh"
        case .untested: "Connected over SSH"
        case .unavailable, .userChoseSSH:
            "Connected over SSH. \(MoshExplanation(state: state)?.title ?? "")"
        }
    }
}

/// Why a Host's sessions use SSH instead of mosh, and the one step that
/// fixes it, in the words the Host page and the Host form show.
struct MoshExplanation: Equatable {
    enum Tone: Equatable {
        /// Something on the Host or the network keeps mosh out.
        case problem
        /// Nothing is wrong: not tested yet, or the user's choice.
        case note
    }

    let title: String
    /// One short line; Markdown, so commands read as code.
    let fix: String
    let tone: Tone

    init(_ reason: MoshUnavailableReason) {
        switch reason {
        case .notInstalled:
            self.init(
                "Mosh isn't installed on this Host.",
                fix: "Install it on the Host, for example with `sudo apt install mosh` "
                    + "or `brew install mosh`.")
        case .noUTF8Locale:
            self.init(
                "This Host has no UTF-8 locale for mosh.",
                fix: "Add one on the Host, for example with `sudo locale-gen en_US.UTF-8`.")
        case .udpBlocked:
            self.init(
                "Mosh can't get through on this network.",
                fix: "Let UDP ports 60000 to 61000 reach the Host, or try another network.")
        case .serverDidNotStart:
            self.init(
                "mosh-server didn't start on this Host.",
                fix: "Run `mosh-server new` on the Host to see why.")
        case .unsupported:
            self.init(
                "Waycar doesn't use mosh with this Host's runtime yet.",
                fix: "Agent sessions use SSH, so there's nothing to test.", tone: .note)
        }
    }

    /// What a connected Host's transport says; nil for MOSH and while a
    /// retest runs.
    init?(state: ConsoleStore.MoshHostCapsuleState) {
        switch state {
        case .available, .testing:
            return nil
        case .untested:
            self.init(
                "Mosh hasn't been tested on this network yet.",
                fix: "Tap Test Mosh Support to test it now.", tone: .note)
        case .userChoseSSH:
            self.init(
                "You chose SSH for this Host.",
                fix: "Tap Test Mosh Support to try mosh again.", tone: .note)
        case .unavailable(let reason?):
            self.init(reason)
        case .unavailable(.none):
            self.init(
                "Mosh didn't work on this connection.",
                fix: "Tap Test Mosh Support to try again.")
        }
    }

    private init(_ title: String, fix: String, tone: Tone = .problem) {
        self.title = title
        self.fix = fix
        self.tone = tone
    }
}

/// One `MoshExplanation`, styled like a Preflight row: the status and its
/// fix-it line, whose commands can be selected and copied.
struct MoshExplanationRow: View {
    let explanation: MoshExplanation

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                switch explanation.tone {
                case .problem:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Brand.Colors.warn)
                case .note:
                    Image(systemName: "circle.dashed")
                        .foregroundStyle(.secondary)
                }
                Text(explanation.title)
            }
            Text((try? AttributedString(markdown: explanation.fix)) ?? AttributedString(explanation.fix))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
