namespace G4 {

    namespace SearchMode {
        public const uint ANY = 0;
        public const uint ALBUM = 1;
        public const uint ARTIST = 2;
        public const uint TITLE = 3;
    }

    public const string[] SORT_MODE_ICONS = {
        "media-optical-cd-audio-symbolic",  // ALBUM
        "system-users-symbolic",            // ARTIST
        "avatar-default-symbolic",          // ARTIST_ALBUM
        "folder-music-symbolic",            // TITLE
        "document-open-recent-symbolic",    // RECENT
        "media-playlist-shuffle-symbolic",  // SHUFFLE
    };

    namespace StackFlags {
        public const uint FIRST = 1;
        public const uint ARTISTS = 1;
        public const uint ALBUMS = 2;
        public const uint PLAYLISTS = 3;
        public const uint LAST = 4;
    }

    [GtkTemplate (ui = "/com/github/neithern/g4music/gtk/store-panel.ui")]
    public class StorePanel : Gtk.Box, SizeWatcher {
        [GtkChild]
        public unowned Gtk.HeaderBar header_bar;
        [GtkChild]
        public unowned Gtk.Label indicator;
        [GtkChild]
        public unowned Gtk.Button sidebar_btn;
        [GtkChild]
        private unowned Gtk.MenuButton sort_btn;
        [GtkChild]
        private unowned Gtk.ToggleButton search_btn;
        [GtkChild]
        private unowned Gtk.SearchBar search_bar;
        [GtkChild]
        private unowned Gtk.SearchEntry search_entry;
        [GtkChild]
        private unowned Gtk.Stack stack_view;

        private Stack _album_stack = new Stack ();
        private Stack _artist_stack = new Stack ();
        private Stack _playlist_stack = new Stack ();
        private DiscoverPanel _discover;
        private Gtk.Widget _key_capture;
        private Gtk.Widget _no_key_capture = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
        private MiniBar _mini_bar = new MiniBar ();
        private Gtk.StackSwitcher _switcher_top = new Gtk.StackSwitcher ();
        private Gtk.StackSwitcher _switcher_btm = new Gtk.StackSwitcher ();

        private Application _app;
        private MusicList _album_list;
        private MusicList _artist_list;
        private MusicList _current_list;
        private MainMusicList _main_list;
        private MusicList _playlist_list;
        private MusicLibrary _library;
        private string? _library_uri = null;
        private Gdk.Paintable _loading_paintable;
        private uint _search_mode = SearchMode.ANY;
        private string _search_text = "";
        private bool _size_allocated = false;
        private uint _sort_mode = -1;
        private bool _updating_store = false;

        /** The playing song, the play state or the list that playback was started from has changed */
        public signal void playback_changed ();

        public StorePanel (Application app, Window win, Leaflet leaflet) {
            _app = app;
            _library = app.loader.library;
            margin_bottom = 6;

            var thumbnailer = app.thumbnailer;
            thumbnailer.pango_context = get_pango_context ();
            thumbnailer.scale_factor = this.scale_factor;
            _loading_paintable = thumbnailer.create_simple_text_paintable ("...", Thumbnailer.ICON_SIZE);

            search_btn.toggled.connect (on_search_btn_toggled);
            _key_capture = win.content;
            search_bar.key_capture_widget = _key_capture;
            search_entry.search_changed.connect (on_search_text_changed);

            _main_list = create_main_music_list ();
            _main_list.data_store = _app.music_queue;
            _app.current_list = _main_list.filter_model;
            _current_list = _main_list;
            stack_view.add_titled (_main_list, PageName.PLAYING, _("Playing")).icon_name = "user-home-symbolic";

            _artist_list = create_artist_list ();
            _artist_stack.add (_artist_list, PageName.ARTIST);
            _artist_stack.bind_property ("visible-child", this, "visible-child");
            stack_view.add_titled (_artist_stack.widget, PageName.ARTIST, _("Artists")).icon_name = "system-users-symbolic";

            _album_list = create_album_list ();
            _album_stack.add (_album_list, PageName.ALBUM);
            _album_stack.bind_property ("visible-child", this, "visible-child");
            stack_view.add_titled (_album_stack.widget, PageName.ALBUM, _("Albums")).icon_name = "drive-multidisk-symbolic";

            _playlist_list = create_playlist_list ();
            _playlist_stack.add (_playlist_list, PageName.PLAYLIST);
            _playlist_stack.bind_property ("visible-child", this, "visible-child");
            stack_view.add_titled (_playlist_stack.widget, PageName.PLAYLIST, _("Playlists")).icon_name = "view-list-symbolic";

            //  after the (hidden) Playlists tab, so the tabs read: Playing, Artists, Albums, Discover
            _discover = new DiscoverPanel (app);
            stack_view.add_titled (_discover, PageName.DISCOVER, _("Discover")).icon_name = "discover-symbolic";

            stack_view.transition_type = Gtk.StackTransitionType.SLIDE_LEFT_RIGHT;
            stack_view.bind_property ("visible-child", this, "visible-child");

            var mini_revealer = new Gtk.Revealer ();
            mini_revealer.child = _mini_bar;
            mini_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_UP;
            _mini_bar.activated.connect (leaflet.push);
            append (mini_revealer);
            leaflet.bind_property ("folded", mini_revealer, "reveal-child", BindingFlags.SYNC_CREATE);
            leaflet.bind_property ("folded", header_bar, "show-title-buttons");

            var top_revealer = new NarrowBar ();
            top_revealer.child = _switcher_top;
            _switcher_top.stack = stack_view;
            fix_switcher_style (_switcher_top);
            header_bar.pack_end (top_revealer);

            var btm_revealer = new Gtk.Revealer ();
            btm_revealer.child = _switcher_btm;
            btm_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_UP;
            append (btm_revealer);
            top_revealer.bind_property ("reveal", btm_revealer, "reveal-child", BindingFlags.INVERT_BOOLEAN);

            _switcher_btm.margin_top = 2;
            _switcher_btm.margin_start = 6;
            _switcher_btm.margin_end = 6;
            _switcher_btm.stack = stack_view;
            fix_switcher_style (_switcher_btm);

            app.music_changed.connect (on_music_changed);
            app.player.state_changed.connect ((state) => playback_changed ());
            app.music_library_changed.connect (on_music_library_changed);
            app.playlist_added.connect (on_playlist_added);
            app.playlist_cover_changed.connect (on_playlist_cover_changed);
            app.thumbnail_changed.connect (on_thumbnail_changed);

            var settings = app.settings;
            settings.bind ("sort-mode", this, "sort-mode", SettingsBindFlags.DEFAULT);
            _library_uri = settings.get_string ("library-uri");
            initialize_library_page ();
        }

        public MusicList current_list {
            get {
                return _current_list;
            }
        }

        public bool modified {
            get {
                return _current_list.modified;
            }
            set {
                indicator.visible = _current_list.modified;
                root.action_set_enabled (ACTION_WIN + ACTION_SAVE_LIST, _current_list.modified);
            }
        }

        public uint sort_mode {
            get {
                return _sort_mode;
            }
            set {
                _sort_mode = value;
                if (value < SORT_MODE_ICONS.length)
                    sort_btn.set_icon_name (SORT_MODE_ICONS[value]);
                if (_main_list.get_height () > 0)
                    _main_list.create_factory ();
            }
        }

        public Gtk.Widget visible_child {
            set {
                if (_size_allocated) {
                    update_visible_stack ();
                }
                save_if_modified (true);
                show_discover_mode (stack_view.visible_child == _discover);

                if (value == stack_view.visible_child) {
                    var stack = get_current_stack ();
                    if (stack != null)
                        value = ((!)stack).visible_child;
                }
                if (value is MusicList) {
                    var list = _current_list = (MusicList) value;
                    indicator.visible = _current_list.modified;
                    sort_btn.visible = _current_list == _main_list;
                    _search_mode = SearchMode.ANY;
                    on_search_btn_toggled ();

                    var scroll = !_overlayed_lists.remove (list);
                    set_to_current_music (scroll);
                }
                save_current_page ();
            }
        }

        public void first_allocated () {
            // Delay set model after the window size allocated to avoid showing slowly
            _size_allocated = true;
        }

        public void remove_from_list (Music music) {
            uint position = -1;
            if (_current_list.data_store.find (music, out position)) {
                _current_list.data_store.remove (position);
                _current_list.modified = true;
            }
        }

        public bool save_if_modified (bool prompt = true, VoidFunc? done = null) {
            if (_current_list != _main_list) {
                _main_list.save_if_modified.begin (false, (obj, res) => _main_list.save_if_modified.end (res));
            }
            if (_current_list.modified) {
                _current_list.save_if_modified.begin (prompt, (obj, res) => {
                    var ret = _current_list.save_if_modified.end (res);
                    if (ret != Result.FAILED) {
                        _current_list.modified = false;
                        if (done != null)
                            ((!)done) ();
                    }
                });
                return true;
            }
            return false;
        }

        public void set_mini_cover (Gdk.Paintable? cover) {
            _mini_bar.cover = cover;
        }

        public void size_to_change (int width, int height) {
        }

        public void start_search (string text, uint mode = SearchMode.ANY) {
            switch (mode) {
                case SearchMode.ALBUM:
                    stack_view.visible_child = _album_stack.widget;
                    break;
                case SearchMode.ARTIST:
                    stack_view.visible_child = _artist_stack.widget;
                    break;
                case SearchMode.TITLE:
                    stack_view.visible_child = _main_list;
                    break;
            }

#if GTK_4_10
            var delay = search_entry.search_delay;
            search_entry.search_delay = 0;
            run_idle_once (() => search_entry.search_delay = delay);
#endif
            search_entry.text = text;
            search_entry.select_region (0, -1);
            search_btn.active = true;
            _search_mode = mode;
        }

        public bool toggle_search () {
            if (stack_view.visible_child == _discover) {
                _discover.show_search ();
                return true;
            }
            search_btn.active = ! search_btn.active;
            return search_btn.active;
        }

        /**
         * The Discover page has its own search bar: the search and sort buttons of the library lists
         * are not for it, and typing must not open the search bar of the library.
         */
        private void show_discover_mode (bool discovering) {
            search_btn.visible = !discovering;
            //  a widget that is not shown gets no key presses, so nothing is captured
            search_bar.key_capture_widget = discovering ? _no_key_capture : _key_capture;
            if (discovering) {
                search_btn.active = false;
                sort_btn.visible = false;
                indicator.visible = false;
                _discover.show_search ();
            }
        }

        private void bind_music_list_properties (MusicList list, bool editable = false) {
            _app.settings.bind ("compact-playlist", list, "compact-list", SettingsBindFlags.DEFAULT);
            _app.settings.bind ("single-click-activate", list, "single-click-activate", SettingsBindFlags.DEFAULT);
            if (list.item_type != typeof (Music))
                _app.settings.bind ("grid-mode", list, "grid-mode", SettingsBindFlags.DEFAULT);
            if (editable)
                list.bind_property ("modified", this, "modified");
        }

        private MusicList create_album_list (Artist? artist = null) {
            var list = new MusicList (_app, typeof (Album), artist);
            list.item_activated.connect ((position, obj) => create_stack_page (artist, obj as Album));
            list.item_binded.connect ((item) => {
                var cell = (MusicWidget) item.child;
                var album = (Album) item.item;
                var album_artist = album.album_artist;
                cell.music = album;
                cell.paintable = _loading_paintable;
                cell.title = album.album;
                var subtitle = album.get_date_string ();
                if (artist == null && album_artist.length > 0)
                    subtitle = album_artist + " " + subtitle;
                cell.subtitle = subtitle.length > 0 ? subtitle : " ";
            });
            bind_music_list_properties (list);
            return list;
        }

        private MusicList create_artist_list () {
            var list = new MusicList (_app, typeof (Artist));
            list.item_activated.connect ((position, obj) => create_stack_page (obj as Artist));
            list.item_binded.connect ((item) => {
                var cell = (MusicWidget) item.child;
                var artist = (Artist) item.item;
                cell.cover.ratio = 0.5;
                cell.music = artist;
                cell.paintable = _loading_paintable;
                cell.title = artist.artist;
                cell.subtitle = "";
            });
            bind_music_list_properties (list);
            return list;
        }

        private MusicList create_music_list (Album album, bool from_artist = false) {
            var is_playlist = album is Playlist;
            var is_artist_playlist = is_playlist && from_artist;
            var sort_mode = is_artist_playlist ? SortMode.ALBUM : SortMode.TITLE;
            var list = new MusicList (_app, typeof (Music), album, is_playlist);
            list.item_activated.connect ((position, obj) => play_current_list ((int) position));
            list.item_binded.connect ((item) => {
                var entry = (MusicEntry) item.child;
                var music = (Music) item.item;
                entry.paintable = _loading_paintable;
                entry.set_titles (music, sort_mode);
            });
            bind_music_list_properties (list, is_playlist);
            return list;
        }

        private MainMusicList create_main_music_list () {
            var list = new MainMusicList (_app);
            list.item_activated.connect ((position, obj) => play_current_list ((int) position));
            list.item_binded.connect ((item) => {
                var entry = (MusicEntry) item.child;
                var music = (Music) item.item;
                entry.paintable = _loading_paintable;
                entry.set_titles (music, _sort_mode);
            });
            bind_music_list_properties (list, true);
            return list;
        }

        private MusicList create_playlist_list () {
            var list = new MusicList (_app, typeof (Playlist));
            list.item_activated.connect ((position, obj) => create_stack_page (null, obj as Playlist));
            list.item_binded.connect ((item) => {
                var cell = (MusicWidget) item.child;
                var playlist = (Playlist) item.item;
                cell.music = playlist;
                cell.paintable = _loading_paintable;
                cell.title = playlist.title;
            });
            bind_music_list_properties (list);
            return list;
        }

        private Gtk.Box create_title_bar (string title, string? icon_name = null, Playlist? plist = null) {
            var label = new Gtk.Label (title);
            label.ellipsize = Pango.EllipsizeMode.MIDDLE;
            var icon = new Gtk.Image.from_icon_name (icon_name);
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            box.halign = Gtk.Align.CENTER;
            box.hexpand = true;
            box.append (icon);
            box.append (label);
            if (plist != null && ((!)plist).list_uri.length > 0) {
                var playlist = (!)plist;
                var entry = new Gtk.Entry ();
                entry.max_width_chars = 1024;
                entry.text = title;
                entry.visible = false;
                entry.activate.connect (() => {
                    entry.visible = false;
                    label.visible = true;
                    var text = entry.text;
                    if (text.length > 0 && text != playlist.title) {
                        _app.rename_playlist_async.begin (playlist, text, (obj, res) => {
                            var ret = _app.rename_playlist_async.end (res);
                            if (ret)
                                label.label = playlist.title;
                        });
                    }
                });
                var event = new Gtk.EventControllerKey ();
                event.key_pressed.connect ((keyval, keycode, state) => {
                    if (keyval == Gdk.Key.Escape) {
                        entry.visible = false;
                        label.visible = true;
                        return true;
                    }
                    return false;
                });
                entry.add_controller (event);
                make_widget_clickable (label).released.connect (() => {
                    entry.text = label.label;
                    entry.visible = true;
                    entry.grab_focus ();
                    label.visible = false;
                });
                box.append (entry);
            }

            var header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            header.hexpand = true;
            header.add_css_class ("flat");
            header.add_css_class ("toolbar");
            header.append (box);
            return header;
        }

        private GenericSet<unowned MusicList> _overlayed_lists = new GenericSet<unowned MusicList> (direct_hash, direct_equal);

        private void create_stack_page (Artist? artist, Album? album = null) {
            var album_mode = album != null;
            var artist_mode = artist != null;
            var playlist_mode = album is Playlist;
            var mlist = album_mode ? create_music_list ((!)album, artist_mode) : create_album_list (artist);
            mlist.update_store ();

            var icon_name = (album is Playlist) ? "x-office-document-symbolic" : (album_mode ? "media-optical-cd-audio-symbolic" : "avatar-default-symbolic");
            var title = (album_mode ? album?.title : artist?.title) ?? "";
            var stack = artist_mode ? _artist_stack : playlist_mode ? _playlist_stack : _album_stack;
            if (playlist_mode) {
                var playlist = (Playlist) album;
                var plist_header = new PlaylistHeader (_app, playlist);
                plist_header.back.connect (stack.pop);
                //  Start from the beginning, in random order if the toggle next to it is on
                plist_header.play.connect (() => open_page (build_library_uri (null, playlist), true, _app.random_play));
                plist_header.query_active.connect ((current) => is_playlist_active (current));
                var playback_id = playback_changed.connect (plist_header.update_play_button);
                plist_header.destroy.connect (() => disconnect (playback_id));
                plist_header.update_play_button ();
                var menu = create_menu_for_album (playlist) as Menu;
                menu?.remove (0); // Play
                plist_header.set_more_menu (menu);
                mlist.prepend (plist_header);
            } else {
                var header = create_title_bar (title, icon_name, null);
                mlist.prepend (header);

                var back_btn = new Gtk.Button.from_icon_name ("go-previous-symbolic");
                back_btn.tooltip_text = _("Back");
                back_btn.clicked.connect (stack.pop);
                header.prepend (back_btn);

                var key_length = album?.album_key?.length ?? 0;
                if (artist_mode || key_length > 0) {
                    var split_btn = new Adw.SplitButton ();
                    split_btn.icon_name = "media-playback-start-symbolic";
                    split_btn.tooltip_text = _("Play");
                    split_btn.clicked.connect (() => open_page (build_library_uri (artist, album), true));
                    if (artist != null)
                        split_btn.menu_model = create_menu_for_artist ((!)artist);
                    else if (album != null)
                        split_btn.menu_model = create_menu_for_album ((!)album);
                    (split_btn.menu_model as Menu)?.remove (0); // Play
                    header.append (split_btn);
                }
            }

            if (stack.animate_transitions && stack.visible_child == _current_list)
                _overlayed_lists.add (_current_list);
            stack.add (mlist, album_mode ? album?.album_key : artist?.artist_name);
        }

        private Stack? get_current_stack () {
            var child = stack_view.visible_child;
            if (_artist_stack.widget == child)
                return _artist_stack;
            else if (_album_stack.widget == child)
                return _album_stack;
            else if (_playlist_stack.widget == child)
                return _playlist_stack;
            return null;
        }

        private void initialize_library_page () {
            if (_library_uri != null) {
                open_page ((!)_library_uri);
                if (!_library.empty) {
                    _library_uri = null;
                    if (_current_list.playable)
                        _album_key_of_list = _current_list.music_node?.album_key;
                    set_to_current_music ();
                }
            }
        }

        private void save_current_page () {
            //  Discover is not a page of the library, the page that was open before stays the one to restore
            if (stack_view.visible_child == _discover)
                return;
            var paths = new GenericArray<string> (4);
            var stack = get_current_stack ();
            if (stack != null) {
                ((!)stack).get_visible_names (paths);
            } else {
                paths.add (stack_view.get_visible_child_name () ?? "");
            }
            var uri = build_library_uri_from_sa (paths.data);
            _app.settings.set_string ("library-uri", uri);
            _album_key_of_list = _current_list.music_node?.album_key;
        }

        public bool open_page (string uri, bool play_now = false, bool shuffle = false) {
            string? ar = null, al = null, pl = null, page = null;
            if (parse_library_uri (uri, out ar, out al, out pl, out page)) {
                stack_view.transition_type = Gtk.StackTransitionType.NONE;
                stack_view.visible_child_name = (!)page;
                stack_view.transition_type = Gtk.StackTransitionType.SLIDE_LEFT_RIGHT;
                var stk = get_current_stack ();
                if (stk != null) {
                    var stack = (!)stk;
                    stack.animate_transitions = false;
                    Artist? artist = null;
                    Album? album = null;
                    if (ar != null) {
                        artist = _library.get_artist ((!)ar);
                        if (artist != null) {
                            if (stack.get_child_by_name (((!)artist).artist) == null) {
                                create_stack_page (artist);
                            }
                            if (al != null) {
                                if (((!)al).length > 0)
                                    album = ((!)artist)[(!)al];
                                else
                                    album = ((!)artist).to_playlist ();
                            }
                        }
                    } else if (al != null) {
                        album = _library.get_album ((!)al);
                    } else if (pl != null) {
                        album = _library.get_playlist ((!)pl);
                    }
                    if (album != null && stack.get_child_by_name (((!)album).album_key) == null) {
                        if ((stack.visible_child as MusicList)?.playable ?? false)
                            stack.pop ();
                        create_stack_page (artist, album);
                    }
                    ((!)stack).animate_transitions = true;
                    if (album != null) {
                        if (shuffle) {
                            sort_music_store (_current_list.data_store, SortMode.SHUFFLE);
                        } else {
                            ((!)album).overwrite_to (_current_list.data_store);
                        }
                        if (play_now) {
                            play_current_list ();
                        }
                    }
                    return true;
                }
            }
            return false;
        }

        public int open_next_playable_page () {
            var stk = get_current_stack ();
            if (stk != null && !_updating_store) {
                var stack = (!)stk;
                if (_current_list.music_node is Playlist) {
                    pop_page_without_animation (stack);
                    if (_current_list.music_node is Artist)
                        pop_page_without_animation (stack);
                } else if (_current_list.set_to_current_item (false) >= (int) _current_list.visible_count - 1) {
                    pop_page_without_animation (stack);
                    if (_current_list.set_to_current_item (false) >= (int) _current_list.visible_count - 1) {
                        pop_page_without_animation (stack);
                    }
                }
                if (!_current_list.playable) {
                    var index = _current_list.set_to_current_item ();
                    _current_list.activate_item (index < (int) _current_list.visible_count - 1 ? index + 1 : 0);
                    if (!_current_list.playable)
                        _current_list.activate_item (0);
                }
                if (_current_list.playable) {
                    //  the queue ran out: go on with the next album/playlist, which is not added by hand
                    var playlist = _current_list.get_as_playlist ();
                    _app.insert_to_queue (playlist, -1, false, false);
                }
            }

            var index = _app.current_item + 1;
            return index < (int) _app.current_list.get_n_items () ? index : 0;
        }

        public void open_playing_page () {
            if (stack_view.visible_child != _main_list)
                stack_view.visible_child = _main_list;
            else
                set_to_current_music ();
        }

        private void on_music_changed (Music? music) {
            if (_current_list.playable) {
                _current_list.current_node = music;
            } else if (_current_list.item_type == typeof (Artist)) {
                var artist_name = music?.artist_name ?? "";
                _current_list.current_node = _library.get_artist (artist_name);
            } else if (_current_list.item_type == typeof (Album)) {
                var album = music?.album_key ?? "";
                var artist = _current_list.music_node as Artist;
                _current_list.current_node = artist != null ? ((!)artist)[album] : _library.get_album (album);
            } else if (_current_list.item_type == typeof (Playlist)) {
                if (_album_key_of_list != null)
                    _current_list.current_node = _library.get_playlist ((!)_album_key_of_list);
            }
            _mini_bar.title = music?.title ?? "";

            var scroll = _current_list.dropping_item == -1 && !_current_list.multi_selection;
            _current_list.set_to_current_item (scroll);
            playback_changed ();
        }

        private Gtk.Bitset _changing_stacks = new Gtk.Bitset.empty ();

        private void on_music_library_changed (bool external) {
            _main_list.modified |= _app.list_modified;
            if (external) {
                _changing_stacks.add_range (StackFlags.FIRST, StackFlags.LAST - StackFlags.FIRST);
                if (_size_allocated) {
                    update_visible_stack ();
                    initialize_library_page ();
                }
            }
        }

        private void on_playlist_cover_changed (Playlist playlist) {
            //  Let the playlist cells bind again, so they show the new cover
            var store = _playlist_list.data_store;
            for (uint i = 0; i < store.get_n_items (); i++) {
                if (store.get_item (i) == playlist) {
                    store.items_changed (i, 1, 1);
                    break;
                }
            }
        }

        private void on_playlist_added (Playlist playlist) {
            var list = _playlist_stack.visible_child as MusicList;
            var node = list?.music_node;
            if (strcmp (playlist.list_uri, (node as Playlist)?.list_uri) == 0) {
                playlist.overwrite_to (((!)list).data_store);
            }

            var arr = new GenericArray<Music> (1);
            arr.add (playlist);
            uint position = -1;
            merge_items_to_store (_playlist_list.data_store, arr, ref position);
            sort_music_store (_playlist_list.data_store, SortMode.TITLE);
        }

        private void on_search_btn_toggled () {
            if (search_btn.active) {
                search_entry.grab_focus ();
            }
            on_search_text_changed ();
        }

        private bool on_search_match (Object obj) {
            unowned var music = (Music) obj;
            unowned var text = _search_text;
            switch (_search_mode) {
                case SearchMode.ALBUM:
                    return text.match_string (music.album, true);
                case SearchMode.ARTIST:
                    return text.match_string (music.artist, true)
                        || text.match_string (music.album_artist, true)
                        || ((music as Artist)?.find_by_partial_artist (text) != null);
                case SearchMode.TITLE:
                    return text.match_string (music.title, true);
                default:
                    return text.match_string (music.album, true)
                        || text.match_string (music.album_artist, true)
                        || text.match_string (music.artist, true)
                        || text.match_string (music.title, true);
            }
        }

        private void on_search_text_changed () {
            _search_text = search_entry.text;
            parse_search_mode (ref _search_text, ref _search_mode);
            if (_current_list == _album_list) {
                _search_mode = SearchMode.ALBUM;
            } else if (_current_list == _artist_list) {
                _search_mode = SearchMode.ARTIST;
            }

            var model = _current_list.filter_model;
            if (search_btn.active && model.get_filter () == null) {
                model.set_filter (new Gtk.CustomFilter (on_search_match));
            } else if (!search_btn.active && model.get_filter () != null) {
                model.set_filter (null);
            }
            model.get_filter ()?.changed (Gtk.FilterChange.DIFFERENT);
        }

        private void on_thumbnail_changed (Music music, Gdk.Paintable paintable) {
            _current_list.update_item_cover (music, paintable);
        }

        private string? _album_key_of_list = null;

        //  The playlist that playback was last started from, null if it was started from somewhere else
        private string? _playing_playlist_key = null;

        private static string playlist_key (Playlist playlist) {
            //  playlists of an artist are not saved, so they have no uri
            return playlist.list_uri.length > 0 ? playlist.list_uri : "artist:" + playlist.title;
        }

        private static bool has_song (Playlist playlist, string uri) {
            foreach (var item in playlist.items) {
                //  strcmp, because "==" on strings would compare the pointers here
                if (strcmp (item.uri, uri) == 0)
                    return true;
            }
            return false;
        }

        /**
         * Whether the playlist is the one loaded in the player, no matter if it is playing or paused.
         * That is when the current song belongs to it, however the playback was started (play bar,
         * queue, after a restart...). Its play button then resumes or pauses instead of starting over.
         */
        private bool is_playlist_active (Playlist playlist) {
            var music = _app.current_music;
            if (music == null)
                return false;
            unowned var uri = ((!) music).uri;
            if (!has_song (playlist, uri))
                return false;
            //  Several playlists can have the same song: the one that playback was started from wins
            if (_playing_playlist_key != null && strcmp ((!) _playing_playlist_key, playlist_key (playlist)) != 0) {
                var origin = _library.get_playlist ((!) _playing_playlist_key);
                if (origin != null && has_song ((!) origin, uri))
                    return false;
            }
            return true;
        }

        private void play_current_list (int index = 0) {
            //  Picking a song in the play queue keeps the origin: the queue is what the playlist put there
            if (_current_list != _main_list) {
                var origin = _current_list.music_node as Playlist;
                if (origin != null)
                    _playing_playlist_key = playlist_key ((!) origin);
                else
                    _playing_playlist_key = null;
            }

            if (_app.current_list == _current_list.filter_model) {
                _app.current_item = index;
            } else if (_current_list.playable) {
                //  songs added by hand stay in the queue, the songs of the previous playlist are replaced
                var playlist = _current_list.get_as_playlist ();
                _app.start_playlist (playlist, index, _current_list.music_node?.title);
            }
            if (!_app.player.playing) {
                _app.player.play ();
            }

            _album_key_of_list = _current_list.music_node?.album_key;
            playback_changed ();
        }

        private void pop_page_without_animation (Stack stack) {
            var animate = stack.animate_transitions;
            stack.animate_transitions = false;
            stack.pop ();
            stack.animate_transitions = animate;
        }

        private void set_to_current_music (bool scroll = true) {
            on_music_changed (_app.current_music);
            _current_list.set_to_current_item (scroll);
        }

        private void update_stack_pages (Stack stack) {
            var children = stack.get_children ();
            for (var i = children.length - 1; i >= 0; i--) {
                var mlist = (MusicList) children[i];
                if (mlist.music_node != null && mlist.update_store () == 0)
                    pop_page_without_animation (stack);
            }
        }

        private void update_visible_stack () {
            _updating_store = true;
            var child = stack_view.visible_child;
            if (child == _album_stack.widget && _changing_stacks.remove (StackFlags.ALBUMS)) {
                update_stack_pages (_album_stack);
                _library.overwrite_albums_to (_album_list.data_store);
            } else if (child == _artist_stack.widget && _changing_stacks.remove (StackFlags.ARTISTS)) {
                update_stack_pages (_artist_stack);
                _library.overwrite_artists_to (_artist_list.data_store);
            } else if (child == _playlist_stack.widget && _changing_stacks.remove (StackFlags.PLAYLISTS)) {
                update_stack_pages (_playlist_stack);
                var text = _("No playlist found in %s").printf (get_display_name (_app.music_folder));
                _library.overwrite_playlists_to (_playlist_list.data_store);
                _playlist_list.set_empty_text (text);
            }
            _updating_store = false;
        }
    }

    public void fix_switcher_style (Gtk.StackSwitcher switcher) {
        var layout = switcher.get_layout_manager () as Gtk.BoxLayout;
        layout?.set_spacing (4);
        switcher.remove_css_class ("linked");
        var index = 0;
        for (var child = switcher.get_first_child (); child != null; child = child?.get_next_sibling ()) {
            child?.add_css_class ("flat");
            ((!)child).width_request = 48;
            //  Playlists live in the left sidebar now: hide their tab (page order: Playing, Artists, Albums, Playlists)
            if (index == 3)
                ((!)child).visible = false;
            index++;
        }
    }

    public void parse_search_mode (ref string text, ref uint mode) {
        if (text.ascii_ncasecmp ("album:", 6) == 0) {
            mode = SearchMode.ALBUM;
            text = text.substring (6);
        } else if (text.ascii_ncasecmp ("artist:", 7) == 0) {
            mode = SearchMode.ARTIST;
            text = text.substring (7);
        } else if (text.ascii_ncasecmp ("title:", 6) == 0) {
            mode = SearchMode.TITLE;
            text = text.substring (6);
        }
    }

    /**
     * Header of an opened playlist, laid out like Spotify: the cover on the left, and beside it
     * the big title, the number of songs with their total length, and the buttons for play/pause,
     * random play, adding songs and editing the playlist.
     */
    public class PlaylistHeader : Gtk.Box {
        private const int COVER_SIZE = 150;

        private Application _app;
        private Playlist _playlist;
        private Gtk.Image _cover = new Gtk.Image ();
        private Gtk.Label _title = new Gtk.Label ("");
        private Gtk.Label _info = new Gtk.Label ("");
        private Gtk.Button _play_btn = new Gtk.Button.from_icon_name ("media-playback-start-symbolic");
        private Gtk.Button _add_btn = new Gtk.Button.from_icon_name ("list-add-symbolic");
        private Gtk.Button _edit_btn = new Gtk.Button.from_icon_name ("document-edit-symbolic");
        private Gtk.MenuButton _more_btn = new Gtk.MenuButton ();
        private uint _generation = 0;

        public signal void back ();
        /** Start the playlist from the beginning (in random order if random play is on) */
        public signal void play ();
        /** Ask whether the playlist is the one loaded in the player, playing or paused */
        public signal bool query_active (Playlist playlist);

        public PlaylistHeader (Application app, Playlist playlist) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
            margin_top = 6;
            margin_bottom = 12;
            margin_start = 12;
            margin_end = 12;
            _app = app;
            _playlist = playlist;

            var back_btn = new Gtk.Button.from_icon_name ("go-previous-symbolic");
            back_btn.tooltip_text = _("Back");
            back_btn.halign = Gtk.Align.START;
            back_btn.add_css_class ("flat");
            back_btn.clicked.connect (() => back ());
            append (back_btn);

            _cover.pixel_size = COVER_SIZE;
            _cover.valign = Gtk.Align.END;
            _cover.overflow = Gtk.Overflow.HIDDEN;
            _cover.add_css_class ("card");

            _title.xalign = 0;
            _title.hexpand = true;
            _title.wrap = true;
            _title.wrap_mode = Pango.WrapMode.WORD_CHAR;
            _title.lines = 2;
            _title.ellipsize = Pango.EllipsizeMode.END;
            var attrs = new Pango.AttrList ();
            attrs.insert (Pango.attr_scale_new (2.4));
            attrs.insert (Pango.attr_weight_new (Pango.Weight.HEAVY));
            _title.attributes = attrs;

            _info.xalign = 0;
            _info.wrap = true;
            _info.add_css_class ("dim-label");

            _play_btn.tooltip_text = _("Play");
            _play_btn.add_css_class ("circular");
            _play_btn.add_css_class ("suggested-action");
            _play_btn.set_size_request (52, 52);
            _play_btn.valign = Gtk.Align.CENTER;
            _play_btn.clicked.connect (on_play_clicked);

            //  A toggle that is saved in the settings, it decides how the play button starts the playlist
            var random_btn = new Gtk.ToggleButton ();
            random_btn.icon_name = "media-playlist-shuffle-symbolic";
            random_btn.tooltip_text = _("Random Play");
            app.bind_property ("random-play", random_btn, "active", BindingFlags.SYNC_CREATE | BindingFlags.BIDIRECTIONAL);

            _add_btn.tooltip_text = _("Add Songs");
            _add_btn.clicked.connect (() => add_songs.begin ());

            _edit_btn.tooltip_text = _("Edit Playlist Details");
            _edit_btn.clicked.connect (show_edit_dialog);

            _more_btn.icon_name = "view-more-symbolic";
            _more_btn.visible = false;

            var controls = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            controls.margin_top = 8;
            controls.append (_play_btn);
            foreach (var button in new Gtk.Widget[] { random_btn, _add_btn, _edit_btn, _more_btn }) {
                button.valign = Gtk.Align.CENTER;
                button.add_css_class ("flat");
                controls.append (button);
            }

            var texts = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            texts.hexpand = true;
            texts.valign = Gtk.Align.END;
            texts.append (_title);
            texts.append (_info);
            texts.append (controls);

            var hero = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 20);
            hero.append (_cover);
            hero.append (texts);
            append (hero);

            update ();

            var added_id = app.playlist_added.connect (on_playlist_changed);
            var cover_id = app.playlist_cover_changed.connect (on_playlist_changed);
            destroy.connect (() => {
                app.disconnect (added_id);
                app.disconnect (cover_id);
            });
        }

        /** Show pause while this playlist is playing, play otherwise (also while it is paused) */
        public void update_play_button () {
            var playing = _app.player.playing && query_active (_playlist);
            _play_btn.icon_name = playing ? "media-playback-pause-symbolic" : "media-playback-start-symbolic";
            _play_btn.tooltip_text = playing ? _("Pause") : _("Play");
        }

        private void on_play_clicked () {
            if (query_active (_playlist)) {
                //  Already loaded in the player: a normal play/pause, it must not start over
                _app.play_pause ();
            } else {
                play ();
            }
        }

        public void set_more_menu (MenuModel? menu) {
            if (menu != null)
                _more_btn.menu_model = (!) menu;
            _more_btn.visible = menu != null;
        }

        private void on_playlist_changed (Playlist playlist) {
            if (strcmp (playlist.list_uri, _playlist.list_uri) == 0) {
                _playlist = playlist;
                update ();
            }
        }

        private void update () {
            var playlist = _playlist;
            var saved = playlist.list_uri.length > 0;
            _add_btn.visible = saved;
            _edit_btn.visible = saved;
            _title.label = playlist.title;
            _title.tooltip_text = playlist.title;

            //  number of songs now, the total length follows when it is known
            var count = (int) playlist.length;
            var text = ngettext ("%d song", "%d songs", count).printf (count);
            _info.label = text;
            var generation = ++_generation;
            var uris = new GenericArray<string> (playlist.items.length);
            foreach (var music in playlist.items) {
                if (music.uri.has_prefix ("file://"))
                    uris.add (music.uri);
            }
            var lengths = SongLengths.get_default ();
            lengths.total_seconds.begin (uris, (obj, res) => {
                var seconds = lengths.total_seconds.end (res);
                if (generation == _generation && seconds > 0)
                    _info.label = text + " • " + format_length (seconds);
            });

            //  the custom preview image if there is one, otherwise the default cover as in base Gapless
            var thumbnailer = _app.thumbnailer;
            var paintable = thumbnailer.find (playlist, Thumbnailer.GRID_SIZE);
            if (paintable != null) {
                _cover.paintable = (!) paintable;
                return;
            }
            _cover.clear ();
            _cover.pixel_size = COVER_SIZE;
            thumbnailer.load_async.begin (playlist, Thumbnailer.GRID_SIZE, (obj, res) => {
                var loaded = thumbnailer.load_async.end (res);
                if (loaded != null && generation == _generation) {
                    _cover.paintable = (!) loaded;
                } else if (loaded == null) {
                    //  another list is loading the same cover right now, take it from the cache soon
                    Timeout.add (300, () => {
                        var cached = thumbnailer.find (playlist, Thumbnailer.GRID_SIZE);
                        if (cached != null && generation == _generation)
                            _cover.paintable = (!) cached;
                        return false;
                    });
                }
            });
        }

        private static string format_length (int seconds) {
            var hours = seconds / 3600;
            var minutes = (seconds % 3600) / 60;
            if (hours > 0)
                return _("%d hr %d min").printf (hours, minutes);
            return _("%d min %d sec").printf (minutes, seconds % 60);
        }

        /*  ---- add songs ---- */

        private async void add_songs () {
            var files = yield choose_songs (get_root () as Gtk.Window);
            if (files.length == 0)
                return;
            var playlist = _playlist;
            var loaded = new GenericArray<Music> (files.length);
            yield _app.loader.load_files_async (files, loaded, false, false);
            var before = playlist.length;
            foreach (var music in loaded)
                playlist.add_music (music);
            if (playlist.length > before)
                yield _app.add_playlist_to_file_async (playlist, false);
        }

        private static async File[] choose_songs (Gtk.Window? parent) {
            var filter = new Gtk.FileFilter ();
            filter.name = _("Music Files");
            filter.add_mime_type ("audio/*");
            File[] result = {};
#if GTK_4_10
            var filters = new ListStore (typeof (Gtk.FileFilter));
            filters.append (filter);
            var dialog = new Gtk.FileDialog ();
            dialog.title = _("Add Songs");
            dialog.filters = filters;
            dialog.set_default_filter (filter);
            dialog.modal = true;
            try {
                //  declared nullable or not, depending on the GTK version
                ListModel? list = yield dialog.open_multiple (parent, null);
                if (list != null) {
                    var model = (!) list;
                    for (var i = 0; i < model.get_n_items (); i++) {
                        var file = model.get_item (i) as File;
                        if (file != null)
                            result += (!) file;
                    }
                }
            } catch (Error e) {
            }
            return result;
#else
            var chooser = new Gtk.FileChooserNative (_("Add Songs"), parent, Gtk.FileChooserAction.OPEN, null, null);
            chooser.modal = true;
            chooser.select_multiple = true;
            chooser.add_filter (filter);
            chooser.response.connect ((id) => {
                if (id == Gtk.ResponseType.ACCEPT) {
                    var list = chooser.get_files ();
                    for (var i = 0; i < list.get_n_items (); i++) {
                        var file = list.get_item (i) as File;
                        if (file != null)
                            result += (!) file;
                    }
                }
                Idle.add (choose_songs.callback);
            });
            chooser.show ();
            yield;
            return result;
#endif
        }

        /*  ---- edit name and preview image ---- */

        private void show_edit_dialog () {
            var playlist = _playlist;
            var dialog = new Adw.MessageDialog (get_root () as Gtk.Window, _("Edit Playlist Details"), null);

            var entry = new Gtk.Entry ();
            entry.text = playlist.title;
            entry.placeholder_text = _("Playlist name");
            entry.activates_default = true;

            var choose_btn = new Gtk.Button.with_label (_("Choose Preview Image…"));
            choose_btn.clicked.connect (() => choose_image.begin (playlist));
            var remove_btn = new Gtk.Button.with_label (_("Remove Preview Image"));
            remove_btn.sensitive = find_playlist_image (playlist.list_uri) != null;
            remove_btn.clicked.connect (() => {
                try {
                    remove_playlist_image (playlist.list_uri);
                } catch (Error e) {
                    Window.get_default ()?.show_toast (e.message);
                }
                image_changed (playlist);
                remove_btn.sensitive = false;
            });
            var image_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            image_row.homogeneous = true;
            image_row.append (choose_btn);
            image_row.append (remove_btn);

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            box.append (entry);
            box.append (image_row);
            dialog.set_extra_child (box);
            dialog.add_response ("cancel", _("_Cancel"));
            dialog.add_response ("save", _("_Save"));
            dialog.set_response_appearance ("save", Adw.ResponseAppearance.SUGGESTED);
            dialog.default_response = "save";
            dialog.close_response = "cancel";
            dialog.response.connect ((response) => {
                var title = entry.text.strip ();
                if (response != "save" || title.length == 0 || title == playlist.title)
                    return;
                _app.rename_playlist_async.begin (playlist, title, (obj, res) => {
                    if (!_app.rename_playlist_async.end (res))
                        Window.get_default ()?.show_toast (_("Cannot rename the playlist"));
                });
            });
            dialog.present ();
            entry.grab_focus ();
        }

        private async void choose_image (Playlist playlist) {
            var filter = new Gtk.FileFilter ();
            filter.name = _("Images");
            filter.add_mime_type ("image/jpeg");
            filter.add_mime_type ("image/png");
            filter.add_mime_type ("image/webp");
            var source = yield PlaylistSidebar.show_open_image_dialog (get_root () as Gtk.Window, filter);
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
                Window.get_default ()?.show_toast (_("Cannot set the preview image: %s").printf ((!) error));
            image_changed (playlist);
        }

        private void image_changed (Playlist playlist) {
            playlist.update_custom_image ();
            _app.playlist_cover_changed (playlist);
        }
    }

    /** Song lengths are not stored in the music library, so they are read once and remembered. */
    public class SongLengths : Object {
        private static SongLengths? _instance = null;

        public static SongLengths get_default () {
            if (_instance == null)
                _instance = new SongLengths ();
            return (!) _instance;
        }

        private HashTable<string, int> _seconds = new HashTable<string, int> (str_hash, str_equal);

        public async int total_seconds (GenericArray<string> uris) {
            return yield run_async<int> (() => {
                var total = 0;
                foreach (var uri in uris) {
                    var seconds = -1;
                    lock (_seconds) {
                        if (_seconds.contains (uri))
                            seconds = _seconds[uri];
                    }
                    if (seconds < 0) {
                        seconds = read_seconds (uri);
                        lock (_seconds) {
                            _seconds[uri] = seconds;
                        }
                    }
                    total += seconds;
                }
                return total;
            });
        }

        //  Pause a playbin on the file until it is ready, then ask it for the duration
        private static int read_seconds (string uri) {
            var playbin0 = Gst.ElementFactory.make ("playbin", null);
            var audio_sink = Gst.ElementFactory.make ("fakesink", null);
            var video_sink = Gst.ElementFactory.make ("fakesink", null);
            if (playbin0 == null || audio_sink == null || video_sink == null)
                return 0;
            var playbin = (!) playbin0;
            playbin.set ("uri", uri, "audio-sink", (!) audio_sink, "video-sink", (!) video_sink, null);
            playbin.set_state (Gst.State.PAUSED);
            var bus = playbin.get_bus ();
            if (bus != null)
                ((!) bus).timed_pop_filtered (5 * Gst.SECOND, Gst.MessageType.ASYNC_DONE | Gst.MessageType.ERROR);
            int64 duration = 0;
            playbin.query_duration (Gst.Format.TIME, out duration);
            playbin.set_state (Gst.State.NULL);
            return duration > 0 ? (int) (duration / Gst.SECOND) : 0;
        }
    }
}
