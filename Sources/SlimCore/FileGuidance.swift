import Foundation

public struct FileGuidance: Equatable, Sendable {
    public enum Verdict: String, Sendable {
        case review = "确认后可删除"
        case keep = "建议保留"
        case inspect = "先查看子项"
        case unknown = "用途不明，先保留"
    }

    public let verdict: Verdict
    public let purpose: String
    public let advice: String

    fileprivate init(_ verdict: Verdict, _ purpose: String, _ advice: String) {
        self.verdict = verdict
        self.purpose = purpose
        self.advice = advice
    }
}

public extension Entry {
    /// Estimates from scan metadata only. Review still enforces duplicate and identity checks.
    var guidance: FileGuidance {
        if kind == .trash {
            return FileGuidance(.keep, "已移入废纸篓，仍占用磁盘空间。",
                                "误删时请在清倒前打开废纸篓，右键选择“放回原处”。")
        }
        if mayBePartialDownload {
            return FileGuidance(.keep, "名称提示下载可能尚未完成，里面可能有断点续传数据。",
                                "请在下载它的浏览器或应用中查看进度。不再需要时，在那里取消下载。")
        }
        if canTrash && kind == .cache {
            return FileGuidance(.review, "编译时生成的中间文件，可加快后续构建。",
                                "先停下构建并关闭项目。下次需要重新编译，也可能要下载依赖。")
        }
        let suffix = Policy.ext(name.lowercased())
        if !canTrash, let protected = protectionGuidance(suffix) { return protected }
        if isDirectory {
            return FileGuidance(.inspect, "这里显示整个文件夹的占用，里面可能有多种资料。",
                                "先查看子项，按占用找到具体文件。看不到时可单独扫描此文件夹。")
        }
        if let format = Self.personalFormat(suffix) {
            if canTrash { return FileGuidance(.review, format.purpose, format.advice) }
            return FileGuidance(.keep, format.purpose, "此位置或文件受保护。先在访达中核实来源和用途。")
        }
        return FileGuidance(.unknown, "仅凭名称和位置无法判断文件的用途。",
                            "在访达中显示，按 ⌘I 查看种类和所在文件夹。来源不明时不要打开或删除。")
    }
}

private extension Entry {
    func protectionGuidance(_ suffix: String) -> FileGuidance? {
        let parts = (path.lowercased() as NSString).pathComponents
        if parts.contains(where: { $0 == "mobilesync" || $0.contains("backup") || $0.contains("备份") }) {
            return FileGuidance(.keep, "名称或位置提示这可能是备份，用于恢复设备或资料。",
                                "先核对备份日期和其他副本。请通过创建备份的应用管理，避免破坏整份备份。")
        }
        if parts.contains(where: { $0.hasSuffix(".photoslibrary") || $0.hasSuffix(".photolibrary") }) {
            return FileGuidance(.keep, "照片图库可能包含原片、相册和编辑记录。",
                                "请在“照片”中整理。若开启了云同步，删除可能影响其他设备。")
        }
        if parts.contains(where: { $0.hasSuffix(".fcpbundle") || $0.hasSuffix(".imovielibrary")
            || $0.hasSuffix(".musiclibrary") || $0.hasSuffix(".tvlibrary") }) {
            return FileGuidance(.keep, "媒体资料库可能包含原始素材、播放列表或剪辑工程。",
                                "请在管理资料库的应用中核对素材，单独移走文件可能导致媒体丢失。")
        }
        if kind == .model {
            if suffix == "bin" && !parts.contains(where: { Policy.modelDirs.contains(String($0)) }) {
                return FileGuidance(.unknown, "BIN 是通用二进制格式，可能是模型、固件或应用数据。",
                                    "在访达中核对上级目录和同名文件，确认所属应用前先保留。")
            }
            return FileGuidance(.keep, "可能是本地 AI 模型或配套资源，用于推理、绘图等任务。",
                                "先在模型管理工具中检查引用。移走后任务可能失败，需要重新下载。")
        }
        if parts.contains("coresimulator") {
            return FileGuidance(.keep, "可能是 Xcode 模拟器的系统文件、测试应用或设备资料。",
                                "先保存测试数据，再通过 Xcode 管理不再使用的模拟器。")
        }
        if parts.contains(where: { $0.hasSuffix(".xcarchive") }) {
            return FileGuidance(.keep, "Xcode 归档可能包含发布版本和分析崩溃所需的调试信息。",
                                "先确认不需要再分发或排查这个版本，再在 Xcode 中管理归档。")
        }
        if parts.contains("caches") || parts.contains(".cache") {
            return FileGuidance(.keep, "缓存常用于加快加载，也可能存有离线内容。",
                                "先核对离线资料，再用原应用的清理功能。")
        }
        if kind == .cache || parts.contains(".build") || parts.contains("deriveddata") {
            return FileGuidance(.keep, "开发工具目录可能混有缓存、依赖和项目数据，无法确认全部都能重建。",
                                "优先通过开发工具清理，避免直接移走整个目录。")
        }
        if parts.contains(".git") {
            return FileGuidance(.keep, "Git 仓库保存版本历史、分支和本地提交。",
                                "先在项目中检查同步状态，未推送的历史可能只有这份。")
        }
        if kind == .project {
            return FileGuidance(.keep, "可能是项目源码、依赖或工程引用的素材。",
                                "先核对项目和版本库中的备份。移走后可能无法构建或找回修改。")
        }
        if parts.last == "docker.raw" || parts.last == "docker.qcow2" {
            return FileGuidance(.keep, "Docker 的虚拟磁盘可能同时保存镜像、容器和数据卷。",
                                "先核对数据卷，再通过 Docker 管理镜像和容器。移走磁盘可能丢失全部本地数据。")
        }
        if ["qcow2", "vmdk", "vdi", "vhd", "vhdx"].contains(suffix)
            || parts.contains(where: { $0.hasSuffix(".pvm") || $0.hasSuffix(".vmwarevm") || $0.hasSuffix(".utm") }) {
            return FileGuidance(.keep, "虚拟机或它的磁盘，可能保存整个系统和里面的文件。",
                                "先核对快照和备份。单独移走磁盘可能导致虚拟机无法启动。")
        }
        if !isDirectory && ["sqlite", "sqlite3", "db", "sqlite-wal", "sqlite-shm", "db-wal", "db-shm"].contains(suffix) {
            return FileGuidance(.keep, "可能是数据库或配套文件，保存应用记录和未写完的更改。",
                                "请在原应用中备份并管理记录，单独移走可能损坏数据库。")
        }
        if parts.contains(where: { $0.hasSuffix(".app") || $0.hasSuffix(".framework") }) {
            return FileGuidance(.keep, "应用程序或其运行需要的组件和资源。",
                                "单独移走组件可能导致应用打不开。若不再使用，请按应用说明卸载。")
        }
        if !isDirectory && ["plist", "json", "yaml", "yml", "toml", "ini"].contains(suffix) {
            return FileGuidance(.keep, "这类文件常保存应用设置、索引或结构化数据。",
                                "请核对所属应用。移走后可能重置偏好设置或丢失记录。")
        }
        if !isDirectory && suffix == "log" {
            return FileGuidance(.keep, "可能是记录运行状态和错误的日志文件。",
                                "先确认所属应用是否还在写入或排查故障，再用应用内的清理功能。")
        }
        if parts.contains(where: { ["library", "application support", "containers", "group containers"].contains($0) }) {
            return FileGuidance(.keep, "系统或应用在这里保存设置、账号资料和本地数据。",
                                "通过上级文件夹核对所属应用，优先在应用内管理数据。")
        }
        return nil
    }

    static func personalFormat(_ suffix: String) -> (purpose: String, advice: String)? {
        switch suffix {
        case "dmg", "iso":
            return ("磁盘映像，可装载为磁盘，里面可能是安装程序或个人资料。",
                    "先核对来源和内容。若仅用于安装，推出映像后确认应用仍能启动。")
        case "pkg", "mpkg":
            return ("安装包，用于在 Mac 上安装软件。", "确认安装已完成，且无需保留这个版本来重装。")
        case "ipsw":
            return ("设备固件，用于更新或恢复系统。", "确认设备没有正在更新或恢复，且不需保留此版本。")
        case _ where Policy.archives.contains(suffix):
            return ("压缩包，可能打包了多个文件或整个文件夹。", "确认所需文件已完整解压或另有备份。来源不明时不要打开。")
        case "mp4", "mov", "mkv", "avi", "webm", "m4v":
            return ("视频文件，可能是录屏、原片或导出成片。", "预览并核对备份，确认剪辑工程不再引用这份素材。")
        case "wav", "mp3", "aac", "flac", "m4a", "aiff":
            return ("音频文件，可能是音乐、录音或音轨。", "试听并检查是否为唯一的原始录音，或仍被工程引用。")
        case _ where Policy.media.contains(suffix):
            return ("图片文件，可能是照片、截图或设计素材。", "预览并核对原图和备份，确认没有应用或项目仍在使用。")
        case "srt", "vtt":
            return ("字幕文件，保存对白和显示时间。", "检查同名视频是否需要外挂字幕，确认有副本再处理。")
        case _ where Policy.docs.contains(suffix):
            return ("\(suffix.uppercased()) 文档，可能包含个人资料或工作成果。", "先预览内容，确认版本和备份，避免移走唯一副本。")
        default:
            return nil
        }
    }
}
