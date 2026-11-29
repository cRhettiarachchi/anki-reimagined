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
