# Après-midi

- Don't use the visionOS Simulator: no booting it, installing or launching the app in it, screenshots or recordings.
- Check code changes by building for the headset instead:
  `xcodebuild -project PianoVision.xcodeproj -scheme PianoVision -destination 'generic/platform=visionOS' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build`
- Leave how it looks, moves and performs to Kevin on the Vision Pro, and say what to check.
