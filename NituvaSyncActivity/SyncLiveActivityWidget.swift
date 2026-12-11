//
//  SyncLiveActivityWidget.swift
//  NituvaSyncActivity
//
//  Lock screen + Dynamic Island for big sync runs. Colors and the Lato font come from the app's
//  design system (Colors.swift and Resources/Lato are shared with this target).
//

import ActivityKit
import SwiftUI
import WidgetKit

private enum Style {
    static let accent = Color(uiColor: Colors.mainMagenta)
    static let good = Color(uiColor: Colors.brightGreen)
    static let bad = Color(uiColor: Colors.brightRed)
    static let background = Color(uiColor: Colors.gray700)
    static let text = Color(uiColor: Colors.gray100)
    static let secondary = Color(uiColor: Colors.gray400)
    static let track = Color(uiColor: Colors.gray600)

    static func lato(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "Lato-Bold" : "Lato-Regular", size: size)
    }

    static func tint(_ state: SyncLiveActivityAttributes.ContentState) -> Color {
        switch state.step {
        case .done: return good
        case .failed: return bad
        default: return accent
        }
    }
}

struct SyncLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SyncLiveActivityAttributes.self) { context in
            SyncLockScreenView(state: context.state)
                .activityBackgroundTint(Style.background)
                .activitySystemActionForegroundColor(Style.text)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: state.symbol)
                        .font(.title2)
                        .foregroundStyle(Style.tint(state))
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let percent = state.percentText {
                        Text(percent)
                            .font(Style.lato(17, bold: true))
                            .foregroundStyle(Style.text)
                            .monospacedDigit()
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(state.title)
                            .font(Style.lato(15, bold: true))
                            .foregroundStyle(Style.text)
                            .lineLimit(1)
                        Text(verbatim: "Nituva · \(state.placesText)")
                            .font(Style.lato(12))
                            .foregroundStyle(Style.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        SyncProgressBar(state: state)
                        Text(state.detail)
                            .font(Style.lato(13))
                            .foregroundStyle(Style.secondary)
                            .monospacedDigit()
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: state.symbol)
                    .foregroundStyle(Style.tint(state))
            } compactTrailing: {
                SyncCompactProgress(state: state)
            } minimal: {
                SyncCompactProgress(state: state)
            }
            .keylineTint(Style.accent)
        }
    }
}

struct SyncLockScreenView: View {
    let state: SyncLiveActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: state.symbol)
                    .font(.title2)
                    .foregroundStyle(Style.tint(state))
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(Style.lato(16, bold: true))
                        .foregroundStyle(Style.text)
                        .lineLimit(1)
                    Text(verbatim: "Nituva · \(state.placesText)")
                        .font(Style.lato(13))
                        .foregroundStyle(Style.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let percent = state.percentText {
                    Text(percent)
                        .font(Style.lato(20, bold: true))
                        .foregroundStyle(Style.text)
                        .monospacedDigit()
                }
            }
            SyncProgressBar(state: state)
            Text(state.detail)
                .font(Style.lato(13))
                .foregroundStyle(Style.secondary)
                .monospacedDigit()
                .lineLimit(2)
        }
        .padding(16)
    }
}

/// The bar fills from `fraction`; it stays empty while the total is not known (the text counts).
struct SyncProgressBar: View {
    let state: SyncLiveActivityAttributes.ContentState

    var body: some View {
        ProgressView(value: state.fraction ?? 0)
        .progressViewStyle(.linear)
        .tint(Style.tint(state))
        .background(Style.track.clipShape(Capsule()))
    }
}

/// The Dynamic Island's small right side: a ring, or a check / warning when finished.
struct SyncCompactProgress: View {
    let state: SyncLiveActivityAttributes.ContentState

    var body: some View {
        switch state.step {
        case .done:
            Image(systemName: "checkmark").foregroundStyle(Style.good)
        case .failed:
            Image(systemName: "exclamationmark").foregroundStyle(Style.bad)
        default:
            ProgressView(value: state.fraction ?? 0)
                .progressViewStyle(.circular)
                .tint(Style.accent)
                .frame(width: 18, height: 18)
        }
    }
}
