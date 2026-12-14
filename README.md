<img align="left" alt="Project logo" src="data/icons/hicolor/scalable/apps/app.svg" width="96" />

# Gapless+

Gapless+ is a fork of [Gapless](https://github.com/neithern/g4music) (GPL-3.0-or-later) with a
Spotify-style library layout, server sync and a YouTube **Discover** page. All original credit goes to the
Gapless authors.

<br clear="left" />

- [What is new](#what-is-new)
- [Discord status](#discord-status)
- [Install and build](#install-and-build): [Debian / Ubuntu](#debian--ubuntu), [NixOS / Nix](#nixos--nix), [FreeBSD](#freebsd)
- [About Gapless](#about-gapless)

## What is new

- **Discover: search and play YouTube.** The compass button next to *Playing*, *Artists* and *Albums*
  opens the Discover page, and its search bar slides open:
  - type something and press Enter; the search is done on YouTube
  - shorts are left out (videos from the `/shorts/` section, anything not longer than a minute, and live streams
    without a length)
  - every result is a card with the title, the uploader, the number of views and the length
  - click a card (anywhere on it, or its play button) to stream the audio. The song is put right after
    the current one in the play queue (the songs you queued by hand stay), and it is not kept after a restart.
  - the **⋮** button of a card has **Download** and **Add to Playlist…**:
    - *Download* saves the audio (m4a when YouTube has it) into a `YouTube` folder inside your music folder, as
      `Title [video id].m4a`, and adds it to the library. A video that is downloaded already is not downloaded again.
    - *Add to Playlist…* asks for the playlist, downloads the video if needed (see above) and adds the file to it.
    - *Correct Info and Download…* and *Correct Info and Add to Playlist…* first open a window where you can change the
      title and the artist/composer (they start as the title and uploader of the video). What you type becomes the
      title tag, the artist and composer tags, and the title in the file name. This needs ffmpeg. If the video was
      downloaded before, its file is kept (same name, so playlists that have it stay right) and only its tags are
      written again; the library shows the new title and artist right away.
  - Discover needs [yt-dlp](https://github.com/yt-dlp/yt-dlp) to be installed (see [Install and build](#install-and-build)).
    ffmpeg is optional: with it the title and uploader are saved as tags in downloaded files (and *Correct Info*
    needs it).
    YouTube changes often, so keep yt-dlp up to date if searching or playing stops working.
- **Import a playlist from Spotify or YouTube.** The download button in the playlist sidebar (or *Import Playlist* in
  the main menu) first asks where to import from, then for the link of the playlist. A pasted link of another
  supported service is recognised too.
  - **YouTube** (also YouTube Music): the videos of a public or unlisted playlist become the songs, up to 200.
    Their title and artist are guessed from the video title and the channel ("Artist - Title (Official Video)" on
    any channel, or a song on an "Artist - Topic" channel). Private playlists, and "Liked videos" or "Watch later",
    can't be read.
  - **Spotify** (playlists and albums, no Spotify account needed): each song is looked for in your library first,
    then on YouTube. The title, the artist and the length are compared, videos from "Artist - Topic" channels are
    preferred, and live, cover or remix videos are avoided unless the song itself is one. Spotify only hands out the
    **first 100 songs** of a playlist to programs that are not logged in, so a longer playlist is cut there (the
    window says so). Private playlists and the ones Spotify makes for you (Daily Mix…) can't be read; make a copy of
    such a playlist in your own account and share that link.
  - The proposed playlist opens in a window. Every song has a **play** button to listen to it, a **pencil** to change
    its title and artist/composer (saved as tags, like *Correct Info*; not for local files, which keep their own
    tags), and a **search** button to choose another YouTube video (the search text can be changed), a song of your
    library, or any audio file. A warning sign marks songs that were not found or are a doubtful match. Songs can be
    unticked, and the playlist name can be changed.
  - *Create Playlist* downloads the songs that are on YouTube (three at a time) into the `YouTube` folder and saves
    the playlist as an `.m3u` in your music folder. Songs that fail are left out and listed afterwards.
  - Needs yt-dlp (for Spotify, only your own files can be matched without it) and ffmpeg for the tags.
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
- **Playlist page header.** Opening a playlist shows its cover, title, number of songs and total length,
  with these buttons:
  - **Play / Pause.** Starts the playlist from the beginning. While a song of this playlist is loaded in the
    player, the same button pauses and resumes it (it never starts over), and shows a pause icon while
    the playlist is playing.
  - **Random Play** toggle. When it is on, **Play** starts the playlist in random order. The toggle is
    remembered after a restart. It only affects how the playlist is started: switching it while the playlist
    plays does not reshuffle it.
  - **Add Songs** and **Edit Playlist Details** (for saved playlists).
  - a **⋮** menu with the other playlist actions (random play once, play next, add to queue, add to another
    playlist, show the `.m3u` file, move it to the trash).
- **Play queue panel.** The button in the player header, or `Ctrl+U`, swaps the cover for "Now playing" and
  "Next in queue" while the play controls stay visible:
  - click a song to play it; drag songs to reorder them (or `Alt+Up` / `Alt+Down` on the focused song)
  - remove a song with its **×** button or the `Delete` key; **Clear** removes every song after the current one
  - dropping songs from the library adds them at the drop position
- **Loop button with three states.** The repeat button of the player goes to the next state with every click:
  - *not looping* (no highlight): after the last song the player goes on with the next playlist or album, as before
  - *looping the playlist* (highlighted): after the last song of the play queue the first one is played again, and
    Previous and Next go around the ends of the queue as well
  - *looping the song* (highlighted, with a 1 on the arrows): the same song is played again and again

  It is not looping after every start of the program.
- **Server sync over SSH / SFTP / FTP** (main menu: *Server Settings…* and *Sync with Server*):
  - default local folder is `/home/$USER/music`, changeable in Server Settings. If that folder is empty and
    your XDG music folder (usually `~/Music`) is not, the XDG folder is used instead.
  - after connecting, both folders are compared; new local files (music and playlists) are offered
    for upload, then new server files for download. Each time choose **Transfer All**,
    **Skip**, or tick files and **Transfer Selected**
  - transport uses GIO/GVfs, so GVfs with its network backends must be installed
    (`gvfs-backends` on Debian/Ubuntu, `services.gvfs.enable = true;` on NixOS; most desktops have it already).
    Passwords are asked at connect time and never stored; SSH keys and the agent work.

Missing files are synced as described above and nothing is deleted. Playlists (`.m3u`) are the exception
to "nothing is overwritten", because they can be edited on both sides:

- every saved `.m3u` carries a `#LASTCHANGE:<UTC time>` line (older files without it fall back to the file date)
- if the same playlist exists on both sides with different content, you are asked what to do:
  **Use Newer**, **Keep This Computer's**, **Keep Server's** or **Skip**, optionally for all remaining
  playlists, with a **Show Differences** view (red = only here, green = only on the server)
- copies that differ only by their timestamp are not reported

## Discord status

Gapless+ can show a "Listening to …" status on Discord. Main menu → *Discord Presence…* → switch *Show what I'm listening to* on. Keep the Discord desktop app running
(Discord installed natively, as a Flatpak or as a Snap is detected). The song title and artist are shown with a
progress bar, and the status is removed when you pause or stop. It only talks to Discord's local socket.

**For whoever builds/distributes Gapless+:** create one application at
https://discord.com/developers/applications (its name is what Discord shows after "Listening to", its icon is
shown on the status) and build with its Application ID, so users need no Discord setup:

    meson setup build -Ddiscord_client_id=123456789012345678

(Nix: change the number in `mesonFlags` in `default.nix`, see [NixOS / Nix](#nixos--nix).)
The ID is public, not a secret. Without it, each user pastes their own ID in the same dialog.

## Install and build

Gapless+ is written in Vala and needs few dependencies: Vala, Meson, and the development packages of GTK 4,
libadwaita, GStreamer, libsoup 3 and json-glib (the last two are for the Spotify import; at run time
`glib-networking` is needed for https, which every GNOME desktop has). Get the code first:

    git clone https://github.com/LetsPlaySimi/gapless-plus
    cd gapless-plus

### Debian / Ubuntu

    sudo apt install valac meson ninja-build libgtk-4-dev libadwaita-1-dev libgstreamer1.0-dev \
         libgstreamer-plugins-base1.0-dev gettext desktop-file-utils \
         libsoup-3.0-dev libjson-glib-dev \
         gvfs-backends gstreamer1.0-plugins-good gstreamer1.0-plugins-bad
    meson setup build --buildtype=release
    ninja -C build
    sudo ninja -C build install

`gvfs-backends` (server sync) and the GStreamer plugins (which audio formats can be played) are only needed to run it.

For [Discover](#what-is-new) install `yt-dlp` too, and `ffmpeg` if you want tags in downloaded files. The `yt-dlp` of
the distribution is often too old for YouTube, so the version from the
[yt-dlp project](https://github.com/yt-dlp/yt-dlp#installation) (for example `pipx install yt-dlp`) is the better choice.

### NixOS / Nix

The repository has a `default.nix` that builds Gapless+ from this source, based on the `gapless` package of
nixpkgs (so all dependencies come from nixpkgs). It needs a `nixpkgs` channel, as on a default NixOS install.

**Build and try it** (compiles from source; the program ends up in `./result/bin/g4music`):

    nix-build
    ./result/bin/g4music

**Install it for your user** (not declarative):

    nix-env -if .

**Install it with your NixOS configuration** (`configuration.nix`; with Home Manager put the package in
`home.packages` instead):

```nix
{ pkgs, ... }:
let
  gapless-plus = import (builtins.fetchGit {
    url = "https://github.com/LetsPlaySimi/gapless-plus";
    ref = "master";
    # rev = "<commit hash>";  # pin a commit to get the same build every time
  }) { inherit pkgs; };
in
{
  environment.systemPackages = [ gapless-plus ];

  # GVfs is needed for the SFTP / FTP server sync
  services.gvfs.enable = true;
}
```

Then run `sudo nixos-rebuild switch`. The Discord application ID is set by `mesonFlags` in `default.nix`;
change it there if you build your own copy. `yt-dlp` (for Discover) is added to the program by `default.nix`,
nothing more has to be installed.

**Compile for development.** `nix-shell` opens a shell with Vala, Meson, GTK 4, libadwaita and GStreamer, and
the usual Meson steps work inside it:

    nix-shell
    meson setup build
    ninja -C build

To start the program from the build folder instead of `./result`, its settings schema has to be compiled first:

    glib-compile-schemas build/data
    export XDG_DATA_DIRS="$GSETTINGS_SCHEMAS_PATH:$XDG_DATA_DIRS"
    GSETTINGS_SCHEMA_DIR=build/data ./build/src/g4music

### FreeBSD

    pkg install vala meson libadwaita gstreamer1-plugins-all gettext gtk4 yt-dlp

then build as in the steps for [Debian / Ubuntu](#debian--ubuntu) (`meson setup build`, `ninja -C build`,
`meson install -C build`).

## About Gapless

<img src="https://gitlab.gnome.org/neithern/screenshots/-/raw/main/g4music/window.png" width="1134"/>
<img src="https://gitlab.gnome.org/neithern/screenshots/-/raw/main/g4music/albums.png" width="1134"/>
<img src="https://gitlab.gnome.org/neithern/screenshots/-/raw/main/g4music/playing.png" width="462"/>
<img src="https://gitlab.gnome.org/neithern/screenshots/-/raw/main/g4music/playlist.png" width="466"/>

*(Screenshots of the original Gapless; Gapless+ has the sidebar and playlist pages described above.)*

Gapless (AKA: G4Music) is a light weight music player written in GTK4, focuses on large music collection.

### Features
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

### Change log
Gapless+ changes are in this repository's commit history. For the changes of the original Gapless, check the
[upstream release tags](https://gitlab.gnome.org/neithern/g4music/-/tags).
