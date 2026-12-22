// swift-tools-version:5.9
// The Swift package lives at the repository root so SwiftPM can resolve it
// from the git tag; its sources are under swift/.
import PackageDescription

let package = Package(
    name: "SungakoPay",
    platforms: [.macOS(.v12)],
    products: [.library(name: "SungakoPay", targets: ["SungakoPay"])],
    dependencies: [
        // CryptoKit on Apple platforms; swift-crypto provides the same API on Linux.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
    ],
    targets: [
        .target(
            name: "SungakoPay",
            dependencies: [.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))],
            path: "swift/Sources/SungakoPay"
        ),
        .testTarget(
            name: "SungakoPayTests",
            dependencies: ["SungakoPay"],
            path: "swift/Tests/SungakoPayTests"
        ),
    ]
)
