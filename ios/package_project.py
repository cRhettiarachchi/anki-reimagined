# Copyright: Anki Software, LLC and contributors
# License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

output = Path("out/Anki-Reimagined-iPhone-iPad.zip")
inputs = [
    Path("ios/App"),
    Path("ios/App.xcconfig"),
    Path("ios/AnkiReimagined.xcodeproj/project.pbxproj"),
    Path("ios/AnkiReimagined.xcodeproj/xcshareddata"),
    Path("ios/README.md"),
    Path("LICENSE"),
    Path("out/ios/AnkiMobile.xcframework"),
    Path("out/ios/Reviewer"),
]
staging = output.with_suffix(".partial")
with ZipFile(staging, "w", compression=ZIP_DEFLATED, compresslevel=5) as archive:
    for item in inputs:
        for path in sorted(item.rglob("*")) if item.is_dir() else [item]:
            if path.is_file() and not path.name.startswith("."):
                archive.write(path, Path("Anki Reimagined") / path)
staging.replace(output)
print(output.resolve())
