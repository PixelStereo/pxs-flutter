// swift-tools-version: 5.9

import PackageDescription

let core = [
    "c/controls.cpp", "c/core.cpp", "c/dmx.cpp", "c/filter.cpp", "c/interaction.cpp", "c/midi.cpp", "c/osc.cpp", "c/physics.cpp",
    "c/tree.cpp", "c/ui.cpp", "c/websocket.cpp", "controls_control.cpp", "controls_filters.cpp", "controls_hub.cpp", "controls_list.cpp",
    "detail/sha1.cpp", "dmx_frame.cpp", "dmx_sources.cpp",
    "filter.cpp", "interaction.cpp", "interaction_describe.cpp", "interaction_graph.cpp", "interaction_host.cpp",
    "interaction_json.cpp", "interaction_runner.cpp", "interaction_runner_graph.cpp", "interaction_runner_step.cpp",
    "midi_message.cpp", "osc_codec.cpp", "osc_names.cpp", "oscquery_answer.cpp", "oscquery_client.cpp",
    "oscquery_description.cpp", "oscquery_remote.cpp", "oscquery_server.cpp", "physics.cpp", "timeline.cpp",
    "tree.cpp", "tree_bind.cpp", "tree_dispatch.cpp", "tree_osc_bridge.cpp", "tree_parameter.cpp",
    "tree_parameter_binding.cpp", "tree_preset.cpp", "tree_preset_library.cpp", "tree_structure.cpp", "ui/choices.cpp", "ui/color.cpp", "ui/controls.cpp", "ui/draw.cpp", "ui/multi.cpp", "ui/paint.cpp", "ui/play.cpp",
    "ui/surface.cpp", "ui/theme.cpp", "ui/values.cpp", "value.cpp",
    "websocket_frame.cpp",
].map { "pxs-core/src/\($0)" }

let package = Package(
    name: "pxs_flutter",
    platforms: [
        .iOS("15.0"),
        .macOS("12.0"),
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
