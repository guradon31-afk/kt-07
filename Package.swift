// swift-tools-version:5.9
import PackageDescription
// 計算部分だけをMacなしでテストするための定義。アプリ本体は project.yml から作る。
let package = Package(
    name: "Core",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "Stretch", path: "Stretch", exclude: ["third"], publicHeadersPath: "include", linkerSettings: [.linkedLibrary("atomic", .when(platforms: [.linux])), .linkedFramework("Accelerate", .when(platforms: [.macOS, .iOS]))]),
        .target(name: "Net", path: "Net", publicHeadersPath: "include", linkerSettings: [.linkedFramework("Accelerate", .when(platforms: [.macOS, .iOS]))]),
        .target(name: "Core", dependencies: ["Stretch", "Net"], path: "Core"),
        .testTarget(name: "CoreTests", dependencies: ["Core", "Net"], path: "Tests/CoreTests", exclude: ["signs.json"]),
    ],
    cxxLanguageStandard: .cxx17
)
