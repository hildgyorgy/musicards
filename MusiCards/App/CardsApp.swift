//
//  CardsApp.swift
//  Cards
//
//  Created by Hild György on 2026. 04. 05..
//

import SwiftUI

@MainActor
enum SharedMusiCardsModel {
    static let instance = MusiCardsAppModel()
}

@main
struct CardsApp: App {
    #if os(iOS)
    @StateObject private var appModel = SharedMusiCardsModel.instance
    @UIApplicationDelegateAdaptor(DeviceOrientationDelegate.self) private var orientationDelegate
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
/// Foldable displays and iPads rotate; conventional phones retain portrait.
final class DeviceOrientationDelegate: NSObject, UIApplicationDelegate {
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
