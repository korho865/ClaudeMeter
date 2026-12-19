//
//  ClaudeMeterApp.swift
//  ClaudeMeter
//
//  Created by Juho Korhonen on 19.12.2026.
//

import SwiftUI

@main
struct ClaudeMeterApp: App {
    @State private var store = UsageStore()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(store: store)
        } label: {
            MenuBarLabel(state: store.menuBarState, showPercent: true)
        }
        .menuBarExtraStyle(.window)
    }
}
