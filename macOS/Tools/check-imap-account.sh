#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
dir=$(mktemp -d "$TMPDIR/JarvisIMAP.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/home" "$dir/tmp" "$dir/out" "$dir/src" "$dir/project"
flags=(-parse-as-library -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0")
if [[ "${1:-}" = "--offline-views" ]]; then
    cp Jarvis/*.swift "$dir/src/"
    sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift >"$dir/src/JarvisApp.swift"
else
    # Compile the production validator and enum cases, without the runtime transport.
    cp Jarvis/IMAPAccountForm.swift "$dir/src/"
    { echo 'import Foundation'; sed -n '/^enum IMAPSetup {/,/^}/p; /^enum ConnectorAction: Sendable {/,/    case imap(/p' Jarvis/ConnectorHub.swift; echo '}'; } > "$dir/src/Rules.swift"
fi
if [[ "${1:-}" = "--form-only" ]]; then
    # Unit preview of only this sheet, with no entry points to real connectors.
    cp Jarvis/Orb.swift Jarvis/SheetDesign.swift "$dir/src/"
    cat > "$dir/src/ConnectorViews.swift" <<'SWIFT'
import SwiftUI
@MainActor final class JarvisStore: ObservableObject {
    init(dataFolder:URL) {}
    @Published var english=false
    var locale: Locale { Locale(identifier:english ? "en":"zh-Hans") }
    var accent:Color { .blue }
    func t(_ cn:String, _ en:String)->String { english ? en:cn }
}
struct ConnectorInfo: Identifiable {
    var id: String
    static let catalog = [ConnectorInfo(id:"gmail"),ConnectorInfo(id:"eml")]
}
struct ConnectorSetup: View {
    let item:ConnectorInfo
    var body:some View { EmptyView() }
}
struct ConnectorPanel: View {
    let id:String
    var body:some View { EmptyView() }
}
SWIFT
    sed -n '/^struct ConnectorIMAP: View {/,$p' Jarvis/ConnectorViews.swift >> "$dir/src/ConnectorViews.swift"
fi
if [[ "${1:-}" = "--offline-views" || "${1:-}" = "--form-only" ]]; then
    sed -i '' 's/\.buttonStyle(\.glassProminent)/.buttonStyle(.borderedProminent)/g;s/\.buttonStyle(\.glass)/.buttonStyle(.bordered)/g' "$dir/src/ConnectorViews.swift"
    cat >>"$dir/src/ConnectorViews.swift" <<'SWIFT'

extension ConnectorIMAP {
    static func fixture(_ sample:IMAPAccountForm) -> ConnectorIMAP {
        var view=ConnectorIMAP { _ in preconditionFailure("Unexpected submission") }
        view._form = State(initialValue:sample)
        return view
    }
}
SWIFT
    flags+=(-whole-module-optimization -D JARVIS_MEMORY_TEST -D JARVIS_MAIL_FIXTURE)
fi
xcrun swiftc "${flags[@]}" "$dir/src/"*.swift Tools/IMAPAccountChecks.swift -o "$dir/probe"
env -i HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" TMPDIR="$dir/tmp/" PATH=/usr/bin:/bin \
    JARVIS_PROJECT_ROOT="$dir/project" JARVIS_SYNTHETIC_FIXTURE="$dir" "$dir/probe"
if [[ "${1:-}" = "--offline-views" || "${1:-}" = "--form-only" ]]; then
    mkdir -p .build/guide-audit/imap
    cp "$dir/out/"*.png .build/guide-audit/imap/
fi
