#!/bin/sh
# Regenerates Sources/AppleNotesStore/Notestore.pb.swift from proto/Notestore.proto.
#
#   sh scripts/generate-proto.sh                   # regenerate from the copy in proto/
#   sh scripts/generate-proto.sh --update          # first replace the copy with upstream's latest
#   sh scripts/generate-proto.sh --update <commit> # ...or with upstream's file at <commit>
#
# --update downloads apple_cloud_notes_parser's notestore.proto and records the commit in its header.
# Review the diff of proto/Notestore.proto before committing: a renamed message or field changes the
# Swift types the converter uses. Local additions to the copy are overwritten, so send them upstream.
#
# Needs protoc and protoc-gen-swift at the SwiftProtobuf version in Package.swift
# (brew install protobuf swift-protobuf). Set PROTOC to use another protoc.
set -eu
cd "$(dirname "$0")/.."
upstream=https://github.com/threeplanetssoftware/apple_cloud_notes_parser

if [ "${1:-}" = "--update" ]; then
    commit="${2:-$(git ls-remote "$upstream.git" HEAD | cut -f1)}"
    downloaded="$(mktemp)"
    curl -fsSL "https://raw.githubusercontent.com/threeplanetssoftware/apple_cloud_notes_parser/$commit/proto/notestore.proto" \
        -o "$downloaded"
    {
        echo "// Apple Notes protobuf schema, from apple_cloud_notes_parser (MIT, Three Planets Software), at commit"
        echo "// $commit:"
        echo "// $upstream/blob/$commit/proto/notestore.proto"
        echo "// Update and regenerate with: sh scripts/generate-proto.sh --update"
        echo
        cat "$downloaded"
    } > proto/Notestore.proto
    rm "$downloaded"
    echo "Updated proto/Notestore.proto to $commit"
fi

${PROTOC:-protoc} -Iproto --swift_out=Sources/AppleNotesStore proto/Notestore.proto
echo "Regenerated Sources/AppleNotesStore/Notestore.pb.swift"
