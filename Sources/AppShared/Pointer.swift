/// What the user does with a finger or a mouse, for texts shared by all devices.
enum Pointer {
    #if os(macOS)
    static let tap = "Click"
    static let openMenu = "Control-click"
    #else
    static let tap = "Tap"
    static let openMenu = "Touch and hold"
    #endif
}
