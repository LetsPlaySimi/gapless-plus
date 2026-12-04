namespace G4 {

    public enum TransferChoice {
        NONE,       // skip
        ALL,        // transfer every new file
        SELECTED    // transfer only the ticked files
    }

    /** Remote server connection settings (ssh / sftp / ftp) and the local music folder. */
    public class ServerSettingsWindow : Adw.PreferencesWindow {
        private const string[] PROTOCOLS = { "ssh", "sftp", "ftp" };

        private Adw.ComboRow _protocol_row = new Adw.ComboRow ();
        private Adw.EntryRow _host_row = new Adw.EntryRow ();
        private Adw.EntryRow _port_row = new Adw.EntryRow ();
        private Adw.EntryRow _user_row = new Adw.EntryRow ();
        private Adw.EntryRow _path_row = new Adw.EntryRow ();
        private Adw.ActionRow _local_row = new Adw.ActionRow ();
        private Application _app;

        public signal void saved (bool sync_now);

        public ServerSettingsWindow (Application app, Gtk.Window? parent) {
            _app = app;
            this.title = _("Server Settings");
            this.modal = true;
            if (parent != null)
                this.transient_for = (!)parent;
            this.search_enabled = false;
            this.default_width = 480;

            var page = new Adw.PreferencesPage ();

            var server = new Adw.PreferencesGroup ();
            server.title = _("Server");
            server.description = _("Passwords are asked when connecting and never stored. SSH keys and the SSH agent work too.");

            _protocol_row.title = _("Protocol");
            _protocol_row.model = new Gtk.StringList ({ _("SSH"), _("SFTP"), _("FTP") });
            server.add (_protocol_row);

            _host_row.title = _("Host");
            server.add (_host_row);
            _port_row.title = _("Port (empty for default)");
            _port_row.input_purpose = Gtk.InputPurpose.DIGITS;
            server.add (_port_row);
            _user_row.title = _("User name");
            server.add (_user_row);
            _path_row.title = _("Music folder on the server");
            server.add (_path_row);
            page.add (server);

            var local = new Adw.PreferencesGroup ();
            local.title = _("This computer");
            _local_row.title = _("Local music folder");
            var change_btn = new Gtk.Button.with_label (_("Change…"));
            change_btn.valign = Gtk.Align.CENTER;
            change_btn.clicked.connect (() => pick_music_folder (_app, this, (dir) => update_local_row ()));
            _local_row.add_suffix (change_btn);
            local.add (_local_row);
            page.add (local);

            var actions = new Adw.PreferencesGroup ();
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            box.halign = Gtk.Align.END;
            var save_btn = new Gtk.Button.with_label (_("Save"));
            var sync_btn = new Gtk.Button.with_label (_("Save and Sync"));
            sync_btn.add_css_class ("suggested-action");
            save_btn.clicked.connect (() => save (false));
            sync_btn.clicked.connect (() => save (true));
            box.append (save_btn);
            box.append (sync_btn);
            actions.add (box);
            page.add (actions);

            this.add (page);
            load ();
        }

        private void update_local_row () {
            _local_row.subtitle = File.new_for_uri (_app.music_folder).get_parse_name ();
        }

        private void load () {
            var cfg = RemoteConfig.load (_app.settings);
            var index = 0;
            for (var i = 0; i < PROTOCOLS.length; i++) {
                if (PROTOCOLS[i] == cfg.protocol)
                    index = i;
            }
            _protocol_row.selected = index;
            _host_row.text = cfg.host;
            _port_row.text = cfg.port > 0 ? cfg.port.to_string () : "";
            _user_row.text = cfg.user;
            _path_row.text = cfg.path;
            update_local_row ();
        }

        private void save (bool sync_now) {
            var cfg = new RemoteConfig ();
            cfg.protocol = PROTOCOLS[_protocol_row.selected];
            cfg.host = _host_row.text;
            uint port = 0;
            if (_port_row.text.strip ().length > 0 && !uint.try_parse (_port_row.text.strip (), out port)) {
                Window.get_default ()?.show_toast (_("The port must be a number"));
                return;
            }
            cfg.port = port;
            cfg.user = _user_row.text;
            cfg.path = _path_row.text;
            if (sync_now && !cfg.valid) {
                Window.get_default ()?.show_toast (_("Enter a host name first"));
                return;
            }
            cfg.save (_app.settings);
            close ();
            saved (sync_now);
        }
    }

    /** Lets the user pick which new files to transfer: all, none (skip) or only some. */
    public class TransferWindow : Gtk.Window {
        private GenericArray<SyncItem> _items;
        private Gtk.Button _selected_btn = new Gtk.Button ();
        private TransferChoice _choice = TransferChoice.NONE;
        private SourceFunc? _callback = null;
        private GenericArray<Gtk.CheckButton> _checks = new GenericArray<Gtk.CheckButton> ();
        private bool _updating = false;

        public TransferWindow (Gtk.Window? parent, string title, string subtitle, GenericArray<SyncItem> items) {
            _items = items;
            this.title = title;
            this.modal = true;
            if (parent != null)
                this.transient_for = (!)parent;
            this.default_width = 520;
            this.default_height = 560;

            var header = new Gtk.HeaderBar ();
            header.show_title_buttons = false;
            header.title_widget = new Gtk.Label (title);
            this.titlebar = header;

            var skip_btn = new Gtk.Button.with_label (_("Skip"));
            skip_btn.tooltip_text = _("Transfer none of these files");
            skip_btn.clicked.connect (() => finish (TransferChoice.NONE));
            header.pack_start (skip_btn);

            var all_btn = new Gtk.Button.with_label (_("Transfer All"));
            all_btn.clicked.connect (() => finish (TransferChoice.ALL));
            header.pack_end (all_btn);
            _selected_btn.add_css_class ("suggested-action");
            _selected_btn.clicked.connect (() => finish (TransferChoice.SELECTED));
            header.pack_end (_selected_btn);

            var content = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            content.margin_top = content.margin_bottom = 8;
            content.margin_start = content.margin_end = 12;

            var label = new Gtk.Label (subtitle);
            label.wrap = true;
            label.xalign = 0;
            content.append (label);

            var tools = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var select_all = new Gtk.Button.with_label (_("Select All"));
            var select_none = new Gtk.Button.with_label (_("Select None"));
            select_all.add_css_class ("flat");
            select_none.add_css_class ("flat");
            select_all.clicked.connect (() => set_all (true));
            select_none.clicked.connect (() => set_all (false));
            tools.append (select_all);
            tools.append (select_none);
            content.append (tools);

            var list = new Gtk.ListBox ();
            list.selection_mode = Gtk.SelectionMode.NONE;
            list.add_css_class ("boxed-list");
            foreach (var item in items) {
                var row_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
                row_box.margin_top = row_box.margin_bottom = 4;
                row_box.margin_start = row_box.margin_end = 8;
                var check = new Gtk.CheckButton.with_label (item.rel_path);
                check.active = item.selected;
                check.hexpand = true;
                var child_label = check.get_last_child () as Gtk.Label;
                if (child_label != null) {
                    ((!)child_label).ellipsize = Pango.EllipsizeMode.MIDDLE;
                    ((!)child_label).xalign = 0;
                }
                var captured = item;
                check.toggled.connect (() => {
                    captured.selected = check.active;
                    update_selected_label ();
                });
                _checks.add (check);
                row_box.append (check);
                var info = new Gtk.Label (item.is_playlist ? _("Playlist") : format_size (item.size));
                info.add_css_class ("dim-label");
                info.add_css_class ("caption");
                row_box.append (info);
                list.append (row_box);
            }
            var scroll = new Gtk.ScrolledWindow ();
            scroll.vexpand = true;
            scroll.child = list;
            content.append (scroll);

            this.child = content;
            update_selected_label ();
        }

        public async TransferChoice choose () {
            _callback = choose.callback;
            present ();
            yield;
            return _choice;
        }

        public override bool close_request () {
            //  closing the window counts as "skip"
            finish (TransferChoice.NONE, false);
            return false;
        }

        private void finish (TransferChoice choice, bool close_window = true) {
            if (_callback == null)
                return;
            _choice = choice;
            var cb = (owned) _callback;
            _callback = null;
            if (close_window)
                close ();
            cb ();
        }

        private void set_all (bool value) {
            _updating = true;
            foreach (var check in _checks)
                check.active = value;
            _updating = false;
            update_selected_label ();
        }

        private void update_selected_label () {
            if (_updating)
                return;
            var count = 0;
            foreach (var item in _items) {
                if (item.selected)
                    count++;
            }
            _selected_btn.label = _("Transfer Selected (%d)").printf (count);
            _selected_btn.sensitive = count > 0;
        }
    }

    public class ProgressWindow : Gtk.Window {
        private Gtk.Label _label = new Gtk.Label ("");
        private Gtk.ProgressBar _bar = new Gtk.ProgressBar ();

        public ProgressWindow (Gtk.Window? parent, Cancellable cancellable) {
            this.modal = true;
            this.resizable = false;
            this.deletable = false;
            this.default_width = 420;
            if (parent != null)
                this.transient_for = (!)parent;

            var header = new Gtk.HeaderBar ();
            header.show_title_buttons = false;
            header.title_widget = new Gtk.Label (_("Syncing"));
            this.titlebar = header;

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 10);
            box.margin_top = box.margin_bottom = 16;
            box.margin_start = box.margin_end = 16;
            _label.wrap = true;
            _label.ellipsize = Pango.EllipsizeMode.MIDDLE;
            _label.xalign = 0;
            box.append (_label);
            box.append (_bar);
            var cancel = new Gtk.Button.with_label (_("Cancel"));
            cancel.halign = Gtk.Align.END;
            cancel.clicked.connect (() => cancellable.cancel ());
            box.append (cancel);
            this.child = box;
        }

        public void update (string message, double fraction = -1) {
            _label.label = message;
            if (fraction >= 0)
                _bar.fraction = fraction;
            else
                _bar.pulse ();
        }
    }

    /** Runs the connect → compare → upload → pull flow. */
    public class SyncController : Object {
        private Application _app;
        private Window _win;
        private bool _busy = false;

        public SyncController (Application app, Window win) {
            _app = app;
            _win = win;
        }

        public void show_settings () {
            var dialog = new ServerSettingsWindow (_app, _win);
            dialog.saved.connect ((sync_now) => {
                if (sync_now)
                    sync_now_internal ();
            });
            dialog.present ();
        }

        public void sync_now () {
            var cfg = RemoteConfig.load (_app.settings);
            if (!cfg.valid) {
                show_settings ();
                return;
            }
            sync_now_internal ();
        }

        private void sync_now_internal () {
            if (_busy)
                return;
            sync_async.begin ((obj, res) => sync_async.end (res));
        }

        private async void sync_async () {
            _busy = true;
            var cancel = new Cancellable ();
            var progress = new ProgressWindow (_win, cancel);
            var sync = new RemoteSync (_win);
            sync.progress.connect ((message, fraction) => progress.update (message, fraction));
            try {
                var cfg = RemoteConfig.load (_app.settings);
                var local = File.new_for_uri (_app.music_folder);
                var remote = File.new_for_uri (cfg.build_uri ());

                progress.update (_("Connecting to %s…").printf (cfg.host));
                progress.present ();
                yield sync.connect_async (remote, cancel);

                progress.update (_("Comparing folders…"));
                var local_items = yield sync.scan_async (local, cancel);
                var remote_items = yield sync.scan_async (remote, cancel);
                var plan = RemoteSync.compare (local_items, remote_items);
                progress.update (_("Checking playlists for changes…"));
                yield sync.find_conflicts_async (plan, local, remote, local_items, remote_items, cancel);
                progress.close ();

                //  0. playlists that exist on both sides but differ
                var replaced_local = yield resolve_conflicts (sync, plan.conflicts, local, remote, cancel);

                //  1. new local files → server
                yield run_phase (sync, plan.to_upload, local, remote, true, cfg, cancel);

                //  2. new server files → this computer
                var pulled = yield run_phase (sync, plan.to_pull, remote, local, false, cfg, cancel);
                if (pulled || replaced_local)
                    _app.reload_library ();
            } catch (Error e) {
                progress.close ();
                if (!(e is IOError.CANCELLED))
                    _win.show_toast (_("Sync failed: %s").printf (e.message));
            }
            progress.close ();
            _busy = false;
        }

        /** Ask about each changed playlist. Returns true if a local file was replaced. */
        private async bool resolve_conflicts (RemoteSync sync, GenericArray<PlaylistConflict> conflicts,
                                              File local, File remote, Cancellable cancel) {
            var replaced_local = false;
            var replaced_remote = 0;
            var remembered = ConflictChoice.SKIP;
            var apply_all = false;
            for (var i = 0; i < conflicts.length; i++) {
                var conflict = conflicts[i];
                var choice = remembered;
                if (!apply_all) {
                    var window = new ConflictWindow (_win, conflict, conflicts.length - i - 1);
                    choice = yield window.choose ();
                    if (window.apply_to_all) {
                        apply_all = true;
                        remembered = choice;
                    }
                }

                //  work out the direction: +1 = this computer → server, -1 = server → this computer
                var direction = 0;
                switch (choice) {
                    case ConflictChoice.USE_NEWER:
                        direction = conflict.newer;
                        break;
                    case ConflictChoice.KEEP_LOCAL:
                        direction = 1;
                        break;
                    case ConflictChoice.KEEP_SERVER:
                        direction = -1;
                        break;
                    default:
                        break;
                }
                if (direction > 0) {
                    if (yield sync.overwrite_async (local, remote, conflict.rel_path, cancel))
                        replaced_remote++;
                } else if (direction < 0) {
                    if (yield sync.overwrite_async (remote, local, conflict.rel_path, cancel))
                        replaced_local = true;
                }
            }
            if (replaced_remote > 0)
                _win.show_toast (ngettext ("Updated %d playlist on the server", "Updated %d playlists on the server", replaced_remote).printf (replaced_remote));
            return replaced_local;
        }

        private async bool run_phase (RemoteSync sync, GenericArray<SyncItem> items, File from, File to,
                                      bool upload, RemoteConfig cfg, Cancellable cancel) {
            if (items.length == 0) {
                _win.show_toast (upload ? _("No new files to upload") : _("No new files on the server"));
                return false;
            }

            var title = upload ? _("Upload to Server") : _("Download from Server");
            var subtitle = upload
                ? ngettext ("%d new file on this computer is not on %s yet.",
                            "%d new files on this computer are not on %s yet.", items.length).printf (items.length, cfg.host)
                : ngettext ("%d new file on %s is not on this computer yet.",
                            "%d new files on %s are not on this computer yet.", items.length).printf (items.length, cfg.host);

            var dialog = new TransferWindow (_win, title, subtitle, items);
            var choice = yield dialog.choose ();

            var selected = new GenericArray<SyncItem> ();
            foreach (var item in items) {
                if (choice == TransferChoice.ALL || (choice == TransferChoice.SELECTED && item.selected))
                    selected.add (item);
            }
            if (selected.length == 0)
                return false;

            var progress = new ProgressWindow (_win, cancel);
            var handler = sync.progress.connect ((message, fraction) => progress.update (message, fraction));
            progress.present ();
            var failures = yield sync.transfer_async (from, to, selected, upload ? _("Uploading") : _("Downloading"), cancel);
            sync.disconnect (handler);
            progress.close ();

            var done = selected.length - failures;
            if (failures > 0)
                _win.show_toast (_("%d transferred, %d failed").printf (done, failures));
            else
                _win.show_toast (upload ? _("Uploaded %d files").printf (done) : _("Downloaded %d files").printf (done));
            return done > 0;
        }
    }
}
