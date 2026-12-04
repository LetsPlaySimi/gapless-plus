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
    }

    public class SyncPlan : Object {
        public GenericArray<SyncItem> to_upload = new GenericArray<SyncItem> ();
        public GenericArray<SyncItem> to_pull = new GenericArray<SyncItem> ();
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
        return Path.build_filename (Environment.get_home_dir (), "music");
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
            var attrs = FileAttribute.STANDARD_NAME + "," + FileAttribute.STANDARD_TYPE + "," + FileAttribute.STANDARD_SIZE;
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
