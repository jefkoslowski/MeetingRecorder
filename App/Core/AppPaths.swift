import Foundation

/// Where the app keeps its files. One place, so a demo build can point both at a scratch folder.
enum AppPaths {
    static var applicationSupport: URL {
        #if DEMO_MODE
        return DemoMode.supportRoot
        #else
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
    }

    static var meetingsRoot: URL {
        #if DEMO_MODE
        return DemoMode.meetingsRoot
        #else
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Meetings", isDirectory: true)
        #endif
    }
}
