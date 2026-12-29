//
//  CardsApp.swift
//  Cards
//
//  Created by Hild György on 2026. 04. 05..
//

import SwiftUI
#if os(iOS)
import WatchConnectivity
#endif

@MainActor
enum SharedMusiCardsModel {
    static let instance = MusiCardsAppModel()

    #if os(iOS)
    static let watchPlayback: WatchPlaybackCoordinator? = WCSession.isSupported()
        ? WatchPlaybackCoordinator(playback: instance.playbackController, details: instance.trackDetailStore)
        : nil
    #endif
}

@main
struct CardsApp: App {
    #if os(iOS)
    @StateObject private var appModel = SharedMusiCardsModel.instance
    @UIApplicationDelegateAdaptor(MusiCardsAppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        MusiCardsMacWindow()
        #else
        WindowGroup {
            ContentView(appModel: appModel)
        }
        #endif
    }
}

#if os(macOS)
@MainActor
enum HostedDeckCommands {
    static var selection = DeckSelection(activeID: MusiCardID.home, activeSlotIndex: MusiCardID.home.slotIndex)
}

private struct MusiCardsMacWindow: Scene {
    var body: some Scene {
        WindowGroup {
            if !HostedTestProcess.isRunning {
                ContentView(appModel: SharedMusiCardsModel.instance)
                    .frame(
                        width: MacWindowMetrics.contentSize.width,
                        height: MacWindowMetrics.contentSize.height
                    )
                    .containerBackground(.clear, for: .window)
                    .background(WindowAccessor())
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(
            width: MacWindowMetrics.contentSize.width,
            height: MacWindowMetrics.contentSize.height
        )
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(HostedTestProcess.isRunning ? .suppressed : .automatic)
        .commands {
            MacDeckCommands(selection: Binding(
                get: {
                    if HostedTestProcess.isRunning { return HostedDeckCommands.selection }
                    return SharedMusiCardsModel.instance.deckSelection
                },
                set: { selection in
                    if HostedTestProcess.isRunning {
                        HostedDeckCommands.selection = selection
                    } else {
                        SharedMusiCardsModel.instance.deckSelection = selection
                    }
                }
            ))
        }
    }
}
#endif

#if os(iOS)
final class MusiCardsAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = SharedMusiCardsModel.watchPlayback
        return true
    }

    /// Foldable displays and iPads rotate; conventional phones retain portrait.
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        if let window {
            if #available(iOS 27.1, *),
               !window.reservedRegions(kind: .division, options: .includeInactive).isEmpty {
                return .all
            }
        }
        return [.portrait, .portraitUpsideDown]
    }
}
#endif
