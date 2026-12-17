import Foundation

// Pure settings-object transformations for the Claude statusline bridge. The
// app layer handles paths, backups and atomic writes; keeping the JSON shape
// here lets preservation/restoration edge cases be tested without touching a
// real home directory.
enum StatuslineSettings {
    static func statusLine(in settings: [String: Any]) -> [String: Any]? {
        settings["statusLine"] as? [String: Any]
    }

    // Returns the settings with the bridge installed plus the statusline object
    // that must be preserved for restoration. `original` is nil when there was
    // no meaningful prior statusline, and also when the bridge is already
    // installed (in which case the previously stored original must be kept).
    static func installing(into settings: [String: Any], helperPath: String)
        -> (settings: [String: Any], original: [String: Any]?) {
        let current = statusLine(in: settings)
        if current?["command"] as? String == helperPath {
            return (settings, nil)
        }
        var out = settings
        var bridge = current ?? [:]
        bridge["type"] = "command"
        bridge["command"] = helperPath
        out["statusLine"] = bridge
        return (out, current?.isEmpty == false ? current : nil)
    }

    // Restores the exact object captured before installation, or removes
    // statusLine when there was none. A foreign/current user-owned statusline
    // is never overwritten.
    static func uninstalling(from settings: [String: Any], helperPath: String,
                             original: [String: Any]?) -> [String: Any] {
        guard statusLine(in: settings)?["command"] as? String == helperPath else { return settings }
        var out = settings
        if let original { out["statusLine"] = original }
        else { out.removeValue(forKey: "statusLine") }
        return out
    }
}
