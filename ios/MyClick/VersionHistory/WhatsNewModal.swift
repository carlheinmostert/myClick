// MyClick/VersionHistory/WhatsNewModal.swift
import SwiftUI

/// The major-release forced "What's New" screen — a full-screen cover shown once on the first launch after a
/// major update, dismissed with a single "Continue". Monochrome; the only accent is the blue Continue button
/// and the small feature glyphs. Copy comes straight from the ledger entry (already sanitized, founder-voice).
struct WhatsNewModal: View {
    let entry: ReleaseEntry
    let onContinue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // A61 — the shared mark in its small-caps label treatment. The case is applied INSIDE the
                    // wordmark: `.textCase(.uppercase)` does not reach into an AttributedString, so setting it
                    // here would have left the mark mixed-case while looking like it had been handled.
                    MyClickWordmark(font: .system(size: 13, weight: .bold),
                                    leadingColor: .secondary,
                                    uppercased: true,
                                    kerning: 1.2)
                        .padding(.bottom, 10)

                    (Text("What's New in ")
                        .foregroundStyle(.primary)
                     + Text(entry.version)
                        .foregroundStyle(Color.accentColor))
                        .font(.system(size: 34, weight: .heavy, design: .default))
                        .padding(.bottom, 6)

                    if let headline = entry.headline, !headline.isEmpty {
                        Text(headline)
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 30)
                    } else {
                        Color.clear.frame(height: 20)
                    }

                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(Array(entry.new.enumerated()), id: \.offset) { _, note in
                            FeatureRow(text: note)
                        }
                        if !entry.fixed.isEmpty {
                            ForEach(Array(entry.fixed.enumerated()), id: \.offset) { _, note in
                                FeatureRow(text: note, glyph: "wrench.and.screwdriver")
                            }
                        }
                    }
                }
                .padding(.horizontal, 30)
                .padding(.top, 60)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack {
                Button(action: onContinue) {
                    Text("Continue")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Color.accentColor)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) { Divider() }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .interactiveDismissDisabled(true)
    }
}

/// One feature line in the modal: an accent glyph plus the sanitized ledger bullet.
private struct FeatureRow: View {
    let text: String
    var glyph: String = "sparkles"

    var body: some View {
        HStack(alignment: .top, spacing: 15) {
            Image(systemName: glyph)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(.primary.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        }
    }
}
