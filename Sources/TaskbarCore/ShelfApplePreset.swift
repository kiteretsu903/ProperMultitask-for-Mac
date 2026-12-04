/// A curated Apple-first ordering. This transforms only the supplied layout;
/// installed applications absent from the layout are never inserted.
public enum ShelfApplePreset {
    private static let mainIDs = [
        "com.apple.Safari", "com.apple.mail", "com.apple.FaceTime",
        "com.apple.MobileSMS", "com.apple.Maps", "com.apple.findmy",
        "com.apple.Photos", "com.apple.AddressBook", "com.apple.iCal",
        "com.apple.reminders", "com.apple.Notes", "com.apple.freeform",
        "com.apple.TV", "com.apple.Music", "com.apple.podcasts",
        "com.apple.iBooksX", "com.apple.AppStore", "com.apple.systempreferences",
        "com.apple.Passwords", "com.apple.Home", "com.apple.ScreenContinuity",
        "com.apple.news", "com.apple.stocks", "com.apple.weather",
        "com.apple.clock", "com.apple.VoiceMemos", "com.apple.journal",
        "com.apple.games", "com.apple.mobilephone", "com.apple.GenerativePlaygroundApp",
        "com.apple.garageband10", "com.apple.iMovieApp", "com.apple.Pages", "com.apple.Numbers", "com.apple.Keynote"
    ]

    private static let utilityIDs = [
        "com.apple.Automator", "com.apple.shortcuts", "com.apple.ScriptEditor2",
        "com.apple.Terminal", "com.apple.ActivityMonitor", "com.apple.Console",
        "com.apple.DiskUtility", "com.apple.SystemProfiler",
        "com.apple.keychainaccess", "com.apple.MigrateAssistant",
        "com.apple.audio.AudioMIDISetup", "com.apple.ColorSyncUtility",
        "com.apple.DigitalColorMeter", "com.apple.VoiceOverUtility",
        "com.apple.airport.airportutility", "com.apple.BluetoothFileExchange",
        "com.apple.printcenter", "com.apple.Image_Capture", "com.apple.screenshot.launcher",
        "com.apple.screencaptureui", "com.apple.ScreenSharing", "com.apple.Magnifier",
        "com.apple.backup.launcher", "com.apple.exposelauncher",
        "com.apple.QuickTimePlayerX", "com.apple.Preview", "com.apple.TextEdit",
        "com.apple.calculator", "com.apple.Dictionary", "com.apple.FontBook",
        "com.apple.Stickies", "com.apple.PhotoBooth", "com.apple.Chess",
        "com.apple.DVDPlayer", "com.apple.grapher", "com.apple grapher",
        "com.apple.AboutThisMacLauncher", "com.apple.apps.launcher", "com.apple.archiveutility",
        "com.apple.DeskCam", "com.apple.DirectoryUtility", "com.apple.ExpansionSlotUtility",
        "com.apple.appleseed.FeedbackAssistant", "com.apple.FolderActionsSetup", "com.apple.IPAInstaller",
        "com.apple.siri.launcher", "com.apple.campo", "com.apple.Ticket-Viewer", "com.apple.helpviewer", "com.apple.wifi.diagnostics"
    ]

    private static let otherID = "folder:apple-other"

    /// Preserves folder definitions (including orphans), opaque IDs, and version.
    /// Existing folders keep their identity and order; new utility folders use
    /// an unoccupied identity. Page placement belongs to the current grid.
    public static func apply(
        to layout: ShelfArrangement, installedIDs: [String]
    ) -> ShelfArrangement {
        let installed = Set(installedIDs)
        let members = Set(layout.folders.values.flatMap { $0.apps })
        let loose = Set(layout.root.filter {
            installed.contains($0) && !$0.hasPrefix("folder:")
                && layout.folders[$0] == nil && !members.contains($0)
        })
        let main = mainIDs.filter { loose.contains($0) }
        let utilities = utilityIDs.filter { loose.contains($0) }
        let moved = Set(main + utilities)
        let remainder = layout.root.filter { !moved.contains($0) }
        var result = layout
        var prefix = main

        if !utilities.isEmpty {
            // Include every stored identity and the installed inventory so even
            // orphan folders and unavailable identities cannot be overwritten.
            let occupied = Set(layout.root).union(layout.folders.keys)
                .union(members).union(installed)
            var id = otherID
            var suffix = 2
            while occupied.contains(id) {
                id = "\(otherID):\(suffix)"
                suffix += 1
            }
            result.folders[id] = ShelfFolder(name: "Other", apps: utilities)
            prefix.append(id)
        }

        result.root = prefix + remainder
        result.refreshPlacementMembership()
        return result
    }
}
