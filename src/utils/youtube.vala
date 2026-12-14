namespace G4 {

    /**
     * YouTube support for "Discover". Everything is done by the `yt-dlp` program, which has to be installed.
     *
     * A YouTube song in the play queue has the address `youtube://<video id>`. The address of the audio stream
     * is only looked up when the song is played, because it stops working after a few hours.
     */

    public const string YOUTUBE_SCHEME = "youtube://";

    /** How many results a search asks for. Shorts are removed afterwards, so ask for more than is shown. */
    public const int SEARCH_COUNT = 40;
    /** Videos that are not longer than this are treated as shorts. */
    private const int MAX_SHORT_SECONDS = 60;
    /** A looked up stream address is used again for this long (in microseconds). */
    private const int64 STREAM_CACHE_TIME = 20 * 60 * 1000000;
    private const string FIELD_SEPARATOR = "\x1f";

    public errordomain YouTubeError {
        NOT_INSTALLED,
        FAILED
    }

    public inline bool is_youtube_uri (string uri) {
        return uri.has_prefix (YOUTUBE_SCHEME);
    }

    public inline string youtube_uri (string video_id) {
        return YOUTUBE_SCHEME + video_id;
    }

    public inline string youtube_id (string uri) {
        return uri.substring (YOUTUBE_SCHEME.length);
    }

    public inline string youtube_watch_url (string video_id) {
        return "https://www.youtube.com/watch?v=" + video_id;
    }

    public bool youtube_available () {
        return Environment.find_program_in_path ("yt-dlp") != null;
    }

    /** A video id is 11 characters of letters, digits, '-' and '_'. */
    private bool is_video_id (string id) {
        if (id.length != 11)
            return false;
        for (var i = 0; i < id.length; i++) {
            var c = id[i];
            if (!(c.isalnum () || c == '-' || c == '_'))
                return false;
        }
        return true;
    }

    /** One search result. */
    public class YouTubeVideo : Object {
        public string id = "";
        public string title = "";
        public string uploader = "";
        public int64 views = -1; // -1: not known
        public int duration = 0; // in seconds

        public Music to_music () {
            return new YouTubeMusic (this);
        }
    }

    /** The title and the artist/composer as the user corrected them, instead of what YouTube says. */
    public class YouTubeInfo : Object {
        public string title = "";
        public string artist = "";
    }

    /** A YouTube song in the play queue. */
    public class YouTubeMusic : Music {
        public YouTubeMusic (YouTubeVideo video) {
            base (youtube_uri (video.id), video.title, 0);
            artist = video.uploader.length > 0 ? video.uploader : UNKNOWN_ARTIST;
            album = "YouTube";
            _title_key = title.collate_key_for_filename ();
            _artist_key = artist.collate_key_for_filename ();
        }
    }

    /**
     * Reads the output of the search: one video per line, the fields separated by 0x1f
     * (id, title, uploader, views, duration, url). Shorts and videos without a length
     * (live streams, premieres that did not start yet) are left out.
     */
    public GenericArray<YouTubeVideo> parse_youtube_search (string output) {
        var videos = new GenericArray<YouTubeVideo> ();
        var seen = new GenericSet<string> (str_hash, str_equal);
        foreach (unowned var line in output.split ("\n")) {
            var fields = line.split (FIELD_SEPARATOR);
            if (fields.length < 6)
                continue;
            var id = fields[0].strip ();
            var title = fields[1].strip ();
            if (!is_video_id (id) || title.length == 0 || seen.contains (id))
                continue;
            if (fields[5].contains ("/shorts/"))
                continue;
            double seconds = 0;
            if (!double.try_parse (fields[4].strip (), out seconds) || seconds <= MAX_SHORT_SECONDS)
                continue;

            var video = new YouTubeVideo ();
            video.id = id;
            video.title = title;
            video.duration = (int) seconds;
            var uploader = fields[2].strip ();
            //  yt-dlp writes NA for what it does not know
            video.uploader = strcmp (uploader, "NA") != 0 ? uploader : "";
            int64 views = -1;
            if (int64.try_parse (fields[3].strip (), out views) && views >= 0)
                video.views = views;
            seen.add (id);
            videos.add (video);
        }
        return videos;
    }

    private class ProcessResult {
        public int status = -1;
        public string output = "";
        public string errors = "";
    }

    /** The last error line of yt-dlp, short enough to show to the user. */
    private string short_error (string errors) {
        var message = "";
        foreach (unowned var line in errors.split ("\n")) {
            var text = line.strip ();
            if (text.has_prefix ("ERROR:"))
                message = text.substring (6).strip ();
            else if (message.length == 0 && text.length > 0)
                message = text;
        }
        if (message.char_count () > 300)
            message = message.substring (0, message.index_of_nth_char (300)) + "…";
        return message;
    }

    private async ProcessResult run_yt_dlp_async (string[] args, Cancellable? cancellable) throws Error {
        var program = Environment.find_program_in_path ("yt-dlp");
        if (program == null)
            throw new YouTubeError.NOT_INSTALLED (_("yt-dlp is not installed"));

        var argv = new string[args.length + 1];
        argv[0] = (!) program;
        for (var i = 0; i < args.length; i++)
            argv[i + 1] = args[i];

        var process = new Subprocess.newv (argv, SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
        ulong handler = 0;
        if (cancellable != null)
            handler = ((!) cancellable).cancelled.connect (() => process.force_exit ());

        string? output = null, errors = null;
        try {
            yield process.communicate_utf8_async (null, null, out output, out errors);
        } finally {
            if (handler != 0)
                ((!) cancellable).disconnect (handler);
        }
        if (cancellable?.is_cancelled () ?? false)
            throw new IOError.CANCELLED ("Cancelled");

        var result = new ProcessResult ();
        result.status = process.get_if_exited () ? process.get_exit_status () : -1;
        result.output = output ?? "";
        result.errors = errors ?? "";
        return result;
    }

    public async GenericArray<YouTubeVideo> youtube_search_async (string query, Cancellable? cancellable = null,
                                                                  int count = SEARCH_COUNT) throws Error {
        var result = yield run_yt_dlp_async ({
            "--flat-playlist", "--no-warnings", "--socket-timeout", "15",
            "--print", string.joinv (FIELD_SEPARATOR, {
                "%(id)s", "%(title)s", "%(channel,uploader)s", "%(view_count)s", "%(duration)s", "%(url)s"
            }),
            "ytsearch%d:%s".printf (count, query)
        }, cancellable);

        var videos = parse_youtube_search (result.output);
        if (videos.length == 0 && result.status != 0)
            throw new YouTubeError.FAILED (short_error (result.errors));
        return videos;
    }

    /** A playlist of YouTube: the videos that can be played (private and deleted ones are left out). */
    public class YouTubePlaylist : Object {
        public string name = "";
        public GenericArray<YouTubeVideo> videos = new GenericArray<YouTubeVideo> ();
    }

    /** Reads at most this many videos of a playlist. */
    public const int YOUTUBE_PLAYLIST_LIMIT = 200;

    /** Lists the videos of a public or unlisted playlist (no download, no search). */
    public async YouTubePlaylist youtube_playlist_async (string playlist_id, Cancellable? cancellable = null,
                                                         int limit = YOUTUBE_PLAYLIST_LIMIT) throws Error {
        var result = yield run_yt_dlp_async ({
            "--flat-playlist", "--no-warnings", "--socket-timeout", "15", "--playlist-end", limit.to_string (),
            "--print", string.joinv (FIELD_SEPARATOR, {
                "%(id)s", "%(title)s", "%(channel,uploader)s", "%(view_count)s", "%(duration)s", "%(url)s",
                "%(playlist_title)s"
            }),
            "https://www.youtube.com/playlist?list=" + playlist_id
        }, cancellable);

        var playlist = new YouTubePlaylist ();
        playlist.videos = parse_youtube_search (result.output);
        if (playlist.videos.length == 0 && result.status != 0)
            throw new YouTubeError.FAILED (short_error (result.errors));

        //  the last field of every line is the name of the playlist
        foreach (unowned var line in result.output.split ("\n")) {
            var fields = line.split (FIELD_SEPARATOR);
            if (fields.length >= 7) {
                var name = fields[6].strip ();
                if (name.length > 0 && strcmp (name, "NA") != 0) {
                    playlist.name = name;
                    break;
                }
            }
        }
        return playlist;
    }

    /** Looks up the address of the audio stream of a video and remembers it for a while. */
    public class YouTubeResolver : Object {
        private class Entry {
            public string url = "";
            public int64 until = 0;
        }

        private HashTable<string, Entry> _cache = new HashTable<string, Entry> (str_hash, str_equal);

        public async string resolve_async (string video_id, Cancellable? cancellable = null) throws Error {
            Entry? cached = _cache.lookup (video_id);
            if (cached != null && ((!) cached).until > get_monotonic_time ())
                return ((!) cached).url;

            var result = yield run_yt_dlp_async ({
                "-f", "bestaudio/best", "-g", "--no-playlist", "--no-warnings", "--socket-timeout", "15",
                youtube_watch_url (video_id)
            }, cancellable);

            string? url = null;
            foreach (unowned var line in result.output.split ("\n")) {
                var text = line.strip ();
                if (text.has_prefix ("http")) {
                    url = text;
                    break;
                }
            }
            if (url == null) {
                var message = result.status != 0 ? short_error (result.errors) : "";
                throw new YouTubeError.FAILED (message.length > 0 ? message : _("No audio stream found"));
            }

            var entry = new Entry ();
            entry.url = (!) url;
            entry.until = get_monotonic_time () + STREAM_CACHE_TIME;
            _cache.insert (video_id, entry);
            return entry.url;
        }
    }

    /**
     * Finds the file of a video that was downloaded before. The name of a downloaded file ends with
     * "[<video id>]" in front of its extension, that is how it is told from other files.
     */
    public File? find_downloaded_video (File folder, string video_id) {
        var marker = "[%s].".printf (video_id);
        try {
            var children = folder.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE);
            FileInfo? info = null;
            while ((info = children.next_file ()) != null) {
                unowned var name = ((!) info).get_name ();
                //  partial downloads and the extra files of yt-dlp do not count
                if (name.contains (marker) && !name.has_suffix (".part") && !name.has_suffix (".ytdl")
                        && !name.has_suffix (".json") && !name.has_suffix (".jpg") && !name.has_suffix (".webp")
                        && !name.has_suffix (".png") && name.index_of (".temp.") < 0)
                    return folder.get_child (name);
            }
        } catch (Error e) {
        }
        return null;
    }

    /**
     * yt-dlp leaves temporary files behind when it fails half way (".temp.m4a", ".part"). They would show up in
     * the library as songs, so they are deleted.
     */
    private void remove_leftovers (File folder, string video_id) {
        var marker = "[%s].".printf (video_id);
        try {
            var children = folder.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE);
            FileInfo? info = null;
            while ((info = children.next_file ()) != null) {
                unowned var name = ((!) info).get_name ();
                if (name.contains (marker) && (name.contains (".temp.") || name.has_suffix (".part")
                        || name.has_suffix (".ytdl"))) {
                    try {
                        folder.get_child (name).delete ();
                    } catch (Error e) {
                    }
                }
            }
        } catch (Error e) {
        }
    }

    /**
     * Text as an output template of yt-dlp, which gives the same text back: "%" is doubled, ":" is escaped
     * (the option is FROM:TO), and the field with a default stops a single word like "Hello" from being
     * taken for the name of a field.
     */
    private string literal_template (string text) {
        return text.replace ("%", "%%").replace (":", "\\:") + "%(zz|)s";
    }

    /**
     * Downloads the audio of a video into `folder`, as m4a when possible. Returns the file.
     *
     * With `info` the title and the artist/composer tags of the file are what the user typed. If the video
     * was downloaded before, its file is kept (same name, so playlists that have it stay right) and only
     * its tags are written again.
     */
    public async File youtube_download_async (YouTubeVideo video, File folder, YouTubeInfo? info = null,
                                              Cancellable? cancellable = null) throws Error {
        var path = folder.get_path ();
        if (path == null)
            throw new YouTubeError.FAILED (_("The music folder is not a local folder"));
        try {
            folder.make_directory_with_parents ();
        } catch (Error e) {
            if (!(e is IOError.EXISTS))
                throw e;
        }

        //  "%" has a meaning in the output template, so it is doubled in the folder name
        var template = Path.build_filename (((!) path).replace ("%", "%%"), "%(title).150B [%(id)s].%(ext)s");
        var args = new GenericArray<string> ();
        foreach (var arg in new string[] { "-f", "bestaudio[ext=m4a]/bestaudio", "--embed-metadata", "--no-playlist",
                                           "--no-warnings", "--socket-timeout", "15" })
            args.add (arg);

        if (info != null) {
            var corrected = (!) info;
            var old_file = find_downloaded_video (folder, video.id);
            if (old_file != null) {
                //  the same file again: yt-dlp sees that it is there and only writes the tags
                var name = ((!) old_file).get_basename () ?? "";
                var dot = name.last_index_of_char ('.');
                var stem = dot > 0 ? name.substring (0, dot) : name;
                template = Path.build_filename (((!) path).replace ("%", "%%"), stem.replace ("%", "%%") + ".%(ext)s");
            }
            if (corrected.title.length > 0) {
                args.add ("--parse-metadata");
                args.add (literal_template (corrected.title) + ":%(title)s");
            }
            if (corrected.artist.length > 0) {
                //  "composer" as well, as only the artist is shown in the library
                foreach (var field in new string[] { "artist", "composer" }) {
                    args.add ("--parse-metadata");
                    args.add (literal_template (corrected.artist) + ":%(meta_" + field + ")s");
                }
            }
        }
        args.add ("-o");
        args.add (template);
        args.add (youtube_watch_url (video.id));
        var result = yield run_yt_dlp_async (args.data, cancellable);

        remove_leftovers (folder, video.id);

        //  The tags can fail (no ffmpeg) after the download was done. That is no problem for a plain download,
        //  but the user asked for these tags: tell that they are missing, the file stays.
        if (info != null && result.status != 0 && find_downloaded_video (folder, video.id) != null) {
            var message = short_error (result.errors);
            throw new YouTubeError.FAILED (_("The info could not be saved: %s").printf (message.length > 0 ? message : _("unknown error")));
        }

        //  Otherwise only the file counts
        var file = find_downloaded_video (folder, video.id);
        if (file == null) {
            var message = short_error (result.errors);
            throw new YouTubeError.FAILED (message.length > 0 ? message : _("The download failed"));
        }
        return (!) file;
    }
}
