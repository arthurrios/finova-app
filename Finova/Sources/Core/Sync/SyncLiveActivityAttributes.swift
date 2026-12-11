//
//  SyncLiveActivityAttributes.swift
//  Finova
//
//  The data the sync Live Activity shows. Shared by the app (which starts and updates the
//  activity) and the NituvaSyncActivity widget extension (which draws it). Keep it small: iOS
//  caps the size of each update.
//

import ActivityKit
import Foundation

struct SyncLiveActivityAttributes: ActivityAttributes {
    enum Kind: String, Codable, Hashable {
        case first
        case catchUp
        case move
    }

    enum Step: String, Codable, Hashable {
        case connecting
        case receiving
        case saving
        case sending
        case done
        case failed
    }

    struct ContentState: Codable, Hashable {
        /// "iCloud", "Google Drive". The current place is last.
        var places: [String]
        var kind: Kind
        var step: Step
        /// Items handled in this step (received, saved or sent).
        var count: Int
        /// Items in this step, 0 when not known.
        var total: Int
        /// 0...1, nil while the total is not known.
        var fraction: Double?

        var isFinished: Bool { step == .done || step == .failed }
    }
}
