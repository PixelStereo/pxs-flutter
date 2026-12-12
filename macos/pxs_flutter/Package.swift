// swift-tools-version: 5.9

import PackageDescription

let core = [
    "c_api.cpp", "osc_codec.cpp", "osc_names.cpp", "dmx_frame.cpp", "midi_message.cpp", "value.cpp",
    "tree.cpp", "tree_bind.cpp", "tree_structure.cpp", "tree_dispatch.cpp", "tree_parameter.cpp", "tree_parameter_binding.cpp",
    "tree_osc_bridge.cpp", "tree_oscquery.cpp", "tree_oscquery_server.cpp", "tree_preset.cpp", "tree_remote.cpp",
    "websocket_frame.cpp", "detail/sha1.cpp", "detail/base64.cpp", "timeline.cpp", "filter.cpp", "physics.cpp",
    "interaction.cpp", "interaction_json.cpp", "interaction_graph.cpp", "interaction_runner.cpp",
].map { "pxs-core/src/\($0)" }

let package = Package(
    name: "pxs_flutter",
    platforms: [
        .macOS("12.0")
    ],
    products: [
        .library(name: "pxs-flutter", targets: ["pxs_flutter"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        // pxs-core (the submodule at third_party/pxs-core, symlinked here) built from source, with the C interface that
        // dart:ffi reaches through DynamicLibrary.process().
        .target(
            name: "PxsCoreNative",
            path: "Sources/PxsCoreNative",
            sources: ["pxs_flutter_keep.cpp"] + core,
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("pxs-core/include"),
                .headerSearchPath("pxs-core/src"),
                .headerSearchPath("pxs-core/third_party"),
                .headerSearchPath("generated"),
            ]
        ),
        .target(
            name: "pxs_flutter",
            dependencies: [
                "PxsCoreNative",
                .product(name: "FlutterFramework", package: "FlutterFramework"),
            ]
        ),
    ],
    cxxLanguageStandard: .cxx20
)
