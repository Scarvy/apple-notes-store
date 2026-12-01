#!/bin/sh
# Regenerates Sources/AppleNotesStore/Notestore.pb.swift from proto/Notestore.proto.
# Needs protoc and protoc-gen-swift at the SwiftProtobuf version in Package.swift
# (brew install protobuf swift-protobuf). Set PROTOC to use another protoc.
set -eu
cd "$(dirname "$0")/.."
${PROTOC:-protoc} -Iproto --swift_out=Sources/AppleNotesStore proto/Notestore.proto
echo "Regenerated Sources/AppleNotesStore/Notestore.pb.swift"
