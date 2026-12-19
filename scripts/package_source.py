#!/usr/bin/env python3
"""Export the public MacSlim source tree, including local edits, without Git history."""

from pathlib import Path
import plistlib
import re
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parent.parent
REQUIRED = (
    ".gitignore", "Package.swift", "LICENSE", "README.md", "CONTRIBUTING.md", "SECURITY.md",
    ".github/workflows/macos.yml", ".github/pull_request_template.md",
    ".github/ISSUE_TEMPLATE/bug_report.md", ".github/ISSUE_TEMPLATE/feature_request.md",
    "scripts/Icon.swift", "scripts/Info.plist", "scripts/build.sh", "scripts/package_source.py",
    "scripts/Render.swift", "scripts/screenshots.sh",
)
TARGETS = ("Sources/SlimApp", "Sources/SlimCore", "Tests/SlimAppTests", "Tests/SlimCoreTests")


def public_files():
    files = [ROOT / name for name in REQUIRED]
    if (ROOT / "CHANGELOG.md").exists():
        files.append(ROOT / "CHANGELOG.md")
    for target in TARGETS:
        sources = list((ROOT / target).glob("[!.]*.swift"))
        if not sources:
            raise SystemExit(f"没有找到 Swift 源码：{target}")
        files.extend(sources)
    files.extend((ROOT / "docs/images").glob("[!.]*.png"))
    for path in sorted(files):
        relative = path.relative_to(ROOT)
        if path.resolve() != path or not path.is_file() or path.stat().st_nlink != 1:
            raise SystemExit(f"缺少文件或文件为链接：{relative}")
        yield relative


def main():
    files = list(public_files())
    info = plistlib.loads((ROOT / "scripts/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version):
        raise SystemExit("请检查 Info.plist 中的版本号。")
    folder = f"MacSlim-{version}"
    output = ROOT / "build" / f"{folder}-source.zip"
    if output.parent.is_symlink() or output.is_symlink():
        raise SystemExit("输出路径指向符号链接，已停止。")
    output.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        archive = Path(stage) / output.name
        with zipfile.ZipFile(archive, "w") as package:
            for path in files:
                # ZipInfo defaults to a fixed timestamp. Do not copy host metadata.
                entry = zipfile.ZipInfo(f"{folder}/{path.as_posix()}")
                entry.create_system = 3
                entry.external_attr = (0o100755 if path.suffix == ".sh" else 0o100644) << 16
                package.writestr(entry, (ROOT / path).read_bytes(), zipfile.ZIP_DEFLATED)
        archive.replace(output)
    print(output.relative_to(ROOT))


if __name__ == "__main__":
    main()
