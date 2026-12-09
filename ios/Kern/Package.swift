// swift-tools-version:5.9
// Der Teil der App ohne UIKit: Verschluesselung, Liedformat, Server.
// Eigenes Paket, damit es sich auch ohne Mac pruefen laesst (swift test,
// etwa im Docker-Abbild "swift").
import PackageDescription

let package = Package(
    name: "USDXKern",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "USDXKern", targets: ["USDXKern"])],
    targets: [
        .target(name: "USDXKern"),
        .testTarget(name: "USDXKernTests", dependencies: ["USDXKern"]),
    ]
)
