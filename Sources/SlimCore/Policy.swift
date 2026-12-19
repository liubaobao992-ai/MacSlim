import Foundation

enum Policy {
    static let personal: Set<String> = ["Downloads", "Desktop", "Documents", "Movies", "Pictures", "Music"]
    static let projectMarkers: Set<String> = [
        ".git", ".svn", ".hg", "package.swift", "package.json", "cargo.toml", "pom.xml",
        "go.mod", "pyproject.toml", "requirements.txt", "makefile", "cmakelists.txt",
        "build.gradle", "build.gradle.kts", "composer.json", "gemfile", "pubspec.yaml"
    ]
    private static let projectChildren: Set<String> = ["src", "sources", "node_modules", ".venv", "venv"]
    static let projectDirs: Set<String> = projectChildren.union([
        "build", "target", "dist", "vendor",
        "projects", "developer", "代码", "源码", "项目", "工程", "repos"
    ])
    private static let managedFolders: Set<String> = [
        "mobilesync",
        "settings", "application support", "appdata", "library", "containers", "group containers",
        "coresimulator", "caches", "deriveddata"
    ]
    static let partialDownloads: Set<String> = ["incomplete", "crdownload", "part", "partial", "download"]
    private static let mediaLibraries: Set<String> = [
        "photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle"
    ]
    static let packages: Set<String> = mediaLibraries.union([
        "app", "bundle", "framework", "pkg", "plugin", "xcassets",
        "band", "logicx", "sparsebundle", "backupbundle", "pages",
        "numbers", "key", "rtfd", "vmwarevm", "pvm", "utm", "xcodeproj", "xcworkspace", "playground",
        "xctest", "xcarchive", "xcframework", "kext", "appex", "dsym", "prefpane", "qlgenerator", "saver", "service"
    ])
    static let modelDirs: Set<String> = [
        "models", "model", "模型", "checkpoints", "weights", "loras", "diffusion_models",
        ".ollama", ".lmstudio", ".sushi", "huggingface", "comfyui", "comfyui-shared"
    ]
    static let modelExtensions: Set<String> = [
        "gguf", "safetensors", "ckpt", "ggml", "pt", "pth", "onnx", "mlmodel", "mlmodelc",
        "mlpackage", "tflite", "h5", "pkl", "npz", "pb", "torchscript", "bin"
    ]
    static let sources: Set<String> = [
        "swift", "m", "mm", "c", "cpp", "h", "hpp", "cc", "cs", "java", "kt", "kts", "scala",
        "py", "pyi", "ipynb", "rs", "go", "rb", "php", "sh", "zsh", "fish", "bash", "lua",
        "js", "ts", "tsx", "jsx", "vue", "svelte", "html", "css", "scss", "sql", "dart", "pl",
        "xib", "storyboard", "metal", "gradle", "r", "asm", "cmake", "proto"
    ]
    static let installers: Set<String> = ["dmg", "pkg", "mpkg", "iso", "ipsw"]
    static let archives: Set<String> = ["zip", "tar", "gz", "bz2", "rar", "7z", "xz", "tgz", "zst"]
    static let media: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "tiff", "bmp", "mp4", "mov", "mkv",
        "avi", "webm", "m4v", "wav", "mp3", "aac", "flac", "m4a", "aiff", "avif"
    ]
    static let docs: Set<String> = [
        "txt", "md", "rtf", "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "csv",
        "epub", "pages", "numbers", "odt", "ods", "odp", "srt", "vtt"
    ]

    static func ext(_ name: String) -> String {
        guard let dot = name.lastIndex(of: ".") else { return "" }
        return String(name[name.index(after: dot)...])
    }

    // The file system tests the first byte even when a combining mark follows it.
    private static func hidden(_ name: String) -> Bool { name.utf8.first == UInt8(ascii: ".") }

    // Preserve the scan and byte count, but never authorize a path whose displayed
    // order or line boundaries can be changed by embedded control characters.
    static func ambiguousForReview(_ path: String) -> Bool {
        path.unicodeScalars.contains { scalar in
            if scalar.isASCII { return scalar.value < 32 || scalar.value == 127 }
            return scalar.properties.isBidiControl || scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
        }
    }

    static func exclude(_ name: String) -> String? {
        if name.contains("shadowrocket") || name.contains("shadworket") || name.contains("shadworet") {
            return "已排除的应用数据"
        }
        if name == "cloudstorage" || name == "mobile documents" || name.hasSuffix(".icloud") {
            return "云存储或占位文件"
        }
        return nil
    }

    static func isProject(_ names: [String], detectLooseCode: Bool) -> Bool {
        names.contains { raw in
            let name = raw.lowercased()
            return projectMarkers.contains(name) || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")
                || (detectLooseCode && (projectChildren.contains(name) || name.hasSuffix(".xcassets")
                    || sources.contains(ext(name))))
        }
    }

    private static func isBackup(_ name: String) -> Bool {
        name.contains("backup") || name.contains("备份")
    }

    // Check directory names only. A Contents subtree is conservatively treated as a
    // bundle even if its extension is unregistered or Info.plist cannot be opened.
    static func protectedFolder(_ name: String) -> Bool {
        let suffix = ext(name)
        return hidden(name) || isBackup(name) || packages.contains(suffix)
            || managedFolders.contains(name) || partialDownloads.contains(suffix)
    }

    static func hasManagedContents(_ names: [String]) -> Bool {
        var index = false
        var companion = false
        for raw in names {
            let name = raw.lowercased()
            if name == "contents" || mediaLibraries.contains(ext(name))
                || (hidden(name) && name.hasSuffix(".lock")) { return true }
            if name == "index.json" { index = true }
            if name == ".tmp" || name == "plays" || name == "avatars" { companion = true }
            if index && companion { return true }
        }
        return false
    }

    static func directory(_ name: String, parent: Kind, project: Bool, managed: Bool) -> Kind {
        let suffix = ext(name)
        if parent == .trash || name == ".trash" || name == ".trashes" { return .trash }
        if parent == .model || modelDirs.contains(name) || modelExtensions.contains(suffix) { return .model }
        if parent == .protected || managed || protectedFolder(name) { return .protected }
        if parent == .project || project || projectDirs.contains(name) { return .project }
        return parent
    }

    static func file(_ name: String, parent: Kind) -> Kind {
        if parent == .trash { return .trash }
        let suffix = ext(name)
        if parent == .model || modelExtensions.contains(suffix) { return .model }
        if parent == .project || sources.contains(suffix) || projectMarkers.contains(name) { return .project }
        guard parent == .ordinary, !hidden(name), !isBackup(name) else { return .protected }
        if installers.contains(suffix) { return .installer }
        if archives.contains(suffix) { return .archive }
        if media.contains(suffix) { return .media }
        return docs.contains(suffix) ? .ordinary : .protected
    }

    static func reason(_ kind: Kind) -> String {
        switch kind {
        case .ordinary: return "常用个人目录中的文档"
        case .archive: return "常用个人目录中的压缩包"
        case .installer: return "常用个人目录中的安装包或磁盘映像"
        case .media: return "常用个人目录中的图片、音频或视频"
        case .cache: return "已识别的编译中间产物"
        case .project: return "源码、项目或构建目录，可能包含工作成果"
        case .model: return "模型目录或权重文件，可能被本地工具引用"
        case .trash: return "已经在废纸篓中"
        case .protected: return "应用数据、备份或无法确认用途的内容"
        }
    }
}

extension Entry {
    /// A filename or enclosing download package is a hint, not proof of active writes.
    public var mayBePartialDownload: Bool {
        (path as NSString).pathComponents.contains { Policy.partialDownloads.contains(Policy.ext($0.lowercased())) }
    }
}

extension Policy {
    static func isCacheSummary(path: String, home: String) -> Bool {
        path.hasSuffix("/.build") || path.hasSuffix("/.cache") || path == home + "/Library/Developer"
            || path == home + "/Library/Developer/Xcode/DerivedData" || path == home + "/Library/Caches"
    }

    private static let buildExtensions: Set<String> = [
        "o", "d", "dia", "swiftdeps", "swiftmodule", "swiftinterface", "swiftdoc",
        "swiftsourceinfo", "swiftconstvalues", "pcm", "pch", "a", "dylib", "bc",
        "linkfilelist", "swiftfilelist", "swiftmodulemap", "xcfilelist", "xcactivitylog"
    ]

    static func isBuildArtifact(_ name: String) -> Bool {
        !hidden(name) && !isBackup(name) && buildExtensions.contains(ext(name))
    }
}
