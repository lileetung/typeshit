#!/bin/zsh
# Builds typeshit with only the Command Line Tools (no Xcode).
#
# The macOS SDK declares SwiftUI's @State as a macro whose plugin ships only
# with Xcode. This builds from a temporary copy of the sources in which
# @State is replaced by an equivalent property wrapper, so the real sources
# are never modified. The result is an ad-hoc signed app at build/typeshit.app.
# Resources that need actool (the asset catalog) are taken from an installed
# typeshit.app, so install one first, or set TEMPLATE_APP.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
OUT_DIR="${OUT_DIR:-$PROJECT_DIR/build}"
APP="$OUT_DIR/typeshit.app"
TEMPLATE_APP="${TEMPLATE_APP:-/Applications/typeshit.app}"
TARGET="${TARGET:-arm64-apple-macos14.0}"

[[ -d "$TEMPLATE_APP" ]] || { print -u2 "Template app not found: $TEMPLATE_APP (set TEMPLATE_APP)"; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cp -R "$PROJECT_DIR/typeshit" "$WORK/src"
cat > "$WORK/src/Compat.swift" <<'SWIFT'
import SwiftUI

/// Stand-in for SwiftUI's @State, which is a macro in recent SDKs.
@propertyWrapper
struct LState<V>: DynamicProperty {
    private var box: SwiftUI.State<V>
    init(wrappedValue: V) { box = SwiftUI.State<V>(wrappedValue: wrappedValue) }
    var wrappedValue: V { get { box.wrappedValue } nonmutating set { box.wrappedValue = newValue } }
    var projectedValue: Binding<V> { box.projectedValue }
}
extension LState where V: ExpressibleByNilLiteral { init() { self.init(wrappedValue: nil) } }
SWIFT
find "$WORK/src" -name "*.swift" -exec sed -i '' -E 's/@State( (private )?var)/@LState\1/' {} +

swiftc -parse-as-library -O -target "$TARGET" -o "$WORK/typeshit" $(find "$WORK/src" -name "*.swift")

# A running typeshit with the same bundle id would swallow `open`.
rm -rf "$APP"
mkdir -p "$OUT_DIR"
cp -R "$TEMPLATE_APP" "$APP"
rm -rf "$APP/Contents/_CodeSignature"
cp "$WORK/typeshit" "$APP/Contents/MacOS/typeshit"
cp "$PROJECT_DIR/typeshit/Resources/qwen_bridge.py" "$PROJECT_DIR/typeshit/Resources/bootstrap-runtime.sh" "$APP/Contents/Resources/"
codesign --force --deep --sign - --entitlements "$PROJECT_DIR/typeshit/Resources/typeshit.entitlements" "$APP"
codesign -v "$APP"

print "Built $APP"
print "Quit any running typeshit first, then: open \"$APP\""
