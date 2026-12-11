/// What this library reports itself as in the event `sdk` field and the `X-Sentry-Auth` header. `VERSION` at the repo
/// root holds the same string and a test keeps the two equal, so a release bumps both.
public enum GlitchTipSDK {
    public static let name = "glitchtip-swift"
    public static let version = "1.1.0"
}
