# Packaged notation reader

OpenSheetMusicDisplay **2.2.1**, from the official npm package:
https://registry.npmjs.org/opensheetmusicdisplay/-/opensheetmusicdisplay-2.2.1.tgz

`osmd-2.2.1.min.js` is the unmodified package asset. SHA256:
`224ee5bee61d31ff3d07ade025f931a6cecd394cb54d2e39b1e7af2f0c7f1f5d`.
The same-version official GitHub release has exactly these bytes plus its
sourceMappingURL trailer. The source map was used to verify the bundled modules.

The upstream npm package omits the extracted licence file named in its opening
comment. [osmd-LICENSE.txt](osmd-LICENSE.txt) retains OSMD's BSD-3-Clause notice
and the notices for JSZip 3.10.1, loglevel 1.9.2, typescript-collections 1.3.3,
and VexFlow 1.2.93. This distribution uses JSZip under its **MIT option**; the
original dual-license text remains intact.

The 2026-11-04 completion also includes the dependencies nested inside JSZip's
browser bundle:

| Component | Source-equivalent release | Included license |
|---|---|---|
| Pako | 1.0.5 | MIT and the zlib-derived source notice |
| lie | 3.3.0 | MIT |
| immediate | 3.0.6 | MIT |
| setImmediate | 1.0.5 | MIT |

The official OSMD source map contains a JSZip minified bundle that matches the
3.10.1 npm archive byte for byte. The unminified counterpart from that archive
was used to match all 19 nested source modules against the releases above.
Pako matches all 16 modules of 1.0.5; it does not match all modules of 1.0.11.
The immediate and setImmediate modules contain only the expected Browserify
global wrapper around the matching source. These are source-equivalent release
matches, not a recovered historical dependency lockfile.

Additional source-level notices, including Basarat Ali Syed's 2013 copyright
in typescript-collections, are preserved. VexFlow code in the official OSMD
distribution includes upstream OSMD patches; this project has not changed that
runtime. The project license does not replace these third-party licenses,
including when the library is embedded into generated ESP resources.

The original direct-dependency record is preserved in
[UI02 provenance](../../docs/research/UI02_osmd_notices_provenance.json).
The new [completion record](../../docs/research/OSMD_LICENSE_COMPLETION_2026-11-04.json)
contains package URLs, hashes, per-module matches, source notices, and checks of
all 13 generated ESP gzip assets. The completed notice SHA-256 is
`e1a9be5e2a9dcec5a6a8a0786ecb8119997ab8f83294b78e58a4261c84769401`.

Both runtime and combined notices are packaged in the Android APK and exposed
as gzip flash assets by the ESP HTTP server. The runtime is loaded only when an
original MXL score is opened; static eight-key exercise notation uses project
code and does not load the larger reader. There is no CDN runtime dependency.
