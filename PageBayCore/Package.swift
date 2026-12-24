// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PageBayCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PageBayCore", targets: ["PageBayCore"]),
        .executable(name: "pdfwork", targets: ["pdfwork"]),
    ],
    targets: [
        .target(name: "PageBayCore"),
        // Inside the app the library is a framework: a debug build finds it in
        // the build folder, a release only here.
        .executableTarget(name: "pdfwork", dependencies: ["PageBayCore"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "PageBayCoreTests", dependencies: ["PageBayCore"]),
    ]
)
