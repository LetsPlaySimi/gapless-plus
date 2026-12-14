namespace G4 {

    /**
     * What "Import Playlist" works with, whatever the playlist comes from:
     *  - ImportList: the name and the songs of a playlist that was read from a service
     *  - ImportTrack: one song of it
     * The review window and the creation of the playlist only know these, so a new service needs
     * nothing more than a way to recognise its links and to read the songs.
     */

    public errordomain ImportError {
        BAD_LINK,
        NOT_FOUND,
        FAILED
    }

    public enum ImportSource {
        SPOTIFY,
        YOUTUBE;

        public string title () {
            switch (this) {
                case SPOTIFY:
                    return "Spotify";
                default:
                    return "YouTube";
            }
        }

        public string default_name () {
            switch (this) {
                case SPOTIFY:
                    return _("Spotify Playlist");
                default:
                    return _("YouTube Playlist");
            }
        }
    }

    /** One song of a playlist that is read from a service. */
    public class ImportTrack : Object {
        public string title = "";
        public string artist = "";   // all artists as the service shows them: "A, B"
        public int duration = 0;     // in seconds, 0 if not known
        /** The song is a YouTube video already: it needs no search. */
        public YouTubeVideo? video = null;
    }

    /** A playlist (or an album) that was read from a service. */
    public class ImportList : Object {
        public ImportSource source = ImportSource.SPOTIFY;
        public string id = "";
        public string kind = "playlist";
        public string name = "";
        public GenericArray<ImportTrack> tracks = new GenericArray<ImportTrack> ();
        /** The service gives out this many songs at most (0: no limit that is known). */
        public int limit = 0;

        /** The service stopped at its limit, so the real list may be longer. */
        public bool maybe_truncated {
            get {
                return limit > 0 && tracks.length >= limit;
            }
        }

        public string truncation_note {
            owned get {
                if (source == ImportSource.SPOTIFY) {
                    return ngettext (
                        "Spotify only gives out the first %d song of a playlist to apps that are not logged in. If the playlist is longer, the rest is not in this list.",
                        "Spotify only gives out the first %d songs of a playlist to apps that are not logged in. If the playlist is longer, the rest is not in this list.",
                        limit).printf (limit);
                }
                return ngettext (
                    "Only the first %d video of the playlist is read. If the playlist is longer, the rest is not in this list.",
                    "Only the first %d videos of the playlist are read. If the playlist is longer, the rest is not in this list.",
                    limit).printf (limit);
            }
        }
    }

    private const string[] YOUTUBE_HOSTS = {
        "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"
    };

    private bool is_playlist_id (string id) {
        //  "PL…", "OLAK5uy_…" (albums of YouTube Music), "UU…" (all uploads of a channel), "RD…" (mixes)
        if (id.length < 13 || id.length > 64)
            return false;
        for (var i = 0; i < id.length; i++) {
            var c = id[i];
            if (!(c.isalnum () || c == '-' || c == '_'))
                return false;
        }
        return true;
    }

    private string? youtube_host_of (string text) {
        var link = text.strip ();
        if (link.has_prefix ("www.youtube.com/") || link.has_prefix ("youtube.com/") || link.has_prefix ("music.youtube.com/")
            || link.has_prefix ("youtu.be/"))
            link = "https://" + link;
        if (!link.has_prefix ("https://") && !link.has_prefix ("http://"))
            return null;
        try {
            var host = Uri.parse (link, UriFlags.NONE).get_host ();
            if (host != null) {
                foreach (var known in YOUTUBE_HOSTS) {
                    if ((!) host == known)
                        return known;
                }
            }
        } catch (Error e) {
        }
        return null;
    }

    /** True for any link of YouTube, also one that has no playlist in it (a single video, a channel). */
    public bool is_youtube_link (string text) {
        return youtube_host_of (text) != null;
    }

    /**
     * Finds the id of the playlist in a link of YouTube or YouTube Music. All of these work:
     *   https://www.youtube.com/playlist?list=PLxxxxxxxxxxxxxxxx
     *   https://www.youtube.com/watch?v=abcdefghijk&list=PLxxxxxxxxxxxxxxxx
     *   https://music.youtube.com/playlist?list=OLAK5uy_xxxxxxxx
     *   https://youtu.be/abcdefghijk?list=PLxxxxxxxxxxxxxxxx
     * Short ids like "LL" (liked videos) and "WL" (watch later) are private, so they do not count.
     */
    public bool parse_youtube_playlist_link (string text, out string id) {
        id = "";
        if (youtube_host_of (text) == null)
            return false;
        var link = text.strip ();
        if (!link.has_prefix ("http"))
            link = "https://" + link;
        try {
            var query = Uri.parse (link, UriFlags.NONE).get_query ();
            if (query == null)
                return false;
            var params = Uri.parse_params ((!) query, -1, "&", UriParamsFlags.NONE);
            string? list = params.lookup ("list");
            if (list != null && is_playlist_id ((!) list)) {
                id = (!) list;
                return true;
            }
        } catch (Error e) {
        }
        return false;
    }

    /** Which service a link belongs to, or null if it is a link of none that can be imported. */
    public ImportSource? detect_import_source (string text) {
        string kind, id;
        if (parse_spotify_link (text, out kind, out id))
            return ImportSource.SPOTIFY;
        if (parse_youtube_playlist_link (text, out id))
            return ImportSource.YOUTUBE;
        return null;
    }

    /** A message for a link that can't be imported: says what is wrong with it. */
    public string describe_bad_link (string text, ImportSource wanted) {
        if (text.strip ().length == 0)
            return _("Paste the link of a playlist first.");
        if (is_youtube_link (text))
            return _("This YouTube link has no playlist in it. Open the playlist itself, and copy its link.");
        if (is_other_spotify_link (text))
            return _("Only the links of playlists (and albums) can be imported, not of a single song or an artist.");
        if (wanted == ImportSource.YOUTUBE)
            return _("This is not the link of a YouTube playlist. It looks like https://www.youtube.com/playlist?list=…");
        return _("This is not the link of a Spotify playlist. It looks like https://open.spotify.com/playlist/…");
    }

    /** Reads the playlist of a link, from whatever service it is. */
    public async ImportList fetch_import_list_async (string link, Cancellable? cancellable = null) throws Error {
        string kind, id;
        if (parse_spotify_link (link, out kind, out id))
            return yield fetch_spotify_list_async (kind, id, cancellable);
        if (parse_youtube_playlist_link (link, out id))
            return yield fetch_youtube_import_list_async (id, cancellable);
        throw new ImportError.BAD_LINK (describe_bad_link (link, ImportSource.SPOTIFY));
    }

    /** A playlist of YouTube: the videos are the songs already, the title and artist are guessed from them. */
    private async ImportList fetch_youtube_import_list_async (string playlist_id, Cancellable? cancellable) throws Error {
        YouTubePlaylist playlist;
        try {
            playlist = yield youtube_playlist_async (playlist_id, cancellable, YOUTUBE_PLAYLIST_LIMIT);
        } catch (YouTubeError e) {
            if (e is YouTubeError.NOT_INSTALLED)
                throw new ImportError.FAILED (_("yt-dlp is not installed. It is needed to read a YouTube playlist."));
            throw new ImportError.NOT_FOUND (_("The playlist can't be read (it may be private): %s").printf (e.message));
        }

        var list = new ImportList ();
        list.source = ImportSource.YOUTUBE;
        list.id = playlist_id;
        list.name = playlist.name;
        list.limit = YOUTUBE_PLAYLIST_LIMIT;
        foreach (var video in playlist.videos) {
            var track = new ImportTrack ();
            guess_song_info (video.title, video.uploader, out track.title, out track.artist);
            track.duration = video.duration;
            track.video = video;
            list.tracks.add (track);
        }
        if (list.tracks.length == 0)
            throw new ImportError.NOT_FOUND (_("There are no videos in this playlist"));
        return list;
    }
}
