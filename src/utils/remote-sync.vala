namespace G4 {

    /**
     * Connection settings for a remote music server.
     * Transport is provided by GIO/GVfs, so sftp/ssh/ftp work wherever
     * gvfs-backends is installed. Passwords are never written to GSettings:
     * the GTK mount operation prompts for them (SSH keys / agent also work).
     */
    public class RemoteConfig : Object {
        public string protocol = "sftp";   // "sftp", "ssh" or "ftp"
        public string host = "";
        public uint port = 0;              // 0 = protocol default
        public string user = "";
        public string path = "/music";

        public bool valid {
            get {
                return host.strip ().length > 0;
            }
        }

        public static RemoteConfig load (Settings settings) {
            var cfg = new RemoteConfig ();
            cfg.protocol = settings.get_string ("remote-protocol");
            cfg.host = settings.get_string ("remote-host");
            cfg.port = settings.get_uint ("remote-port");
            cfg.user = settings.get_string ("remote-user");
            cfg.path = settings.get_string ("remote-path");
            return cfg;
        }

        public void save (Settings settings) {
            settings.set_string ("remote-protocol", protocol);
            settings.set_string ("remote-host", host.strip ());
            settings.set_uint ("remote-port", port);
            settings.set_string ("remote-user", user.strip ());
            settings.set_string ("remote-path", path.strip ());
        }

        public string build_uri () {
            //  GVfs names the SSH file transfer backend "sftp" (with "ssh" as an alias)
            var scheme = protocol == "ftp" ? "ftp" : "sftp";
            var uri = new StringBuilder (scheme + "://");
            if (user.strip ().length > 0)
                uri.append (Uri.escape_string (user.strip (), null, false) + "@");
            uri.append (host.strip ());
            if (port > 0)
                uri.append (":%u".printf (port));
            var p = path.strip ();
            if (!p.has_prefix ("/"))
                p = "/" + p;
            uri.append (p);
            return uri.str;
        }
    }

    public class SyncItem : Object {
        public string rel_path { get; set; default = ""; }
        public int64 size { get; set; default = 0; }
        public bool is_playlist { get; set; default = false; }
        public bool selected { get; set; default = true; }
        public int64 modified { get; set; default = 0; }   // file modification time (unix)
    }

    /** The same playlist exists on both sides with different content. */
    public class PlaylistConflict : Object {
        public string rel_path { get; set; default = ""; }
        public string local_text { get; set; default = ""; }
        public string remote_text { get; set; default = ""; }
        public int64 local_time { get; set; default = 0; }
        public int64 remote_time { get; set; default = 0; }

        /** 1 = this computer is newer, -1 = the server is newer, 0 = same time */
        public int newer {
            get {
                return local_time > remote_time ? 1 : (local_time < remote_time ? -1 : 0);
            }
        }
    }

    public class SyncPlan : Object {
        public GenericArray<SyncItem> to_upload = new GenericArray<SyncItem> ();
        public GenericArray<SyncItem> to_pull = new GenericArray<SyncItem> ();
        public GenericArray<PlaylistConflict> conflicts = new GenericArray<PlaylistConflict> ();
    }

    public struct DiffLine {
        public char kind;     // ' ' same, '-' only on this computer, '+' only on the server
        public string text;
    }

    /** Line based diff (longest common subsequence) between two texts. */
    public GenericArray<DiffLine?> build_line_diff (string a, string b) {
        var la = a.replace ("\r\n", "\n").split ("\n");
        var lb = b.replace ("\r\n", "\n").split ("\n");
        var result = new GenericArray<DiffLine?> ();
        var n = la.length, m = lb.length;
        if ((int64) n * m > 4000000) {
            //  too large for a table: show both versions
            foreach (var l in la) result.add ({ '-', l });
            foreach (var l in lb) result.add ({ '+', l });
            return result;
        }
        var table = new int[(n + 1) * (m + 1)];
        for (var i = n - 1; i >= 0; i--) {
            for (var j = m - 1; j >= 0; j--) {
                table[i * (m + 1) + j] = la[i] == lb[j]
                    ? table[(i + 1) * (m + 1) + j + 1] + 1
                    : int.max (table[(i + 1) * (m + 1) + j], table[i * (m + 1) + j + 1]);
            }
        }
        int x = 0, y = 0;
        while (x < n && y < m) {
            if (la[x] == lb[y]) {
                result.add ({ ' ', la[x] }); x++; y++;
            } else if (table[(x + 1) * (m + 1) + y] >= table[x * (m + 1) + y + 1]) {
                result.add ({ '-', la[x] }); x++;
            } else {
                result.add ({ '+', lb[y] }); y++;
            }
        }
        while (x < n) result.add ({ '-', la[x++] });
        while (y < m) result.add ({ '+', lb[y++] });
        return result;
    }

    public const string[] SYNC_AUDIO_EXTS = {
        "mp3", "flac", "ogg", "oga", "opus", "wav", "m4a", "aac",
        "wma", "ape", "mka", "mpc", "wv", "aif", "aiff"
    };
    public const string[] SYNC_PLAYLIST_EXTS = { "m3u", "m3u8", "pls" };

    /** 0 = not a syncable file, 1 = audio, 2 = playlist */
    public int sync_file_kind (string name) {
        var dot = name.last_index_of_char ('.');
        if (dot < 0 || dot == name.length - 1)
            return 0;
        var ext = name.substring (dot + 1).down ();
        foreach (var e in SYNC_PLAYLIST_EXTS)
            if (e == ext)
                return 2;
        foreach (var e in SYNC_AUDIO_EXTS)
            if (e == ext)
                return 1;
        return 0;
    }

    /** Default local music folder: /home/$USER/music */
    public string default_music_dir () {
        var home_music = Path.build_filename (Environment.get_home_dir (), "music");
        string? xdg_music = (string?) Environment.get_user_special_dir (UserDirectory.MUSIC);
        if (!dir_has_entries (home_music) && xdg_music != null && dir_has_entries ((!) xdg_music))
            return (!) xdg_music;   // e.g. ~/Music, where an existing library usually lives
        return home_music;
    }

    private bool dir_has_entries (string path) {
        try {
            var dir = Dir.open (path);
            return dir.read_name () != null;
        } catch (FileError e) {
            return false;
        }
    }

    public class RemoteSync : Object {
        public signal void progress (string message, double fraction);

        private Gtk.Window? _parent;

        public RemoteSync (Gtk.Window? parent) {
            _parent = parent;
        }

        /** Mount the remote location; prompts for a password through GTK if required. */
        public async void connect_async (File remote, Cancellable? cancellable = null) throws Error {
            try {
                yield remote.mount_enclosing_volume (MountMountFlags.NONE,
                                                     new Gtk.MountOperation (_parent), cancellable);
            } catch (IOError e) {
                //  already mounted is fine, and a plain ftp/sftp URI may not need an explicit mount
                if (e.code != IOError.ALREADY_MOUNTED && e.code != IOError.NOT_SUPPORTED)
                    throw e;
            }
            //  make sure the remote folder exists
            if (!remote.query_exists (cancellable)) {
                remote.make_directory_with_parents (cancellable);
            }
        }

        public async HashTable<string, SyncItem> scan_async (File root, Cancellable? cancellable = null) throws Error {
            var table = new HashTable<string, SyncItem> (str_hash, str_equal);
            if (root.query_exists (cancellable))
                yield scan_dir_async (root, root, table, cancellable);
            return table;
        }

        private async void scan_dir_async (File root, File dir, HashTable<string, SyncItem> table,
                                           Cancellable? cancellable) throws Error {
            var attrs = FileAttribute.STANDARD_NAME + "," + FileAttribute.STANDARD_TYPE + "," + FileAttribute.STANDARD_SIZE + "," + FileAttribute.TIME_MODIFIED;
            var enumerator = yield dir.enumerate_children_async (attrs, FileQueryInfoFlags.NONE,
                                                                  Priority.DEFAULT, cancellable);
            while (true) {
                var infos = yield enumerator.next_files_async (64, Priority.DEFAULT, cancellable);
                if (infos.length () == 0)
                    break;
                foreach (var info in infos) {
                    var name = info.get_name ();
                    if (name.has_prefix ("."))
                        continue;
                    var child = dir.get_child (name);
                    if (info.get_file_type () == FileType.DIRECTORY) {
                        yield scan_dir_async (root, child, table, cancellable);
                    } else {
                        var kind = sync_file_kind (name);
                        if (kind == 0)
                            continue;
                        var rel = root.get_relative_path (child);
                        if (rel == null)
                            continue;
                        var item = new SyncItem ();
                        item.rel_path = (!)rel;
                        item.size = info.get_size ();
                        var mtime = info.get_modification_date_time ();
                        item.modified = mtime != null ? ((!)mtime).to_unix () : 0;
                        item.is_playlist = kind == 2;
                        table[item.rel_path] = item;
                    }
                }
            }
            yield enumerator.close_async (Priority.DEFAULT, cancellable);
        }

        /** New files only: local-only files can be uploaded, remote-only files can be pulled. */
        public static SyncPlan compare (HashTable<string, SyncItem> local, HashTable<string, SyncItem> remote) {
            var plan = new SyncPlan ();
            local.foreach ((path, item) => {
                if (!remote.contains (path))
                    plan.to_upload.add (item);
            });
            remote.foreach ((path, item) => {
                if (!local.contains (path))
                    plan.to_pull.add (item);
            });
            plan.to_upload.sort_with_data ((a, b) => strcmp (a.rel_path, b.rel_path));
            plan.to_pull.sort_with_data ((a, b) => strcmp (a.rel_path, b.rel_path));
            return plan;
        }

        /**
         * Playlists (.m3u/.m3u8) that exist on both sides but differ. The time of each copy is the
         * "#LASTCHANGE:" line in the file, falling back to the file modification time.
         */
        public async void find_conflicts_async (SyncPlan plan, File local_root, File remote_root,
                                                HashTable<string, SyncItem> local, HashTable<string, SyncItem> remote,
                                                Cancellable? cancellable = null) {
            var paths = new GenericArray<string> ();
            local.foreach ((path, item) => {
                var low = path.down ();
                if (item.is_playlist && (low.has_suffix (".m3u") || low.has_suffix (".m3u8")) && remote.contains (path))
                    paths.add (path);
            });
            paths.sort_with_data ((a, b) => strcmp (a, b));
            foreach (var path in paths) {
                try {
                    var lt = yield read_text_async (local_root.resolve_relative_path (path), cancellable);
                    var rt = yield read_text_async (remote_root.resolve_relative_path (path), cancellable);
                    if (strip_playlist_timestamp (lt) == strip_playlist_timestamp (rt))
                        continue;
                    var conflict = new PlaylistConflict ();
                    conflict.rel_path = path;
                    conflict.local_text = lt;
                    conflict.remote_text = rt;
                    var lts = parse_playlist_timestamp (lt);
                    var rts = parse_playlist_timestamp (rt);
                    conflict.local_time = lts > 0 ? lts : local[path].modified;
                    conflict.remote_time = rts > 0 ? rts : remote[path].modified;
                    plan.conflicts.add (conflict);
                } catch (Error e) {
                    warning ("Compare %s failed: %s", path, e.message);
                }
            }
        }

        private async string read_text_async (File file, Cancellable? cancellable) throws Error {
            uint8[] data;
            yield file.load_contents_async (cancellable, out data, null);
            return (string) data;
        }

        /** Replace the copy in `to_root` with the copy in `from_root`. */
        public async bool overwrite_async (File from_root, File to_root, string rel_path, Cancellable? cancellable = null) {
            try {
                var src = from_root.resolve_relative_path (rel_path);
                var dst = to_root.resolve_relative_path (rel_path);
                yield src.copy_async (dst, FileCopyFlags.OVERWRITE, Priority.DEFAULT, cancellable);
                return true;
            } catch (Error e) {
                warning ("Replace %s failed: %s", rel_path, e.message);
                return false;
            }
        }

        /** Copy the given items from one root to another. Returns the number of failures. */
        public async int transfer_async (File from_root, File to_root, GenericArray<SyncItem> items,
                                         string verb, Cancellable? cancellable = null) {
            var failures = 0;
            var total = items.length;
            for (var i = 0; i < total; i++) {
                if (cancellable != null && ((!)cancellable).is_cancelled ())
                    break;
                var item = items[i];
                progress ("%s %s (%d/%d)".printf (verb, item.rel_path, i + 1, total), (double) i / total);
                var src = from_root.resolve_relative_path (item.rel_path);
                var dst = to_root.resolve_relative_path (item.rel_path);
                try {
                    var parent = dst.get_parent ();
                    if (parent != null && !((!)parent).query_exists (cancellable))
                        ((!)parent).make_directory_with_parents (cancellable);
                    yield src.copy_async (dst, FileCopyFlags.NONE, Priority.DEFAULT, cancellable);
                } catch (Error e) {
                    warning ("%s failed for %s: %s", verb, item.rel_path, e.message);
                    failures++;
                }
            }
            progress ("", 1.0);
            return failures;
        }
    }
}
