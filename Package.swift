// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "AppScope",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "AppScopeKit", targets: ["AppScopeKit"]),
        .executable(name: "appscope", targets: ["appscope"]),
        // The SwiftUI app. Not named "AppScope": APFS ignores case, so it would collide with `appscope`.
        // `make app` wraps it in AppScope.app.
        .executable(name: "AppScopeApp", targets: ["AppScopeApp"]),
        // Privileged helper, a launchd daemon inside AppScope.app (see AppScopeKit/PrivilegedHelper.swift).
        .executable(name: "appscope-helper", targets: ["appscope-helper"]),
    ],
    targets: [
        // Shared core: process enumeration, profiling, output capture. Used by the CLI and (M5) the app.
        .target(name: "AppScopeKit"),
        .executableTarget(name: "appscope", dependencies: ["AppScopeKit"]),
        .executableTarget(name: "AppScopeApp", dependencies: ["AppScopeKit"]),
        .executableTarget(name: "appscope-helper", dependencies: ["AppScopeKit"]),
        .testTarget(name: "AppScopeKitTests", dependencies: ["AppScopeKit"]),
    ]
)
