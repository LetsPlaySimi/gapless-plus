namespace G4 {

    /** "1.2M views", "523K views", "1,234 views" ... */
    public string format_view_count (int64 views) {
        if (views < 0)
            return "";
        string number;
        if (views >= 1000000000) {
            number = compact_number (views / 1e9, "B");
        } else if (views >= 1000000) {
            number = compact_number (views / 1e6, "M");
        } else if (views >= 10000) {
            number = "%dK".printf ((int) (views / 1000));
        } else {
            number = views.to_string ();
        }
        return ngettext ("%s view", "%s views", (ulong) (views > 1000 ? 1000 : views)).printf (number);
    }

    private string compact_number (double value, string suffix) {
        //  one decimal below 10 ("1.2M"), none above ("12M")
        return value < 10 ? "%.1f%s".printf (value, suffix) : "%d%s".printf ((int) value, suffix);
    }

    /**
     * One search result: the title, the uploader, the number of views and the length.
     * Clicking anywhere on it (or its play button) plays it. The menu button has Download and Add to Playlist,
     * also with the title and artist corrected first.
     */
    public class DiscoverCard : Gtk.Box {
        private Gtk.Label _title = new Gtk.Label ("");
        private Gtk.Label _uploader = new Gtk.Label ("");
        private Gtk.Label _views = new Gtk.Label ("");
        private Gtk.Label _duration = new Gtk.Label ("");
        private YouTubeVideo? _video = null;

        public signal void play (YouTubeVideo video);
        public signal void download (YouTubeVideo video, bool correct_info);
        public signal void add_to_playlist (YouTubeVideo video, bool correct_info);

        public DiscoverCard () {
            Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 12);
            add_css_class ("card");
            margin_start = margin_end = 12;
            margin_top = margin_bottom = 4;

            var play_btn = new Gtk.Button.from_icon_name ("media-playback-start-symbolic");
            play_btn.tooltip_text = _("Play");
            play_btn.valign = Gtk.Align.CENTER;
            play_btn.margin_start = 8;
            play_btn.add_css_class ("circular");
            play_btn.clicked.connect (() => {
                if (_video != null)
                    play ((!) _video);
            });
            append (play_btn);

            _title.xalign = 0;
            _title.ellipsize = Pango.EllipsizeMode.END;
            _title.add_css_class ("heading");
            _uploader.xalign = 0;
            _uploader.ellipsize = Pango.EllipsizeMode.END;
            _uploader.add_css_class ("dim-label");
            var texts = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            texts.hexpand = true;
            texts.valign = Gtk.Align.CENTER;
            texts.margin_top = texts.margin_bottom = 10;
            texts.append (_title);
            texts.append (_uploader);
            append (texts);

            _views.xalign = 1;
            _duration.xalign = 1;
            _views.add_css_class ("dim-label");
            _views.add_css_class ("numeric");
            _duration.add_css_class ("numeric");
            var numbers = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            numbers.valign = Gtk.Align.CENTER;
            numbers.halign = Gtk.Align.END;
            numbers.append (_views);
            numbers.append (_duration);
            append (numbers);

            var menu = new Menu ();
            menu.append (_("Download"), "card.download");
            menu.append (_("Add to Playlist…"), "card.add-to-playlist");
            var correct_menu = new Menu ();
            correct_menu.append (_("Correct Info and Download…"), "card.correct-download");
            correct_menu.append (_("Correct Info and Add to Playlist…"), "card.correct-add-to-playlist");
            menu.append_section (null, correct_menu);
            var more_btn = new Gtk.MenuButton ();
            more_btn.icon_name = "view-more-symbolic";
            more_btn.tooltip_text = _("More");
            more_btn.menu_model = menu;
            more_btn.valign = Gtk.Align.CENTER;
            more_btn.margin_end = 8;
            more_btn.add_css_class ("flat");
            more_btn.add_css_class ("circular");
            append (more_btn);

            var actions = new SimpleActionGroup ();
            add_card_action (actions, "download", (video) => download (video, false));
            add_card_action (actions, "add-to-playlist", (video) => add_to_playlist (video, false));
            add_card_action (actions, "correct-download", (video) => download (video, true));
            add_card_action (actions, "correct-add-to-playlist", (video) => add_to_playlist (video, true));
            insert_action_group ("card", actions);
        }

        private delegate void VideoFunc (YouTubeVideo video);

        private void add_card_action (SimpleActionGroup actions, string name, owned VideoFunc func) {
            var action = new SimpleAction (name, null);
            action.activate.connect (() => {
                if (_video != null)
                    func ((!) _video);
            });
            actions.add_action (action);
        }

        public YouTubeVideo? video {
            get {
                return _video;
            }
            set {
                _video = value;
                if (value != null) {
                    var v = (!) value;
                    _title.label = v.title;
                    _title.tooltip_text = v.title;
                    _uploader.label = v.uploader;
                    _views.label = format_view_count (v.views);
                    _duration.label = format_time (v.duration);
                }
            }
        }
    }

    /**
     * The "Discover" page: a search bar that slides open, and below it the YouTube results.
     */
    public class DiscoverPanel : Gtk.Box {
        private Application _app;
        private Gtk.Revealer _search_revealer = new Gtk.Revealer ();
        private Gtk.SearchEntry _entry = new Gtk.SearchEntry ();
        private Gtk.Revealer _loading_revealer = new Gtk.Revealer ();
        private Gtk.Stack _stack = new Gtk.Stack ();
        private Adw.StatusPage _status = new Adw.StatusPage ();
        private Gtk.ScrolledWindow _scroller = new Gtk.ScrolledWindow ();
        private ListStore _store = new ListStore (typeof (YouTubeVideo));
        private Cancellable? _search_cancel = null;
        private string _last_query = "";

        public DiscoverPanel (Application app) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            _app = app;
            hexpand = true;
            vexpand = true;

            _entry.hexpand = true;
#if GTK_4_10
            _entry.placeholder_text = _("Search YouTube");
#endif
            _entry.activate.connect (on_entry_activate);
            _entry.stop_search.connect (() => _entry.text = "");
            var search_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            search_box.margin_start = search_box.margin_end = 12;
            search_box.margin_top = search_box.margin_bottom = 6;
            search_box.append (_entry);
            _search_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_DOWN;
            _search_revealer.child = search_box;
            append (_search_revealer);

            //  shown while the stream of the song that was clicked is looked up
            var loading_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            loading_box.halign = Gtk.Align.CENTER;
            loading_box.margin_bottom = 6;
            var spinner = new Gtk.Spinner ();
            spinner.spinning = true;
            loading_box.append (spinner);
            loading_box.append (new Gtk.Label (_("Loading audio…")));
            _loading_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_DOWN;
            _loading_revealer.child = loading_box;
            append (_loading_revealer);
            app.stream_loading_changed.connect ((loading) => _loading_revealer.reveal_child = loading);

            var factory = new Gtk.SignalListItemFactory ();
            factory.setup.connect ((obj) => {
                var item = (Gtk.ListItem) obj;
                var card = new DiscoverCard ();
                card.play.connect (play_video);
                card.download.connect (download_video);
                card.add_to_playlist.connect (add_video_to_playlist);
                item.child = card;
            });
            factory.bind.connect ((obj) => {
                var item = (Gtk.ListItem) obj;
                ((DiscoverCard) item.child).video = item.item as YouTubeVideo;
            });
            var list = new Gtk.ListView (new Gtk.NoSelection (_store), factory);
            list.single_click_activate = true;
            list.activate.connect ((position) => {
                var video = _store.get_item (position) as YouTubeVideo;
                if (video != null)
                    play_video ((!) video);
            });
            _scroller.child = list;
            _scroller.hscrollbar_policy = Gtk.PolicyType.NEVER;
            _scroller.vexpand = true;

            var spinner_big = new Gtk.Spinner ();
            spinner_big.spinning = true;
            spinner_big.halign = spinner_big.valign = Gtk.Align.CENTER;
            spinner_big.set_size_request (32, 32);

            _status.vexpand = true;
            _stack.add_named (_status, "status");
            _stack.add_named (spinner_big, "loading");
            _stack.add_named (_scroller, "results");
            _stack.vexpand = true;
            show_hint ();

            var clamp = new Adw.Clamp ();
            clamp.maximum_size = 900;
            clamp.tightening_threshold = 700;
            clamp.vexpand = true;
            clamp.child = _stack;
            append (clamp);
        }

        /** The page was opened: slide the search bar open and put the cursor in it. */
        public void show_search () {
            _search_revealer.reveal_child = true;
            if (_store.get_n_items () == 0 && _search_cancel == null)
                show_hint ();
            run_idle_once (() => _entry.grab_focus ());
        }

        private void show_message (string icon, string title, string description) {
            _status.icon_name = icon;
            _status.title = title;
            _status.description = description;
            _stack.visible_child_name = "status";
        }

        private void show_hint () {
            if (youtube_available ()) {
                show_message ("discover-symbolic", _("Discover"),
                              _("Search YouTube and play what you find. Press Enter to search."));
            } else {
                show_message ("dialog-warning-symbolic", _("yt-dlp is not installed"),
                              _("Discover needs yt-dlp to search and play YouTube. Install it and try again."));
            }
        }

        private void on_entry_activate () {
            var query = _entry.text.strip ();
            if (query.length > 0)
                search.begin (query, (obj, res) => search.end (res));
        }

        private async void search (string query) {
            _search_cancel?.cancel ();
            var cancel = new Cancellable ();
            _search_cancel = cancel;
            _last_query = query;
            _stack.visible_child_name = "loading";

            GenericArray<YouTubeVideo>? videos = null;
            string? failure = null;
            var missing = false;
            try {
                videos = yield youtube_search_async (query, cancel);
            } catch (Error e) {
                failure = e.message;
                missing = e is YouTubeError.NOT_INSTALLED;
            }
            if (cancel.is_cancelled ())
                return; // a newer search took over

            _search_cancel = null;
            if (videos != null) {
                var found = (!) videos;
                _store.splice (0, _store.get_n_items (), (Object[]) found.data);
                if (found.length > 0) {
                    _scroller.vadjustment.value = 0;
                    _stack.visible_child_name = "results";
                } else {
                    show_message ("system-search-symbolic", _("No results"),
                                  _("Nothing was found for “%s”.").printf (_last_query));
                }
            } else if (missing) {
                show_hint ();
            } else {
                _store.remove_all ();
                show_message ("dialog-error-symbolic", _("Search failed"), failure ?? "");
            }
        }

        private void play_video (YouTubeVideo video) {
            _app.play_youtube (video);
        }

        private void download_video (YouTubeVideo video, bool correct_info) {
            download_async.begin (video, correct_info, (obj, res) => download_async.end (res));
        }

        private async void download_async (YouTubeVideo video, bool correct_info) {
            YouTubeInfo? info = null;
            if (correct_info) {
                info = yield ask_info (video, _("_Download"));
                if (info == null)
                    return;
            }
            yield _app.download_youtube_async (video, info);
        }

        private void add_video_to_playlist (YouTubeVideo video, bool correct_info) {
            add_to_playlist_async.begin (video, correct_info, (obj, res) => add_to_playlist_async.end (res));
        }

        private async void add_to_playlist_async (YouTubeVideo video, bool correct_info) {
            YouTubeInfo? info = null;
            if (correct_info) {
                info = yield ask_info (video, _("_Continue"));
                if (info == null)
                    return;
            }
            yield _app.add_youtube_to_playlist_async (video, info);
        }

        /**
         * Ask for the title and the artist/composer of a video, filled with what YouTube says.
         * Returns null if the user cancels.
         */
        private async YouTubeInfo? ask_info (YouTubeVideo video, string accept_label) {
            var dialog = new Adw.MessageDialog ((Gtk.Window?) get_root (), _("Correct Info"),
                _("Change the title and the artist before the song is saved."));
            var title_entry = new Gtk.Entry ();
            title_entry.text = video.title;
            title_entry.activates_default = true;
            var artist_entry = new Gtk.Entry ();
            artist_entry.text = video.uploader;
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
            dialog.add_response ("accept", accept_label);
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
                ask_info.callback ();
            });
            dialog.present ();
            title_entry.grab_focus ();
            yield;
            return info;
        }
    }
}
