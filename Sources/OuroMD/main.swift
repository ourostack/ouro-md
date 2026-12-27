import Foundation
import AppKit

// Entry point. Command-line flags are handled first and exit before any window
// is created; otherwise the GUI editor launches.

let rawArgs = Array(CommandLine.arguments.dropFirst())

func argValue(_ flag: String) -> String? {
    if let i = rawArgs.firstIndex(of: flag), i + 1 < rawArgs.count {
        return rawArgs[i + 1]
    }
    return nil
}

func hasFlag(_ flag: String) -> Bool { rawArgs.contains(flag) }

if hasFlag("--help") || hasFlag("-h") {
    print(OuroCLI.helpText)
    exit(0)
}
if hasFlag("--mcp") {
    // The MCP door: stdin and stdout belong to the protocol, so this runs before anything can print.
    MainActor.assumeIsolated { OuroMDMCPServer.run(arguments: rawArgs) }
}
if hasFlag("--version") {
    print("ouro-md \(OuroCLI.versionDescription)")
    exit(0)
}
if hasFlag("--bundleprobe") {
    // Diagnostic: print where Bundle.main resolves + whether the SwiftPM
    // resource bundle is findable, WITHOUT touching Bundle.module (which
    // fatalErrors when it can't find the bundle). Used to debug packaging.
    let main = Bundle.main
    print("bundleURL:    \(main.bundleURL.path)")
    print("resourceURL:  \(main.resourceURL?.path ?? "nil")")
    print("executableURL:\(main.executableURL?.path ?? "nil")")
    let name = "ouro-md_OuroMD.bundle"
    for (label, base) in [("bundleURL", main.bundleURL), ("resourceURL", main.resourceURL ?? main.bundleURL)] {
        let candidate = base.appendingPathComponent(name).path
        print("  \(label)/\(name): \(FileManager.default.fileExists(atPath: candidate) ? "EXISTS" : "missing")  (\(candidate))")
    }
    // Exercise the actual resolver the app uses — this is the real go/no-go.
    if let web = OuroResources.web("index", "html") {
        print("OuroResources.web(index.html): FOUND  (\(web.path))")
        exit(0)
    } else {
        print("OuroResources.web(index.html): NOT FOUND")
        exit(1)
    }
}
if hasFlag("--list-themes") {
    for theme in ThemeStore.shared.themes {
        print("\(theme.id)\t\(theme.displayName)")
    }
    exit(0)
}
if hasFlag("--render") {
    guard let path = argValue("--render") else {
        FileHandle.standardError.write(Data("ouro-md: --render requires a FILE path\n".utf8))
        exit(2)
    }
    OuroCLI.render(path: path, themeId: argValue("--theme") ?? ThemeStore.shared.defaultTheme.id)
}

if hasFlag("--undotest") {
    UndoTester().run()
}

if hasFlag("--wraptest") {
    WrapTester().run()
}

if hasFlag("--linktest") {
    LinkTester(
        markdownPath: argValue("--linktest-file"),
        artifactDirectoryPath: argValue("--linktest-artifact-dir"),
        requestedMode: argValue("--linktest-mode")
    ).run()
}

if hasFlag("--wrapgluetest") {
    WrapGlueTester().run()
}

if hasFlag("--tablewraptest") {
    let width = Double(argValue("--tablewrap-width") ?? "") ?? 480
    let height = Double(argValue("--tablewrap-height") ?? "") ?? 640
    TableWrapTester(markdownPath: argValue("--tablewrap-file"), viewportWidth: CGFloat(width), viewportHeight: CGFloat(height)).run()
}

if hasFlag("--codewraptest") {
    let width = Double(argValue("--codewrap-width") ?? "") ?? 480
    let height = Double(argValue("--codewrap-height") ?? "") ?? 640
    CodeWrapTester(viewportWidth: CGFloat(width), viewportHeight: CGFloat(height)).run()
}

if hasFlag("--alerttest") {
    AlertMarkerTester().run()
}

if hasFlag("--mermaidcliptest") {
    MermaidClipTester().run()
}

if hasFlag("--reloadrendertest") {
    ReloadRenderTester().run()
}

if hasFlag("--darkdiagramtest") {
    DarkDiagramTester().run()
}

if hasFlag("--writingtoolstest") {
    WritingToolsTester().run()
}

if hasFlag("--changehighlighttest") {
    ChangeHighlightTester().run()
}

if hasFlag("--selectionblurtest") {
    SelectionBlurTester().run()
}

if hasFlag("--copyflavortest") {
    CopyFlavorTester().run()
}

if hasFlag("--renderprobe") {
    RenderProbe().run()
}

if hasFlag("--performanceprobe") {
    MainActor.assumeIsolated {
        PerformanceProbe().run()
    }
}

if hasFlag("--accessibilityaudit") {
    MainActor.assumeIsolated {
        AccessibilityAuditTester().run()
    }
}

if hasFlag("--markdownparitytest") {
    MainActor.assumeIsolated {
        MarkdownParityTester().run()
    }
}

if hasFlag("--visualqatest") {
    let width = Double(argValue("--visualqa-width") ?? "") ?? 720
    let height = Double(argValue("--visualqa-height") ?? "") ?? 900
    VisualQATester(
        markdownPath: argValue("--visualqa-file"),
        viewportWidth: CGFloat(width),
        viewportHeight: CGFloat(height),
        themeID: argValue("--theme") ?? ThemeStore.shared.defaultTheme.id,
        zoom: Double(argValue("--visualqa-zoom") ?? "") ?? 1.0
    ).run()
}

if hasFlag("--searchrevealtest") {
    SearchRevealTester().run()
}

if hasFlag("--uisurfacetest") {
    MainActor.assumeIsolated {
        UISurfaceTester().run()
    }
}

if hasFlag("--editorsurfacetest") {
    MainActor.assumeIsolated {
        EditorSurfaceTester().run()
    }
}

if hasFlag("--firstlaunchtest") {
    MainActor.assumeIsolated {
        FirstLaunchTester().run()
    }
}

if hasFlag("--liveupdatetest") {
    guard let fromVersion = argValue("--live-update-from-version"),
          let destination = argValue("--live-update-destination") else {
        FileHandle.standardError.write(Data("ouro-md: --liveupdatetest requires --live-update-from-version and --live-update-destination\n".utf8))
        exit(2)
    }
    LiveUpdateTester(
        fromVersion: fromVersion,
        expectedToVersion: argValue("--live-update-to-version"),
        destinationBundle: URL(fileURLWithPath: destination)
    ).run()
}

if hasFlag("--roundtrip") {
    guard let path = argValue("--roundtrip") else {
        FileHandle.standardError.write(Data("ouro-md: --roundtrip requires a FILE path\n".utf8))
        exit(2)
    }
    let out = argValue("--out").map { URL(fileURLWithPath: $0) }
    do {
        try RoundTripper(
            fileURL: URL(fileURLWithPath: path),
            outURL: out,
            strictRaw: argValue("--roundtrip-strict") == "raw"
        ).run()
    } catch {
        FileHandle.standardError.write(Data("roundtrip: cannot read \(path): \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

if hasFlag("--shoot") {
    guard let path = argValue("--shoot") else {
        FileHandle.standardError.write(Data("ouro-md: --shoot requires a FILE path\n".utf8))
        exit(2)
    }
    let out = argValue("--out") ?? "/tmp/ouro-shot.png"
    let themeID = argValue("--theme") ?? ThemeStore.shared.defaultTheme.id
    let width = Double(argValue("--width") ?? "") ?? 1000
    let height = Double(argValue("--height") ?? "") ?? 1300
    Snapshotter(fileURL: URL(fileURLWithPath: path),
                outURL: URL(fileURLWithPath: out),
                themeID: themeID,
                size: NSSize(width: width, height: height),
                zoom: Double(argValue("--zoom") ?? "") ?? 1.0,
                selectionScript: argValue("--select-js")).run()
}

// GUI launch.
MainActor.assumeIsolated {
    let appDelegate = AppDelegate()
    if let firstFile = rawArgs.first(where: { !$0.hasPrefix("-") }) {
        appDelegate.initialFilePath = firstFile
    }

    // A Markdown editor must keep literal quotes and dashes: macOS smart
    // substitution would silently curl " into “ ” (corrupting the source on
    // save) and also defeats the auto-pair skip-over. Turn it off for our app's
    // text input before any editor view comes up.
    UserDefaults.standard.set(false, forKey: "NSAutomaticQuoteSubstitutionEnabled")
    UserDefaults.standard.set(false, forKey: "NSAutomaticDashSubstitutionEnabled")

    let application = NSApplication.shared
    application.setActivationPolicy(.regular)
    application.delegate = appDelegate
    MenuBuilder.install(into: application, target: appDelegate)
    application.run()
}
// Rehearsal of #313: an app change under a released version. Not for merging.
