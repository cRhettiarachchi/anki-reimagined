# Copyright: Anki Software, LLC and contributors
# License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
"""Package both Rust target libraries for use with Xcode."""
import shutil
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

root = Path("out/ios").resolve()
destination = root / "AnkiMobile.xcframework"
headers = Path("ios/Core/include").resolve()
args = ["xcodebuild", "-create-xcframework"]
for target in ("aarch64-apple-ios", "aarch64-apple-ios-sim"):
    args.extend(["-library", str(root / "rust" / target / "release/libanki_mobile.a"),
                 "-headers", str(headers)])
with TemporaryDirectory(dir=root) as stage:
    product = Path(stage) / destination.name
    subprocess.run([*args, "-output", str(product)], check=True)
    if destination.exists():
        shutil.rmtree(destination)
    product.rename(destination)

# Bundle the exact reviewer, MathJax installation and styles used on desktop.
web = Path("out/qt/_aqt/data/web")
reviewer = root / "Reviewer"
shutil.copytree("ios/Reviewer", reviewer, dirs_exist_ok=True, ignore=shutil.ignore_patterns("._*"))
for asset in ("js/reviewer.js", "css/webview.css", "css/reviewer.css", "js/mathjax.js"):
    target = reviewer / asset
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(web / asset, target)
shutil.copytree(web / "js/vendor/mathjax", reviewer / "js/vendor/mathjax", dirs_exist_ok=True)
