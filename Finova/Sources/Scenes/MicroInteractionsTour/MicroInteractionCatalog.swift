//
//  MicroInteractionCatalog.swift
//  Finova
//
//  The list the micro-interactions tour walks through, one item per page.
//

import Foundation

struct MicroInteractionItem: Equatable {
    enum Demo: Equatable {
        case buttonPress, tabSwitch, plusButton, typeChip, modeSegments, hideValues
        case saved, deleted, invalidInput, moneyRoll, chartScrub, daySlider, longPress
    }

    /// Also the stem of its strings: `microTour.<id>.title`, `.description`, `.where`.
    let id: String
    let demo: Demo
    /// Nil: the interaction is motion only.
    let haptic: HapticEvent?
    /// True when 2.0 already had it and this work only moved it onto the shared helper.
    let existedBefore: Bool

    var titleKey: String { "microTour.\(id).title" }
    var descriptionKey: String { "microTour.\(id).description" }
    var whereKey: String { "microTour.\(id).where" }
}

enum MicroInteractionCatalog {
    static let items: [MicroInteractionItem] = [
        .init(id: "buttonPress", demo: .buttonPress, haptic: nil, existedBefore: false),
        .init(id: "tabSwitch", demo: .tabSwitch, haptic: .selection, existedBefore: false),
        .init(id: "plusButton", demo: .plusButton, haptic: .tap, existedBefore: false),
        .init(id: "typeChip", demo: .typeChip, haptic: .selection, existedBefore: false),
        .init(id: "modeSegments", demo: .modeSegments, haptic: .selection, existedBefore: false),
        .init(id: "hideValues", demo: .hideValues, haptic: .tap, existedBefore: false),
        .init(id: "saved", demo: .saved, haptic: .saved, existedBefore: false),
        .init(id: "deleted", demo: .deleted, haptic: .deleted, existedBefore: false),
        .init(id: "invalidInput", demo: .invalidInput, haptic: .invalidInput, existedBefore: false),
        .init(id: "moneyRoll", demo: .moneyRoll, haptic: nil, existedBefore: true),
        .init(id: "chartScrub", demo: .chartScrub, haptic: .selection, existedBefore: true),
        .init(id: "daySlider", demo: .daySlider, haptic: .selection, existedBefore: true),
        .init(id: "longPress", demo: .longPress, haptic: .longPress, existedBefore: true),
    ]

    /// The string key that names an item's vibration on its page.
    static func hapticKey(_ event: HapticEvent?) -> String {
        switch event {
        case nil: return "microTour.haptic.none"
        case .selection: return "microTour.haptic.selection"
        case .tap: return "microTour.haptic.tap"
        case .longPress: return "microTour.haptic.longPress"
        case .saved: return "microTour.haptic.saved"
        case .deleted: return "microTour.haptic.deleted"
        case .invalidInput: return "microTour.haptic.invalidInput"
        case .warning: return "microTour.haptic.warning"
        }
    }
}
