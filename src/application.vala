namespace G4 {

    /** What happens when a song ends: the queue goes on (or ends), starts over, or the same song is played again. */
    public enum LoopMode {
        NONE,   // not looping
        ALL,    // the queue starts over with its first song after its last one
        ONE     // the same song again
    }

    public class Application : Adw.Application {
        private ActionHandles? _actions = null;
        private int _current_index = -1;
        private uint _current_list_size = 0;
        private Music? _current_music = null;
        private string _current_uri = "";
        private Gst.Sample? _current_cover = null;
        private bool _list_modified = false;
        private bool _loading = false;
        private string _music_folder = "";
        private uint _mpris_id = 0;
        private MusicLoader _loader = new MusicLoader ();
        private Gtk.FilterListModel _current_list = new Gtk.FilterListModel (null, null);
        private ListStore _music_queue = new ListStore (typeof (Music));
        //  Songs the user added to the queue by hand ("Next in queue"). Every other song of the queue was added
        //  automatically when a playlist/album was started ("Next from ..."). Only meaningful after the playing song.
        private GenericSet<Music> _manual_songs = new GenericSet<Music> (direct_hash, direct_equal);
        private string? _queue_context = null;
        private StringBuilder _next_uri = new StringBuilder ();

        private YouTubeResolver _youtube = new YouTubeResolver ();
        private HashTable<string, Music> _youtube_songs = new HashTable<string, Music> (str_hash, str_equal);
        private GenericSet<string> _downloading = new GenericSet<string> (str_hash, str_equal);
        private Cancellable? _stream_cancel = null;
        private bool _stream_loading = false;
        private GstPlayer _player = new GstPlayer ();
        private Settings _settings;
        private uint _sort_mode = SortMode.TITLE;
        private bool _store_external_changed = false;
        private Thumbnailer _thumbnailer = new Thumbnailer ();
        private bool _window_inited = false;

        public signal void index_changed (int index, uint size);
        public signal void queue_context_changed ();
        public signal void music_changed (Music? music);
        public signal void music_cover_parsed (Music music, Gdk.Pixbuf? cover, string? cover_uri);
        public signal void music_library_changed (bool external);
        public signal void playlist_added (Playlist playlist);
        public signal void playlist_cover_changed (Playlist playlist);
        /** A YouTube song is waiting for its audio stream to be found (true), or that is over (false) */
        public signal void stream_loading_changed (bool loading);
        public signal void thumbnail_changed (Music music, Gdk.Paintable paintable);

        public Application () {
            Object (application_id: Config.APP_ID, flags: ApplicationFlags.HANDLES_OPEN);
        }

        public override void startup () {
            base.startup ();

            //  Icons bundled in the resources (see gresource.xml), for names that icon themes may lack
            var display = Gdk.Display.get_default ();
            if (display != null)
                Gtk.IconTheme.get_for_display ((!)display).add_resource_path ("/com/github/neithern/g4music/icons");

            //  Must load tag cache after the app register (GLib init), to make sort works
            _loader.load_tag_cache ();

            _actions = new ActionHandles (this);

            _current_list.model = _music_queue;
            _current_list.items_changed.connect (on_music_list_changed);
            _music_queue.items_changed.connect (on_music_library_changed);
            _loader.loading_changed.connect ((loading) => _loading = loading);
            _loader.music_found.connect (on_music_found);
            _loader.music_lost.connect (on_music_lost);

            _thumbnailer.cover_finder = _loader.cover_cache;
            _thumbnailer.tag_updated.connect (_loader.add_to_cache);

            _player.end_of_stream.connect (on_player_end);
            _player.error.connect (on_player_error);
            _player.next_uri_request.connect (on_player_next_uri_request);
            _player.next_uri_start.connect (on_player_next_uri_start);
            _player.state_changed.connect (on_player_state_changed);
            _player.tag_parsed.connect (on_player_tag_parsed);

            _mpris_id = Bus.own_name (BusType.SESSION,
                "org.mpris.MediaPlayer2." + application_id,
                BusNameOwnerFlags.NONE,
                on_bus_acquired,
                null, null
            );
            if (_mpris_id == 0)
                warning ("Initialize MPRIS session failed\n");

            var settings = _settings = new Settings (application_id); 
            _discord = new DiscordPresence (this);
            settings.bind ("color-scheme", this, "color-scheme", SettingsBindFlags.DEFAULT);
            settings.bind ("music-dir", this, "music-folder", SettingsBindFlags.DEFAULT);
            settings.bind ("sort-mode", this, "sort-mode", SettingsBindFlags.DEFAULT);
            settings.bind ("random-play", this, "random-play", SettingsBindFlags.DEFAULT);
            settings.bind ("monitor-changes", _loader, "monitor-changes", SettingsBindFlags.DEFAULT);
            settings.bind ("remote-thumbnail", _thumbnailer, "remote-thumbnail", SettingsBindFlags.DEFAULT);
            settings.bind ("gapless-playback", _player, "gapless", SettingsBindFlags.DEFAULT);
            settings.bind ("replay-gain", _player, "replay-gain", SettingsBindFlags.DEFAULT);
            settings.bind ("audio-sink", _player, "audio-sink", SettingsBindFlags.DEFAULT);
            settings.bind ("volume", _player, "volume", SettingsBindFlags.DEFAULT);
        }

        public override void activate () {
            base.activate ();

            var window = Window.get_default ();
            (window ?? new Window (this))?.present ();

            if (!_window_inited) {
                open ({}, "");
            }
        }

        public override void open (File[] files, string hint) {
            var window = Window.get_default ();
            var initial = !_window_inited;
            (window ?? new Window (this))?.present ();
            _window_inited = true;

            if (initial && _current_music == null) {
                var folders = files;
                folders.resize (folders.length + 1);
                folders[folders.length - 1] = File.new_for_uri (music_folder);
                var recent_uri = _current_music?.uri ?? _settings.get_string ("recent-music");
                foreach (var file in folders) {
                    if (recent_uri.has_prefix (file.get_uri ())) {
                        // 1.Load recent played uri if in folders
                        _current_music = new Music (recent_uri, "", 0);
                        _player.uri = _current_uri = recent_uri;
                        _player.state = Gst.State.PAUSED;
                        break;
                    }
                }
            }

            var saved_modified = _list_modified;
            var plist_file = get_playing_list_file ();
            var load_plist = initial && files.length == 0;
            var files_ref = load_plist ? new File[] { plist_file } : files;
            // 2.Load last playing queue if no other files to load
            open_files_async.begin (files_ref, -1, files.length > 0, !load_plist, (obj, res) => {
                var ret = open_files_async.end (res);
                if (ret) {
                    _list_modified = saved_modified;
                    if (load_plist) {
                        _loader.library.remove_playlist (plist_file.get_uri ());
                        restore_manual_songs ();
                    }
                }
                if (initial) {
                    // 3. Load music folder to build the library
                    load_music_folder_async.begin ((obj, res)
                        => load_music_folder_async.end (res));
                }
            });
        }

        public override void shutdown () {
            _actions = null;
            _loader.save_tag_cache ();
            delete_cover_tmp_file_async.begin ((obj, res) => delete_cover_tmp_file_async.end (res));

            if (_mpris_id != 0) {
                Bus.unown_name (_mpris_id);
                _mpris_id = 0;
            }
            base.shutdown ();
        }

        public uint color_scheme {
            get {
                return (uint) style_manager.color_scheme;
            }
            set {
                var action = lookup_action (ACTION_SCHEME);
                (action as SimpleAction)?.set_state (value.to_string ());
                style_manager.color_scheme = (Adw.ColorScheme) value;
            }
        }

        public unowned Gst.Sample? current_cover {
            get {
                return _current_cover;
            }
        }

        public int current_item {
            get {
                return _current_index;
            }
            set {
                var count = (int) _current_list.get_n_items ();
                if (_loop_mode == LoopMode.ALL && count > 0) {
                    //  after the last song comes the first one, and before the first one the last one
                    value = (value % count + count) % count;
                } else if (value >= count) {
                    value = Window.get_default ()?.open_next_playable_page () ?? value;
                }
                current_music = _current_list.get_item (value) as Music;
                _current_index = value;
                _current_list_size = _current_list.get_n_items ();
                index_changed (value, _current_list_size);
                update_next_item ();
            }
        }

        public Gtk.FilterListModel current_list {
            get {
                return _current_list;
            }
            set {
                if (_current_list != value) {
                    _current_list.items_changed.disconnect (on_music_list_changed);
                    _current_list = value;
                    _current_list.items_changed.connect (on_music_list_changed);
                    update_current_item ();
                }
            }
        }

        public Music? current_music {
            get {
                return _current_music;
            }
            set {
                //  a queued song that starts playing is consumed, like on Spotify
                if (value != null && _manual_songs.length > 0)
                    _manual_songs.remove ((!)value);
                var playing = _current_music != null || _player.state == Gst.State.PLAYING;
                if (_current_music != value || value == null) {
                    _current_music = value;
                    music_changed (value);
                }
                var uri = value?.uri ?? "";
                if (_current_uri != uri) {
                    _current_cover = null;
                    _player.state = Gst.State.READY;
                    _current_uri = uri;
                    if (is_youtube_uri (uri)) {
                        //  the address of the stream is looked up first, play/pause is remembered until then
                        _player.defer ();
                        _player.state = playing ? Gst.State.PLAYING : Gst.State.PAUSED;
                        look_up_stream.begin (uri, (obj, res) => look_up_stream.end (res));
                    } else {
                        cancel_stream_lookup ();
                        _player.uri = uri;
                        if (uri.length > 0)
                            _player.state = playing ? Gst.State.PLAYING : Gst.State.PAUSED;
                    }
                }
                //  a YouTube song is not restored after a restart
                if (!is_youtube_uri (uri))
                    _settings.set_string ("recent-music", uri);
            }
        }

        private void cancel_stream_lookup () {
            _stream_cancel?.cancel ();
            _stream_cancel = null;
            if (_stream_loading) {
                _stream_loading = false;
                stream_loading_changed (false);
            }
        }

        private async void look_up_stream (string uri) {
            _stream_cancel?.cancel ();
            var cancel = new Cancellable ();
            _stream_cancel = cancel;
            if (!_stream_loading) {
                _stream_loading = true;
                stream_loading_changed (true);
            }

            string? stream = null;
            string? failure = null;
            try {
                stream = yield _youtube.resolve_async (youtube_id (uri), cancel);
            } catch (Error e) {
                failure = e.message;
            }
            if (cancel.is_cancelled ())
                return; // another song took over, it looks after the loading state

            _stream_cancel = null;
            _stream_loading = false;
            stream_loading_changed (false);
            if (_current_uri == uri) {
                if (stream == null) {
                    var title = _current_music?.title ?? "";
                    Window.get_default ()?.show_toast (_("Can't play “%s”: %s").printf (title, failure ?? ""));
                }
                _player.finish_deferred (stream);
            }
        }

        private Gtk.IconPaintable? _icon = null;

        public Gtk.IconPaintable? icon {
            get {
                if (_icon == null) {
                    var theme = Gtk.IconTheme.get_for_display (active_window.display);
                    _icon = theme.lookup_icon (application_id, null, _cover_size,
                        active_window.scale_factor, Gtk.TextDirection.NONE, Gtk.IconLookupFlags.FORCE_REGULAR);
                }
                return _icon;
            }
        }

        public bool list_modified {
            get {
                return _list_modified;
            }
            set {
                _list_modified = value;
            }
        }

        public MusicLoader loader {
            get {
                return _loader;
            }
        }

        public bool loading {
            get {
                return _loading;
            }
        }

        public string music_folder {
            get {
                if (_music_folder.length == 0) {
                    var path = default_music_dir ();
                    DirUtils.create_with_parents (path, 0755);
                    _music_folder = File.new_build_filename (path).get_uri ();
                }
                return _music_folder;
            }
            set {
                if (_music_folder != value) {
                    _music_folder = value;
                    if (Window.get_default () != null)
                        reload_library ();
                }
            }
        }

        public ListStore music_queue {
            get {
                return _music_queue;
            }
        }

        public string name {
            get {
                return _("Gapless+");
            }
        }

        public DiscordPresence? discord {
            get {
                return _discord;
            }
        }

        public GstPlayer player {
            get {
                return _player;
            }
        }

        public Settings settings {
            get {
                return _settings;
            }
        }

        private LoopMode _loop_mode = LoopMode.NONE;

        public LoopMode loop_mode {
            get {
                return _loop_mode;
            }
            set {
                if (_loop_mode != value) {
                    _loop_mode = value;
                    //  the song that is played next can be another one now, and so can the buttons for it
                    update_next_item ();
                    index_changed (_current_index, _current_list_size);
                }
            }
        }

        /** Go to the next loop mode: not looping, the queue, the song, and from the start again. */
        public void cycle_loop_mode () {
            loop_mode = _loop_mode == LoopMode.NONE ? LoopMode.ALL : (_loop_mode == LoopMode.ALL ? LoopMode.ONE : LoopMode.NONE);
        }

        /** There is a song after the one with this index. Looping the queue has one after the last song too. */
        public bool can_go_next (int index, uint size) {
            return index < (int) size - 1 || (_loop_mode == LoopMode.ALL && size > 0);
        }

        public bool can_go_previous (int index, uint size) {
            return index > 0 || (_loop_mode == LoopMode.ALL && size > 0);
        }

        /**
         * Whether the play button of a playlist starts it in random order.
         * Saved in the settings, so it stays the same after a restart.
         */
        public bool random_play { get; set; }

        public uint sort_mode {
            get {
                return _sort_mode;
            }
            set {
                var action = lookup_action (ACTION_SORT);
                var state = new Variant.string (value.to_string ());
                (action as SimpleAction)?.set_state (state);

                if (_sort_mode != value) {
                    _sort_mode = value;
                    sort_music_store ((ListStore) _music_queue, value);
                }
            }
        }

        public Thumbnailer thumbnailer {
            get {
                return _thumbnailer;
            }
        }

        public async bool add_playlist_to_file_async (Playlist playlist, bool append) {
            var file = File.new_for_uri (playlist.list_uri);
            var uris = new GenericArray<string> (1024);
            var saved = yield run_async <bool> (() => {
                string? title = null;
                var map = new GenericSet<string> (str_hash, str_equal);
                if (append) {
                    title = load_playlist_file (file, uris);
                    uris.foreach ((uri) => map.add (uri));
                }
                foreach (var music in playlist.items) {
                    var uri = music.uri;
                    if (!map.contains (uri))
                        uris.add (uri);
                }
                var ret = save_playlist_file (file, uris, title ?? playlist.title);
                if (ret) {
                    //  Replace items if loaded from existing file
                    playlist.clear ();
                    foreach (var uri in uris) {
                        var music = _loader.find_cache (uri);
                        if (music != null)
                            playlist.add_music ((!)music);
                    }
                    playlist.set_cover_uri ();
                    if (title != null)
                        playlist.set_title ((!)title);
                }
                return ret;
            });
            if (saved)
                playlist_added (_loader.library.add_playlist (playlist));
            else
                Window.get_default ()?.show_toast (_("Save playlist failed"));
            return saved;
        }

        /** Title of the playlist/album that the automatically added songs of the queue come from. */
        public string? queue_context {
            get {
                return _queue_context;
            }
        }

        /** Was the song added to the queue by hand (as opposed to coming with the playing playlist)? */
        public bool is_manually_queued (Music music) {
            return _manual_songs.contains (music);
        }

        /** Start a playlist/album/artist and play its song at `index`.
         *
         * Like on Spotify, the songs that were added to the queue by hand stay (they play next),
         * and every song that was added automatically by an earlier playlist is replaced by the songs of `playlist`.
         */
        public void start_playlist (Playlist playlist, int index = 0, string? context = null) {
            var items = playlist.items;
            if (items.length == 0)
                return;
            index = index.clamp (0, (int) items.length - 1);
            var target = items[index];

            //  the manually added songs that are still waiting; the one that is started now is played, not queued
            var kept = new GenericArray<Music> ();
            var kept_set = new GenericSet<Music> (direct_hash, direct_equal);
            var count = _music_queue.get_n_items ();
            for (var i = get_upcoming_start (); i < count; i++) {
                var music = (Music) _music_queue.get_item (i);
                if (music != target && _manual_songs.contains (music)) {
                    kept.add (music);
                    kept_set.add (music);
                }
            }

            //  playlist (up to the started song), the manual songs, the rest of the playlist
            var arr = new GenericArray<Music> (items.length + kept.length);
            for (var i = 0; i < items.length; i++) {
                if (i != index && kept_set.contains (items[i]))
                    continue;
                arr.add (items[i]);
                if (i == index)
                    kept.foreach ((music) => arr.add (music));
            }

            _manual_songs.remove_all ();
            kept.foreach ((music) => _manual_songs.add (music));
            _queue_context = context;
            _music_queue.splice (0, count, (Object[]) arr.data);
            list_modified = true;
            queue_context_changed ();

            var position = find_item_in_model (_current_list, target);
            if (position != -1) {
                current_item = position;
            } else {
                //  hidden by the search filter of the playing list
                current_music = target;
                update_current_item ();
            }
        }

        /** Add songs right after the playing one, in front of the other manually added songs ("Play next"). */
        public int insert_after_current (Playlist playlist) {
            uint position = get_upcoming_start ();
            var changed = insert_songs (playlist.items, ref position, true);
            list_modified |= changed;
            if (changed) {
                update_current_item ();
            }
            return (int) position;
        }

        /**
         * Add songs to the queue. `manual` songs go to the end of "Next in queue" (the manually added songs),
         * others to the end of the automatically added songs. `position` is only a wish: the songs always stay
         * in their own section.
         */
        public bool insert_to_queue (Playlist playlist, uint position = -1, bool play_now = false, bool manual = true) {
            if (play_now && manual && position == -1) {
                //  play it now, but keep the songs that were queued before
                position = get_upcoming_start ();
            }
            var changed = insert_songs (playlist.items, ref position, manual);
            list_modified |= changed;
            if (play_now) {
                current_item = (int) position;
                _player.play ();
            } else if (changed) {
                update_current_item ();
            }
            return changed;
        }

        /**
         * Remove one song from the play queue. The playing song is left alone.
         */
        public bool remove_from_queue (Music music) {
            uint position = -1;
            if (music != _current_music && _music_queue.find (music, out position)) {
                _music_queue.remove (position);
                _manual_songs.remove (music);
                list_modified = true;
                return true;
            }
            return false;
        }

        /**
         * Remove the songs that were added to the queue by hand ("Clear queue" on Spotify).
         * The songs that come with the playlist stay. Works on what is actually playing next,
         * so songs hidden by a search filter stay too.
         */
        public uint clear_upcoming_queue () {
            var index = find_item_in_model (_current_list, _current_music, int.max (0, _current_index));
            var count = _current_list.get_n_items ();
            var arr = new GenericArray<Music> ();
            for (var i = index + 1; i < (int) count; i++) {
                var music = (Music) _current_list.get_item (i);
                if (_manual_songs.contains (music))
                    arr.add (music);
            }
            var removed = remove_items_from_store (_music_queue, arr);
            arr.foreach ((music) => _manual_songs.remove (music));
            if (removed > 0)
                list_modified = true;
            return removed;
        }

        public async void load_music_folder_async () {
            var files = new File[] { File.new_for_uri (music_folder) };
            var musics = new GenericArray<Music> (4096);
            yield _loader.load_files_async (files, musics, false, false, _sort_mode);
            _store_external_changed = true;
            if (_music_queue.get_n_items () == 0) {
                _manual_songs.remove_all ();
                _music_queue.splice (0, _music_queue.get_n_items (), (Object[]) musics.data);
            } else {
                on_music_library_changed (0, 1, 1);
            }
            if (_current_music == null && _current_list.get_n_items () > 0) {
                current_item = 0;
            } else {
                update_current_item ();
            }
        }

        public async bool open_files_async (File[] files, uint position = -1, bool play_now = false, bool manual = true) {
            var playlist = new Playlist ("");
            yield _loader.load_files_async (files, playlist.items);
            return playlist.length > 0 && insert_to_queue (playlist, position, play_now || _current_music == null, manual);
        }

        /** Play a search result of "Discover" right now. The songs that were queued by hand stay. */
        public void play_youtube (YouTubeVideo video) {
            Music? music = _youtube_songs.lookup (video.id);
            if (music == null) {
                music = video.to_music ();
                _youtube_songs.insert (video.id, (!) music);
            }
            var playlist = new Playlist ("");
            playlist.add_music ((!) music);
            insert_to_queue (playlist, -1, true, true);
        }

        /** The folder that downloaded videos go to, inside the music folder. */
        public File youtube_folder {
            owned get {
                return File.new_for_uri (music_folder).get_child ("YouTube");
            }
        }

        private async void sleep_async (uint milliseconds) {
            Timeout.add (milliseconds, sleep_async.callback);
            yield;
        }

        /**
         * Download the audio of a video, unless it was downloaded before. Shows what happens in toasts.
         * Returns the file, or null if it failed.
         *
         * With `info` (the title and artist/composer that the user corrected) the tags are written from it, also
         * into a file that was downloaded before.
         */
        public async File? download_youtube_async (YouTubeVideo video, YouTubeInfo? info = null) {
            string? failure = null;
            return yield download_youtube_core_async (video, info, false, null, out failure);
        }

        /**
         * The same without toasts, for many downloads at once (the import of a playlist). Can be cancelled.
         * Returns the file, or null if it failed. `failure` says what went wrong: also if a file was returned,
         * because only its tags could not be written (no ffmpeg).
         */
        public async File? download_youtube_quiet_async (YouTubeVideo video, YouTubeInfo? info, Cancellable? cancellable,
                                                         out string? failure) {
            return yield download_youtube_core_async (video, info, true, cancellable, out failure);
        }

        private async File? download_youtube_core_async (YouTubeVideo video, YouTubeInfo? info, bool quiet,
                                                         Cancellable? cancellable, out string? failure) {
            failure = null;
            var folder = youtube_folder;
            var id = video.id;
            if (_downloading.contains (id)) {
                //  it is on its way already: wait for it
                while (_downloading.contains (id))
                    yield sleep_async (500);
                return find_downloaded_video (folder, id);
            }

            var found = find_downloaded_video (folder, id);
            if (found != null && info == null) {
                if (!quiet)
                    Window.get_default ()?.show_toast (_("“%s” is already downloaded").printf (video.title), ((!) found).get_uri ());
                return found;
            }

            _downloading.add (id);
            Adw.Toast? progress = null;
            if (!quiet) {
                progress = Window.get_default ()?.show_toast (found != null
                    ? _("Correcting the info of “%s”…").printf (video.title) : _("Downloading “%s”…").printf (video.title));
            }
            File? file = null;
            try {
                var downloaded = yield youtube_download_async (video, folder, info, cancellable);
                file = downloaded;
                progress?.dismiss ();
                if (found != null) {
                    yield refresh_tags_async (downloaded);
                    if (!quiet)
                        Window.get_default ()?.show_toast (_("Corrected the info of “%s”").printf (video.title), downloaded.get_uri ());
                } else {
                    yield register_downloaded_file (downloaded);
                    if (!quiet)
                        Window.get_default ()?.show_toast (_("Downloaded “%s”").printf (video.title), downloaded.get_uri ());
                }
            } catch (Error e) {
                progress?.dismiss ();
                failure = e.message;
                if (!quiet) {
                    Window.get_default ()?.show_toast (_("Download failed: %s").printf (e.message));
                } else if (info != null && (cancellable == null || !((!) cancellable).is_cancelled ())) {
                    //  only the tags failed: the song is there, and that is what a playlist needs
                    var saved = find_downloaded_video (folder, id);
                    if (saved != null) {
                        file = saved;
                        yield register_downloaded_file ((!) saved);
                    }
                }
            } finally {
                _downloading.remove (id);
            }
            return file;
        }

        /** A name for a new playlist file in the music folder that is not used yet. */
        public File new_playlist_file (string name) {
            var title = name.strip ().replace ("/", "_");
            while (title.has_prefix ("."))
                title = title.substring (1);
            if (title.length == 0)
                title = _("Playlist");
            var folder = File.new_for_uri (music_folder);
            var file = folder.get_child (title + ".m3u");
            var n = 2;
            while (file.query_exists ())
                file = folder.get_child ("%s (%d).m3u".printf (title, n++));
            return file;
        }

        /**
         * The tags of a file in the library were written again: read them again, so that the library and the
         * queue show the corrected title and artist.
         */
        private async void refresh_tags_async (File file) {
            var music = _loader.find_cache (file.get_uri ());
            if (music == null)
                return;
            var song = (!) music;
            //  yt-dlp puts the old modification time back. A new one keeps the saved tags of the old file
            //  (they are saved with the modification time) from being used again after a restart.
            try {
                file.set_attribute_uint64 (FileAttribute.TIME_MODIFIED, get_real_time () / 1000000, FileQueryInfoFlags.NONE);
                var info = yield file.query_info_async (FileAttribute.TIME_MODIFIED, FileQueryInfoFlags.NONE);
                song.modified_time = info.get_modification_date_time ()?.to_unix () ?? song.modified_time;
            } catch (Error e) {
            }
            yield run_void_async (() => {
                //  the artist can be another one now, so the song moves to the list of that artist
                _loader.library.remove_music (song);
                song.parse_tags ();
                _loader.library.add_music (song);
            });
            on_music_found (new GenericArray<Music> ());
        }

        /** Make a new file part of the library right away, like the files that are found in the music folder. */
        private async void register_downloaded_file (File file) {
            var known = _loader.find_cache (file.get_uri ()) != null;
            var musics = new GenericArray<Music> (1);
            yield _loader.load_files_async ({ file }, musics);
            if (!known && musics.length > 0)
                on_music_found (musics);
        }

        /** Let the user choose a playlist, download the video if needed and add it to the playlist. */
        public async void add_youtube_to_playlist_async (YouTubeVideo video, YouTubeInfo? info = null) {
            var dialog = new PlaylistDialog (this);
            var chosen = yield dialog.choose (Window.get_default ());
            if (chosen == null)
                return;
            var file = yield download_youtube_async (video, info);
            if (file == null)
                return;

            var playlist = new Playlist (video.title);
            yield _loader.load_files_async ({ (!) file }, playlist.items);
            if (playlist.length == 0) {
                Window.get_default ()?.show_toast (_("Can't add “%s” to the playlist").printf (video.title));
                return;
            }
            var list_uri = ((!) chosen).list_uri;
            if (list_uri.length > 0) {
                playlist.set_list_uri (list_uri);
                var saved = yield add_playlist_to_file_async (playlist, true);
                if (saved)
                    Window.get_default ()?.show_toast (_("Added “%s” to “%s”").printf (video.title, playlist.title));
            } else {
                //  a new playlist: ask for its name and place
                yield save_to_playlist_file_async (playlist);
            }
        }

        public void play_next () {
            current_item++;
            _player.play ();
        }

        public void play_pause() {
            _player.playing = !_player.playing;
        }

        public void play_previous () {
            current_item--;
            _player.play ();
        }

        private bool _reloading = false;

        public void reload_library () {
            if (!_loading && !_reloading) {
                _reloading = true;
                var file = get_playing_list_file ();
                file.delete_async.begin (Priority.DEFAULT, null, (obj, res) => {
                    try {
                        file.delete_async.end (res);
                    } catch (Error e) {
                    }
                    _loader.remove_all ();
                    load_music_folder_async.begin ((obj, res) => {
                        load_music_folder_async.end (res);
                        _reloading = false;
                    });
                });
            }
        }

        public void request_background () {
            var portal = _actions?.portal ?? new Portal ();
            portal.request_background_async.begin (_("Keep playing after window closed"),
                (obj, res) => portal.request_background_async.end (res));
        }

        public async bool rename_playlist_async (Playlist playlist, string title) {
            var file = File.new_for_uri (playlist.list_uri);
            var uris = new GenericArray<string> (playlist.length);
            playlist.items.foreach ((music) => uris.add (music.uri));
            var saved = yield run_async<bool> (() => save_playlist_file (file, uris, title));
            if (saved) {
                playlist.set_title (title);
                playlist_added (_loader.library.add_playlist (playlist));
            }
            return saved;
        }

        public async bool save_queue_to_file () {
            var count = _music_queue.get_n_items ();
            var uris = new GenericArray<string> (count);
            for (var i = 0; i < count; i++) {
                var music = (Music) _music_queue.get_item (i);
                //  streams are not saved: their address is no use after a restart
                if (!is_youtube_uri (music.uri))
                    uris.add (music.uri);
            }
            var file = get_playing_list_file ();
            var ret = yield run_async<bool> (() => save_playlist_file (file, uris, null, false), false, true);
            if (ret) {
                _list_modified = false;
                save_manual_songs ();
            }
            return ret;
        }

        public async void save_to_playlist_file_async (Playlist playlist) {
            var uri = playlist.list_uri;
            var file = File.new_for_uri (uri);
            var append = uri.length == 0;
            if (append) {
                var filter = new Gtk.FileFilter ();
                filter.name = _("Playlist Files");
                filter.add_mime_type ("audio/x-mpegurl");
                filter.add_mime_type ("audio/x-scpls");
                filter.add_mime_type ("public.m3u-playlist");
                var initial = File.new_for_uri (music_folder).get_child (playlist.title + ".m3u");
                var file_new = yield show_save_file_dialog (active_window, initial, {filter});
                if (file_new == null)
                    return;
                file = (!)file_new;
                playlist.set_list_uri (file.get_uri ());
                playlist.set_title (get_file_display_name (file));
                _settings.set_string ("recent-playlist", playlist.list_uri);
            }
            var saved = yield add_playlist_to_file_async (playlist, append);
            if (saved && append)
                Window.get_default ()?.show_toast (_("Save playlist successfully"), build_library_uri (null, playlist));
        }

        public async void show_add_playlist_dialog (Playlist playlist) {
            var dialog = new PlaylistDialog (this);
            var pls = yield dialog.choose (Window.get_default ());
            if (pls != null) {
                var list_uri = ((!)pls).list_uri;
                if (list_uri.length > 0) {
                    playlist.set_list_uri (list_uri);
                    yield add_playlist_to_file_async (playlist, true);
                } else {
                    yield save_to_playlist_file_async (playlist);
                }
            }
        }

        private File? _cover_tmp_file = null;

        private async void delete_cover_tmp_file_async () {
            try {
                if (_cover_tmp_file != null) {
                    yield ((!)_cover_tmp_file).delete_async ();
                    _cover_tmp_file = null;
                }
            } catch (Error e) {
            }
        }

        private int find_music_item_by_uri (string uri) {
            var music = _loader.find_cache (uri);
            if (music != null) {
                var index = find_item_in_model (_current_list, music, _current_index);
                if (index != -1)
                    return index;
            }
            var count = _current_list.get_n_items ();
            for (var i = 0; i < count; i++) {
                var m = (Music) _current_list.get_item (i);
                if (m.uri == uri)
                    return (int) i;
            }
            return -1;
        }

        private void on_bus_acquired (DBusConnection connection, string name) {
            try {
                connection.register_object ("/org/mpris/MediaPlayer2", new MprisPlayer (this, connection));
                connection.register_object ("/org/mpris/MediaPlayer2", new MprisRoot (this));
            } catch (Error e) {
                warning ("Register MPRIS failed: %s\n", e.message);
            }
        }

        private void on_music_found (GenericArray<Music> arr) {
            _store_external_changed = true;
            if (arr.length > 0) {
                arr.foreach ((music) => _manual_songs.remove (music));
                _music_queue.splice (_music_queue.get_n_items (), 0, (Object[]) arr.data);
            } else {
                on_music_library_changed (0, 1, 1);
            }
        }

        private uint _pending_mic_handler = 0;
        private uint _pending_msc_handler = 0;

        private void on_music_list_changed (uint position, uint removed, uint added) {
            if (removed != 0 || added != 0) {
                if (_pending_mic_handler != 0)
                    Source.remove (_pending_mic_handler);
                _pending_mic_handler = run_idle_once (() => {
                    _pending_mic_handler = 0;
                    normalize_queue ();
                    update_current_item ();
                }, Priority.LOW);
            }
        }

        private void on_music_library_changed (uint position, uint removed, uint added) {
            if (removed != 0 || added != 0) {
                if (_pending_msc_handler != 0)
                    Source.remove (_pending_msc_handler);
                _pending_msc_handler = run_idle_once (() => {
                    _pending_msc_handler = 0;
                    music_library_changed (_store_external_changed);
                    _store_external_changed = false;
                }, Priority.LOW);
            }
        }

        private void on_music_lost (GenericSet<Music> removed) {
            _store_external_changed = true;
            if (removed.length > 0) {
                var arr = new GenericArray<Music> (removed.length);
                removed.foreach ((music) => arr.add (music));
                remove_items_from_store (_music_queue, arr);
            } else {
                on_music_library_changed (0, 1, 1);
            }
        }

        private void on_player_end () {
            //  a queue of one song that is looped plays that song again, there is no other one to go to
            if (_loop_mode == LoopMode.ONE || (_loop_mode == LoopMode.ALL && _current_list_size <= 1)) {
                _player.seek (0);
                _player.play ();
            } else {
                current_item++;
            }
        }

        private void on_player_error (Error err) {
            Window.get_default ()?.show_toast (err.message);
            if (!_player.gapless) {
                on_player_end ();
            }
        }

        private string? on_player_next_uri_request () {
            //  This is NOT called in main UI thread
            lock (_next_uri) {
                if (_loop_mode != LoopMode.ONE)
                    _current_uri = _next_uri.str;
                //  next_uri_start will be received soon later
                //  (a YouTube song can not be opened before its stream is looked up, so no gapless playing into it)
                return is_youtube_uri (_current_uri) ? "" : _current_uri;
            }
        }

        private void on_player_next_uri_start () {
            //  Received after next_uri_request
            on_player_end ();
        }

        private uint _inhibit_id = 0;

        private void on_player_state_changed (Gst.State state) {
            if (state == Gst.State.PLAYING && _inhibit_id == 0) {
                _inhibit_id = this.inhibit (Window.get_default (), Gtk.ApplicationInhibitFlags.SUSPEND, _("Keep playing"));
            } else if (state != Gst.State.PLAYING && _inhibit_id != 0) {
                this.uninhibit (_inhibit_id);
                _inhibit_id = 0;
            }
        }

        private int _cover_size = 360;
        private DiscordPresence? _discord = null;

        private async void on_player_tag_parsed (string? u, Gst.TagList? tags) {
            var uri = u ?? "";
            if (_current_music != null && _current_uri == uri) {
                var music = _loader.find_cache (_current_uri) ?? (!)_current_music;
                if (music != _current_music) {
                    _current_music = music;
                    music_changed (music);
                } else if (music.has_unknown () && tags != null && music.from_gst_tags ((!)tags)) {
                    _loader.add_to_cache (music);
                    music_changed (music);
                }

                _current_cover = tags != null ? parse_image_from_tag_list ((!)tags) : null;
                if (_current_cover == null && u != null) {
                    _current_cover = yield run_async<Gst.Sample?> (() => {
                        var file = File.new_for_uri ((!)uri);
                        var t = parse_gst_tags (file);
                        return t != null ? parse_image_from_tag_list ((!)t) : null;
                    });
                }

                Gdk.Pixbuf? pixbuf = null;
                var image = _current_cover;
                if (_current_uri == uri) {
                    var size = _cover_size * _thumbnailer.scale_factor;
                    if (image != null) {
                        pixbuf = yield run_async<Gdk.Pixbuf?> (
                            () => load_clamp_pixbuf_from_sample ((!)image, size), true);
                    }
                    if (pixbuf == null) {
                        pixbuf = yield _thumbnailer.load_directly_async (music, size);
                    }
                }

                if (_current_uri == uri) {
                    var cover_uri = music.cover_uri;
                    if (cover_uri == null) {
                        var dir = File.new_build_filename (Environment.get_user_cache_dir (), application_id);
                        var name = Checksum.compute_for_string (ChecksumType.MD5, music.cover_key);
                        var file = dir.get_child (name);
                        cover_uri = file.get_uri ();
                        if (image != null) {
                            yield save_sample_to_file_async (file, (!)image);
                        } else {
                            var svg = _thumbnailer.create_music_text_svg (music);
                            yield save_text_to_file_async (file, svg);
                        }
                        if (strcmp (cover_uri, _cover_tmp_file?.get_uri ()) != 0) {
                            yield delete_cover_tmp_file_async ();
                            _cover_tmp_file = file;
                        }
                    }
                    if (_current_uri == uri) {
                        music_cover_parsed (music, pixbuf, cover_uri);
                    }
                }

                //  Update thumbnail cache if remote thumbnail not loaded
                if (pixbuf != null && !(_thumbnailer.find (music) is Gdk.Texture)) {
                    var minbuf = yield run_async<Gdk.Pixbuf?> (
                        () => create_clamp_pixbuf ((!)pixbuf, Thumbnailer.ICON_SIZE * _thumbnailer.scale_factor)
                    );
                    if (minbuf != null) {
                        var paintable = Gdk.Texture.for_pixbuf ((!)minbuf);
                        _thumbnailer.put (music, paintable, true, Thumbnailer.ICON_SIZE);
                        thumbnail_changed (music, paintable);
                    }
                }
            }
        }

        /** Index in the queue of the first song after the playing one. */
        private uint get_upcoming_start () {
            if (_current_music == null)
                return 0;
            var count = (int) _music_queue.get_n_items ();
            var index = find_item_in_model (_music_queue, _current_music, int.min (int.max (0, _current_index), count));
            if (index == -1) {
                //  right after start the playing song is only known by its uri
                unowned var uri = ((!)_current_music).uri;
                for (var i = 0; i < count; i++) {
                    if (((Music) _music_queue.get_item (i)).uri == uri) {
                        index = i;
                        break;
                    }
                }
            }
            return index + 1;
        }

        /** The queue is: playing song, manually added songs, automatically added songs. This is where the latter start. */
        private uint get_manual_end (uint start) {
            var count = _music_queue.get_n_items ();
            var end = start;
            while (end < count && _manual_songs.contains ((Music) _music_queue.get_item (end)))
                end++;
            return end;
        }

        /**
         * Put songs into the queue, in the section they belong to, and return their new position in `position`.
         * A song that is already in the queue is moved. Returns false if nothing changed.
         */
        private bool insert_songs (GenericArray<Music> songs, ref uint position, bool manual) {
            var start = get_upcoming_start ();
            var end = get_manual_end (start);
            var count = _music_queue.get_n_items ();
            position = manual ? position.clamp (start, end) : position.clamp (end, count);

            //  the songs that are moved leave their old place first, which shifts the target position
            var moving = new GenericSet<Music> (direct_hash, direct_equal);
            songs.foreach ((music) => moving.add (music));
            uint before = 0;
            for (var i = 0; i < position; i++) {
                if (moving.contains ((Music) _music_queue.get_item (i)))
                    before++;
            }

            //  set the flags first: the views read them when the store notifies them
            songs.foreach ((music) => {
                if (manual && music != _current_music)
                    _manual_songs.add (music);
                else
                    _manual_songs.remove (music);
            });

            var first_pos = -1;
            remove_items_from_store (_music_queue, songs, out first_pos);
            position -= before;
            position = uint.min (position, _music_queue.get_n_items ());
            _music_queue.splice (position, 0, (Object[]) songs.data);
            return !(songs.length == 1 && first_pos == (int) position);
        }

        /** Remember which songs of the saved queue were added by hand. */
        private void save_manual_songs () {
            var uris = new GenericArray<string> ();
            var count = _music_queue.get_n_items ();
            for (var i = get_upcoming_start (); i < count; i++) {
                var music = (Music) _music_queue.get_item (i);
                if (_manual_songs.contains (music) && !is_youtube_uri (music.uri))
                    uris.add (music.uri);
            }
            //  a null terminated array is needed here
            var strv = new string[uris.length];
            for (var i = 0; i < uris.length; i++)
                strv[i] = uris[i];
            _settings.set_strv ("queue-manual-songs", strv);
            _settings.set_string ("queue-context", _queue_context != null ? (!)_queue_context : "");
        }

        /** The queue was loaded from the file: mark the songs that were added by hand when it was saved. */
        private void restore_manual_songs () {
            var wanted = new GenericSet<string> (str_hash, str_equal);
            foreach (var uri in _settings.get_strv ("queue-manual-songs"))
                wanted.add (uri);
            var context = _settings.get_string ("queue-context");
            var count = _music_queue.get_n_items ();
            for (var i = get_upcoming_start (); i < count; i++) {
                var music = (Music) _music_queue.get_item (i);
                if (wanted.contains (music.uri))
                    _manual_songs.add (music);
            }
            if (context.length > 0)
                _queue_context = context;
            if (_manual_songs.length > 0) {
                //  tell the views, which have read the queue without the flags
                _music_queue.items_changed (0, count, count);
            }
            queue_context_changed ();
        }

        /**
         * Sorting or dragging songs around on the "Playing" page can mix the two sections up.
         * Put the manually added songs in front of the automatically added ones again.
         */
        private void normalize_queue () {
            if (_manual_songs.length == 0)
                return;
            var count = _music_queue.get_n_items ();
            var first_auto = get_upcoming_start ();
            while (first_auto < count && _manual_songs.contains ((Music) _music_queue.get_item (first_auto)))
                first_auto++;
            var last_manual = -1;
            for (var i = (int) count - 1; i >= (int) first_auto; i--) {
                if (_manual_songs.contains ((Music) _music_queue.get_item (i))) {
                    last_manual = i;
                    break;
                }
            }
            if (last_manual == -1)
                return;
            var manual = new GenericArray<Music> ();
            var auto = new GenericArray<Music> ();
            for (var i = first_auto; i <= last_manual; i++) {
                var music = (Music) _music_queue.get_item (i);
                if (_manual_songs.contains (music))
                    manual.add (music);
                else
                    auto.add (music);
            }
            auto.foreach ((music) => manual.add (music));
            _music_queue.splice (first_auto, last_manual - first_auto + 1, (Object[]) manual.data);
        }

        private void update_current_item () {
            var index = find_item_in_model (_current_list, _current_music, _current_index);
            if (index == -1 && _current_music != null) {
                unowned var uri = ((!)_current_music).uri;
                index = find_music_item_by_uri (uri);
                current_music = index != -1 ? _current_list.get_item (index) as Music : _loader.find_cache (uri);
            }
            var size = _current_list.get_n_items ();
            if (_current_index != index || _current_list_size != size) {
                _current_index = index;
                _current_list_size = size;
                index_changed (index, size);
            }
            update_next_item ();
        }

        private void update_next_item () {
            var next_index = _current_index + 1;
            //  when the queue is looped, the song after the last one is the first one
            if (_loop_mode == LoopMode.ALL && next_index >= (int) _current_list.get_n_items ())
                next_index = 0;
            var next_music = (Music?) _current_list.get_item (next_index);
            lock (_next_uri) {
                var next_uri = next_music?.uri ?? "";
                _next_uri.assign (is_youtube_uri (next_uri) ? "" : next_uri);
            }
        }
    }

    public File get_playing_list_file () {
        var cache_dir = Environment.get_user_cache_dir ();
        return File.new_build_filename (cache_dir, Config.APP_ID, PageName.PLAYING + ".m3u");
    }

    public async bool save_sample_to_file_async (File file, Gst.Sample sample) {
        var buffer = sample.get_buffer ();
        Gst.MapInfo? info = null;
        try {
            var stream = yield file.replace_async (null, false, FileCreateFlags.NONE);
            if (buffer?.map (out info, Gst.MapFlags.READ) ?? false) {
                return yield stream.write_all_async (info?.data, Priority.DEFAULT, null, null);
            }
        } catch (Error e) {
        } finally {
            if (info != null)
                buffer?.unmap ((!)info);
        }
        return false;
    }

    public async bool save_text_to_file_async (File file, string text) {
        try {
            var stream = yield file.replace_async (null, false, FileCreateFlags.NONE);
            unowned uint8[] data = (uint8[])text;
            var size = text.length;
            return yield stream.write_all_async (data[0:size], Priority.DEFAULT, null, null);
        } catch (Error e) {
        }
        return false;
    }
}
