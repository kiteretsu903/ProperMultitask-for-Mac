#!/bin/bash
# Source from build/test scripts. Swift Build may otherwise stamp the deployment
# target as the SDK version, selecting compatibility UI despite a modern SDK.
taskbar_sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
taskbar_sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
taskbar_sdk_options=(--sdk "$taskbar_sdk_path" -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$taskbar_sdk_version")
