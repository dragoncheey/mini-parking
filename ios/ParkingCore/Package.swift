// swift-tools-version:5.9
import PackageDescription

// 省心停车的纯逻辑层：计费、推荐、路线、出入口、范围、录入表单、车牌。
// 只依赖 Foundation，App 和 `swift test` 共用；逻辑与小程序 utils/*.js 一一对应。
let package = Package(
    name: "ParkingCore",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ParkingCore", targets: ["ParkingCore"])
    ],
    targets: [
        .target(name: "ParkingCore"),
        .testTarget(
            name: "ParkingCoreTests",
            dependencies: ["ParkingCore"],
            resources: [.copy("Fixtures")]
        )
    ]
)
