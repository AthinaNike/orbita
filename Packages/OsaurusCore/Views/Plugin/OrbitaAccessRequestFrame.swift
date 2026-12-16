//
//  OrbitaAccessRequestFrame.swift
//  osaurus
//
//  Every access request card (a tool approval or a macOS permission) wears
//  this frame: an amber "RICHIESTA DI ACCESSO" bar and a thick amber edge,
//  so it is never mistaken for an ordinary message.
//

import SwiftUI

struct OrbitaAccessRequestFrame<Content: View>: View {
    /// Nome dell'agente che chiede l'accesso (VEGA se chiede l'orchestratore).
    var agentName: String = "VEGA"
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private static var amber: Color { Color(red: 1, green: 0xB5 / 255, blue: 0x47 / 255) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 13, weight: .bold))
                Text(verbatim: "RICHIESTA DI ACCESSO")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .tracking(1.8)
                Spacer(minLength: 8)
                Text(verbatim: "ORBITA · \(agentName.uppercased())")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .opacity(0.75)
            }
            .foregroundStyle(Color(red: 0x05 / 255, green: 0x08 / 255, blue: 0x0D / 255))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Self.amber)
            content()
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Self.amber.opacity(pulse ? 1 : 0.6), lineWidth: 3)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "Richiesta di accesso"))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}
