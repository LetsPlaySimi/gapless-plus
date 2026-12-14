namespace G4 {

    /**
     * Left-hand playlist bar, similar to Spotify's "Your Library":
     *  - a search icon that expands into a search bar
     *  - a button to hide the bar (the main header gets a button to show it again)
     *  - a button to create a new playlist
     *  - a "Downloaded" filter that only shows playlists whose songs are all local files
     *  - a context menu (right click) to rename, delete or share a playlist, or to set its preview image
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
        //  the rows that show a playlist right now
        private GenericSet<Gtk.ListItem> _bound_rows = new GenericSet<Gtk.ListItem> (direct_hash, direct_equal);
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
            factory.unbind.connect (on_item_unbind);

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

            install_menu_actions ();

            _stack.add_named (scroll, "list");
            _stack.add_named (_empty_label, "empty");
            _stack.vexpand = true;
            append (_stack);

            app.music_library_changed.connect ((external) => reload_playlists ());
            app.playlist_added.connect ((playlist) => reload_playlists ());
            app.playlist_cover_changed.connect ((playlist) => reload_playlists ());
            reload_playlists ();
        }

        /** Re-read the playlists from the music library. */
        public void reload_playlists () {
            _app.loader.library.overwrite_playlists_to (_store);
            refilter ();
            update_empty_state ();
            refresh_rows ();
        }

        /**
         * A song that is added to a playlist (or a new title) changes the Playlist object itself, and the list view
         * does not bind a row again for an item it already shows. So the rows are bound again here, or the song
         * count, the title and the cover of a row would stay as they were.
         */
        private void refresh_rows () {
            foreach (var item in _bound_rows.get_values ()) {
                if (item.item is Playlist)
                    on_item_bind (item);
            }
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

            //  the same button as before, now with a menu: where to import from
            var import_menu = new Menu ();
            import_menu.append (_("From Spotify…"), ACTION_WIN + ACTION_IMPORT_SPOTIFY);
            import_menu.append (_("From YouTube…"), ACTION_WIN + ACTION_IMPORT_YOUTUBE);
            var import_btn = new Gtk.MenuButton ();
            import_btn.icon_name = "folder-download-symbolic";
            import_btn.tooltip_text = _("Import Playlist");
            import_btn.add_css_class ("flat");
            import_btn.menu_model = import_menu;
            box.append (import_btn);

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
            icon.overflow = Gtk.Overflow.HIDDEN;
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

            //  right click (or long press) opens the context menu of the playlist in this row
            var click = new Gtk.GestureClick ();
            click.button = Gdk.BUTTON_SECONDARY;
            click.pressed.connect ((n, x, y) => {
                var playlist = item.item as Playlist;
                if (playlist != null)
                    show_context_menu (box, (!) playlist, x, y);
            });
            box.add_controller (click);
            var press = new Gtk.GestureLongPress ();
            press.pressed.connect ((x, y) => {
                var playlist = item.item as Playlist;
                if (playlist != null)
                    show_context_menu (box, (!) playlist, x, y);
            });
            box.add_controller (press);
        }

        private void on_item_unbind (Object obj) {
            _bound_rows.remove ((Gtk.ListItem) obj);
        }

        private void on_item_bind (Object obj) {
            var item = (Gtk.ListItem) obj;
            _bound_rows.add (item);
            var playlist = (Playlist) item.item;
            var box = (Gtk.Box) item.child;
            var vbox = (Gtk.Box) ((!) ((!) box.get_first_child ()).get_next_sibling ());
            var title = (Gtk.Label) ((!) vbox.get_first_child ());
            var subtitle = (Gtk.Label) ((!) title.get_next_sibling ());
            var badge = (!) box.get_last_child ();
            var icon = (Gtk.Image) ((!) box.get_first_child ());
            bind_cover (item, icon, playlist);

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

        /*  ---- preview images ---- */

        //  Same cover as everywhere else: the custom preview image if the user set one,
        //  otherwise the default cover of the playlist (as in base Gapless).
        private void bind_cover (Gtk.ListItem item, Gtk.Image icon, Playlist playlist) {
            var thumbnailer = _app.thumbnailer;
            icon.pixel_size = 44;
            var paintable = thumbnailer.find (playlist, Thumbnailer.ICON_SIZE);
            if (paintable != null) {
                icon.paintable = (!) paintable;
                return;
            }
            icon.clear ();
            icon.pixel_size = 44;
            thumbnailer.load_async.begin (playlist, Thumbnailer.ICON_SIZE, (obj, res) => {
                var paintable2 = thumbnailer.load_async.end (res);
                //  The row can be reused for another playlist while the cover is loading
                if (paintable2 != null && item.item == playlist) {
                    icon.paintable = (!) paintable2;
                } else if (paintable2 == null) {
                    //  Another list is loading the same cover right now, take it from the cache soon
                    Timeout.add (300, () => {
                        var cached = thumbnailer.find (playlist, Thumbnailer.ICON_SIZE);
                        if (cached != null && item.item == playlist)
                            icon.paintable = (!) cached;
                        return false;
                    });
                }
            });
        }

        /*  ---- context menu ---- */

        private const string ACTION_PREFIX = "playlist-menu.";

        private void install_menu_actions () {
            var group = new SimpleActionGroup ();
            ActionEntry[] entries = {
                { "rename", on_action_rename, "s" },
                { "delete", on_action_delete, "s" },
                { "set-image", on_action_set_image, "s" },
                { "remove-image", on_action_remove_image, "s" },
                { "share", on_action_share, "s" },
            };
            group.add_action_entries (entries, this);
            insert_action_group ("playlist-menu", group);
        }

        private static MenuItem menu_item (string label, string action, string list_uri) {
            var item = new MenuItem (label, null);
            item.set_action_and_target_value (ACTION_PREFIX + action, new Variant.string (list_uri));
            return item;
        }

        private void show_context_menu (Gtk.Widget row, Playlist playlist, double x, double y) {
            var uri = playlist.list_uri;
            if (uri.length == 0)
                return;
            var menu = new Menu ();
            var section1 = new Menu ();
            section1.append_item (menu_item (_("_Rename…"), "rename", uri));
            section1.append_item (menu_item (_("Set Preview _Image…"), "set-image", uri));
            if (find_playlist_image (uri) != null)
                section1.append_item (menu_item (_("Remove Preview Image"), "remove-image", uri));
            menu.append_section (null, section1);
            var section2 = new Menu ();
            section2.append_item (menu_item (_("_Share…"), "share", uri));
            menu.append_section (null, section2);
            var section3 = new Menu ();
            section3.append_item (menu_item (_("_Delete…"), "delete", uri));
            menu.append_section (null, section3);

            var popover = new Gtk.PopoverMenu.from_model (menu);
            popover.set_parent (row);
            popover.has_arrow = false;
            popover.halign = Gtk.Align.START;
            Gdk.Rectangle rect = { (int) x, (int) y, 1, 1 };
            popover.set_pointing_to (rect);
            popover.closed.connect (() => Idle.add (() => {
                popover.unparent ();
                return Source.REMOVE;
            }));
            popover.popup ();
        }

        private Playlist? playlist_from_param (Variant? parameter) {
            var uri = parameter?.get_string () ?? "";
            return uri.length > 0 ? _app.loader.library.get_playlist (uri) : (Playlist?) null;
        }

        private void show_toast (string text, string? uri = null) {
            Window.get_default ()?.show_toast (text, uri);
        }

        private void on_action_rename (SimpleAction action, Variant? parameter) {
            var playlist = playlist_from_param (parameter);
            if (playlist == null)
                return;
            var pl = (!) playlist;
            var dialog = new Adw.MessageDialog ((Gtk.Window?) get_root (), _("Rename Playlist"), null);
            var entry = new Gtk.Entry ();
            entry.text = pl.title;
            entry.placeholder_text = _("Playlist name");
            entry.activates_default = true;
            dialog.set_extra_child (entry);
            dialog.add_response ("cancel", _("_Cancel"));
            dialog.add_response ("rename", _("_Rename"));
            dialog.set_response_appearance ("rename", Adw.ResponseAppearance.SUGGESTED);
            dialog.default_response = "rename";
            dialog.close_response = "cancel";
            dialog.response.connect ((response) => {
                var title = entry.text.strip ();
                if (response != "rename" || title.length == 0 || title == pl.title)
                    return;
                _app.rename_playlist_async.begin (pl, title, (obj, res) => {
                    if (!_app.rename_playlist_async.end (res))
                        show_toast (_("Cannot rename the playlist"));
                });
            });
            dialog.present ();
            entry.grab_focus ();
        }

        private void on_action_delete (SimpleAction action, Variant? parameter) {
            var playlist = playlist_from_param (parameter);
            if (playlist == null)
                return;
            var pl = (!) playlist;
            var dialog = new Adw.MessageDialog ((Gtk.Window?) get_root (),
                _("Delete Playlist?"),
                _("Gapless+ moves the playlist \"%s\" to the trash. It does not delete the songs.").printf (pl.title));
            dialog.add_response ("cancel", _("_Cancel"));
            dialog.add_response ("delete", _("_Delete"));
            dialog.set_response_appearance ("delete", Adw.ResponseAppearance.DESTRUCTIVE);
            dialog.default_response = "cancel";
            dialog.close_response = "cancel";
            dialog.response.connect ((response) => {
                if (response == "delete")
                    delete_playlist.begin (pl);
            });
            dialog.present ();
        }

        private async void delete_playlist (Playlist playlist) {
            var uri = playlist.list_uri;
            var file = File.new_for_uri (uri);
            var image = find_playlist_image (uri);
            try {
                yield trash_file (file);
            } catch (Error e) {
                show_toast (_("Cannot delete the playlist: %s").printf (e.message));
                return;
            }
            if (image != null) {
                try {
                    yield trash_file ((!) image);
                } catch (Error e) {
                    warning ("Trash playlist image: %s", e.message);
                }
            }
            yield _app.loader.on_file_removed (file);
            reload_playlists ();
            show_toast (_("The playlist \"%s\" is in the trash").printf (playlist.title));
        }

        //  Use the trash portal first (it also works in a Flatpak sandbox), then GIO.
        private static async void trash_file (File file) throws Error {
            try {
                if (yield new Portal ().trash_file_async (file.get_uri ()))
                    return;
            } catch (Error e) {
                debug ("Trash portal: %s", e.message);
            }
            yield file.trash_async (Priority.DEFAULT, null);
        }

        private void on_action_set_image (SimpleAction action, Variant? parameter) {
            var playlist = playlist_from_param (parameter);
            if (playlist != null)
                choose_image.begin ((!) playlist);
        }

        private async void choose_image (Playlist playlist) {
            var filter = new Gtk.FileFilter ();
            filter.name = _("Images");
            filter.add_mime_type ("image/jpeg");
            filter.add_mime_type ("image/png");
            filter.add_mime_type ("image/webp");
            var source = yield show_open_image_dialog ((Gtk.Window?) get_root (), filter);
            if (source == null)
                return;
            var uri = playlist.list_uri;
            var src = (!) source;
            string? error = null;
            yield run_void_async (() => {
                try {
                    set_playlist_image (uri, src);
                } catch (Error e) {
                    error = e.message;
                }
            });
            if (error != null)
                show_toast (_("Cannot set the preview image: %s").printf ((!) error));
            playlist.update_custom_image ();
            _app.playlist_cover_changed (playlist);
            reload_playlists ();
        }

        private void on_action_remove_image (SimpleAction action, Variant? parameter) {
            var playlist = playlist_from_param (parameter);
            if (playlist == null)
                return;
            try {
                remove_playlist_image (((!) playlist).list_uri);
            } catch (Error e) {
                show_toast (e.message);
            }
            ((!) playlist).update_custom_image ();
            _app.playlist_cover_changed ((!) playlist);
            reload_playlists ();
        }

        public static async File? show_open_image_dialog (Gtk.Window? parent, Gtk.FileFilter filter) {
#if GTK_4_10
            var filters = new ListStore (typeof (Gtk.FileFilter));
            filters.append (filter);
            var dialog = new Gtk.FileDialog ();
            dialog.title = _("Select a Preview Image");
            dialog.filters = filters;
            dialog.set_default_filter (filter);
            dialog.modal = true;
            var pictures = (string?) Environment.get_user_special_dir (UserDirectory.PICTURES);
            if (pictures != null)
                dialog.initial_folder = File.new_for_path ((!) pictures);
            try {
                return yield dialog.open (parent, null);
            } catch (Error e) {
            }
            return null;
#else
            File? result = null;
            var chooser = new Gtk.FileChooserNative (_("Select a Preview Image"), parent, Gtk.FileChooserAction.OPEN, null, null);
            chooser.modal = true;
            chooser.add_filter (filter);
            chooser.response.connect ((id) => {
                if (id == Gtk.ResponseType.ACCEPT)
                    result = chooser.get_file ();
                Idle.add (show_open_image_dialog.callback);
            });
            chooser.show ();
            yield;
            return result;
#endif
        }

        private void on_action_share (SimpleAction action, Variant? parameter) {
            var playlist = playlist_from_param (parameter);
            if (playlist != null)
                share_playlist.begin ((!) playlist);
        }

        private async void share_playlist (Playlist playlist) {
            var filter = new Gtk.FileFilter ();
            filter.name = _("Compressed Archive (tar.gz)");
            filter.add_pattern ("*.tar.gz");
            filter.add_pattern ("*.tgz");
            var downloads = ((string?) Environment.get_user_special_dir (UserDirectory.DOWNLOAD)) ?? Environment.get_home_dir ();
            var initial = File.new_for_path (downloads).get_child (safe_file_name (playlist.title) + ".tar.gz");
            var target = yield show_save_file_dialog ((Gtk.Window?) get_root (), initial, {filter});
            if (target == null)
                return;

            var file = (!) target;
            var name = file.get_basename () ?? "";
            if (!name.has_suffix (".tar.gz") && !name.has_suffix (".tgz")) {
                var parent = file.get_parent ();
                if (parent != null)
                    file = ((!) parent).get_child (name + ".tar.gz");
            }

            show_toast (_("Gapless+ puts the playlist \"%s\" into an archive…").printf (playlist.title));
            //  take a copy of the song list: the playlist can change while the archive is written
            var copy = new Playlist (playlist.title, playlist.list_uri);
            copy.extend (playlist.items);
            ShareResult? result = null;
            string? error = null;
            yield run_void_async (() => {
                try {
                    result = share_playlist_to_archive (copy, file);
                } catch (Error e) {
                    error = e.message;
                }
            });
            if (error != null || result == null) {
                show_toast (_("Cannot share the playlist: %s").printf (error ?? ""));
                return;
            }
            var r = (!) result;
            var text = ngettext ("%d song is in %s", "%d songs are in %s", r.added).printf (r.added, file.get_basename () ?? "");
            if (r.skipped > 0)
                text += " " + ngettext ("(%d song is not a local file and is not in the archive)", "(%d songs are not local files and are not in the archive)", r.skipped).printf (r.skipped);
            show_toast (text, file.get_uri ());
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
