#if os(macOS)
/// Production default: construct the real Rust-backed session driver.
@MainActor
public extension XMageSessionController {
    convenience init() {
        self.init(sessionFactory: { options in
            try XMageNativeSession(options: options)
        })
    }
}
#endif
