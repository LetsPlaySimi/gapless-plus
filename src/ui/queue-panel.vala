namespace G4 {

    /**
     * The songs that will play after the current one.
     *
     * It follows `Application.current_list`, which is the list the player really walks through,
     * so what is shown here is exactly what plays next (a search filter on the "Playing" page is respected).
     */
    public class UpcomingModel : Object, ListModel {
        private Application _app;
        private ListModel _source;
        private uint _offset = 0;       // index in the source of the first upcoming song
        private uint _source_count = 0;
        private uint _count = 0;        // number of items reported to the views

        public UpcomingModel (Application app) {
            _app = app;
            _source = app.current_list;
            _offset = compute_offset ();
            _source_count = _source.get_n_items ();
            _count = _source_count > _offset ? _source_count - _offset : 0;
            _source.items_changed.connect (() => refresh (false));
            app.index_changed.connect (() => refresh (true));
        }

        /** Index in `Application.current_list` of the item at `position` of this model. */
        public uint get_source_index (uint position) {
            return _offset + position;
        }

        public Object? get_item (uint position) {
            return _source.get_item (_offset + position);
        }

        public Type get_item_type () {
            return typeof (Music);
        }

        public uint get_n_items () {
            return _count;
        }

        private uint compute_offset () {
            var music = _app.current_music;
            if (music == null)
                return 0;
            //  -1 (not found) becomes 0, so everything is "upcoming"
            return find_item_in_model (_source, music, int.max (0, _app.current_item)) + 1;
        }

        private void refresh (bool index_only) {
            var offset = compute_offset ();
            var source_count = _source.get_n_items ();
            var count = source_count > offset ? source_count - offset : 0;
            if (index_only && source_count == _source_count) {
                if (offset == _offset)
                    return;
                if (offset == _offset + 1 && count + 1 == _count) {
                    //  the usual case: the next song started playing, so it leaves the list
                    _offset = offset;
                    _count = count;
                    items_changed (0, 1, 0);
                    return;
                }
            }
            var removed = _count;
            _offset = offset;
            _source_count = source_count;
            _count = count;
            if (removed != 0 || count != 0)
                items_changed (0, removed, count);
        }
    }

    /** A title row of the queue: "Next in queue" or "Next from: ...". */
    public class QueueHeader : Object {
        public string title { get; private set; }
        public uint count { get; private set; }
        public bool clearable { get; private set; }

        public QueueHeader (string title, uint count, bool clearable) {
            this.title = title;
            this.count = count;
            this.clearable = clearable;
        }

        public bool same_as (string title, uint count) {
            return this.title == title && this.count == count;
        }
    }

    /**
     * The queue as it is shown, like the queue of Spotify:
     *
     *   "Next in queue"   (the songs that were added by hand, can be cleared)
     *   ...songs...
     *   "Next from: X"    (the songs that came with the playlist that was started)
     *   ...songs...
     *
     * The application keeps the manually added songs in front of the others, so this only has to count them.
     * A section without songs has no title.
     */
    public class QueueSections : Object, ListModel {
        private Application _app;
        private UpcomingModel _source;
        private uint _manual = 0;       // songs in "Next in queue"
        private uint _auto = 0;         // songs in "Next from"
        private QueueHeader? _manual_header = null;
        private QueueHeader? _auto_header = null;

        public QueueSections (Application app, UpcomingModel source) {
            _app = app;
            _source = source;
            rebuild ();
            _source.items_changed.connect (on_source_changed);
            _app.queue_context_changed.connect (on_context_changed);
        }

        public Object? get_item (uint row) {
            if (row >= get_n_items ())
                return null;
            if (_manual > 0) {
                if (row == 0)
                    return _manual_header;
                if (row <= _manual)
                    return _source.get_item (row - 1);
                row -= _manual + 1;
            }
            if (row == 0)
                return _auto_header;
            return _source.get_item (_manual + row - 1);
        }

        public Type get_item_type () {
            return typeof (Object);
        }

        public uint get_n_items () {
            return count_rows (_manual, _auto);
        }

        /** Index in the upcoming songs of the item at `row`, or -1 if it is a title. */
        public int get_song_index (uint row) {
            if (_manual > 0) {
                if (row == 0)
                    return -1;
                if (row <= _manual)
                    return (int) row - 1;
                row -= _manual + 1;
            }
            if (row == 0)
                return -1;
            return (int) (_manual + row - 1);
        }

        /** The opposite of `get_song_index`. */
        public uint get_song_row (uint song_index) {
            if (song_index < _manual)
                return song_index + 1;
            return (_manual > 0 ? _manual + 1 : 0) + (song_index - _manual) + 1;
        }

        private static uint count_rows (uint manual, uint auto) {
            return (manual > 0 ? manual + 1 : 0) + (auto > 0 ? auto + 1 : 0);
        }

        private string get_auto_title () {
            var context = _app.queue_context;
            if (context != null && ((!)context).length > 0)
                return _("Next from: %s").printf ((!)context);
            return _("Next up");
        }

        //  keep the old title objects when nothing changed, so their rows are not bound again
        private void rebuild () {
            var total = _source.get_n_items ();
            uint manual = 0;
            while (manual < total && _app.is_manually_queued ((Music) _source.get_item (manual)))
                manual++;
            _manual = manual;
            _auto = total - manual;

            var title = _("Next in queue");
            if (_manual == 0)
                _manual_header = null;
            else if (_manual_header == null || !((!)_manual_header).same_as (title, _manual))
                _manual_header = new QueueHeader (title, _manual, true);

            title = get_auto_title ();
            if (_auto == 0)
                _auto_header = null;
            else if (_auto_header == null || !((!)_auto_header).same_as (title, _auto))
                _auto_header = new QueueHeader (title, _auto, false);
        }

        private void on_source_changed (uint position, uint removed, uint added) {
            var old_manual = _manual;
            var old_auto = _auto;
            var old_rows = get_n_items ();
            rebuild ();

            if (position == 0 && removed == 1 && added == 0) {
                //  the usual case: the next song started playing. The song leaves its section,
                //  and the title row (which shows the number of songs) is replaced; keep the scroll position.
                var from_manual = old_manual > 0;
                var section_left = from_manual ? _manual : _auto;
                var expected = from_manual ? old_manual - 1 : old_auto - 1;
                var same = from_manual ? _auto == old_auto : _manual == 0;
                if (same && section_left == expected) {
                    items_changed (0, 2, section_left > 0 ? 1 : 0);
                    return;
                }
            }
            items_changed (0, old_rows, get_n_items ());
        }

        private void on_context_changed () {
            var old_header = _auto_header;
            rebuild ();
            if (old_header != _auto_header && _auto_header != null)
                items_changed (_manual > 0 ? _manual + 1 : 0, 1, 1);
        }
    }

    namespace QueueDrop {
        public const string BEFORE = "drop-before";
        public const string AFTER = "drop-after";
    }

    /**
     * One row of the queue: either a song (drag handle, cover, titles and a remove button)
     * or the title of a section.
     */
    public class QueueRow : Gtk.Box {
        private Gtk.Image _handle = new Gtk.Image.from_icon_name ("queue-drag-handle-symbolic");
        private MusicEntry _entry = new MusicEntry (true);
        private Gtk.Button _remove_btn = new Gtk.Button.from_icon_name ("window-close-symbolic");
        private Gtk.Box _header_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        private Gtk.Label _header_title = new Gtk.Label ("");
        private Gtk.Label _header_count = new Gtk.Label ("");
        private Gtk.Button _clear_btn = new Gtk.Button.with_label (_("Clear"));

        public signal void remove_clicked ();
        public signal void clear_clicked ();

        public QueueRow () {
            orientation = Gtk.Orientation.HORIZONTAL;
            add_css_class ("queue-row");

            _handle.margin_start = 10;
            _handle.opacity = 0.5;
            _handle.valign = Gtk.Align.CENTER;
            append (_handle);

            _entry.hexpand = true;
            _entry.width_request = 0; // let the row shrink in a narrow window
            append (_entry);

            _remove_btn.valign = Gtk.Align.CENTER;
            _remove_btn.margin_end = 6;
            _remove_btn.tooltip_text = _("Remove from Queue");
            _remove_btn.add_css_class ("flat");
            _remove_btn.add_css_class ("circular");
            _remove_btn.clicked.connect (() => remove_clicked ());
            append (_remove_btn);

            _header_box.hexpand = true;
            _header_box.margin_start = 6;
            _header_box.margin_top = 8;
            _header_box.margin_bottom = 2;
            _header_box.visible = false;

            _header_title.add_css_class ("heading");
            _header_title.ellipsize = Pango.EllipsizeMode.END;
            _header_title.xalign = 0;
            _header_box.append (_header_title);

            _header_count.hexpand = true;
            _header_count.halign = Gtk.Align.START;
            _header_count.add_css_class ("dim-label");
            _header_box.append (_header_count);

            _clear_btn.tooltip_text = _("Remove the songs that were added to the queue");
            _clear_btn.add_css_class ("flat");
            _clear_btn.clicked.connect (() => clear_clicked ());
            _header_box.append (_clear_btn);
            append (_header_box);
        }

        public MusicEntry entry {
            get {
                return _entry;
            }
        }

        public bool is_header {
            get {
                return _header_box.visible;
            }
        }

        public Music? music {
            get {
                return _entry.music;
            }
        }

        public void show_song () {
            _header_box.visible = false;
            _handle.visible = _entry.visible = _remove_btn.visible = true;
        }

        public void show_header (QueueHeader header) {
            //  rows are reused: forget the song that was shown here
            _entry.music = null;
            _handle.visible = _entry.visible = _remove_btn.visible = false;
            _header_title.label = header.title;
            _header_count.label = ngettext ("%u song", "%u songs", header.count).printf (header.count);
            _clear_btn.visible = header.clearable;
            _header_box.visible = true;
        }

        public void set_drop_marker (string? marker) {
            if (marker != QueueDrop.BEFORE)
                remove_css_class (QueueDrop.BEFORE);
            if (marker != QueueDrop.AFTER)
                remove_css_class (QueueDrop.AFTER);
            if (marker != null && !has_css_class ((!)marker))
                add_css_class ((!)marker);
        }
    }

    /**
     * Spotify-like queue: the playing song, then "Next in queue" (the songs that were added by hand),
     * then "Next from: ..." (the songs that came with the playlist that was started).
     * The songs can be rearranged by dragging them (or with Alt+Up / Alt+Down) and trimmed with the remove buttons.
     * Songs dragged here from the library are added to "Next in queue".
     */
    public class QueuePanel : Gtk.Box {
        private Application _app;
        private UpcomingModel _upcoming;
        private QueueSections _model;
        private Music? _dragging = null;    // the song of this queue that is being dragged, if any
        private Gtk.ListView _list_view;
        private Gtk.ScrolledWindow _scroll = new Gtk.ScrolledWindow ();
        private Gtk.DropControllerMotion _scroll_motion = new Gtk.DropControllerMotion ();
        private Gtk.Stack _stack = new Gtk.Stack ();
        private Gtk.Box _now_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
        private MusicEntry _now_entry = new MusicEntry (false);
        private Gdk.Paintable? _loading_paintable = null;
        private HashTable<Music, QueueRow> _rows = new HashTable<Music, QueueRow> (direct_hash, direct_equal);

        private uint _autoscroll_id = 0;
        private double _autoscroll_speed = 0;

        public QueuePanel (Application app) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            _app = app;
            hexpand = true;
            vexpand = true;

            append (create_now_playing ());

            _upcoming = new UpcomingModel (app);
            _model = new QueueSections (app, _upcoming);
            _model.items_changed.connect (update_state);

            var factory = new Gtk.SignalListItemFactory ();
            factory.setup.connect (on_item_setup);
            factory.bind.connect (on_item_bind);
            factory.unbind.connect (on_item_unbind);

            _list_view = new Gtk.ListView (new Gtk.NoSelection (_model), factory);
            _list_view.single_click_activate = true;
            _list_view.add_css_class ("navigation-sidebar");
            _list_view.activate.connect (on_item_activate);
            _list_view.add_controller (create_key_controller ());

            _scroll.child = _list_view;
            _scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
            _scroll.vexpand = true;
            _scroll.add_controller (create_end_drop_target ());
            _scroll_motion.motion.connect ((x, y) => update_autoscroll (y));
            _scroll_motion.leave.connect (stop_autoscroll);
            _scroll.add_controller (_scroll_motion);

            var empty = new Gtk.Label (_("Nothing is queued after this song.\nDrag songs here to add them."));
            empty.justify = Gtk.Justification.CENTER;
            empty.wrap = true;
            empty.margin_start = empty.margin_end = 16;
            empty.add_css_class ("dim-label");

            _stack.add_named (_scroll, "list");
            _stack.add_named (empty, "empty");
            _stack.vexpand = true;
            append (_stack);

            app.music_changed.connect (on_music_changed);
            app.thumbnail_changed.connect (on_thumbnail_changed);
            on_music_changed (app.current_music);
            update_state ();
        }

        /** The loading placeholder needs the thumbnailer to be ready, so it is created on first use. */
        private Gdk.Paintable get_loading_paintable () {
            if (_loading_paintable == null)
                _loading_paintable = _app.thumbnailer.create_simple_text_paintable ("...", Thumbnailer.ICON_SIZE);
            return (!)_loading_paintable;
        }

        private Gtk.Widget create_now_playing () {
            var title = new Gtk.Label (_("Now playing"));
            title.halign = Gtk.Align.START;
            title.margin_start = 16;
            title.margin_top = 10;
            title.margin_bottom = 2;
            title.add_css_class ("heading");

            _now_entry.width_request = 0;
            _now_entry.margin_start = 6;
            _now_entry.margin_end = 6;
            _now_entry.playing.visible = true;

            _now_box.append (title);
            _now_box.append (_now_entry);
            return _now_box;
        }

        private void update_state () {
            _stack.visible_child_name = _upcoming.get_n_items () > 0 ? "list" : "empty";
        }

        private void on_music_changed (Music? music) {
            _now_box.visible = music != null;
            if (music != null) {
                _now_entry.set_titles ((!)music, SortMode.TITLE);
                load_cover (_now_entry, (!)music);
            }
        }

        private void on_thumbnail_changed (Music music, Gdk.Paintable paintable) {
            if (_rows.contains (music))
                _rows[music].entry.paintable = paintable;
            if (_now_entry.music == music)
                _now_entry.paintable = paintable;
        }

        private void load_cover (MusicEntry entry, Music music) {
            entry.disconnect_first_draw ();
            var paintable = _app.thumbnailer.find (music, Thumbnailer.ICON_SIZE);
            if (paintable != null) {
                entry.paintable = paintable;
            } else {
                entry.paintable = get_loading_paintable ();
                entry.first_draw_handler = entry.cover.first_draw.connect (() => {
                    entry.disconnect_first_draw ();
                    _app.thumbnailer.load_async.begin (music, Thumbnailer.ICON_SIZE, (obj, res) => {
                        var loaded = _app.thumbnailer.load_async.end (res);
                        if (entry.music == music)
                            entry.paintable = loaded;
                    });
                });
            }
        }

        // ---- list items ----

        private void on_item_setup (Object obj) {
            var item = (Gtk.ListItem) obj;
            var row = new QueueRow ();
            row.remove_clicked.connect (() => {
                var music = row.music;
                if (music != null)
                    _app.remove_from_queue ((!)music);
            });
            row.clear_clicked.connect (() => _app.clear_upcoming_queue ());
            item.child = row;
            setup_drag_source (row);
            setup_row_drop_target (row);
        }

        private void on_item_bind (Object obj) {
            var item = (Gtk.ListItem) obj;
            var row = (QueueRow) item.child;
            var header = item.item as QueueHeader;
            //  the titles of the sections are rows of the list too, but can not be played
            item.activatable = item.selectable = header == null;
            if (header != null) {
                row.show_header ((!)header);
                return;
            }
            var music = (Music) item.item;
            row.show_song ();
            row.entry.set_titles (music, SortMode.TITLE);
            load_cover (row.entry, music);
            _rows[music] = row;
        }

        private void on_item_unbind (Object obj) {
            var item = (Gtk.ListItem) obj;
            var row = (QueueRow) item.child;
            row.entry.disconnect_first_draw ();
            row.entry.paintable = null;
            row.set_drop_marker (null);
            var music = row.music;
            if (music != null && _rows[(!)music] == row)
                _rows.remove ((!)music);
        }

        private void on_item_activate (uint position) {
            var index = _model.get_song_index (position);
            if (index < 0)
                return;
            _app.current_item = (int) _upcoming.get_source_index ((uint) index);
            if (!_app.player.playing)
                _app.player.play ();
        }

        // ---- drag and drop ----

        private void setup_drag_source (QueueRow row) {
            var point = Graphene.Point ();
            var source = new Gtk.DragSource ();
            source.actions = Gdk.DragAction.LINK;
            source.prepare.connect ((x, y) => {
                var music = row.music;
                if (music == null)
                    return null;
                point.init ((float) x, (float) y);
                //  same payload as the other lists, so a song can also be dropped on a playlist of the sidebar
                return create_content_provider (to_playlist ({ (!)music }));
            });
            source.drag_begin.connect ((drag) => {
                _dragging = row.music;
                row.add_css_class ("dragging");
                source.set_icon (create_widget_paintable (row, ref point, null, 360), (int) point.x, (int) point.y);
            });
            source.drag_end.connect ((drag, delete_data) => {
                _dragging = null;
                row.remove_css_class ("dragging");
            });
            row.add_controller (source);
        }

        private void setup_row_drop_target (QueueRow row) {
            var target = new Gtk.DropTarget (Type.INVALID, Gdk.DragAction.COPY | Gdk.DragAction.LINK);
            target.set_gtypes ({ typeof (Playlist) });
            target.accept.connect ((drop) => !row.is_header && drop.formats.contain_gtype (typeof (Playlist)));
            target.motion.connect ((x, y) => {
                row.set_drop_marker (y < row.get_height () * 0.5 ? QueueDrop.BEFORE : QueueDrop.AFTER);
                return Gdk.DragAction.LINK;
            });
            target.leave.connect (() => row.set_drop_marker (null));
#if GTK_4_10
            target.drop.connect ((value, x, y) => on_row_drop (row, value, y));
#else
            target.on_drop.connect ((value, x, y) => on_row_drop (row, value, y));
#endif
            row.add_controller (target);
        }

        private Gtk.DropTarget create_end_drop_target () {
            //  the free space below the last song: add to the end of the queue
            var target = new Gtk.DropTarget (Type.INVALID, Gdk.DragAction.COPY | Gdk.DragAction.LINK);
            target.set_gtypes ({ typeof (Playlist) });
            target.accept.connect ((drop) => drop.formats.contain_gtype (typeof (Playlist)));
            target.motion.connect ((x, y) => Gdk.DragAction.LINK);
#if GTK_4_10
            target.drop.connect ((value, x, y) => on_end_drop (value));
#else
            target.on_drop.connect ((value, x, y) => on_end_drop (value));
#endif
            return target;
        }

        private bool on_row_drop (QueueRow row, Value value, double y) {
            stop_autoscroll ();
            row.set_drop_marker (null);
            var music = row.music;
            if (music == null || !value.holds (typeof (Playlist)))
                return false;
            uint position = -1;
            if (!_app.music_queue.find ((!)music, out position))
                return false;
            if (y >= row.get_height () * 0.5)
                position++;
            //  songs from elsewhere are added by hand; a song of this queue that is moved stays where it is dropped
            var manual = _dragging == null || _app.is_manually_queued ((!)music);
            _app.insert_to_queue ((Playlist) value.get_object (), position, false, manual);
            return true;
        }

        private bool on_end_drop (Value value) {
            stop_autoscroll ();
            if (!value.holds (typeof (Playlist)))
                return false;
            //  songs from elsewhere go to the end of "Next in queue". A song of this queue that is dropped
            //  here goes after the last song that is shown (songs hidden by a filter keep their place)
            uint position = -1;
            var manual = true;
            var count = _upcoming.get_n_items ();
            if (_dragging != null && count > 0) {
                var last = (Music) _upcoming.get_item (count - 1);
                uint last_position = -1;
                if (_app.music_queue.find (last, out last_position))
                    position = last_position + 1;
                manual = _app.is_manually_queued (last);
            }
            _app.insert_to_queue ((Playlist) value.get_object (), position, false, manual);
            return true;
        }

        //  GtkListView does not scroll by itself while dragging, which makes long queues hard to rearrange
        private void update_autoscroll (double y) {
            const double ZONE = 56;
            var height = _scroll.get_height ();
            if (y < ZONE)
                _autoscroll_speed = -(2 + (ZONE - y) / ZONE * 16);
            else if (y > height - ZONE)
                _autoscroll_speed = 2 + (y - (height - ZONE)) / ZONE * 16;
            else
                _autoscroll_speed = 0;

            if (_autoscroll_speed != 0 && _autoscroll_id == 0) {
                _autoscroll_id = Timeout.add (16, () => {
                    var adj = _scroll.vadjustment;
                    var max = double.max (adj.lower, adj.upper - adj.page_size);
                    adj.value = (adj.value + _autoscroll_speed).clamp (adj.lower, max);
                    if (_autoscroll_speed == 0 || !_scroll_motion.contains_pointer) {
                        _autoscroll_id = 0;
                        return false;
                    }
                    return true;
                });
            }
        }

        private void stop_autoscroll () {
            _autoscroll_speed = 0;
            if (_autoscroll_id != 0) {
                Source.remove (_autoscroll_id);
                _autoscroll_id = 0;
            }
        }

        // ---- keyboard ----

        private Gtk.EventControllerKey create_key_controller () {
            var key = new Gtk.EventControllerKey ();
            key.key_pressed.connect ((keyval, keycode, state) => {
                var row = find_focused_row ();
                var music = row?.music;
                if (music == null)
                    return false;
                if (keyval == Gdk.Key.Delete) {
                    _app.remove_from_queue ((!)music);
                    return true;
                }
                if ((state & Gdk.ModifierType.ALT_MASK) != 0) {
                    if (keyval == Gdk.Key.Up) {
                        move_by ((!)music, -1);
                        return true;
                    } else if (keyval == Gdk.Key.Down) {
                        move_by ((!)music, 1);
                        return true;
                    }
                }
                return false;
            });
            return key;
        }

        private QueueRow? find_focused_row () {
            var window = _list_view.root as Gtk.Window;
            var widget = window?.get_focus ();
            while (widget != null && widget != _list_view) {
                if (widget is QueueRow)
                    return (QueueRow) widget;
                var child = ((!)widget).get_first_child () as QueueRow;
                if (child != null)
                    return child;
                widget = ((!)widget).get_parent ();
            }
            return null;
        }

        private void move_by (Music music, int delta) {
            var index = find_item_in_model (_upcoming, music);
            var neighbour_index = index + delta;
            if (index < 0 || neighbour_index < 0 || neighbour_index >= (int) _upcoming.get_n_items ())
                return;
            var neighbour = (Music?) _upcoming.get_item (neighbour_index);
            uint position = -1;
            if (neighbour == null || !_app.music_queue.find ((!)neighbour, out position))
                return;
            //  a song can not leave its section this way
            var manual = _app.is_manually_queued (music);
            if (manual != _app.is_manually_queued ((!)neighbour))
                return;
            if (delta > 0)
                position++;
            _app.insert_to_queue (to_playlist ({ music }), position, false, manual);
#if GTK_4_12
            //  keep the keyboard focus on the song that was moved
            _list_view.scroll_to (_model.get_song_row (neighbour_index), Gtk.ListScrollFlags.FOCUS, null);
#endif
        }
    }
}
