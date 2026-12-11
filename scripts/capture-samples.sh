#!/bin/zsh
# Re-create the bundled sample logs: break copies of the demo app (and a tiny Cart package) on
# purpose, build them from fresh DerivedData, and sanitise the logs. Writes to $OUT (default: a new
# temporary folder) and never touches Sources/BuildEvidenceSamples. Timestamps, process ids, the
# Xcode version and the repo's layout change the logs' size; the failures and error lines are the same.
#
#   scripts/capture-samples.sh            # prints the output folder
#   OUT=~/Desktop/samples scripts/capture-samples.sh
set -u
REPO=${0:A:h:h}
OUT=${OUT:-$(mktemp -d -t build-evidence-samples)}
WORK=$(mktemp -d -t build-evidence-work)
mkdir -p "$OUT"

# 1. Four copies of the demo app: compile errors, a missing symbol, a failing run script, clean.
for k in compile linker script success; do
  rsync -a --exclude build --exclude .build --exclude .git "$REPO/" "$WORK/$k/"
done

cat >> "$WORK/compile/Demo/EvidenceDemoView.swift" <<'EOF'

struct CartLine {
    let price: Int
    let quantity: Int
}

func cartTotal(_ lines: [CartLine]) -> Int {
    let label: String = lines.count
    return lines.reduce(0) { $0 + $1.price * $1.quantty }
}

func applyDiscount(_ total: Int, percent: Double) -> Int {
    return total * percent
}
EOF

cat >> "$WORK/linker/Demo/DemoApp.swift" <<'EOF'

@_silgen_name("be_missing_checkout_symbol")
func missingCheckoutSymbol() -> Int

let checkoutSentinel = missingCheckoutSymbol()
EOF

# A run-script phase that prints a made-up generator error and exits 1.
python3 - "$WORK/script/Demo.xcodeproj/project.pbxproj" <<'EOF'
import sys
p = sys.argv[1]
s = open(p).read()
sid = '5C21A0000000000000000001'
phase = f'''/* Begin PBXShellScriptBuildPhase section */
		{sid} /* Generate Strings */ = {{
			isa = PBXShellScriptBuildPhase;
			alwaysOutOfDate = 1;
			buildActionMask = 2147483647;
			files = (
			);
			inputPaths = (
			);
			name = "Generate Strings";
			outputPaths = (
			);
			runOnlyForDeploymentPostprocessing = 0;
			shellPath = /bin/sh;
			shellScript = "echo \\"Generating Strings.swift from Localizable.xcstrings\\"\\necho \\"KeyError: checkout.title has no English value\\"\\nexit 1\\n";
		}};
/* End PBXShellScriptBuildPhase section */

/* Begin PBXSourcesBuildPhase section */'''
s = s.replace('/* Begin PBXSourcesBuildPhase section */', phase, 1)
i = s.index('buildPhases = (') + len('buildPhases = (')
s = s[:i] + f'\n\t\t\t\t{sid} /* Generate Strings */,' + s[i:]
open(p, 'w').write(s)
EOF

for k in compile linker script success; do
  (cd "$WORK/$k" && xcodebuild -project Demo.xcodeproj -scheme Demo \
     -destination 'generic/platform=iOS Simulator' -derivedDataPath "$WORK/dd-$k" \
     CODE_SIGNING_ALLOWED=NO build > "$WORK/$k.log" 2>&1)
  echo "$k: xcodebuild exit $?"
done

# 2. A tiny Cart package with one failing XCTest and failing Swift Testing tests.
CART="$WORK/cart"
mkdir -p "$CART/Sources/Cart" "$CART/Tests/CartTests"
cat > "$CART/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Cart", platforms: [.macOS(.v14)],
  targets: [.target(name: "Cart"), .testTarget(name: "CartTests", dependencies: ["Cart"])])
EOF
cat > "$CART/Sources/Cart/Cart.swift" <<'EOF'
public struct LineItem: Sendable { public let pricePence: Int; public let quantity: Int
  public init(pricePence: Int, quantity: Int) { self.pricePence = pricePence; self.quantity = quantity } }
public func subtotal(_ items: [LineItem]) -> Int { items.reduce(0) { $0 + $1.pricePence * $1.quantity } }
public func totalWithVAT(_ items: [LineItem], ratePercent: Int) -> Int { subtotal(items) + subtotal(items) * ratePercent / 100 }
public func discounted(_ pence: Int, percent: Int) -> Int { pence - pence * percent / 1000 }
EOF
cat > "$CART/Tests/CartTests/CartXCTests.swift" <<'EOF'
import XCTest
@testable import Cart
final class CartXCTests: XCTestCase {
  func testSubtotal() { XCTAssertEqual(subtotal([LineItem(pricePence: 250, quantity: 2)]), 500) }
  func testDiscountTenPercent() { XCTAssertEqual(discounted(1000, percent: 10), 900) }
}
EOF
cat > "$CART/Tests/CartTests/CartSwiftTests.swift" <<'EOF'
import Testing
@testable import Cart
@Test func totalIncludesVAT() { #expect(totalWithVAT([LineItem(pricePence: 1000, quantity: 1)], ratePercent: 20) == 1200) }
@Test func discountRoundsDown() { #expect(discounted(999, percent: 10) == 900) }
@Test func emptyCartIsFree() { #expect(subtotal([]) == 0) }
@Test(arguments: [100, 999]) func discountNeverNegative(pence: Int) { #expect(discounted(pence, percent: 10) == pence - pence / 10) }
EOF
(cd "$CART" && swift test > "$WORK/swifttest.log" 2>&1; echo "swift test exit $?")
(cd "$CART" && xcodebuild test -scheme Cart-Package -destination 'platform=macOS' \
   -derivedDataPath "$WORK/dd-cart" > "$WORK/xtest.log" 2>&1; echo "xcodebuild test exit $?")
(cd "$CART" && xcodebuild -scheme Cart-Package -destination 'platform=macOS' \
   -derivedDataPath "$WORK/dd-bt" build test > "$WORK/buildtest.log" 2>&1; echo "xcodebuild build test exit $?")

# 3. Sanitise: scratch paths, the Mac's device id, the time-zone offset, per-user cache folders,
#    and the environment dump xcodebuild prints for a run-script phase.
python3 - "$WORK" "$OUT" <<'EOF'
import re, sys
work, out = sys.argv[1], sys.argv[2]
names = {
    'compile': 'xcodebuild-compile-error', 'linker': 'xcodebuild-linker-error',
    'script': 'xcodebuild-script-failure', 'success': 'xcodebuild-success',
    'xtest': 'xcodebuild-test-failure', 'swifttest': 'swift-test-failure',
    'buildtest': 'xcodebuild-build-test-failure',
}
for key, name in names.items():
    text = open(f'{work}/{key}.log', encoding='utf-8', errors='replace').read()
    for prefix in ('/private' + work, work):
        text = re.sub(re.escape(prefix) + r'/dd-[a-z]+', '/src/DerivedData', text)
        text = text.replace(prefix + '/cart', '/src').replace(prefix + '/' + key, '/src')
        text = text.replace(prefix, '/tmp/scratch')
    text = re.sub(r'id:[0-9A-F]{8}-[0-9A-F]{16}', 'id:00000000-0000000000000000', text)
    text = re.sub(r'(\d{4}\.\d{2}\.\d{2}_\d{2}-\d{2}-\d{2}-)\+\d{4}', r'\1+0000', text)
    # Per-user cache folders: /var/folders/<2 chars>/<28 chars>gn, replaced at the same length.
    text = re.sub(r'(/var/folders/)([^/\s"\']+)', lambda m: m.group(1) + 'x' * len(m.group(2)), text)
    text = re.sub(r'(/var/folders/x+/)([^/\s"\']+)', lambda m: m.group(1) + 'x' * max(len(m.group(2)) - 2, 0) + m.group(2)[-2:], text)
    lines = text.split('\n')
    exports = [i for i, l in enumerate(lines) if l.startswith('    export ')]
    if exports:
        first = exports[0]
        keep = [l for i, l in enumerate(lines) if not l.startswith('    export ')]
        keep.insert(first, f"    # {len(exports)} 'export' lines (the build settings xcodebuild passes to the script) were removed from this sample for privacy.")
        lines = keep
    open(f'{out}/{name}.log', 'w', encoding='utf-8').write('\n'.join(lines))
EOF

echo "Logs written to $OUT. Check them for anything personal before committing:"
echo "  grep -n \"\$USER\\|/Users/\\|/var/folders\" \"$OUT\"/*.log"
