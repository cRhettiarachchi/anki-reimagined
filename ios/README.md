# Anki Reimagined for iPhone and iPad

This reader uses the same Rust collection, card template renderer, mark storage, undo system, and collection sync as the desktop app. It requires iOS or iPadOS 17 or later.

## Run on your device

Open `ios/AnkiReimagined.xcodeproj` in Xcode on your Mac. The downloadable project includes the compiled AnkiMobile framework and the bundled desktop reviewer assets.

1. In the AnkiReimagined target, open **Signing & Capabilities** and select your Apple development team.
2. Connect your iPhone or iPad, select it as the run destination, and press **Run**. Follow Xcode’s device pairing or Developer Mode prompt if one appears.
3. In the app, sign in with the AnkiWeb account used by your desktop collection. Choose **Download from AnkiWeb** to bring an existing collection to this device.

## Study and sync

Choose a deck, then Unmarked, Familiar, or Known. A parent deck includes its subdecks. Reveal the answer, move between cards, or move a card into another group. **Undo mark** returns to the card you moved. Manual study leaves the review schedule intact.

Use **Sync** on the deck list to update your cards, marks, and media. If you used an earlier build that downloaded only the collection, tap **Sync collection** once on each device. Keep the app open until it says **Cards and media synced**. The media sync checks its own history, downloads missing files from AnkiWeb, and resumes on a later sync if interrupted.

If group counts differ after upgrading from the older group format, sync the updated desktop app first, then tap **Sync collection** on each mobile device. The first desktop sync republishes the existing per-card groups, including Unmarked. After that, changes from either device travel with the card during normal sync. No collection replacement is needed for this repair.

The card view uses the desktop reviewer for HTML, note-type CSS, template scripts, ruby, image occlusion, and MathJax. Images and animated GIFs load from the device’s media folder. Recordings follow the deck’s autoplay setting. Tap a recording’s play button to repeat it or **Replay audio** for the side’s playlist. Typed-answer cards use Anki’s comparison engine. Offline review uses the collection and media already on the device. Templates that reference external websites still need an internet connection.

## Build from the repository

With Xcode, Rustup and the repository build tools installed, run `just ios-build` for the Apple Silicon simulator or `just ios-build iphoneos` for an unsigned device build. Use Xcode for development signing. Run `just ios-package` to create the portable Xcode project.
