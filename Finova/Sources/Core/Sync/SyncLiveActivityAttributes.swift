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
        /// The other cloud runs first; this one waits for its turn.
        case waiting
        case connecting
        /// A second cloud's first read on a device that already has the data: no count.
        case checking
        case receiving
        case saving
        case sending
        case done
        case failed
    }

    /// One cloud's row.
    struct Cloud: Codable, Hashable {
        /// "iCloud", "Google Drive".
        var place: String
        var step: Step
        /// Items handled in this step (received, saved or sent).
        var count: Int = 0
        /// Items in this step, 0 when not known.
        var total: Int = 0
        /// 0...1, nil while the total is not known.
        var fraction: Double?

        var isFinished: Bool { step == .done || step == .failed }
    }

    /// Kept small: iOS caps each update at 4 KB. Two clouds take about 200 bytes.
    struct ContentState: Codable, Hashable {
        var kind: Kind
        /// Every cloud of the pass, in the order they run.
        var clouds: [Cloud]

        var places: [String] { clouds.map(\.place) }

        /// The cloud that runs now, else the last one.
        var current: Cloud? {
            clouds.first { !$0.isFinished && $0.step != .waiting } ?? clouds.first { !$0.isFinished } ?? clouds.last
        }

        /// The whole pass: the running cloud's step; done or failed when every cloud ended.
        var step: Step {
            guard clouds.allSatisfy(\.isFinished) else {
                guard let step = current?.step else { return .connecting }
                return step == .waiting ? .connecting : step
            }
            return clouds.contains { $0.step == .failed } ? .failed : .done
        }

        var isFinished: Bool { step == .done || step == .failed }

        /// The lower of the clouds' fractions (the compact Dynamic Island). A waiting cloud counts
        /// as 0 and a done one as 1; a failed one and one without a total do not count.
        var fraction: Double? {
            clouds.compactMap { cloud -> Double? in
                switch cloud.step {
                case .waiting: return 0
                case .done: return 1
                case .failed: return nil
                default: return cloud.fraction
                }
            }.min()
        }
    }
}
