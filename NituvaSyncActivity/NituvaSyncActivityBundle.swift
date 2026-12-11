//
//  NituvaSyncActivityBundle.swift
//  NituvaSyncActivity
//
//  The widget extension that draws the sync Live Activity. It has no home-screen widgets.
//

import SwiftUI
import WidgetKit

@main
struct NituvaSyncActivityBundle: WidgetBundle {
    var body: some Widget {
        SyncLiveActivityWidget()
    }
}
