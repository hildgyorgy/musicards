//
//  SearchCardHeaderView.swift
//  MusiCards
//
//  Created by Hild György on 2026. 04. 07..
//

import SwiftUI
#if os(iOS)
import VisionKit
#endif

struct SearchScopeControl: View {
    @Binding var scope: SearchScope
    let onChange: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Text("MY LIBRARY")
                .lineLimit(1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.65 : 1)
            Toggle("", isOn: Binding(
                get: { scope == .libraryAndMusicBrainz },
                set: { newValue in
                    scope = newValue ? .libraryAndMusicBrainz : .libraryOnly
                    onChange()
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(.blue)
            Text("MUSICBRAINZ")
                .lineLimit(1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.65 : 1)
        }
        .font(.system(.footnote, design: .monospaced))
        .tracking(1.4)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Search scope")
        .accessibilityValue(scope == .libraryOnly ? "In my library" : "In MusicBrainz")
    }
}

struct SearchCardHeaderView: View {
    @ObservedObject var viewModel: SearchViewModel
    let isShazamListening: Bool
    let onShazamTapped: () -> Void
    let onTapCurrentArtist: () -> Void
    let onBarcodeScanned: (String) -> Void
    let shazamStatusMessage: String?

    @FocusState private var isSearchFocused: Bool
    @State private var isShowingBarcodeScanner = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isReleaseGroupMode: Bool {
        if case .releaseGroupResults = viewModel.mode { return true }
        return false
    }
    
    private var searchPlaceholder: String {
    #if os(iOS)
        isShazamListening ? "Listening…" : "Artist, release"
    #else
        "Artist, release"
    #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            HStack(spacing: 8) {
#if os(iOS)
                Button {
                    onShazamTapped()
                } label: {
                    Image("shazam_icon")
                        .renderingMode(Image.TemplateRenderingMode.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundColor(Color.blue)
                        .frame(width: 18, height: 18)
                        .scaleEffect(isShazamListening ? 1.2 : 1.0)
                        .opacity(isShazamListening ? 1.0 : 1.0)
                        .animation(
                            isShazamListening
                            ? Animation.easeInOut(duration: 0.75).repeatForever(autoreverses: true)
                            : Animation.default,
                            value: isShazamListening
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isShazamListening)
                .accessibilityLabel("Identify song with Shazam")
#else
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
#endif

                if isReleaseGroupMode {
                    Button {
                        viewModel.switchToSearch()
                        isSearchFocused = true
                    } label: {
                        HStack {
                            Text("New search")
                                .font(.callout)
                                .foregroundStyle(.secondary)

                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                } else {
                    TextField(searchPlaceholder, text: $viewModel.searchQuery)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled(true)
#if os(iOS)
                        .keyboardType(.default)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
#endif
                        .focused($isSearchFocused)

                    if !viewModel.searchQuery.isEmpty {
                        Button {
                            viewModel.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                #if os(iOS)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                                #endif
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .transition(.opacity)
                    }
                }
#if os(iOS)
                Button {
                    isShowingBarcodeScanner = true
                } label: {
                    Image(systemName: "barcode.viewfinder")
                        .foregroundStyle(.tint)
                        .font(.callout)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isShazamListening ? 0.35 : 1.0)
                .disabled(isShazamListening)
                .accessibilityLabel("Scan barcode")
#endif
            }
            #if os(iOS)
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            #else
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            #endif
            .background(
                Capsule()
                    .fill(
                        colorScheme == .dark
                        ? AppStyle.boxBackgroundDark
                        : AppStyle.boxBackgroundLight
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                colorScheme == .dark
                                ? AppStyle.strokeDark
                                : AppStyle.strokeLight,
                                lineWidth: 0.5
                            )
                    )
            )

            #if os(iOS)
            if let shazamStatusMessage {
                Text(shazamStatusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            #endif

            if viewModel.showsSearchScopeControl && !isReleaseGroupMode {
                SearchScopeControl(
                    scope: $viewModel.searchScope,
                    onChange: { viewModel.searchScopeDidChange() }
                )
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
            }

            Spacer().frame(height: dynamicTypeSize.isAccessibilitySize ? 12 : 32)

            if isReleaseGroupMode {
                Text(viewModel.displayTitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

                Button {
                    onTapCurrentArtist()
                } label: {
                    Text(viewModel.displayArtist)
                        .font(.title3)
                        .foregroundStyle(.blue)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .onChange(of: viewModel.searchQuery) { _, _ in
            viewModel.queryDidChange()
        }
#if os(iOS)
        .sheet(isPresented: $isShowingBarcodeScanner) {
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                BarcodeScannerView { code in
                    isShowingBarcodeScanner = false
                    onBarcodeScanned(code)
                }
            } else {
                VStack(spacing: 16) {
                    Text("Barcode scanning is not available on this device.")
                        .multilineTextAlignment(.center)

                    Button("Close") {
                        isShowingBarcodeScanner = false
                    }
                }
                .padding()
            }
        }
#endif
    }
}
