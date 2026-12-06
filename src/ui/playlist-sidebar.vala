namespace G4 {

    /**
     * Left-hand playlist bar, similar to Spotify's "Your Library":
     *  - a search icon that expands into a search bar
     *  - a button to hide the bar (the main header gets a button to show it again)
     *  - a button to create a new playlist
     *  - a "Downloaded" filter that only shows playlists whose songs are all local files
     */
    public class PlaylistSidebar : Gtk.Box {
        public const int WIDTH = 280;

        private Gtk.ToggleButton _search_btn = new Gtk.ToggleButton ();
        private Gtk.Revealer _search_revealer = new Gtk.Revealer ();
        private Gtk.SearchEntry _search_entry = new Gtk.SearchEntry ();
        private Gtk.Label _title = new Gtk.Label (_("Playlists"));
        private Gtk.ToggleButton _downloaded_btn = new Gtk.ToggleButton.with_label (_("Downloaded"));
        private Gtk.Stack _stack = new Gtk.Stack ();
        private Gtk.Label _empty_label = new Gtk.Label ("");

        private Application _app;
        private ListStore _store = new ListStore (typeof (Playlist));
        private Gtk.CustomFilter _filter;
        private Gtk.FilterListModel _filter_model;
        private Gtk.ListView _list_view;

        public signal void playlist_activated (Playlist playlist);

        public PlaylistSidebar (Application app, Window win) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            _app = app;
            width_request = WIDTH;
            hexpand = false;
            add_css_class ("playlist-sidebar");

            append (create_header ());
            append (create_filter_row ());

            _filter = new Gtk.CustomFilter (on_filter_match);
            _filter_model = new Gtk.FilterListModel (_store, _filter);
            _filter_model.items_changed.connect (update_empty_state);

            var factory = new Gtk.SignalListItemFactory ();
            factory.setup.connect (on_item_setup);
            factory.bind.connect (on_item_bind);

            _list_view = new Gtk.ListView (new Gtk.NoSelection (_filter_model), factory);
            _list_view.single_click_activate = true;
            _list_view.add_css_class ("navigation-sidebar");
            _list_view.activate.connect (on_list_activate);

            var scroll = new Gtk.ScrolledWindow ();
            scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scroll.child = _list_view;
            scroll.vexpand = true;

            _empty_label.wrap = true;
            _empty_label.justify = Gtk.Justification.CENTER;
            _empty_label.margin_start = _empty_label.margin_end = 16;
            _empty_label.add_css_class ("dim-label");

            _stack.add_named (scroll, "list");
            _stack.add_named (_empty_label, "empty");
            _stack.vexpand = true;
            append (_stack);

            app.music_library_changed.connect ((external) => reload_playlists ());
            app.playlist_added.connect ((playlist) => reload_playlists ());
            reload_playlists ();
        }

        /** Re-read the playlists from the music library. */
        public void reload_playlists () {
            _app.loader.library.overwrite_playlists_to (_store);
            refilter ();
            update_empty_state ();
        }

        public void focus_search () {
            _search_btn.active = true;
        }

        private Gtk.Widget create_header () {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2);
            box.margin_top = 6;
            box.margin_bottom = 2;
            box.margin_start = 8;
            box.margin_end = 8;

            //  search icon that expands into a search bar
            _search_btn.icon_name = "edit-find-symbolic";
            _search_btn.tooltip_text = _("Search playlists");
            _search_btn.add_css_class ("flat");
            _search_btn.toggled.connect (on_search_toggled);
            box.append (_search_btn);

            _search_entry.hexpand = true;
            _search_entry.placeholder_text = _("Search in playlists");
            _search_entry.search_changed.connect (refilter);
            _search_entry.stop_search.connect (() => _search_btn.active = false);
            _search_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_RIGHT;
            _search_revealer.transition_duration = 200;
            _search_revealer.hexpand = true;
            _search_revealer.child = _search_entry;
            _search_revealer.reveal_child = false;
            box.append (_search_revealer);

            _title.hexpand = true;
            _title.halign = Gtk.Align.START;
            _title.margin_start = 6;
            _title.ellipsize = Pango.EllipsizeMode.END;
            _title.add_css_class ("heading");
            box.append (_title);

            var new_btn = new Gtk.Button.from_icon_name ("list-add-symbolic");
            new_btn.tooltip_text = _("New Playlist");
            new_btn.add_css_class ("flat");
            new_btn.clicked.connect (show_new_playlist_dialog);
            box.append (new_btn);

            var hide_btn = new Gtk.Button.from_icon_name ("sidebar-show-symbolic");
            hide_btn.tooltip_text = _("Hide Playlists");
            hide_btn.add_css_class ("flat");
            hide_btn.action_name = ACTION_WIN + ACTION_TOGGLE_PLAYLISTS;
            box.append (hide_btn);
            return box;
        }

        private Gtk.Widget create_filter_row () {
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            box.margin_start = 12;
            box.margin_end = 12;
            box.margin_top = 4;
            box.margin_bottom = 6;

            _downloaded_btn.tooltip_text = _("Only show downloaded playlists");
            _downloaded_btn.add_css_class ("pill");
            _downloaded_btn.toggled.connect (() => {
                refilter ();
                update_empty_state ();
            });
            box.append (_downloaded_btn);
            return box;
        }

        private void on_search_toggled () {
            var active = _search_btn.active;
            _search_revealer.reveal_child = active;
            _title.visible = !active;
            if (active) {
                _search_entry.grab_focus ();
            } else {
                _search_entry.text = "";
            }
            refilter ();
        }

        /** A playlist is downloaded when it is not empty and every song is a local file. */
        public static bool is_downloaded (Playlist playlist) {
            if (playlist.items.length == 0)
                return false;
            foreach (var music in playlist.items) {
                if (!music.uri.has_prefix ("file://"))
                    return false;
            }
            return true;
        }

        private bool on_filter_match (Object obj) {
            var playlist = (Playlist) obj;
            if (_downloaded_btn.active && !is_downloaded (playlist))
                return false;
            var text = _search_entry.text.strip ();
            return text.length == 0 || text.match_string (playlist.title, true);
        }

        private void refilter () {
            _filter.changed (Gtk.FilterChange.DIFFERENT);
        }

        private void update_empty_state () {
            if (_filter_model.get_n_items () > 0) {
                _stack.visible_child_name = "list";
                return;
            }
            if (_store.get_n_items () == 0)
                _empty_label.label = _("No playlists yet.\nUse + to create one.");
            else if (_downloaded_btn.active && _search_entry.text.strip ().length == 0)
                _empty_label.label = _("No downloaded playlists.");
            else
                _empty_label.label = _("No matching playlists.");
            _stack.visible_child_name = "empty";
        }

        private void on_item_setup (Object obj) {
            var item = (Gtk.ListItem) obj;
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            box.margin_top = 4;
            box.margin_bottom = 4;

            var icon = new Gtk.Image.from_icon_name ("view-list-symbolic");
            icon.pixel_size = 24;
            icon.width_request = 44;
            icon.height_request = 44;
            icon.add_css_class ("card");

            var vbox = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            vbox.valign = Gtk.Align.CENTER;
            vbox.hexpand = true;
            var title = new Gtk.Label ("");
            title.halign = Gtk.Align.START;
            title.ellipsize = Pango.EllipsizeMode.END;
            var subtitle = new Gtk.Label ("");
            subtitle.halign = Gtk.Align.START;
            subtitle.ellipsize = Pango.EllipsizeMode.END;
            subtitle.add_css_class ("dim-label");
            subtitle.add_css_class ("caption");
            vbox.append (title);
            vbox.append (subtitle);

            var badge = new Gtk.Image.from_icon_name ("folder-download-symbolic");
            badge.add_css_class ("dim-label");
            badge.valign = Gtk.Align.CENTER;
            badge.tooltip_text = _("Downloaded");

            box.append (icon);
            box.append (vbox);
            box.append (badge);
            item.child = box;
        }

        private void on_item_bind (Object obj) {
            var item = (Gtk.ListItem) obj;
            var playlist = (Playlist) item.item;
            var box = (Gtk.Box) item.child;
            var vbox = (Gtk.Box) ((!) ((!) box.get_first_child ()).get_next_sibling ());
            var title = (Gtk.Label) ((!) vbox.get_first_child ());
            var subtitle = (Gtk.Label) ((!) title.get_next_sibling ());
            var badge = (!) box.get_last_child ();

            title.label = playlist.title;
            var count = (int) playlist.length;
            subtitle.label = ngettext ("Playlist • %d song", "Playlist • %d songs", count).printf (count);
            badge.visible = is_downloaded (playlist);
        }

        private void on_list_activate (uint position) {
            var playlist = _filter_model.get_item (position) as Playlist;
            if (playlist != null)
                playlist_activated ((!)playlist);
        }

        private void show_new_playlist_dialog () {
            var parent = (Gtk.Window?) get_root ();
            var dialog = new Adw.MessageDialog (parent, _("New Playlist"), null);
            var entry = new Gtk.Entry ();
            entry.placeholder_text = _("Playlist name");
            entry.activates_default = true;
            dialog.set_extra_child (entry);
            dialog.add_response ("cancel", _("_Cancel"));
            dialog.add_response ("create", _("_Create"));
            dialog.set_response_appearance ("create", Adw.ResponseAppearance.SUGGESTED);
            dialog.default_response = "create";
            dialog.close_response = "cancel";
            dialog.response.connect ((response) => {
                if (response == "create")
                    create_playlist (entry.text);
            });
            dialog.present ();
            entry.grab_focus ();
        }

        private void create_playlist (string name) {
            var title = name.strip ().replace ("/", "_");
            if (title.length == 0)
                return;

            var folder = File.new_for_uri (_app.music_folder);
            var file = folder.get_child (title + ".m3u");
            var n = 2;
            while (file.query_exists ()) {
                file = folder.get_child ("%s (%d).m3u".printf (title, n++));
            }

            var uris = new GenericArray<string> ();
            if (!save_playlist_file (file, uris, title)) {
                Window.get_default ()?.show_toast (_("Create playlist failed"));
                return;
            }

            var playlist = new Playlist (title, file.get_uri ());
            var added = _app.loader.library.add_playlist (playlist);
            _app.playlist_added (added);
            playlist_activated (added);
        }
    }
}
