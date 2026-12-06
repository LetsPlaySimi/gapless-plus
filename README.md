# Gapless+

Gapless+ is a fork of [Gapless](https://github.com/neithern/g4music) (GPL-3.0-or-later) with a
Spotify-style library layout and server sync. All original credit goes to the Gapless authors.

## What is new

- **Playlist sidebar on the left.** Playlists moved out of the tab bar into their own bar:
  - search icon that expands into a search bar (Esc closes it)
  - **+** button to create a playlist (saved as an `.m3u` in your music folder)
  - **Downloaded** filter: only playlists whose songs are all local files
  - hide button; a show button then appears in the main header
  - right-click a playlist (or long-press it) to open its menu:
    - **Rename…** changes the playlist title (the file name stays the same)
    - **Set Preview Image…** copies a JPEG, PNG or WebP image next to the playlist, with the same name
      (for example `Chill.jpg` for `Chill.m3u`). **Remove Preview Image** deletes this copy.
    - **Share…** packs the playlist, its songs and its preview image into one `.tar.gz` file.
      All files go into one folder, and the `.m3u` in it refers to the songs by their names in that folder.
      Songs that are not local files are not included.
    - **Delete…** moves the playlist file and its preview image to the trash. The songs stay.
- **Server sync over SSH / SFTP / FTP** (main menu: *Server Settings…* and *Sync with Server*):
  - default local folder is `/home/$USER/music`, changeable in Server Settings
  - after connecting, both folders are compared; new local files (music and playlists) are offered
    for upload, then new server files for download. Each time choose **Transfer All**,
    **Skip**, or tick files and **Transfer Selected**
  - transport uses GIO/GVfs, so install `gvfs-backends` (on most GNOME systems it already is).
    Passwords are asked at connect time and never stored; SSH keys and the agent work.

Missing files are synced as described above and nothing is deleted. Playlists (`.m3u`) are the exception
to "nothing is overwritten", because they can be edited on both sides:

- every saved `.m3u` carries a `#LASTCHANGE:<UTC time>` line (older files without it fall back to the file date)
- if the same playlist exists on both sides with different content, you are asked what to do:
  **Use Newer**, **Keep This Computer's**, **Keep Server's** or **Skip**, optionally for all remaining
  playlists, with a **Show Differences** view (red = only here, green = only on the server)
- copies that differ only by their timestamp are not reported

## Discord status ("Listening to …")

Main menu → *Discord Presence…* → switch *Show what I'm listening to* on. Keep the Discord desktop app running
(native, Flatpak and Snap sockets are all detected). The song title and artist are shown with a progress bar,
and the status is removed when you pause or stop. It only talks to Discord's local socket.

**For whoever builds/distributes Gapless+:** create one application at
https://discord.com/developers/applications (its name is what Discord shows after "Listening to", its icon is
shown on the status) and build with its Application ID, so users need no Discord setup:

    meson setup build -Ddiscord_client_id=123456789012345678

(NixOS: `mesonFlags = [ "-Ddiscord_client_id=123456789012345678" ];` in `default.nix`.)
The ID is public, not a secret. Without it, each user pastes their own ID in the same dialog.

## Build

    sudo apt install valac meson libgtk-4-dev libadwaita-1-dev libgstreamer1.0-dev \
         libgstreamer-plugins-base1.0-dev libgstreamer-plugins-bad1.0-dev gvfs-backends
    meson setup build && ninja -C build && sudo ninja -C build install

---

<img align="left" alt="Project logo" src="data/icons/hicolor/scalable/apps/app.svg" />

# Gapless
Play your music elegantly.

<img src="https://gitlab.gnome.org/neithern/screenshots/-/raw/main/g4music/window.png" width="1134"/>
<img src="https://gitlab.gnome.org/neithern/screenshots/-/raw/main/g4music/albums.png" width="1134"/>
<img src="https://gitlab.gnome.org/neithern/screenshots/-/raw/main/g4music/playing.png" width="462"/>
<img src="https://gitlab.gnome.org/neithern/screenshots/-/raw/main/g4music/playlist.png" width="466"/>

Gapless (AKA: G4Music) is a light weight music player written in GTK4, focuses on large music collection.

## Features
- Supports most music file types, Samba and any other remote protocols (depends on GIO and GStreamer).
- Fast loading and parsing thousands of music files in very few seconds, monitor local changes.
- Low memory usage for large music collection with album covers (embedded and external), no thumbnail caches to store.
- Group and sorts by album/artist/title, shuffle list, full-text searching.
- Fluent adaptive user interface for different screen (Desktop, Tablet, Mobile).
- Gaussian blurred cover as background, follows GNOME light/dark mode.
- Supports creating and editing playlists, drag cover to change order or add to another playlist.
- Supports drag and drop with other apps.
- Supports audio peaks visualizer.
- Supports gapless playback.
- Supports normalizing volume with ReplayGain.
- Supports specified audio sink.
- Supports MPRIS control.

## Install from Flathub
<a href="https://flathub.org/apps/com.github.neithern.g4music">
<img src="https://flathub.org/assets/badges/flathub-badge-en.png" width="240"/></a>

## Install from Snapcraft (unofficial)
<a href="https://snapcraft.io/g4music">
<img alt="Get it from the Snap Store" src="https://camo.githubusercontent.com/ab077b20ad9938c23fbdac223ab101df5ed27329bbadbe7f98bfd62d5808f0a7/68747470733a2f2f736e617063726166742e696f2f7374617469632f696d616765732f6261646765732f656e2f736e61702d73746f72652d626c61636b2e737667" data-canonical-src="https://snapcraft.io/static/images/badges/en/snap-store-black.svg" width="240" style="max-width: 100%;"> 

## FreeBSD Dependencies

```bash
pkg install vala meson libadwaita gstreamer1-plugins-all gettext gtk4
```

## How to build 
It is written in Vala, simple and clean code, with few third-party dependencies:

1. Clone the code from gitlab.
2. Install vala, develop packages of gtk4, libadwaita, gstreamer.
3. Run in the project directory:

    `meson setup build --buildtype=release`

    `meson install -C build`

## Change Log
Check the [release tags](https://gitlab.gnome.org/neithern/g4music/-/tags) for change log.
