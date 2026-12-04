namespace G4 {

    public enum ConflictChoice {
        SKIP,           // leave both copies as they are
        USE_NEWER,      // load the newer copy over the older one
        KEEP_LOCAL,     // this computer's copy replaces the server's
        KEEP_SERVER     // the server's copy replaces this computer's
    }

    public string format_sync_time (int64 timestamp) {
        if (timestamp <= 0)
            return _("unknown");
        return new DateTime.from_unix_local (timestamp).format ("%x %X");
    }

    /** Asks what to do with a playlist that differs between this computer and the server. */
    public class ConflictWindow : Gtk.Window {
        private PlaylistConflict _conflict;
        private ConflictChoice _choice = ConflictChoice.SKIP;
        private SourceFunc? _callback = null;
        private Gtk.CheckButton _all_check;
        private Gtk.Revealer _diff_revealer = new Gtk.Revealer ();

        public bool apply_to_all { get; private set; default = false; }

        public ConflictWindow (Gtk.Window? parent, PlaylistConflict conflict, int remaining) {
            _conflict = conflict;
            this.title = _("Playlist Changed");
            this.modal = true;
            if (parent != null)
                this.transient_for = (!)parent;
            this.default_width = 520;
            this.default_height = -1;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            box.margin_top = box.margin_bottom = 16;
            box.margin_start = box.margin_end = 16;

            var name = new Gtk.Label (conflict.rel_path);
            name.add_css_class ("title-3");
            name.xalign = 0;
            name.wrap = true;
            box.append (name);

            var newer = conflict.newer;
            var summary = newer > 0 ? _("The copy on this computer is newer.")
                        : newer < 0 ? _("The copy on the server is newer.")
                        : _("Both copies have the same time, so the newer one can't be told.");
            var info = new Gtk.Label ("%s\n\n%s: %s\n%s: %s".printf (
                summary,
                _("This computer"), format_sync_time (conflict.local_time),
                _("Server"), format_sync_time (conflict.remote_time)));
            info.xalign = 0;
            info.wrap = true;
            box.append (info);

            var diff_btn = new Gtk.ToggleButton.with_label (_("Show Differences"));
            diff_btn.halign = Gtk.Align.START;
            diff_btn.bind_property ("active", _diff_revealer, "reveal-child");
            box.append (diff_btn);

            _diff_revealer.child = create_diff_view ();
            box.append (_diff_revealer);

            if (remaining > 0) {
                _all_check = new Gtk.CheckButton.with_label (
                    ngettext ("Do the same for the %d other changed playlist",
                              "Do the same for the %d other changed playlists", remaining).printf (remaining));
            } else {
                _all_check = new Gtk.CheckButton ();
                _all_check.visible = false;
            }
            box.append (_all_check);

            var buttons = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            buttons.halign = Gtk.Align.END;
            buttons.margin_top = 6;
            var skip = new Gtk.Button.with_label (_("Skip"));
            skip.clicked.connect (() => finish (ConflictChoice.SKIP));
            var keep_local = new Gtk.Button.with_label (_("Keep This Computer's"));
            keep_local.clicked.connect (() => finish (ConflictChoice.KEEP_LOCAL));
            var keep_server = new Gtk.Button.with_label (_("Keep Server's"));
            keep_server.clicked.connect (() => finish (ConflictChoice.KEEP_SERVER));
            var use_newer = new Gtk.Button.with_label (newer > 0 ? _("Use Newer (This Computer)") : _("Use Newer (Server)"));
            use_newer.add_css_class ("suggested-action");
            use_newer.sensitive = newer != 0;
            use_newer.clicked.connect (() => finish (ConflictChoice.USE_NEWER));
            buttons.append (skip);
            buttons.append (keep_local);
            buttons.append (keep_server);
            buttons.append (use_newer);
            box.append (buttons);

            this.child = box;
        }

        private Gtk.Widget create_diff_view () {
            var view = new Gtk.TextView ();
            view.editable = false;
            view.cursor_visible = false;
            view.monospace = true;
            view.wrap_mode = Gtk.WrapMode.WORD_CHAR;
            var buffer = view.buffer;
            var removed = buffer.create_tag ("removed", null);
            removed.foreground = "#c01c28";
            var added = buffer.create_tag ("added", null);
            added.foreground = "#26a269";

            //  "-" = only on this computer, "+" = only on the server
            var lines = build_line_diff (_conflict.local_text, _conflict.remote_text);
            foreach (var line in lines) {
                var l = (!) line;
                if (l.text.strip ().has_prefix (PLAYLIST_TIMESTAMP_TAG) && l.kind == ' ')
                    continue;
                Gtk.TextIter end;
                buffer.get_end_iter (out end);
                var prefix = l.kind == ' ' ? "  " : "%c ".printf (l.kind);
                var text = prefix + l.text + "\n";
                if (l.kind == '-')
                    buffer.insert_with_tags (ref end, text, -1, removed);
                else if (l.kind == '+')
                    buffer.insert_with_tags (ref end, text, -1, added);
                else
                    buffer.insert (ref end, text, -1);
            }

            var legend = new Gtk.Label (_("− only on this computer     + only on the server"));
            legend.add_css_class ("dim-label");
            legend.add_css_class ("caption");
            legend.xalign = 0;

            var scroll = new Gtk.ScrolledWindow ();
            scroll.min_content_height = 200;
            scroll.max_content_height = 320;
            scroll.propagate_natural_height = true;
            scroll.child = view;
            scroll.add_css_class ("card");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            box.append (legend);
            box.append (scroll);
            return box;
        }

        public async ConflictChoice choose () {
            _callback = choose.callback;
            present ();
            yield;
            return _choice;
        }

        public override bool close_request () {
            finish (ConflictChoice.SKIP, false);
            return false;
        }

        private void finish (ConflictChoice choice, bool close_window = true) {
            if (_callback == null)
                return;
            _choice = choice;
            apply_to_all = _all_check.active;
            var cb = (owned) _callback;
            _callback = null;
            if (close_window)
                close ();
            cb ();
        }
    }
}
