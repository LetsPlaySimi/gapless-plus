namespace G4 {

    /**
     * The logic of "Import from Spotify", without any widgets:
     *  - ImportEntry: one song of the playlist and what it is matched to (a YouTube video or a local file)
     *  - LocalIndex: finds songs of the library by their title
     *  - ImportMatcher: matches all songs, first with the library, then with a YouTube search
     *  - ImportRunner: downloads what is needed and creates the playlist
     *  - PreviewPlayer: plays a video or a file so that the user can check it
     */

    public enum ImportSourceKind {
        SEARCHING,
        YOUTUBE,
        LOCAL,
        NONE
    }

    /** One song of the Spotify playlist, and where its audio comes from. */
    public class ImportEntry : Object {
        public string original_title = "";
        public string original_artist = "";
        public int original_seconds = 0;

        /** Title and artist as they are saved: what the service says, unless the user changed it. */
        public string title = "";
        public string artist = "";

        public ImportSourceKind kind = ImportSourceKind.SEARCHING;
        public YouTubeVideo? video = null;
        public File? local_file = null;
        public string local_name = "";
        public int score = 0;
        public string note = "";
        public string detail = "";
        public bool include = true;

        //  filled in while the playlist is created
        public File? result_file = null;
        public string? problem = null;

        public signal void changed ();

        public ImportEntry (ImportTrack track) {
            original_title = title = track.title;
            original_artist = artist = track.artist;
            original_seconds = track.duration;
            //  a song that is a video already needs no search
            if (track.video != null)
                set_youtube ((!) track.video, 100);
        }

        /** What to search for: the first artist and the title. */
        public string search_query {
            owned get {
                return (first_artist (artist) + " " + core_title (title)).strip ();
            }
        }

        /** The match is a guess that the user should check. */
        public bool uncertain {
            get {
                return kind == ImportSourceKind.YOUTUBE && score < MATCH_GOOD_SCORE;
            }
        }

        public bool has_source {
            get {
                return kind == ImportSourceKind.YOUTUBE || kind == ImportSourceKind.LOCAL;
            }
        }

        public void set_youtube (YouTubeVideo value, int value_score) {
            problem = null;
            kind = ImportSourceKind.YOUTUBE;
            video = value;
            local_file = null;
            local_name = "";
            score = value_score;
            note = "";
            include = true;
            changed ();
        }

        public void set_local (File file, string name, int value_score) {
            problem = null;
            kind = ImportSourceKind.LOCAL;
            local_file = file;
            local_name = name;
            video = null;
            score = value_score;
            note = "";
            include = true;
            changed ();
        }

        /** `detail` is the long text of an error, for a tooltip. */
        public void set_none (string reason, string detail = "") {
            this.detail = detail;
            kind = ImportSourceKind.NONE;
            video = null;
            local_file = null;
            local_name = "";
            score = 0;
            note = reason;
            include = false;
            changed ();
        }

        public void set_title_and_artist (string new_title, string new_artist) {
            title = new_title.length > 0 ? new_title : original_title;
            artist = new_artist;
            changed ();
        }
    }

    /** A song of the library that might be the one that is wanted. */
    public class LocalMatch : Object {
        public Music music;
        public int score = 0;

        public LocalMatch (Music music, int score) {
            this.music = music;
            this.score = score;
        }

        public static int compare (LocalMatch a, LocalMatch b) {
            return b.score - a.score;
        }
    }

    /** The titles of all songs of the library by word, so that a song is found without looking at all of them. */
    public class LocalIndex : Object {
        private const int MAX_CANDIDATES = 3000;

        private HashTable<string, GenericArray<Music>> _by_word = new HashTable<string, GenericArray<Music>> (str_hash, str_equal);

        public uint size {
            get;
            private set;
            default = 0;
        }

        public LocalIndex (MusicLibrary library) {
            library.foreach_music ((music) => {
                //  songs that are only a stream do not count
                if (is_youtube_uri (music.uri))
                    return;
                var words = text_words (core_title (music.title));
                var seen = new GenericSet<string> (str_hash, str_equal);
                for (var i = 0; i < words.length; i++) {
                    unowned var word = words[i];
                    if (seen.contains (word))
                        continue;
                    seen.add (word);
                    GenericArray<Music>? list = _by_word.lookup (word);
                    if (list == null) {
                        list = new GenericArray<Music> ();
                        _by_word.insert (word, (!) list);
                    }
                    ((!) list).add (music);
                }
                size++;
            });
        }

        /** The songs that fit best, at least `min_score`, the best first. */
        public GenericArray<LocalMatch> find (string title, string artist, int min_score, int limit) {
            var matches = new GenericArray<LocalMatch> ();
            var words = text_words (core_title (title));

            //  only look at the songs that have the rarest words of the title
            var lists = new GenericArray<GenericArray<Music>> ();
            for (var i = 0; i < words.length; i++) {
                GenericArray<Music>? list = _by_word.lookup (words[i]);
                if (list != null)
                    lists.add ((!) list);
            }
            lists.sort ((a, b) => (int) a.length - (int) b.length);

            var seen = new GenericSet<Music> (direct_hash, direct_equal);
            var checked = 0;
            for (var i = 0; i < lists.length && i < 3 && checked < MAX_CANDIDATES; i++) {
                foreach (var music in lists[i]) {
                    if (seen.contains (music))
                        continue;
                    seen.add (music);
                    checked++;
                    var score = score_local (title, artist, music.title, music.artist);
                    if (score >= min_score)
                        matches.add (new LocalMatch (music, score));
                }
            }
            matches.sort (LocalMatch.compare);
            if (matches.length > limit)
                matches.remove_range (limit, matches.length - limit);
            return matches;
        }
    }

    /** Builds the index of the library in another thread. */
    public async LocalIndex build_local_index_async (MusicLibrary library) {
        var index = yield run_async<LocalIndex> (() => new LocalIndex (library));
        return (!) index;
    }

    /**
     * Finds a source for every song: a song of the library if it is clearly the same, otherwise the video that
     * fits best of a YouTube search. Several searches run at once.
     */
    public class ImportMatcher : Object {
        private const int SEARCHES_AT_ONCE = 3;
        private const int RESULTS_PER_SEARCH = 12;

        private LocalIndex _index;
        private GenericArray<ImportEntry> _entries = new GenericArray<ImportEntry> ();
        private GenericArray<ImportEntry> _queue = new GenericArray<ImportEntry> ();
        private int _next = 0;
        private int _done = 0;
        private int _running = 0;
        private bool _search_failed_for_good = false;

        /** `done` of `total` songs have a result. */
        public signal void progress (int done, int total);

        public ImportMatcher (LocalIndex index) {
            _index = index;
        }

        public async void run_async (GenericArray<ImportEntry> entries, Cancellable cancellable) {
            _entries = entries;
            _done = 0;
            progress (0, entries.length);

            //  the library first: that is quick and needs no download
            foreach (var entry in entries) {
                if (entry.kind != ImportSourceKind.SEARCHING) {
                    //  matched before (a video of a YouTube playlist)
                    _done++;
                    continue;
                }
                var local = _index.find (entry.title, entry.artist, MATCH_LOCAL_SCORE, 1);
                if (local.length > 0) {
                    assign_local (entry, local[0]);
                    _done++;
                } else {
                    _queue.add (entry);
                }
            }
            progress (_done, entries.length);
            if (_queue.length == 0 || cancellable.is_cancelled ())
                return;

            if (!youtube_available ()) {
                foreach (var entry in _queue)
                    entry.set_none (_("yt-dlp is not installed"));
                _done = entries.length;
                progress (_done, entries.length);
                return;
            }

            _running = SEARCHES_AT_ONCE;
            for (var i = 0; i < SEARCHES_AT_ONCE; i++) {
                search_worker.begin (cancellable, (obj, res) => {
                    search_worker.end (res);
                    if (--_running == 0)
                        Idle.add (run_async.callback);
                });
            }
            yield;
        }

        private void assign_local (ImportEntry entry, LocalMatch match) {
            var file = File.new_for_uri (match.music.uri);
            entry.set_local (file, get_file_display_name (file), match.score);
        }

        private async void search_worker (Cancellable cancellable) {
            while (!cancellable.is_cancelled () && !_search_failed_for_good) {
                var index = _next++;
                if (index >= _queue.length)
                    break;
                yield match_youtube (_queue[index], cancellable);
                _done++;
                progress (_done, _entries.length);
            }
            //  what is left after a failure that will not go away
            if (_search_failed_for_good && !cancellable.is_cancelled ()) {
                while (_next < _queue.length) {
                    var entry = _queue[_next++];
                    if (entry.kind == ImportSourceKind.SEARCHING)
                        entry.set_none (_("The search failed"));
                    _done++;
                }
                progress (_done, _entries.length);
            }
        }

        private async void match_youtube (ImportEntry entry, Cancellable cancellable) {
            try {
                var videos = yield youtube_search_async (entry.search_query, cancellable, RESULTS_PER_SEARCH);
                //  the user chose a source by hand while the search was running: that stays
                if (entry.kind != ImportSourceKind.SEARCHING)
                    return;
                YouTubeVideo? best = null;
                var best_score = -1;
                foreach (var video in videos) {
                    var score = score_video (entry.title, entry.artist, entry.original_seconds,
                                             video.title, video.uploader, video.duration);
                    if (score > best_score) {
                        best_score = score;
                        best = video;
                    }
                }
                if (best != null)
                    entry.set_youtube ((!) best, best_score);
                else
                    entry.set_none (_("Nothing found on YouTube"));
            } catch (Error e) {
                if (cancellable.is_cancelled ())
                    return;
                if (e is YouTubeError.NOT_INSTALLED)
                    _search_failed_for_good = true;
                if (entry.kind == ImportSourceKind.SEARCHING)
                    entry.set_none (_("The search failed"), e.message);
            }
        }
    }

    public class ImportResult : Object {
        public Playlist? playlist = null;
        public int added = 0;
        public bool cancelled = false;
        /** Songs that could not be downloaded or read: their `problem` says why, they can be tried again. */
        public GenericArray<ImportEntry> failed = new GenericArray<ImportEntry> ();
        public GenericArray<string> problems = new GenericArray<string> ();
    }

    /** Downloads the songs that are on YouTube and writes the playlist. */
    public class ImportRunner : Object {
        private const int DOWNLOADS_AT_ONCE = 3;

        private Application _app;
        private GenericArray<ImportEntry> _pending = new GenericArray<ImportEntry> ();
        private int _next = 0;
        private int _done = 0;
        private int _running = 0;

        /** `done` of `total` songs are ready. `current` is a song that is being worked on. */
        public signal void progress (int done, int total, string current);

        public ImportRunner (Application app) {
            _app = app;
        }

        /**
         * `chosen` are all songs of the playlist in their order. Those that already have a file from an earlier
         * run are not downloaded again. With `list_uri` that playlist file is written again.
         */
        public async ImportResult run_async (string name, GenericArray<ImportEntry> chosen, Cancellable cancellable,
                                             string? list_uri = null) {
            var result = new ImportResult ();
            _pending = new GenericArray<ImportEntry> ();
            foreach (var entry in chosen) {
                if (entry.result_file == null)
                    _pending.add (entry);
            }
            _next = 0;
            _done = 0;
            progress (0, _pending.length, "");

            if (_pending.length > 0) {
                _running = DOWNLOADS_AT_ONCE;
                for (var i = 0; i < DOWNLOADS_AT_ONCE; i++) {
                    worker.begin (cancellable, (obj, res) => {
                        worker.end (res);
                        if (--_running == 0)
                            Idle.add (run_async.callback);
                    });
                }
                yield;
            }
            if (cancellable.is_cancelled ()) {
                result.cancelled = true;
                return result;
            }

            var playlist = new Playlist (name);
            playlist.set_list_uri (list_uri ?? _app.new_playlist_file (name).get_uri ());
            foreach (var entry in chosen) {
                var label = describe (entry);
                var file = entry.result_file;
                if (file == null) {
                    entry.problem = entry.problem ?? _("No file");
                    result.failed.add (entry);
                    continue;
                }
                var uri = ((!) file).get_uri ();
                var music = _app.loader.find_cache (uri);
                if (music == null) {
                    //  a file from outside of the music folder
                    var loaded = new GenericArray<Music> ();
                    yield _app.loader.load_files_async ({ (!) file }, loaded);
                    music = _app.loader.find_cache (uri);
                }
                if (music == null) {
                    entry.result_file = null;
                    entry.problem = _("The file can't be read");
                    result.failed.add (entry);
                    continue;
                }
                if (!playlist.add_music ((!) music))
                    continue; // the same file twice
                result.added++;
                //  a file that was downloaded without its tags is no failure, but worth a note
                if (entry.problem != null && _pending.find (entry))
                    result.problems.add ("%s: %s".printf (label, (!) entry.problem));
            }

            if (result.added == 0) {
                return result;
            }
            if (yield _app.add_playlist_to_file_async (playlist, false))
                result.playlist = playlist;
            else
                result.problems.add (_("The playlist file could not be saved"));
            return result;
        }

        private string describe (ImportEntry entry) {
            return entry.artist.length > 0 ? "%s – %s".printf (entry.artist, entry.title) : entry.title;
        }

        private async void worker (Cancellable cancellable) {
            while (!cancellable.is_cancelled ()) {
                var index = _next++;
                if (index >= _pending.length)
                    break;
                var entry = _pending[index];
                progress (_done, _pending.length, describe (entry));
                yield prepare (entry, cancellable);
                _done++;
                progress (_done, _pending.length, describe (entry));
            }
        }

        private async void prepare (ImportEntry entry, Cancellable cancellable) {
            entry.result_file = null;
            entry.problem = null;
            if (entry.kind == ImportSourceKind.LOCAL && entry.local_file != null) {
                entry.result_file = entry.local_file;
            } else if (entry.kind == ImportSourceKind.YOUTUBE && entry.video != null) {
                var info = new YouTubeInfo ();
                info.title = entry.title;
                info.artist = entry.artist;
                string? failure = null;
                entry.result_file = yield _app.download_youtube_quiet_async ((!) entry.video, info, cancellable, out failure);
                if (failure != null && !cancellable.is_cancelled ())
                    entry.problem = entry.result_file != null
                        ? _("Downloaded, but the title and artist could not be saved in the file (%s)").printf ((!) failure)
                        : (!) failure;
            } else {
                entry.problem = _("No source");
            }
        }
    }

    /**
     * Plays a YouTube video or a file so that the user can listen before choosing. It is a player of its own,
     * the song that is playing in the window is paused as long as the preview is in use.
     */
    public class PreviewPlayer : Object {
        private Application _app;
        private YouTubeResolver _resolver = new YouTubeResolver ();
        private Gst.Element? _playbin = null;
        private uint _bus_watch = 0;
        private Cancellable? _cancel = null;
        private bool _paused_main = false;

        /** Identifies what is playing: "youtube:<id>" or the address of the file. Empty if nothing is. */
        public string current_key {
            get;
            private set;
            default = "";
        }

        /** The address of the stream is being looked up. */
        public bool loading {
            get;
            private set;
            default = false;
        }

        public signal void state_changed ();
        public signal void failed (string message);

        public PreviewPlayer (Application app) {
            _app = app;
        }

        public static string video_key (YouTubeVideo video) {
            return "youtube:" + video.id;
        }

        public void toggle_video (YouTubeVideo video) {
            var key = video_key (video);
            if (current_key == key) {
                stop ();
            } else {
                start_async.begin (key, video.id, null, (obj, res) => start_async.end (res));
            }
        }

        public void toggle_file (File file) {
            var uri = file.get_uri ();
            if (current_key == uri) {
                stop ();
            } else {
                start_async.begin (uri, null, uri, (obj, res) => start_async.end (res));
            }
        }

        public void stop () {
            _cancel?.cancel ();
            _cancel = null;
            if (_bus_watch != 0) {
                Source.remove (_bus_watch);
                _bus_watch = 0;
            }
            if (_playbin != null) {
                ((!) _playbin).set_state (Gst.State.NULL);
                _playbin = null;
            }
            if (current_key.length > 0 || loading) {
                current_key = "";
                loading = false;
                state_changed ();
            }
        }

        /** The dialog is closed: stop, and let the song of the window go on if this paused it. */
        public void release () {
            stop ();
            if (_paused_main) {
                _paused_main = false;
                if (!_app.player.playing)
                    _app.player.playing = true;
            }
        }

        private async void start_async (string key, string? video_id, string? file_uri) {
            stop ();
            var cancel = new Cancellable ();
            _cancel = cancel;
            current_key = key;
            loading = true;
            state_changed ();

            if (!_paused_main && _app.player.playing) {
                _app.player.playing = false;
                _paused_main = true;
            }

            var uri = file_uri;
            if (video_id != null) {
                try {
                    uri = yield _resolver.resolve_async ((!) video_id, cancel);
                } catch (Error e) {
                    if (!cancel.is_cancelled ()) {
                        stop ();
                        failed (e.message);
                    }
                    return;
                }
            }
            if (cancel.is_cancelled () || uri == null)
                return;

            var made = Gst.ElementFactory.make ("playbin", "preview");
            if (made == null) {
                stop ();
                failed (_("GStreamer can't play this (playbin is missing)"));
                return;
            }
            var playbin = (!) made;
            //  no window for a video
            var fake = Gst.ElementFactory.make ("fakesink", null);
            if (fake != null)
                playbin.set ("video-sink", (!) fake, null);
            playbin.set ("uri", (!) uri, null);
            _playbin = playbin;
            _bus_watch = ((Gst.Pipeline) playbin).get_bus ().add_watch (Priority.DEFAULT, on_bus_message);
            playbin.set_state (Gst.State.PLAYING);
            loading = false;
            state_changed ();
        }

        private bool on_bus_message (Gst.Bus bus, Gst.Message message) {
            switch (message.type) {
                case Gst.MessageType.EOS:
                    _bus_watch = 0;
                    stop ();
                    return false;
                case Gst.MessageType.ERROR:
                    Error error;
                    string? debug;
                    message.parse_error (out error, out debug);
                    _bus_watch = 0;
                    stop ();
                    failed (error.message);
                    return false;
                default:
                    return true;
            }
        }
    }
}
