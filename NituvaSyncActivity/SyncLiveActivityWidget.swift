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
    // The card is always dark (like the Dynamic Island), in light and dark mode. The grays adapt to
    // the mode since 2.0, so they are pinned here: gray700 as the light-mode ink is the dark card,
    // gray100 the light text. Unpinned, dark mode turned the card light with light-gray text.
    private static let lightMode = UITraitCollection(userInterfaceStyle: .light)
    private static let darkMode = UITraitCollection(userInterfaceStyle: .dark)
    private static func pinned(_ color: UIColor, _ traits: UITraitCollection) -> Color {
        Color(uiColor: color.resolvedColor(with: traits))
    }

    static let accent = pinned(Colors.mainMagenta, darkMode)  // the accent made for dark surfaces
    static let good = Color(uiColor: Colors.brightGreen)
    static let bad = Color(uiColor: Colors.brightRed)
    static let background = pinned(Colors.gray700, lightMode)  // #0F0F0F
    static let text = pinned(Colors.gray100, lightMode)        // #F9FBF9
    static let secondary = pinned(Colors.gray400, lightMode)   // #A1A2A1, 7.5:1 on the card
    static let track = pinned(Colors.gray600, lightMode)       // #494A49

    static func lato(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "Lato-Bold" : "Lato-Regular", size: size)
    }

    static func tint(_ step: SyncLiveActivityAttributes.Step) -> Color {
        switch step {
        case .done: return good
        case .failed: return bad
        default: return accent
        }
    }

    static func tint(_ state: SyncLiveActivityAttributes.ContentState) -> Color { tint(state.step) }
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
                    SyncCloudRows(state: state)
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
            }
            SyncCloudRows(state: state)
        }
        .padding(16)
    }
}

/// One row per cloud: name and step on one line, its % on the right, its own bar under it.
struct SyncCloudRows: View {
    let state: SyncLiveActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(state.clouds, id: \.place) { cloud in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(verbatim: cloud.place)
                            .font(Style.lato(13, bold: true))
                            .foregroundStyle(Style.text)
                        Text(cloud.detail)
                            .font(Style.lato(13))
                            .foregroundStyle(Style.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let percent = cloud.percentText {
                            Text(percent)
                                .font(Style.lato(13, bold: true))
                                .foregroundStyle(Style.text)
                                .monospacedDigit()
                        }
                    }
                    SyncProgressBar(fraction: cloud.step == .done ? 1 : cloud.fraction, step: cloud.step)
                }
            }
            if let detail = state.detail, state.clouds.count > 1 || state.step == .failed {
                Text(detail)
                    .font(Style.lato(12))
                    .foregroundStyle(Style.secondary)
                    .lineLimit(2)
            }
        }
    }
}

/// The bar fills from `fraction`; it stays empty while the total is not known (the text counts).
struct SyncProgressBar: View {
    let fraction: Double?
    let step: SyncLiveActivityAttributes.Step

    var body: some View {
        ProgressView(value: fraction ?? 0)
        .progressViewStyle(.linear)
        .tint(Style.tint(step))
        .background(Style.track.clipShape(Capsule()))
    }
}

/// The Dynamic Island's small right side: a ring with the lower of the clouds' fractions, or a
/// check / warning when finished. Each cloud's own % is in the rows (lock screen, expanded island).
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
