namespace G4 {

    /**
     * The windows of "Import Playlist" (Spotify, YouTube):
     *  1. ImportLinkDialog: the link is typed or pasted, the song list is read from the service
     *  2. ImportReviewDialog: the proposed playlist. Every song can be listened to, its title and artist
     *     changed, and its source switched (another video or a file). Then the playlist is created.
     *  3. ImportSourceDialog: the choice of another source for one song
     */

    private bool _import_open = false;

    /** Starts the import from a service: ask for the link, then show the proposed playlist. */
    public async void start_import (Application app, ImportSource source) {
        if (_import_open)
            return;
        _import_open = true;
        var parent = (Gtk.Window?) Window.get_default ();
        var link_dialog = new ImportLinkDialog (source);
        var list = yield link_dialog.ask (parent);
        if (list != null) {
            var review = new ImportReviewDialog (app, (!) list);
            yield review.run (parent);
        }
        _import_open = false;
    }

    /** Title and artist of a song, to change before it is saved. Returns null if the user cancels. */
    public async YouTubeInfo? ask_song_info (Gtk.Window? parent, string title, string artist) {
        var dialog = new Adw.MessageDialog (parent, _("Edit Song"),
            _("Change the title and the artist. They are saved in the file and shown in the library."));
        var title_entry = new Gtk.Entry ();
        title_entry.text = title;
        title_entry.activates_default = true;
        var artist_entry = new Gtk.Entry ();
        artist_entry.text = artist;
        artist_entry.activates_default = true;

        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        foreach (var row in new Object[] { new Gtk.Label (_("Title")), title_entry,
                                           new Gtk.Label (_("Artist / Composer")), artist_entry }) {
            if (row is Gtk.Label) {
                var label = (Gtk.Label) row;
                label.xalign = 0;
                label.margin_top = 6;
                label.add_css_class ("dim-label");
                label.add_css_class ("caption");
            }
            box.append ((Gtk.Widget) row);
        }
        dialog.set_extra_child (box);
        dialog.add_response ("cancel", _("_Cancel"));
        dialog.add_response ("accept", _("_Save"));
        dialog.set_response_appearance ("accept", Adw.ResponseAppearance.SUGGESTED);
        dialog.default_response = "accept";
        dialog.close_response = "cancel";

        YouTubeInfo? info = null;
        dialog.response.connect ((response) => {
            if (response == "accept") {
                info = new YouTubeInfo ();
                ((!) info).title = title_entry.text.strip ();
                ((!) info).artist = artist_entry.text.strip ();
            }
            ask_song_info.callback ();
        });
        dialog.present ();
        title_entry.grab_focus ();
        yield;
        return info;
    }

    /** Choose one audio file. Returns null if the user cancels. */
    private async File? show_open_audio_dialog (Gtk.Window? parent) {
        var filter = new Gtk.FileFilter ();
        filter.name = _("Audio Files");
        filter.add_mime_type ("audio/*");
#if GTK_4_10
        var filters = new ListStore (typeof (Gtk.FileFilter));
        filters.append (filter);
        var dialog = new Gtk.FileDialog ();
        dialog.filters = filters;
        dialog.set_default_filter (filter);
        dialog.modal = true;
        try {
            return yield dialog.open (parent, null);
        } catch (Error e) {
        }
        return null;
#else
        File? result = null;
        var chooser = new Gtk.FileChooserNative (null, parent, Gtk.FileChooserAction.OPEN, null, null);
        chooser.modal = true;
        chooser.add_filter (filter);
        chooser.response.connect ((id) => {
            if (id == Gtk.ResponseType.ACCEPT)
                result = chooser.get_file ();
            show_open_audio_dialog.callback ();
        });
        chooser.show ();
        yield;
        return result;
#endif
    }

    /** The base of the three dialogs: shows itself in the size that they need. */
    public abstract class ImportDialogBase : Dialog {
        protected void show_sized (Gtk.Window? parent, int width, int height) {
#if ADW_1_5
            content_width = width;
            content_height = height;
            ((Adw.Dialog) this).present (parent);
#else
            if (parent != null) {
                modal = true;
                transient_for = (!) parent;
            }
            set_titlebar (new Adw.Bin ());
            default_width = width;
            default_height = height;
            ((Gtk.Window) this).present ();
#endif
        }

        protected Gtk.HeaderBar create_header (string title) {
            var header = new Gtk.HeaderBar ();
            header.title_widget = new Gtk.Label (title);
            header.show_title_buttons = false;
            header.add_css_class ("flat");
            return header;
        }
    }

    /**
     * Asks for the link of a playlist. Stays open while the song list is read from the service,
     * so that a mistake can be corrected right away. `source` is what the user chose in the menu: it
     * decides the texts, but a link of another service that can be imported is taken as well.
     */
    public class ImportLinkDialog : ImportDialogBase {
        private ImportSource _source;
        private Gtk.Entry _entry = new Gtk.Entry ();
        private Gtk.Button _import_btn = new Gtk.Button.with_label (_("Import"));
        private Gtk.Spinner _spinner = new Gtk.Spinner ();
        private Gtk.Label _status = new Gtk.Label ("");
        private Cancellable? _cancel = null;
        private SourceFunc? _callback = null;
        private ImportList? _result = null;

        public ImportLinkDialog (ImportSource source) {
            _source = source;
            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            this.child = content;

            var header = create_header (_("Import from %s").printf (source.title ()));
            var cancel_btn = new Gtk.Button.with_label (_("Cancel"));
            cancel_btn.clicked.connect (() => close ());
            header.pack_start (cancel_btn);
            _import_btn.add_css_class ("suggested-action");
            _import_btn.clicked.connect (on_import);
            header.pack_end (_import_btn);
            content.append (header);

            var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            body.margin_start = body.margin_end = 18;
            body.margin_top = 12;
            body.margin_bottom = 18;

            var intro = new Gtk.Label (source == ImportSource.YOUTUBE
                ? _("Paste the link of a public or unlisted YouTube (or YouTube Music) playlist. Its videos become the songs. You can listen to each one, correct its title and artist, or choose another version, before anything is downloaded.")
                : _("Paste the link of a public Spotify playlist. For each song, a match is looked for in your library and on YouTube, and you can check the result before anything is downloaded."));
            intro.wrap = true;
            intro.xalign = 0;
            body.append (intro);

            _entry.placeholder_text = source == ImportSource.YOUTUBE
                ? "https://www.youtube.com/playlist?list=…" : "https://open.spotify.com/playlist/…";
            _entry.activates_default = false;
            _entry.activate.connect (on_import);
            _entry.changed.connect (() => _status.label = "");
            body.append (_entry);

            var status_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            status_box.append (_spinner);
            _status.wrap = true;
            _status.xalign = 0;
            _status.hexpand = true;
            status_box.append (_status);
            body.append (status_box);

            if (!youtube_available ()) {
                var warning = new Gtk.Label (source == ImportSource.YOUTUBE
                    ? _("yt-dlp is not installed. It is needed to read a YouTube playlist.")
                    : _("yt-dlp is not installed. Without it, songs can only be matched with files that you already have."));
                warning.wrap = true;
                warning.xalign = 0;
                warning.add_css_class ("warning");
                body.append (warning);
            }
            content.append (body);

            closed.connect (on_closed);
        }

        public async ImportList? ask (Gtk.Window? parent) {
            _callback = ask.callback;
            show_sized (parent, 520, -1);
            _entry.grab_focus ();
            fill_from_clipboard ();
            yield;
            return _result;
        }

        /** A link of a playlist that was just copied is filled in. */
        private void fill_from_clipboard () {
            var clipboard = Gdk.Display.get_default ()?.get_clipboard ();
            if (clipboard == null)
                return;
            var board = (!) clipboard;
            board.read_text_async.begin (null, (obj, res) => {
                try {
                    var text = board.read_text_async.end (res);
                    if (text != null && _entry.text.length == 0 && detect_import_source ((!) text) != null)
                        _entry.text = ((!) text).strip ();
                } catch (Error e) {
                }
            });
        }

        private void set_busy (bool busy) {
            _spinner.spinning = busy;
            _spinner.visible = busy;
            _entry.sensitive = !busy;
            _import_btn.sensitive = !busy;
        }

        private void show_error (string message) {
            _status.label = message;
            _status.add_css_class ("error");
        }

        private void on_import () {
            if (_cancel != null)
                return;
            _status.remove_css_class ("error");
            var text = _entry.text.strip ();
            var found = detect_import_source (text);
            if (found == null) {
                show_error (describe_bad_link (text, _source));
                return;
            }
            fetch.begin (text, (!) found, (obj, res) => fetch.end (res));
        }

        private async void fetch (string link, ImportSource found) {
            var cancel = new Cancellable ();
            _cancel = cancel;
            set_busy (true);
            _status.label = _("Reading the playlist from %s…").printf (found.title ());
            try {
                _result = yield fetch_import_list_async (link, cancel);
            } catch (Error e) {
                if (!cancel.is_cancelled ()) {
                    _cancel = null;
                    set_busy (false);
                    show_error (e.message);
                }
                return;
            }
            _cancel = null;
            close ();
        }

        private void on_closed () {
            _cancel?.cancel ();
            var callback = _callback;
            _callback = null;
            if (callback != null)
                Idle.add ((!) callback);
        }
    }

    /** The button that plays or stops a preview, with the icon that fits the state. */
    private void update_preview_button (Gtk.Button button, PreviewPlayer preview, string key) {
        var active = key.length > 0 && preview.current_key == key;
        if (active && preview.loading) {
            button.icon_name = "content-loading-symbolic";
            button.tooltip_text = _("Loading…");
        } else if (active) {
            button.icon_name = "media-playback-stop-symbolic";
            button.tooltip_text = _("Stop");
        } else {
            button.icon_name = "media-playback-start-symbolic";
            button.tooltip_text = _("Listen");
        }
        button.sensitive = key.length > 0;
    }

    private string preview_key_of (ImportEntry entry) {
        if (entry.kind == ImportSourceKind.YOUTUBE && entry.video != null)
            return PreviewPlayer.video_key ((!) entry.video);
        if (entry.kind == ImportSourceKind.LOCAL && entry.local_file != null)
            return ((!) entry.local_file).get_uri ();
        return "";
    }

    /** One song of the proposed playlist. */
    public class ImportRow : Gtk.Box {
        private ImportEntry _entry;
        private PreviewPlayer _preview;
        private Gtk.CheckButton _check = new Gtk.CheckButton ();
        private Gtk.Button _play_btn = new Gtk.Button ();
        private Gtk.Label _title = new Gtk.Label ("");
        private Gtk.Label _artist = new Gtk.Label ("");
        private Gtk.Label _source = new Gtk.Label ("");
        private Gtk.Spinner _spinner = new Gtk.Spinner ();
        private Gtk.Image _warning = new Gtk.Image.from_icon_name ("dialog-warning-symbolic");
        private Gtk.Button _edit_btn = new Gtk.Button.from_icon_name ("document-edit-symbolic");
        private Gtk.Button _change_btn = new Gtk.Button.from_icon_name ("system-search-symbolic");
        private bool _updating = false;

        public signal void edit_clicked (ImportEntry entry);
        public signal void change_clicked (ImportEntry entry);

        public ImportEntry entry {
            get {
                return _entry;
            }
        }

        public ImportRow (ImportEntry entry, PreviewPlayer preview) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 10);
            _entry = entry;
            _preview = preview;
            margin_start = margin_end = 10;
            margin_top = margin_bottom = 8;

            _check.valign = Gtk.Align.CENTER;
            _check.toggled.connect (on_check_toggled);
            append (_check);

            _play_btn.valign = Gtk.Align.CENTER;
            _play_btn.add_css_class ("circular");
            _play_btn.clicked.connect (on_play_clicked);
            append (_play_btn);

            _title.xalign = 0;
            _title.ellipsize = Pango.EllipsizeMode.END;
            _title.add_css_class ("heading");
            _artist.xalign = 0;
            _artist.ellipsize = Pango.EllipsizeMode.END;
            _source.xalign = 0;
            _source.ellipsize = Pango.EllipsizeMode.END;
            _source.add_css_class ("dim-label");
            _source.add_css_class ("caption");

            var source_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            _spinner.spinning = true;
            source_box.append (_spinner);
            source_box.append (_warning);
            source_box.append (_source);

            var texts = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            texts.hexpand = true;
            texts.valign = Gtk.Align.CENTER;
            texts.append (_title);
            texts.append (_artist);
            texts.append (source_box);
            append (texts);

            _edit_btn.valign = Gtk.Align.CENTER;
            _edit_btn.add_css_class ("flat");
            _edit_btn.clicked.connect (() => edit_clicked (_entry));
            append (_edit_btn);

            _change_btn.valign = Gtk.Align.CENTER;
            _change_btn.add_css_class ("flat");
            _change_btn.tooltip_text = _("Choose another video or file…");
            _change_btn.clicked.connect (() => change_clicked (_entry));
            append (_change_btn);

            _entry.changed.connect (refresh);
            _preview.state_changed.connect (refresh_play);
            refresh ();
        }

        private void on_check_toggled () {
            if (!_updating)
                _entry.include = _check.active;
            if (!_updating)
                _entry.changed ();
        }

        private void on_play_clicked () {
            if (_entry.kind == ImportSourceKind.YOUTUBE && _entry.video != null)
                _preview.toggle_video ((!) _entry.video);
            else if (_entry.kind == ImportSourceKind.LOCAL && _entry.local_file != null)
                _preview.toggle_file ((!) _entry.local_file);
        }

        private void refresh_play () {
            update_preview_button (_play_btn, _preview, preview_key_of (_entry));
        }

        private void refresh () {
            _updating = true;
            _title.label = _entry.title;
            _title.tooltip_text = _entry.title;
            _artist.label = _entry.artist.length > 0 ? _entry.artist : UNKNOWN_ARTIST;
            _artist.visible = true;

            _spinner.visible = _entry.kind == ImportSourceKind.SEARCHING;
            _warning.visible = _entry.kind == ImportSourceKind.NONE || _entry.uncertain;
            _check.sensitive = _entry.has_source;
            _check.active = _entry.include && _entry.has_source;
            _edit_btn.sensitive = _entry.kind == ImportSourceKind.YOUTUBE;
            _edit_btn.tooltip_text = _entry.kind == ImportSourceKind.LOCAL
                ? _("Local files keep their own title and artist") : _("Change title and artist");

            switch (_entry.kind) {
                case ImportSourceKind.SEARCHING:
                    _source.label = _("Searching…");
                    _source.tooltip_text = "";
                    break;
                case ImportSourceKind.YOUTUBE:
                    var video = (!) _entry.video;
                    _source.label = video.uploader.length > 0
                        ? "YouTube · %s · %s · %s".printf (video.title, video.uploader, format_time (video.duration))
                        : "YouTube · %s · %s".printf (video.title, format_time (video.duration));
                    _source.tooltip_text = _entry.uncertain
                        ? _("This might not be the right video. Listen to it, or choose another one.") : video.title;
                    _warning.tooltip_text = _source.tooltip_text;
                    break;
                case ImportSourceKind.LOCAL:
                    _source.label = _("On this computer · %s").printf (_entry.local_name);
                    _source.tooltip_text = _entry.local_name;
                    break;
                default:
                    _source.label = _entry.note.length > 0 ? _entry.note : _("Nothing found");
                    _source.tooltip_text = _entry.detail.length > 0 ? _entry.detail
                        : _("No source was found. Use the search button to choose a video or a file.");
                    _warning.tooltip_text = _source.tooltip_text;
                    break;
            }
            //  the download of this source failed: say why
            if (_entry.problem != null && _entry.result_file == null) {
                _warning.visible = true;
                _warning.tooltip_text = (!) _entry.problem;
                _source.label = "%s · %s".printf ((!) _entry.problem, _source.label);
                _source.tooltip_text = (!) _entry.problem;
            }
            refresh_play ();
            _updating = false;
        }
    }

    /** One result in the list of another source: a video or a file, with a button to listen and one to use it. */
    public class SourceRow : Gtk.Box {
        private PreviewPlayer _preview;
        private Gtk.Button _play_btn = new Gtk.Button ();
        private string _key;

        public signal void use_clicked ();

        public SourceRow (PreviewPlayer preview, string key, string title, string subtitle, bool current,
                          owned VoidFunc on_play) {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 10);
            _preview = preview;
            _key = key;
            margin_start = margin_end = 10;
            margin_top = margin_bottom = 8;

            _play_btn.valign = Gtk.Align.CENTER;
            _play_btn.add_css_class ("circular");
            _play_btn.clicked.connect (() => on_play ());
            append (_play_btn);

            var title_label = new Gtk.Label (title);
            title_label.xalign = 0;
            title_label.ellipsize = Pango.EllipsizeMode.END;
            title_label.tooltip_text = title;
            title_label.add_css_class ("heading");
            var sub_label = new Gtk.Label (subtitle);
            sub_label.xalign = 0;
            sub_label.ellipsize = Pango.EllipsizeMode.END;
            sub_label.add_css_class ("dim-label");
            sub_label.add_css_class ("caption");
            var texts = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            texts.hexpand = true;
            texts.valign = Gtk.Align.CENTER;
            texts.append (title_label);
            texts.append (sub_label);
            append (texts);

            var use_btn = new Gtk.Button.with_label (current ? _("Selected") : _("Use"));
            use_btn.valign = Gtk.Align.CENTER;
            use_btn.sensitive = !current;
            if (!current)
                use_btn.add_css_class ("suggested-action");
            use_btn.clicked.connect (() => use_clicked ());
            append (use_btn);

            _preview.state_changed.connect (refresh);
            refresh ();
        }

        private void refresh () {
            update_preview_button (_play_btn, _preview, _key);
        }
    }

    /**
     * Choose another source for a song: the songs of the library that look alike, the results of a YouTube search
     * (the search text can be changed), or any file of the computer.
     */
    public class ImportSourceDialog : ImportDialogBase {
        private Application _app;
        private ImportEntry _entry;
        private LocalIndex _index;
        private PreviewPlayer _preview;
        private Gtk.SearchEntry _search = new Gtk.SearchEntry ();
        private Gtk.ListBox _list = new Gtk.ListBox ();
        private Gtk.Stack _stack = new Gtk.Stack ();
        private Gtk.Label _message = new Gtk.Label ("");
        private Cancellable? _cancel = null;
        private SourceFunc? _callback = null;
        private bool _changed = false;

        public ImportSourceDialog (Application app, ImportEntry entry, LocalIndex index, PreviewPlayer preview) {
            _app = app;
            _entry = entry;
            _index = index;
            _preview = preview;

            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            this.child = content;

            var header = create_header (_("Choose Another Source"));
            var close_btn = new Gtk.Button.with_label (_("Cancel"));
            close_btn.clicked.connect (() => close ());
            header.pack_start (close_btn);
            var file_btn = new Gtk.Button.with_label (_("Choose File…"));
            file_btn.tooltip_text = _("Use a file of this computer");
            file_btn.clicked.connect (() => choose_file.begin ((obj, res) => choose_file.end (res)));
            header.pack_end (file_btn);
            content.append (header);

            var wanted = new Gtk.Label (_("For: %s").printf (entry.artist.length > 0
                ? "%s – %s".printf (entry.artist, entry.title) : entry.title));
            wanted.xalign = 0;
            wanted.margin_start = wanted.margin_end = 14;
            wanted.ellipsize = Pango.EllipsizeMode.END;
            wanted.add_css_class ("dim-label");
            content.append (wanted);

            _search.hexpand = true;
            _search.text = entry.search_query;
            _search.margin_start = _search.margin_end = 12;
            _search.margin_top = _search.margin_bottom = 8;
            _search.activate.connect (do_search);
            content.append (_search);

            _list.selection_mode = Gtk.SelectionMode.NONE;
            _list.add_css_class ("boxed-list");
            _list.margin_start = _list.margin_end = 12;
            _list.margin_bottom = 12;
            var scroller = new Gtk.ScrolledWindow ();
            scroller.child = _list;
            scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;

            var spinner = new Gtk.Spinner ();
            spinner.spinning = true;
            spinner.halign = spinner.valign = Gtk.Align.CENTER;
            spinner.set_size_request (32, 32);
            _message.wrap = true;
            _message.margin_start = _message.margin_end = 24;
            _stack.add_named (scroller, "results");
            _stack.add_named (spinner, "loading");
            _stack.add_named (_message, "message");
            _stack.vexpand = true;
            content.append (_stack);

            closed.connect (on_closed);
        }

        /** Shows the dialog. Returns true if a source was chosen. */
        public async bool choose (Gtk.Window? parent) {
            _callback = choose.callback;
            show_sized (parent, 620, 640);
            do_search ();
            yield;
            return _changed;
        }

        private void on_closed () {
            _cancel?.cancel ();
            var callback = _callback;
            _callback = null;
            if (callback != null)
                Idle.add ((!) callback);
        }

        private void clear_list () {
            Gtk.Widget? row = null;
            while ((row = _list.get_row_at_index (0)) != null)
                _list.remove ((!) row);
        }

        private void do_search () {
            search.begin (_search.text.strip (), (obj, res) => search.end (res));
        }

        private async void search (string query) {
            _cancel?.cancel ();
            var cancel = new Cancellable ();
            _cancel = cancel;
            clear_list ();
            if (query.length == 0)
                return;
            _stack.visible_child_name = "loading";

            //  the library: with what the service says as long as the search text was not changed
            var automatic = query == _entry.search_query;
            var local = _index.find (automatic ? _entry.title : query, automatic ? _entry.artist : "", 25, 8);
            foreach (var match in local) {
                var music = match.music;
                var file = File.new_for_uri (music.uri);
                var current = _entry.kind == ImportSourceKind.LOCAL && _entry.local_file != null
                    && ((!) _entry.local_file).get_uri () == music.uri;
                var subtitle = music.artist.length > 0 && music.artist != UNKNOWN_ARTIST
                    ? _("On this computer · %s").printf (music.artist) : _("On this computer");
                var row = new SourceRow (_preview, music.uri, music.title, subtitle, current, () => _preview.toggle_file (file));
                var score = match.score;
                row.use_clicked.connect (() => {
                    _entry.set_local (file, get_file_display_name (file), score);
                    _changed = true;
                    close ();
                });
                _list.append (row);
            }

            string? failure = null;
            if (youtube_available ()) {
                try {
                    var videos = yield youtube_search_async (query, cancel, 15);
                    foreach (var video in videos)
                        add_video_row (video);
                } catch (Error e) {
                    failure = e.message;
                }
            } else {
                failure = _("yt-dlp is not installed");
            }
            if (cancel.is_cancelled ())
                return;
            _cancel = null;

            if (_list.get_row_at_index (0) != null) {
                _stack.visible_child_name = "results";
            } else {
                _message.label = failure != null
                    ? _("The search failed: %s").printf ((!) failure) : _("Nothing was found for “%s”.").printf (query);
                _stack.visible_child_name = "message";
            }
        }

        private void add_video_row (YouTubeVideo video) {
            var current = _entry.kind == ImportSourceKind.YOUTUBE && _entry.video != null && ((!) _entry.video).id == video.id;
            var subtitle = "YouTube · %s · %s".printf (video.uploader.length > 0 ? video.uploader : "?", format_time (video.duration));
            if (video.views >= 0)
                subtitle += " · " + format_view_count (video.views);
            var row = new SourceRow (_preview, PreviewPlayer.video_key (video), video.title, subtitle, current,
                                     () => _preview.toggle_video (video));
            row.use_clicked.connect (() => {
                var score = score_video (_entry.title, _entry.artist, _entry.original_seconds,
                                         video.title, video.uploader, video.duration);
                _entry.set_youtube (video, score);
                _changed = true;
                close ();
            });
            _list.append (row);
        }

        private async void choose_file () {
            var file = yield show_open_audio_dialog ((Gtk.Window?) Window.get_default ());
            if (file == null)
                return;
            _entry.set_local ((!) file, get_file_display_name ((!) file), 100);
            _changed = true;
            close ();
        }
    }

    /**
     * The proposed playlist. The songs are matched in the background, the rows fill in while that goes on.
     * "Create Playlist" downloads what is needed and saves the playlist.
     */
    public class ImportReviewDialog : ImportDialogBase {
        private Application _app;
        private ImportList _list;
        private GenericArray<ImportEntry> _entries = new GenericArray<ImportEntry> ();
        private PreviewPlayer _preview;
        private LocalIndex? _index = null;
        private Cancellable _match_cancel = new Cancellable ();
        private Cancellable? _run_cancel = null;
        private bool _matching = true;
        private bool _closed = false;
        private int _match_done = 0;

        private Gtk.Stack _stack = new Gtk.Stack ();
        private Gtk.Entry _name_entry = new Gtk.Entry ();
        private Gtk.Button _create_btn = new Gtk.Button.with_label (_("Create Playlist"));
        private Gtk.Button _cancel_btn = new Gtk.Button.with_label (_("Cancel"));
        private Gtk.Label _summary = new Gtk.Label ("");
        private Gtk.Spinner _spinner = new Gtk.Spinner ();
        private Gtk.ProgressBar _match_bar = new Gtk.ProgressBar ();
        private Gtk.ListBox _rows = new Gtk.ListBox ();

        private Gtk.Label _run_title = new Gtk.Label ("");
        private Gtk.ProgressBar _run_bar = new Gtk.ProgressBar ();
        private Gtk.Label _run_current = new Gtk.Label ("");
        private Gtk.Label _run_problems = new Gtk.Label ("");
        private Gtk.Button _run_close = new Gtk.Button.with_label (_("Close"));

        private SourceFunc? _callback = null;

        //  after a run with failed downloads, only those songs are shown to be tried again
        private bool _retrying = false;
        private GenericArray<ImportEntry> _failed = new GenericArray<ImportEntry> ();
        private GenericArray<ImportEntry> _chosen = new GenericArray<ImportEntry> ();
        private GenericArray<string> _notes = new GenericArray<string> ();
        private string? _playlist_uri = null;

        public ImportReviewDialog (Application app, ImportList list) {
            _app = app;
            _list = list;
            _preview = new PreviewPlayer (app);
            _preview.failed.connect ((message) => Window.get_default ()?.show_toast (_("Can't play: %s").printf (message)));

            foreach (var track in list.tracks)
                _entries.add (new ImportEntry (track));

            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            this.child = content;

            var header = create_header (_("Import from %s").printf (list.source.title ()));
            _cancel_btn.clicked.connect (() => close ());
            header.pack_start (_cancel_btn);
            _create_btn.add_css_class ("suggested-action");
            _create_btn.sensitive = false;
            _create_btn.clicked.connect (() => create_playlist.begin ((obj, res) => create_playlist.end (res)));
            header.pack_end (_create_btn);
            content.append (header);

            _stack.add_named (build_review_page (), "review");
            _stack.add_named (build_progress_page (), "progress");
            _stack.vexpand = true;
            content.append (_stack);

            closed.connect (on_closed);
            update_summary ();
        }

        private Gtk.Widget build_review_page () {
            var page = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);

            var name_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            name_box.margin_start = name_box.margin_end = 14;
            name_box.margin_top = 4;
            name_box.margin_bottom = 8;
            var name_label = new Gtk.Label (_("Playlist name"));
            name_label.add_css_class ("dim-label");
            name_box.append (name_label);
            _name_entry.hexpand = true;
            _name_entry.text = _list.name.length > 0 ? _list.name : _list.source.default_name ();
            _name_entry.changed.connect (update_summary);
            name_box.append (_name_entry);
            page.append (name_box);

            if (_list.maybe_truncated) {
                var note = new Gtk.Label (_list.truncation_note);
                note.wrap = true;
                note.xalign = 0;
                note.margin_start = note.margin_end = 14;
                note.margin_bottom = 8;
                note.add_css_class ("warning");
                page.append (note);
            }

            var status = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            status.margin_start = status.margin_end = 14;
            status.margin_bottom = 6;
            _spinner.spinning = true;
            status.append (_spinner);
            _summary.xalign = 0;
            _summary.hexpand = true;
            _summary.add_css_class ("dim-label");
            status.append (_summary);
            page.append (status);

            _match_bar.margin_start = _match_bar.margin_end = 14;
            _match_bar.margin_bottom = 6;
            page.append (_match_bar);

            _rows.selection_mode = Gtk.SelectionMode.NONE;
            _rows.add_css_class ("boxed-list");
            _rows.margin_start = _rows.margin_end = 12;
            _rows.margin_bottom = 12;
            foreach (var entry in _entries) {
                var row = new ImportRow (entry, _preview);
                row.edit_clicked.connect (on_edit_clicked);
                row.change_clicked.connect (on_change_clicked);
                entry.changed.connect (update_summary);
                _rows.append (row);
            }
            var scroller = new Gtk.ScrolledWindow ();
            scroller.child = _rows;
            scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroller.vexpand = true;
            page.append (scroller);
            return page;
        }

        private Gtk.Widget build_progress_page () {
            var page = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            page.valign = Gtk.Align.CENTER;
            page.margin_start = page.margin_end = 24;
            page.margin_top = page.margin_bottom = 24;

            _run_title.add_css_class ("title-3");
            _run_title.wrap = true;
            page.append (_run_title);
            page.append (_run_bar);
            _run_current.ellipsize = Pango.EllipsizeMode.END;
            _run_current.add_css_class ("dim-label");
            page.append (_run_current);

            _run_problems.wrap = true;
            _run_problems.selectable = true;
            _run_problems.xalign = 0;
            _run_problems.visible = false;
            var scroller = new Gtk.ScrolledWindow ();
            scroller.child = _run_problems;
            scroller.max_content_height = 220;
            scroller.propagate_natural_height = true;
            scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            page.append (scroller);

            _run_close.halign = Gtk.Align.CENTER;
            _run_close.visible = false;
            _run_close.clicked.connect (() => close ());
            page.append (_run_close);
            return page;
        }

        public async void run (Gtk.Window? parent) {
            _callback = run.callback;
            show_sized (parent, 780, 720);
            start_matching.begin ((obj, res) => start_matching.end (res));
            yield;
        }

        private void on_closed () {
            _closed = true;
            _match_cancel.cancel ();
            _run_cancel?.cancel ();
            _preview.release ();
            var callback = _callback;
            _callback = null;
            if (callback != null)
                Idle.add ((!) callback);
        }

        private async void start_matching () {
            var index = yield build_local_index_async (_app.loader.library);
            if (_closed)
                return;
            _index = index;
            var matcher = new ImportMatcher (index);
            matcher.progress.connect ((done, total) => {
                _match_done = done;
                update_summary ();
            });
            yield matcher.run_async (_entries, _match_cancel);
            if (_closed)
                return;
            _matching = false;
            update_summary ();
        }

        private void update_summary () {
            if (_closed)
                return;
            if (_retrying) {
                var retry = 0;
                foreach (var entry in _failed) {
                    if (entry.include && entry.has_source)
                        retry++;
                }
                _spinner.visible = false;
                _match_bar.visible = false;
                _summary.label = ngettext ("%d song failed. Try again, or choose another source.",
                                           "%d songs failed. Try again, or choose another source for them.",
                                           _failed.length).printf (_failed.length);
                _create_btn.sensitive = retry > 0 && _name_entry.text.strip ().length > 0;
                return;
            }
            var selected = 0, missing = 0, uncertain = 0;
            foreach (var entry in _entries) {
                if (entry.include && entry.has_source)
                    selected++;
                if (entry.kind == ImportSourceKind.NONE)
                    missing++;
                if (entry.uncertain && entry.include)
                    uncertain++;
            }
            _spinner.visible = _matching;
            _match_bar.visible = _matching;
            if (_matching) {
                _summary.label = _("Looking for the songs… %d of %d").printf (_match_done, _entries.length);
                _match_bar.fraction = _entries.length > 0 ? (double) _match_done / _entries.length : 0;
            } else {
                var text = ngettext ("%d song will be added", "%d songs will be added", selected).printf (selected);
                if (uncertain > 0)
                    text += " · " + ngettext ("%d to check (marked with a warning)", "%d to check (marked with a warning)", uncertain).printf (uncertain);
                if (missing > 0)
                    text += " · " + ngettext ("%d not found", "%d not found", missing).printf (missing);
                _summary.label = text;
            }
            _create_btn.sensitive = !_matching && selected > 0 && _name_entry.text.strip ().length > 0;
        }

        private void on_edit_clicked (ImportEntry entry) {
            edit_entry.begin (entry, (obj, res) => edit_entry.end (res));
        }

        private async void edit_entry (ImportEntry entry) {
            var info = yield ask_song_info ((Gtk.Window?) Window.get_default (), entry.title, entry.artist);
            if (info != null)
                entry.set_title_and_artist (((!) info).title, ((!) info).artist);
        }

        private void on_change_clicked (ImportEntry entry) {
            if (_index == null) {
                Window.get_default ()?.show_toast (_("Please wait a moment, the library is being read"));
                return;
            }
            change_source.begin (entry, (obj, res) => change_source.end (res));
        }

        private async void change_source (ImportEntry entry) {
            var dialog = new ImportSourceDialog (_app, entry, (!) _index, _preview);
            yield dialog.choose ((Gtk.Window?) Window.get_default ());
        }

        private void on_run_progress (int done, int total, string current) {
            if (_closed)
                return;
            _run_bar.fraction = total > 0 ? (double) done / total : 0;
            _run_title.label = _("Getting the songs… %d of %d").printf (done, total);
            _run_current.label = current;
        }

        private async void create_playlist () {
            //  all songs of the playlist in their order: those that are ready, and those to (try to) get
            var chosen = new GenericArray<ImportEntry> ();
            var waiting = 0;
            foreach (var entry in _retrying ? _chosen : _entries) {
                var wanted = entry.include && entry.has_source;
                if (entry.result_file != null || wanted)
                    chosen.add (entry);
                if (entry.result_file == null && wanted)
                    waiting++;
            }
            var name = _name_entry.text.strip ();
            if (waiting == 0 || name.length == 0)
                return;
            if (!_retrying)
                _chosen = chosen;

            _preview.stop ();
            _match_cancel.cancel ();
            _create_btn.visible = false;
            _cancel_btn.label = _("Cancel");
            _stack.visible_child_name = "progress";
            var cancel = new Cancellable ();
            _run_cancel = cancel;
            var runner = new ImportRunner (_app);
            runner.progress.connect (on_run_progress);
            var result = yield runner.run_async (name, chosen, cancel, _playlist_uri);
            _run_cancel = null;

            var window = Window.get_default ();
            if (result.cancelled) {
                window?.show_toast (_("Import cancelled. Songs that were downloaded stay in the YouTube folder."));
                return;
            }
            if (result.playlist != null) {
                var playlist = (!) result.playlist;
                _playlist_uri = playlist.list_uri;
                var format = _retrying
                    ? ngettext ("Saved “%s” with %d song", "Saved “%s” with %d songs", result.added)
                    : ngettext ("Created “%s” with %d song", "Created “%s” with %d songs", result.added);
                window?.show_toast (format.printf (playlist.title, result.added), build_library_uri (null, playlist));
            }
            if (_closed)
                return;
            foreach (var problem in result.problems)
                _notes.add (problem);
            if (result.failed.length > 0) {
                show_failed (result.failed);
                return;
            }
            if (_notes.length == 0) {
                close ();
                return;
            }

            //  something went wrong: stay and say what
            _run_title.label = result.playlist != null
                ? ngettext ("Created the playlist with %d song", "Created the playlist with %d songs", result.added).printf (result.added)
                : _("The playlist was not created");
            _run_bar.visible = false;
            _run_current.visible = false;
            var sb = new StringBuilder ();
            sb.append (_("Some songs need a look:"));
            foreach (var problem in _notes)
                sb.append ("\n• ").append (problem);
            _run_problems.label = sb.str;
            _run_problems.visible = true;
            _run_problems.select_region (0, 0);
            _run_close.visible = true;
            _run_close.grab_focus ();
            _cancel_btn.visible = false;
        }

        /** Back to the list, with only the songs that failed. */
        private void show_failed (GenericArray<ImportEntry> failed) {
            _retrying = true;
            _failed = failed;
            for (var i = 0; _rows.get_row_at_index (i) != null; i++) {
                var list_row = (!) _rows.get_row_at_index (i);
                var row = (ImportRow) list_row.child;
                list_row.visible = failed.find (row.entry);
                if (list_row.visible)
                    row.entry.changed (); // shows the error
            }
            //  the playlist is saved: its name stays
            _name_entry.sensitive = _playlist_uri == null;
            _cancel_btn.label = _playlist_uri != null ? _("Close") : _("Cancel");
            _create_btn.label = _("Try Again");
            _create_btn.visible = true;
            _stack.visible_child_name = "review";
            update_summary ();
        }
    }
}
