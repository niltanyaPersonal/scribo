// swift-tools-version:5.9
// Solo para probar el núcleo por consola (`swift test`) sin simulador.
// La app se abre con Cuartilla.xcodeproj.
import PackageDescription

let package = Package(
    name: "CuartillaCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(name: "CuartillaCore", path: "Cuartilla/Core"),
        .testTarget(name: "CoreTests", dependencies: ["CuartillaCore"], path: "CuartillaTests/Core"),
    ]
)
