import SwiftUI
import UIKit

@main
struct BikeNavApp: App {
    @UIApplicationDelegateAdaptor(BikeNavAppDelegate.self) private var appDelegate


    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}


final class BikeNavAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == OSMPreparation.identifier else {
            completionHandler()
            return
        }
        OSMPreparation.shared.handleBackgroundEvents(completion: completionHandler)
    }
}
