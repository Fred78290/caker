// swift-tools-version:6.0

import PackageDescription

// Client side of the caked gRPC service for the iPhone/iPad/Apple TV app (CakerMobile).
//
// `CakedProtocol` holds the generated protobuf/gRPC code. Its two files are symbolic links to
// `Sources/Grpc/service.pb.swift` and `Sources/Grpc/service.grpc.swift` at the root of the repository,
// so there is a single generated copy: regenerating it (`Sources/Grpc/generate.sh`) updates this package too.
// The root package's `GRPCLib` can't be used here: it depends on macOS-only libraries (CakeAgentLib, ...).
//
// The package also builds for macOS so its tests run with a plain `swift test`.
let package = Package(
	name: "CakerMobileKit",
	platforms: [
		.iOS(.v18),
		.tvOS(.v18),
		.macOS(.v15),
	],
	products: [
		.library(name: "CakerMobileKit", targets: ["CakerMobileKit"]),
		.library(name: "CakedProtocol", targets: ["CakedProtocol"]),
	],
	dependencies: [
		// Same versions as the root Package.swift.
		.package(url: "https://github.com/grpc/grpc-swift.git", exact: "1.27.6"),
		.package(url: "https://github.com/apple/swift-nio.git", exact: "2.99.0"),
		.package(url: "https://github.com/apple/swift-nio-ssl.git", exact: "2.37.0"),
		.package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.35.0"),
		.package(url: "https://github.com/apple/swift-log.git", exact: "1.10.1"),
	],
	targets: [
		.target(
			name: "CakedProtocol",
			dependencies: [
				.product(name: "GRPC", package: "grpc-swift"),
				.product(name: "SwiftProtobuf", package: "swift-protobuf"),
			],
			swiftSettings: [.swiftLanguageMode(.v5)]
		),
		.target(
			name: "CakerMobileKit",
			dependencies: [
				.target(name: "CakedProtocol"),
				.product(name: "GRPC", package: "grpc-swift"),
				.product(name: "Logging", package: "swift-log"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "NIOPosix", package: "swift-nio"),
				.product(name: "NIOSSL", package: "swift-nio-ssl"),
				.product(name: "SwiftProtobuf", package: "swift-protobuf"),
			],
			swiftSettings: [.swiftLanguageMode(.v5)]
		),
		.testTarget(
			name: "CakerMobileKitTests",
			dependencies: [
				.target(name: "CakerMobileKit"),
				.target(name: "CakedProtocol"),
				.product(name: "GRPC", package: "grpc-swift"),
			],
			swiftSettings: [.swiftLanguageMode(.v5)]
		),
	]
)
