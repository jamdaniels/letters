/// Debug builds are a separate app, "Letters Dev", with its own settings, sessions and notes, so that testing never touches
/// those of the installed Letters. Keep in step with build.sh.
public enum AppIdentity {
    #if DEBUG
    public static let name = "Letters Dev"
    #else
    public static let name = "Letters"
    #endif
}
