//
//  ContentView.swift
//  Geilo1982
//
//  Created by Christian Gomnaes on 05/04/2026.
//

import SpriteKit
import SwiftUI

// MARK: - Root View

/// Uses `SpriteView` + explicit `GeometryReader` sizes. Embedding `SKView` via
/// `UIViewRepresentable` often receives a 0×0 proposal on iPhone, so only the SwiftUI overlay appeared.
struct ContentView: View {
    @StateObject private var scoreModel = GameScoreModel()
    @State private var gameScene: Geilo1982Scene?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topTrailing) {
                Color.black
                    .frame(width: size.width, height: size.height)

                if let gameScene {
                    SpriteView(scene: gameScene, isPaused: false, options: [.allowsTransparency])
                        .frame(width: size.width, height: size.height)
                        .clipped()
                }

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(scoreModel.score) kr")
                        .font(.title3.monospacedDigit().bold())
                        .foregroundStyle(.yellow)

                    if !scoreModel.lastResult.isEmpty {
                        Text(scoreModel.lastResult)
                            .font(.caption.bold())
                            .foregroundStyle(
                                scoreModel.lastResult.hasPrefix("+") ? .green : .red
                            )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                .padding(.trailing, 12)
                .padding(.top, 6)
            }
            .frame(width: size.width, height: size.height)
            .onAppear { syncScene(to: size) }
            .onChange(of: size) { _, new in syncScene(to: new) }
        }
        .ignoresSafeArea()
    }

    private func syncScene(to size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }

        if let existing = gameScene {
            existing.scoreModel = scoreModel
            if abs(existing.size.width - size.width) > 1
                || abs(existing.size.height - size.height) > 1
            {
                existing.rebuild(for: size)
            }
        } else {
            let s = Geilo1982Scene(size: size)
            s.scoreModel = scoreModel
            gameScene = s
        }
    }
}

#Preview {
    ContentView()
}
