// swift-tools-version:5.9
// Solo para probar el núcleo por consola (`swift test`) sin simulador.
// La app se abre con Scribo.xcodeproj.
import PackageDescription

let package = Package(
    name: "ScriboCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(name: "ScriboCore", path: "Scribo/Core"),
        .testTarget(name: "CoreTests", dependencies: ["ScriboCore"], path: "ScriboTests/Core"),
    ]
)
