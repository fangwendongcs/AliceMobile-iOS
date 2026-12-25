//
//  ContentView.swift
//  AliceMobile
//
//  Created by 方文栋 on 2026/6/6.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = ChatViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        CompanionHomeView(viewModel: viewModel)
            .preferredColorScheme(.dark)
            .onAppear { viewModel.setActive(scenePhase == .active) }
            .onChange(of: scenePhase) { _, phase in viewModel.setActive(phase == .active) }
            .onDisappear { viewModel.setActive(false) }
    }
}

#Preview {
    ContentView()
}
