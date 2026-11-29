# Anki Reimagined for iPhone and iPad

This reader uses the same Rust collection, card template renderer, mark storage, undo system, and collection sync as the desktop app. It requires iOS or iPadOS 17 or later.

## Run on your device

Open `ios/AnkiReimagined.xcodeproj` in Xcode on your Mac. The downloadable project includes the compiled AnkiMobile framework.

1. In the AnkiReimagined target, open **Signing & Capabilities** and select your Apple development team.
2. Connect your iPhone or iPad, select it as the run destination, and press **Run**. Follow Xcode’s device pairing or Developer Mode prompt if one appears.
3. In the app, sign in with the AnkiWeb account used by your desktop collection. Choose **Download from AnkiWeb** to bring an existing collection to this device.

## Study and sync

Choose a deck, then Unmarked, Familiar, or Known. A parent deck includes its subdecks. Reveal the answer, move between cards, or move a card into another group. **Undo mark** returns to the card you moved. Manual study leaves the review schedule intact.

Use **Sync** on the deck list after studying and sync the other device to pick up the changes. Cards are available offline after the first download. The reader displays card text and ruby annotations, including readings from Anki’s `furigana` filter, on either side. It skips audio and image downloads.

## Build from the repository

With Xcode, Rustup and the repository build tools installed, run `just ios-build` for the Apple Silicon simulator or `just ios-build iphoneos` for an unsigned device build. Use Xcode for development signing. Run `just ios-package` to create the portable Xcode project.
