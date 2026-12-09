# Now Playing MPD

A starter macOS SwiftUI app for syncing the Mac's current media with an MPD server.

## Open the project

Open `NowPlayingMPD.xcodeproj` in Xcode and run the `NowPlayingMPD` scheme. The app currently provides a small MPD host/port screen and a TCP connection check. Track detection and MPD metadata updates are the next pieces to implement.

The project targets macOS 13 and uses SwiftUI plus Apple's Network framework. It does not require third-party packages.
