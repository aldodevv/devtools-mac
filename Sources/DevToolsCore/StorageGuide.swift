import Foundation

public enum StorageOwner: Equatable, Sendable {
    case app(String)
    /// The name points to an app or tool that is not installed any more, as far as can be told.
    case missing(String)
    case macOS
    case none
}

/// What an item is, and what happens without it. Written for the person who has to decide.
public struct StorageFacts: Equatable, Sendable {
    public let what: String, effect: String
    public init(_ what: String, _ effect: String) { self.what = what; self.effect = effect }
}

/// The one command that runs with administrator rights. Names are quoted, so nothing in them is ever run.
public enum AdminRemove {
    public static func shell(_ paths: [String]) -> String {
        "/bin/rm -rf -- " + paths.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
    public static func script(_ paths: [String]) -> String {
        let s = shell(paths).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(s)\" with prompt \"DevTools wants to delete \(paths.count) \(paths.count == 1 ? "item" : "items") for good.\" with administrator privileges"
    }
}

public enum StorageGuide {
    /// Folders that hold one entry for each app.
    static let perApp = ["Containers", "Group Containers", "Application Support", "Caches", "Logs", "Preferences", "HTTPStorages", "WebKit", "Cookies",
                         "Saved Application State", "Application Scripts", "LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools"]

    /// The per-app folder and the entry in it that a path belongs to, at any depth.
    public static func entry(_ path: String, home: String) -> (folder: String, name: String)? {
        let base = path.hasPrefix(home + "/Library/") ? home + "/Library/" : "/Library/"
        guard path.hasPrefix(base) else { return nil }
        var r = path.dropFirst(base.count).split(separator: "/").map(String.init)
        if r.count >= 3, r[0] == "Preferences", r[1] == "ByHost" { r.remove(at: 1) }
        guard r.count >= 2, perApp.contains(r[0]) else { return nil }
        return (r[0], r[1])
    }
    /// The bundle ID inside an entry name, without a team prefix or file ending. Nil for plain names.
    public static func bundleID(_ entry: String) -> String? {
        var s = entry
        for x in [".plist", ".savedState", ".binarycookies"] where s.hasSuffix(x) { s.removeLast(x.count) }
        if s.hasPrefix("group.") { s.removeFirst(6) }
        let p = s.split(separator: ".")
        if let t = p.first, t.count == 10, t.allSatisfy({ $0.isUppercase || $0.isNumber }) { s = String(s.dropFirst(11)); if s.hasPrefix("group.") { s.removeFirst(6) } }
        return s.split(separator: ".").count >= 3 ? s : nil
    }
    /// Folder names that many apps share say nothing about who owns them.
    public static func isShared(_ name: String) -> Bool { perApp.contains(name) || sharedFolders.contains(name) }
    /// Clearing these costs nothing, so there is no reason to suggest removing more.
    public static func disposable(_ path: String, home: String) -> Bool {
        if StoragePolicy.rule(path, home: home) == .safe { return true }
        return entry(path, home: home).map { ["Caches", "Logs"].contains($0.folder) } ?? false
    }

    /// Folders in ~/Library that macOS keeps for itself.
    static let macFolders: [String: StorageFacts] = {
        let ai = StorageFacts("What macOS learned for suggestions and Apple Intelligence", "Suggestions start from zero. macOS builds it again over the next days")
        let account = StorageFacts("Accounts and identity for iCloud, iMessage and FaceTime", "You may be signed out of Apple services and have to verify this Mac again")
        let store = StorageFacts("Purchases and media accounts of Apple services", "Music, TV and the App Store may ask you to sign in again")
        let models = StorageFacts("Models and languages that macOS downloaded", "macOS downloads them again when it needs them")
        let settings = StorageFacts("Settings and state of a macOS service", "That service starts with its defaults. Some settings may be lost")
        let sync = { (n: String) in StorageFacts("The \(n) database of this Mac", "\(n) is empty until iCloud syncs again. Anything that is not in iCloud is lost") }
        var m: [String: StorageFacts] = [
            "Metadata": StorageFacts("The Spotlight index of mail, messages and app content", "Search misses results until macOS has indexed everything again. That can take hours and uses battery"),
            "Spotlight": StorageFacts("Spotlight settings and history", "Spotlight forgets what you often open"),
            "Daemon Containers": StorageFacts("Private data of macOS background services", "Services may misbehave until you restart, and lose their settings"),
            "Keychains": StorageFacts("All passwords and certificates saved on this Mac", "You lose saved passwords, Wi-Fi keys and app logins"),
            "Mail": StorageFacts("Mail that is stored on this Mac", "Mail downloads everything again. Mail that is only on this Mac is lost"),
            "Messages": StorageFacts("Messages and their attachments", "The history on this Mac is gone, unless Messages in iCloud is on"),
            "Safari": StorageFacts("Safari history, bookmarks and open tabs", "Whatever iCloud does not sync is lost"),
            "MediaAnalysis": StorageFacts("What macOS recognized in your photos and videos", "macOS analyses all of them again, which warms up the Mac for a while"),
            "Photos": StorageFacts("Settings of the Photos app", "Photos starts with its defaults. Your library is stored elsewhere"),
            "GameKit": StorageFacts("Game Center data", "Game Center signs in again. Unsynced progress may be lost"),
            "Passes": StorageFacts("Cards and passes in Wallet", "Cards may have to be added again"),
            "Biome": ai, "DuetExpertCenter": ai, "Suggestions": ai, "PersonalizationPortrait": ai, "IntelligencePlatform": ai, "LanguageModeling": ai, "ResponseKit": ai, "Trial": models,
            "Assistant": StorageFacts("Siri data", "Siri forgets what it learned about you"), "Translation": models, "Speech": models, "UnifiedAssetFramework": models,
            "Accounts": account, "IdentityServices": account, "PrivateCloudCompute": account, "KeyboardServices": StorageFacts("Text replacements and keyboard learning", "Replacements come back only if iCloud syncs them"),
            "AppleMediaServices": store, "iTunes": store, "Finance": sync("Wallet"), "FinanceBackup": sync("Wallet"),
            "Contacts": sync("Contacts"), "Reminders": sync("Reminders"), "Calendars": sync("Calendar"), "HomeKit": sync("Home"), "Weather": settings,
        ]
        for n in ["Accessibility", "Autosave Information", "ContainerManager", "CoreFollowUp", "DataDeliveryServices", "DoNotDisturb", "FrontBoard", "Intents", "LockdownMode", "PPM", "SafariSafeBrowsing", "Sharing", "Shortcuts", "StatusKit",
                  "homeenergyd", "studentd", "PDF Services"] { m[n] = settings }
        return m
    }()
    /// Folders in /Library that come with macOS. Others there were put in by an installer.
    static let sharedFolders: Set<String> = ["AppStore", "Application", "Application Support", "Audio", "Bluetooth", "Caches", "Catacomb", "ColorPickers", "ColorSync", "Components", "Compositions", "Contextual Menu Items", "CoreAnalytics", "CoreMediaIO",
        "Documentation", "DriverExtensions", "Extensions", "Filesystems", "Fonts", "Frameworks", "GPUBundles", "Graphics", "Image Capture", "Input Methods", "InstallerSandboxes", "Internet Plug-Ins", "KernelCollections", "Keyboard Layouts",
        "Keychains", "LaunchAgents", "LaunchDaemons", "Logs", "Managed Preferences", "OSAnalytics", "OpenDirectory", "Perl", "PreferencePanes", "Preferences", "Printers", "PrivilegedHelperTools", "QuickLook", "Receipts", "Ruby", "Sandbox", "Screen Savers",
        "ScriptingAdditions", "Scripts", "Security", "Speech", "StagedDriverExtensions", "StagedExtensions", "StartupItems", "SystemExtensions", "SystemMigration", "SystemProfiler", "Trial", "Updates", "User Pictures", "User Template", "Video", "WebServer"]

    /// Folders of tools, relative to the home folder.
    static let tools: [String: StorageFacts] = [
        ".gradle": StorageFacts("Gradle, the Android and Java build tool: downloaded libraries and builds", "The next build downloads everything again and takes longer. Settings in gradle.properties are lost"),
        ".android": StorageFacts("Android emulators, debug key and settings", "Emulators are gone. Apps signed with the old debug key must be removed from devices before you install again"),
        "Library/Android": StorageFacts("The Android SDK: build tools, platforms and emulator images", "Android and Flutter builds stop working until you install the SDK again"),
        "Library/Developer": StorageFacts("Xcode data: simulators, builds and device files", "Simulators with their apps are gone. Xcode makes the rest again"),
        "Library/Developer/Xcode": StorageFacts("Xcode builds, archives and settings", "Archives of released apps are gone. The next build takes longer"),
        "Library/Developer/CoreSimulator": StorageFacts("iOS simulators and the apps in them", "All simulators are gone. Xcode can create new ones"),
        ".npm": StorageFacts("Packages that npm downloaded", "npm downloads them again"), "Library/pnpm": StorageFacts("pnpm, with its global packages and store", "Global commands are gone, and projects need a new install"),
        ".yarn": StorageFacts("Yarn packages and settings", "Yarn downloads them again"), ".bun": StorageFacts("Bun and its packages", "The bun command stops working until you install it again"),
        ".nvm": StorageFacts("Node.js versions installed with nvm", "node and npm stop working until you install a version again"), ".cargo": StorageFacts("Rust packages and installed commands", "cargo and the commands you installed with it stop working"),
        ".rustup": StorageFacts("The Rust compiler versions", "Rust builds stop working until you install it again"), ".pub-cache": StorageFacts("Packages that Dart and Flutter downloaded", "Run “flutter pub get” again. Global Dart commands, fvm perhaps among them, are gone"),
        "fvm": StorageFacts("Flutter versions installed with fvm", "Projects need “fvm install” again before they build"), ".cocoapods": StorageFacts("The CocoaPods library list", "The next “pod install” downloads it again"),
        ".m2": StorageFacts("Libraries that Maven downloaded", "Maven downloads them again. Logins in settings.xml are lost"), ".orbstack": StorageFacts("OrbStack settings", "OrbStack starts with its defaults"),
        ".docker": StorageFacts("Docker settings and logins", "You have to sign in to registries again"), ".cache": StorageFacts("Temporary files of command line tools", "Nothing is lost. Tools make them again"),
        ".vscode": StorageFacts("VS Code extensions", "Extensions have to be installed again"), ".cursor": StorageFacts("Cursor extensions and settings", "Extensions, rules and MCP settings are lost"),
        ".claude": StorageFacts("Claude Code settings, rules, skills and past sessions", "Your rules, skills, memory and conversations are lost"), ".codex": StorageFacts("Codex settings, rules and past sessions", "Your rules and conversations are lost, and you sign in again"),
        ".gemini": StorageFacts("Gemini and Antigravity settings and rules", "Your rules and conversations are lost, and you sign in again"), ".kiro": StorageFacts("Kiro settings, rules and extensions", "Your rules and extensions are lost"),
        ".local": StorageFacts("Commands and data of command line tools", "Commands installed there stop working"), ".swiftpm": StorageFacts("Swift package settings", "Swift packages use their defaults"),
        "Library/CloudStorage": StorageFacts("Files of Google Drive, Dropbox and other cloud folders", "Files are also removed from the cloud and your other devices"),
    ]
    /// Things that are of no use without each other.
    static let families: [[String]] = [["Library/Android", ".android", ".gradle", "/Applications/Android Studio.app"], ["fvm", ".pub-cache", ".fvm", ".dartServer", ".flutter-devtools"], [".cargo", ".rustup"], [".cocoapods", "Library/Caches/CocoaPods"],
        [".npm", ".nvm"], ["Library/pnpm", "Library/Caches/pnpm", "Library/Preferences/pnpm"], [".vscode", "Library/Application Support/Code"], [".cursor", "Library/Application Support/Cursor"]]
    public static func family(_ path: String, home: String) -> [String] {
        let full = families.map { $0.map { $0.hasPrefix("/") ? $0 : home + "/" + $0 } }
        return full.first { $0.contains(path) }?.filter { $0 != path } ?? []
    }

    public static func facts(_ path: String, home: String, owner: StorageOwner) -> StorageFacts {
        let last = (path as NSString).lastPathComponent, rel = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : nil
        let app: String = if case .app(let n) = owner { n } else { "the app" }
        let cap = app == "the app" ? "The app" : app
        if path.hasPrefix("/System/") { return StorageFacts("Comes with macOS", "Cannot be deleted, and would not free any space if it could: the system volume has a fixed size") }
        if path.hasSuffix(".app"), !path.dropLast(4).contains(".app/") { return StorageFacts("The app itself", "\((last as NSString).deletingPathExtension) is gone. Its settings and data stay unless you tick them too") }
        if let e = entry(path, home: home) {
            if owner == .macOS {
                if e.folder == "Caches" || e.folder == "Logs" { return StorageFacts("Temporary files of macOS or an Apple app", "macOS makes them again. A restart may be needed") }
                return StorageFacts("Data of macOS or an app that comes with it", "That part of macOS starts with its defaults. What iCloud does not sync is lost")
            }
            if case .missing = owner, !["Caches", "Logs"].contains(e.folder) {
                return StorageFacts("DevTools finds no installed app that belongs to this", "Probably nothing changes. If you install that app again, it starts like new")
            }
            let inside = !path.hasSuffix("/" + e.name)
            func f(_ what: String, _ effect: String) -> StorageFacts { StorageFacts(inside ? "Part of this: " + what.prefix(1).lowercased() + what.dropFirst() : what, effect) }
            switch e.folder {
            case "Caches": return f("Temporary copies that make \(app) faster", "Nothing is lost. \(cap) downloads or builds them again, so the first start is slower")
            case "Logs": return f("Records of what \(app) did", "Nothing changes. New ones are written")
            case "Preferences": return f("Settings of \(app)", "\(cap) starts with its default settings")
            case "Saved Application State": return f("Which windows of \(app) were open", "Windows do not reopen where you left them")
            case "HTTPStorages", "Cookies", "WebKit": return f("Website logins and data inside \(app)", "You may have to sign in again")
            case "LaunchAgents", "LaunchDaemons": return f("Starts the background part of \(app)", "Updates or helpers of \(app) no longer start by themselves")
            case "PrivilegedHelperTools": return f("A helper with administrator rights for \(app)", "\(cap) asks for your password to install it again")
            case "Application Scripts": return f("Scripts that \(app) may run", "Usually empty. \(cap) makes the folder again")
            case "Group Containers": return f("Data that \(app) shares with its widgets or with other apps of the same maker", "Those apps lose shared settings, logins and local data")
            default: return f("Settings, logins and local data of \(app)", "\(cap) starts like new. Data that is only on this Mac is lost")
            }
        }
        if let rel {
            let r = rel.split(separator: "/").map(String.init)
            if r.count >= 2, r[0] == "Library", let m = macFolders[r[1]] { return m }
            // The closest known folder above explains things inside it.
            for n in stride(from: r.count, through: 1, by: -1) {
                if let t = tools[r.prefix(n).joined(separator: "/")] { return n == r.count ? t : StorageFacts("Part of this: " + t.what.prefix(1).lowercased() + t.what.dropFirst(), t.effect) }
            }
            if r[0] == "Library", r.count == 2 {
                switch r[1] {
                case "Containers": return StorageFacts("One private folder for each sandboxed app, Apple's included", "All those apps start like new, and their local documents are lost. Open it and pick single apps instead")
                case "Group Containers": return StorageFacts("Data that apps share with their widgets and with each other", "Many apps lose logins and local data. Open it and pick single apps instead")
                case let n where perApp.contains(n): return StorageFacts("One entry for each app", "Affects all apps. Open it and pick from inside")
                case let n where n.hasPrefix("com.apple."): return StorageFacts("Data of a macOS service", "That service starts with its defaults")
                default: break
                }
            }
            if r[0] == "Library" { return StorageFacts("Data that an app or tool keeps here", "That app or tool may lose settings or data") }
            if r.contains(".git") { return StorageFacts("The history of a Git project", "Commits that were never pushed are lost. The current files stay") }
            if last == "node_modules" { return StorageFacts("Packages of a project", "Run the install command of the project again") }
            if ["build", ".build", ".dart_tool", "Pods", "target", "DerivedData"].contains(last) { return StorageFacts("Files made by a build", "The next build makes them again") }
            if r[0].hasPrefix(".") { return StorageFacts("Settings or data of a command line tool", "That tool starts with its defaults") }
            return StorageFacts("Your own files", "They are gone from this Mac. DevTools does not know if you have another copy")
        }
        if path.hasPrefix("/opt/homebrew") { return StorageFacts("Homebrew and the commands installed with it", "Those commands stop working. Homebrew itself can remove single packages cleanly") }
        if path.hasPrefix("/Library/Java") { return StorageFacts("Java versions for all users", "Android, Gradle and other Java tools stop working until you install Java again") }
        if path.hasPrefix("/Library/Developer") { return StorageFacts("Command line tools and simulator systems", "git, compilers and simulators may stop working until you install them again") }
        if path.hasPrefix("/Library/Updates") { return StorageFacts("Updates that macOS downloaded", "macOS downloads them again") }
        if path.hasPrefix("/Library/") {
            let n = path.split(separator: "/").map(String.init)[1]
            return sharedFolders.contains(n) || owner == .macOS ? StorageFacts("A folder that macOS and apps share", "Apps or parts of macOS may stop working")
                : StorageFacts("\(n), put here by an installer for all users", "\(n) and everything that builds on it stops working until you install it again")
        }
        return StorageFacts("Installed by a developer tool", "The tool that uses it may stop working")
    }
}
