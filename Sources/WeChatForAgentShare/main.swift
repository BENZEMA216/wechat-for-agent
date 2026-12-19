// Intentionally (almost) empty.
//
// The Share Extension binary is linked with `-Xlinker -e -Xlinker _NSExtensionMain`
// (see Package.swift), so the process entry point is Foundation's `NSExtensionMain`,
// which boots the extension host and instantiates `NSExtensionPrincipalClass`
// (`RCWeChatShareViewController`) from Info.plist. This top-level code never runs;
// SwiftPM only requires a main.swift for executable targets.
//
// The reference below keeps the principal class linked even under dead stripping.
_ = ShareViewController.self
