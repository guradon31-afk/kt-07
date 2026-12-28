// swift-tools-version:5.9
import PackageDescription
// 計算部分だけをMacなしでテストするための定義。アプリ本体は project.yml から作る。
let package = Package(
    name: "Core",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "Stretch", path: "Stretch", exclude: ["third"], publicHeadersPath: "include"),
        .target(name: "Core", dependencies: ["Stretch"], path: "Core"),
        .testTarget(name: "CoreTests", dependencies: ["Core"], path: "Tests/CoreTests"),
    ],
    cxxLanguageStandard: .cxx17
)
