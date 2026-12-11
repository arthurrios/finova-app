//
//  Haptics.swift
//  Finova
//
//  One place that decides how the phone answers a touch.
//

import UIKit

/// What happened, in the app's words. Call sites name the moment; `pattern` decides the feel, so the
/// same moment buzzes the same way on every screen.
enum HapticEvent: CaseIterable {
    /// A value moved to the next step: a tab, a segment, an income/expense chip, a chart point.
    case selection
    /// A light, confirming tap on a control that does something at once (the + button, the eye).
    case tap
    /// A press that opens something heavier, such as a long press on the balance.
    case longPress
    /// A write the user asked for has landed: a transaction or an allocation saved.
    case saved
    /// Something the user removed is gone.
    case deleted
    /// The user tried to go on with input the app cannot accept.
    case invalidInput
    /// A soft alert after the user's own action, such as an expense that tips a budget over.
    case warning

    var pattern: HapticPattern {
        switch self {
        case .selection: return .selection
        case .tap: return .impact(.light, intensity: 0.7)
        case .longPress: return .impact(.medium, intensity: 1)
        case .saved: return .notification(.success)
        case .deleted: return .impact(.rigid, intensity: 0.8)
        case .invalidInput: return .notification(.error)
        case .warning: return .notification(.warning)
        }
    }

    /// Outcome events (`saved`, `deleted`, `invalidInput`, `warning`) win over the small taps that
    /// lead to them: the tap on "Save" must not blur the success that follows it.
    var isOutcome: Bool {
        switch self {
        case .saved, .deleted, .invalidInput, .warning: return true
        case .selection, .tap, .longPress: return false
        }
    }
}

enum HapticPattern: Equatable {
    case selection
    case impact(UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat)
    case notification(UINotificationFeedbackGenerator.FeedbackType)
}

protocol HapticEngine: AnyObject {
    func play(_ pattern: HapticPattern)
}

/// The UIKit generators. iOS itself skips them when the user turned System Haptics off, in Low
/// Power Mode on some models, and while the camera records, so the app adds no setting of its own.
final class SystemHapticEngine: HapticEngine {
    private let selectionGenerator = UISelectionFeedbackGenerator()
    private let notificationGenerator = UINotificationFeedbackGenerator()
    private var impactGenerators: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]

    func play(_ pattern: HapticPattern) {
        switch pattern {
        case .selection:
            selectionGenerator.selectionChanged()
            selectionGenerator.prepare()
        case .impact(let style, let intensity):
            let generator = impactGenerators[style] ?? UIImpactFeedbackGenerator(style: style)
            impactGenerators[style] = generator
            generator.impactOccurred(intensity: intensity)
            generator.prepare()
        case .notification(let type):
            notificationGenerator.notificationOccurred(type)
            notificationGenerator.prepare()
        }
    }
}

/// Plays `HapticEvent`s with two rules that keep the phone calm:
/// - the same event twice inside `repeatInterval` plays once (three invalid fields on one "Save"
///   buzz once, a fast scrub does not rattle);
/// - for `outcomeShadow` after an outcome, small taps are dropped so they cannot blur it.
///
/// Callers never vibrate for passive events (data loading, a sync landing, a timer). That rule
/// lives at the call sites: only user actions call `Haptics.play`.
enum Haptics {
    static var engine: HapticEngine = SystemHapticEngine()
    /// Seconds since boot. Tests swap it for a fixed clock.
    static var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    static let repeatInterval: TimeInterval = 0.08
    static let outcomeShadow: TimeInterval = 0.25

    private static var lastPlayed: [HapticEvent: TimeInterval] = [:]
    private static var lastOutcome: TimeInterval = -.infinity

    /// Plays `event` now. Safe from any thread: work hops to main.
    static func play(_ event: HapticEvent) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { play(event) }
            return
        }
        guard shouldPlay(event) else { return }
        engine.play(event.pattern)
    }

    /// The throttle on its own, so tests can check it without a phone.
    static func shouldPlay(_ event: HapticEvent) -> Bool {
        let time = now()
        if let last = lastPlayed[event], time - last < repeatInterval { return false }
        if !event.isOutcome, time - lastOutcome < outcomeShadow { return false }
        lastPlayed[event] = time
        if event.isOutcome { lastOutcome = time }
        return true
    }

    /// Clears the throttle memory. Tests only.
    static func resetThrottle() {
        lastPlayed = [:]
        lastOutcome = -.infinity
    }
}
