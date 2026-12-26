# SciRIC Control Panel

SciRIC Control Panel 0.1.2 Open Beta provides a SwiftUI interface for the
26-capability SciRIC Unified Core public edition. It includes local setup,
module management, CRO and CEE controls, update and restore controls,
diagnostics, and preferences. The application has its own bundle identity
and uses the dedicated Open Beta state and Codex profile.

## Build on Apple Silicon

Use macOS 14 or later, Xcode Command Line Tools, Python 3.14, Node.js and npm,
FFmpeg and FFprobe, and native Codex. LibreOffice and Poppler support APS
rendering. Obtain SciRIC Core 0.1.8 from its release and verify its SHA-256.
From the extracted Panel source:

```sh
./scripts/build-app.sh /absolute/path/SciRIC-Core-0.1.8.zip ./build
open './build/SciRIC Open Beta.app'
```

The build verifies the embedded Core and creates a locally ad-hoc signed app.
The Open Beta supports local source builds on the Mac. A Developer ID signed,
notarized DMG remains pending. The build script requires a new output bundle
path. Retain the old app bundle and Core state before replacing an
installation. To restore the app, quit it and put the retained bundle back
at the previous location. Use Core's guarded rollback for a Core update.

The command-line host can use the same Open Beta profile:

```sh
CODEX_HOME="$HOME/.codex-sciric-open-beta" codex
```

The Desktop backend is probed against the Open Beta profile. The regular
Desktop app opens its own configured profile. Review and approve native
hooks in the host before using automated lifecycle actions.

MIT licensed. Keep research inputs and private task evidence out of issue
reports. Report defects with the Panel, Core and Codex versions and a
synthetic example.
