# Now Playing MPD

A macOS command-line utility that connects to MPD and publishes the current track, artwork, playback position, and transport controls to macOS Now Playing.

Edit `MPDSettings.swift` to set the MPD server host and port. Build the `NowPlayingMPD` scheme in Xcode, then run `build/Debug/NowPlayingMPD` from Terminal. The process stays running while it syncs MPD with macOS Now Playing; logs are written to stdout.

The project targets macOS 13 and uses Apple's Network and MediaPlayer frameworks. It has no graphical interface or third-party dependencies.
