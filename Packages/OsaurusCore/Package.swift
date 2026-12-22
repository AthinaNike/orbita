// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OsaurusCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "OsaurusCore", targets: ["OsaurusCore"]),
        // Out-of-process native plugin host: loads one plugin dylib via the
        // frozen C ABI and executes it over stdio JSON-RPC so the app can
        // kill/restart wedged accessibility/automation plugin code instead
        // of hanging in-process. See `PluginHost/main.swift` and
        // `Services/Plugin/PluginProcessHost.swift`.
        .executable(name: "osaurus-plugin-host", targets: ["osaurus-plugin-host"]),
        // Workflow code-node runtime: JavaScriptCore in a fresh, Seatbelt-
        // confined process per run, killed on timeout or memory breach. See
        // `JSHost/main.swift` and `Services/Workflow/CodeNodeExecutor.swift`.
        .executable(name: "osaurus-js-host", targets: ["osaurus-js-host"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.88.0"),
        // Keep this exact pin aligned with SandboxRuntimeAssets.initfsReference.
        // 0.54 adds the LinuxPod per-container isolation the sandbox relies
        // on, opt-in seccomp, unpacker path-escape fixes, and VMResources
        // (replacing cpuOverhead/memoryOverhead).
        // Keep both app workspace lockfiles in step when bumping.
        .package(url: "https://github.com/apple/containerization.git", exact: "0.54.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1"),
        // MCP pulls EventSource transitively. Enable its AsyncHTTPClient
        // trait at the root so the target's conditional AsyncHTTPClient
        // source has declared NIO/shim dependencies.
        .package(
            url: "https://github.com/mattt/eventsource.git",
            from: "1.4.1",
            traits: [.trait(name: "AsyncHTTPClient")]
        ),
        .package(url: "https://github.com/orlandos-nl/IkigaJSON", from: "2.3.2"),
        // YAML for the declarative `osaurus_config` document (export / plan /
        // apply). Used only by Configuration/Declarative; skills keep their
        // hand-rolled frontmatter parser.
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
        // FluidAudio minors break source compatibility (0.14.3 added a
        // required `language:` to PocketTTS downloads; 0.18.2 moved the
        // English PocketTTS pack). Stay within one minor so a bump is always
        // paired with a `Managers/TTS` + `SpeechService` update.
        // Traits: `TTS` only. `NemoTextProcessing` links a prebuilt Rust
        // staticlib whose personality routine, on top of the Rust code
        // already in this graph, exceeds what compact unwind can encode
        // (ld: "Too many personality routines"). TTS frontends then use
        // FluidAudio's built-in normalizers. `Diarizer` is unused.
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git", "0.18.3" ..< "0.19.0",
            traits: ["TTS"]),
        // VecturaKit 6.x keeps embedding providers out of the core package.
        // `EmbeddingService` supplies the embedder, so the app graph does not
        // pull a transformer/embedding stack.
        .package(
            url: "https://github.com/rryam/VecturaKit",
            revision: "3bc52538f16a95d956c575abbc7e0423737dfd64"
        ),
        .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1", exact: "0.23.2"),
        .package(path: "../OsaurusNetworking"),
        .package(path: "../OsaurusRepository"),
        .package(url: "https://github.com/mgriebling/SwiftMath", from: "1.7.3"),
        .package(url: "https://github.com/raspu/Highlightr", from: "2.3.0"),
        .package(url: "https://github.com/AAChartModel/AAChartKit-Swift.git", from: "9.5.0"),
        // The onboarding dino character (`Resources/Animations/dino.riv`).
        // 6.29 is the first release whose concurrency API (`Worker`, `File`,
        // `ViewModelInstance`) is the supported data-binding path.
        .package(url: "https://github.com/rive-app/rive-ios", from: "6.29.0"),
    ],
    targets: [
        // Vendored SQLCipher 4.6.1 amalgamation (CommonCrypto
        // provider, FTS5 enabled). See `SQLCipher/README.md` for
        // re-build instructions and the FTS5 header-guard maintenance
        // contract. OsaurusCore links this *instead of* Apple's
        // system `import SQLite3` so every SQLite call goes through
        // the SQLCipher-extended build (giving us `sqlite3_key_v2`
        // for at-rest encryption).
        //
        // ⚠️  FTS5 typedef collision. `sqlite3.h` declares
        //     `Fts5ExtensionApi`, `fts5_api`, `Fts5Context`,
        //     `Fts5PhraseIter` and `fts5_extension_function`
        //     UNCONDITIONALLY (they are NOT gated by
        //     `SQLITE_ENABLE_FTS5`). When another module in the
        //     same Swift compilation unit imports Apple's system
        //     `SQLite3`, Swift's Clang importer sees two different definitions
        //     of those typedefs and rejects the build with
        //         'Fts5ExtensionApi' has different definitions in different modules
        //     The fix is three-part:
        //       1. `include/sqlite3.h` wraps the `_FTS5_H` block in
        //          `#ifndef OSAURUS_OMIT_FTS5_HEADERS` (search for
        //          OSAURUS LOCAL MODIFICATION inside that file).
        //       2. `include/OsaurusSQLCipher.h` defines
        //          `OSAURUS_OMIT_FTS5_HEADERS` before including
        //          sqlite3.h so Swift's Clang module import sees the
        //          hidden extension API.
        //       3. The `cSettings` `.define("OSAURUS_OMIT_FTS5_HEADERS")`
        //          below keeps the C compilation path aligned.
        //     `sqlite3.c` itself inlines its own copy of the header
        //     text, so FTS5's SQL-level functionality keeps working;
        //     we only hide the C-extension API, which Osaurus
        //     doesn't use.
        //     `Tests/Storage/SQLCipherVendorGuardTests.swift` asserts
        //     the header guard, umbrella define, and cSettings flag
        //     are in place — CI fails if a SQLCipher bump strips them.
        //
        // ⚠️  sqlite3ext.h collision. Newer macOS SDKs append fields
        //     to `sqlite3_api_routines` before our pinned SQLCipher
        //     adopts that SQLite version. Osaurus does not compile
        //     SQLite loadable extensions, so the umbrella header hides
        //     sqlite3ext.h's loadable-extension API from the Swift
        //     Clang importer while still including the header to keep
        //     module import warnings quiet.
        .target(
            name: "OsaurusSQLCipher",
            path: "SQLCipher",
            sources: ["sqlite3.c"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .define("SQLITE_HAS_CODEC"),
                .define("SQLCIPHER_CRYPTO_CC"),
                .define("SQLITE_TEMP_STORE", to: "2"),
                .define("SQLITE_THREADSAFE", to: "2"),
                .define("SQLITE_ENABLE_FTS5"),
                .define("SQLITE_ENABLE_RTREE"),
                .define("SQLITE_ENABLE_JSON1"),
                .define("SQLITE_ENABLE_COLUMN_METADATA"),
                .define("SQLITE_ENABLE_LOAD_EXTENSION"),
                .define("SQLITE_ENABLE_DBSTAT_VTAB"),
                .define("HAVE_USLEEP", to: "1"),
                // Strip assert()s. Several SQLite asserts reference
                // identifiers only declared inside debug-only build
                // configs (e.g. `bCorrupt`, `startedWithOom`); the
                // shipped library normally compiles with NDEBUG, so
                // do the same here. NDEBUG must be a compile flag,
                // not a late `#define` in source — Apple's
                // `<assert.h>` is a precompiled Clang module whose
                // expansion is fixed at module-compilation time.
                .define("NDEBUG"),
                .define("SQLITE_OMIT_DEPRECATED"),
                .define("SQLITE_DEFAULT_MEMSTATUS", to: "0"),
                // Hide the FTS5 C-extension typedefs from
                // `include/sqlite3.h` so the Swift Clang importer
                // doesn't conflict with the system SQLite3 module —
                // see the long comment above. `sqlite3.c`'s inlined
                // copy of sqlite3.h text is unaffected, so the C
                // compilation of FTS5 keeps working.
                .define("OSAURUS_OMIT_FTS5_HEADERS"),
                // The SQLite amalgamation calls a few self-references
                // before their forward declarations show up; modern
                // Apple clang upgrades this from a warning to an
                // error. Allow the implicit decls only inside this
                // vendored target so we keep strict diagnostics on
                // the rest of the codebase.
                .unsafeFlags([
                    "-Wno-shorten-64-to-32",
                    "-Wno-ambiguous-macro",
                    "-Wno-implicit-function-declaration",
                    "-Wno-unused-but-set-variable",
                    "-Wno-deprecated-non-prototype",
                ]),
            ],
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        // Objective-C shim for framework calls that raise an NSException Swift
        // cannot `catch` (see `osr_catch_exception`). Kept in its own target
        // because a SwiftPM target cannot mix Swift and Objective-C sources.
        .target(
            name: "OsaurusObjCSupport",
            path: "ObjCSupport",
            publicHeadersPath: "include"
        ),
        .target(
            name: "OsaurusCore",
            dependencies: [
                "OsaurusSQLCipher",
                "OsaurusObjCSupport",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "IkigaJSON", package: "IkigaJSON"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "VecturaKit", package: "VecturaKit"),
                .product(name: "OsaurusNetworking", package: "OsaurusNetworking"),
                .product(name: "OsaurusRepository", package: "OsaurusRepository"),
                .product(name: "P256K", package: "swift-secp256k1"),
                .product(name: "libsecp256k1", package: "swift-secp256k1"),
                .product(name: "SwiftMath", package: "SwiftMath"),
                .product(name: "Containerization", package: "containerization"),
                .product(name: "ContainerizationExtras", package: "containerization"),
                .product(name: "ContainerizationArchive", package: "containerization"),
                .product(name: "Highlightr", package: "Highlightr"),
                .product(name: "AAInfographics", package: "AAChartKit-Swift"),
                .product(name: "RiveRuntime", package: "rive-ios"),
            ],
            path: ".",
            exclude: ["Tests", "DesignLibraryTests", "SQLCipher", "ObjCSupport", "PluginHost", "JSHost"],
            // `.copy` keeps the embedding model's folder intact; `.process`
            // would flatten its config.json/tokenizer.json into the bundle root.
            resources: [
                .process("Resources"),
                .copy("Models/Theme/DesignLibrary/LibraryResources"),
                .copy("EmbeddingModels/potion-base-4M"),
            ],
            swiftSettings: [
                // `SystemLanguageModel.contextSize` only exists in the macOS 26.4+
                // SDK. Enable this flag when building against that SDK (or newer) to
                // read the real on-device context window; leave it off on older SDKs
                // (≤ 26.2), where FoundationModelService falls back to `nil`.
                // .define("HAS_FM_CONTEXT_SIZE"),
            ]
        ),
        // Dependency-free (Foundation-only) helper executable: it must never
        // link the app graph, so a wedged app subsystem can't wedge the
        // helper and the binary stays small enough to respawn instantly.
        .executableTarget(
            name: "osaurus-plugin-host",
            path: "PluginHost"
        ),
        // Foundation + JavaScriptCore only, for the same reason.
        .executableTarget(
            name: "osaurus-js-host",
            path: "JSHost"
        ),
        .testTarget(
            name: "DesignLibraryTests",
            dependencies: ["OsaurusCore"],
            path: "DesignLibraryTests"
        ),
        .testTarget(
            name: "OsaurusCoreTests",
            dependencies: [
                "OsaurusCore",
                "OsaurusSQLCipher",
                // Ensures the helper binary is built into the products
                // directory for every test lane (swift test AND xcodebuild),
                // so PluginProcessHostTests can spawn the real executable.
                "osaurus-plugin-host",
                "osaurus-js-host",
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "VecturaKit", package: "VecturaKit"),
            ],
            path: "Tests",
            exclude: ["Fixtures/BrowserPages"],
            resources: [
                .process("ComputerUse/Fixtures"), .copy("Identity/Fixtures"), .copy("Workflow/RegistryFixtures"),
                .copy("Home/Widgets/WidgetFixtures"),
                .copy("Onboarding/StarterV1Fixtures"), .copy("Upgrade/ClassicRootFixture"),
            ]
        ),
    ]
)
