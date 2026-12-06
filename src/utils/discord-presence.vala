namespace G4 {

    /**
     * Minimal Discord Rich Presence client. It talks to the local Discord app over its
     * unix socket (discord-ipc-N), so no extra library or network access is needed.
     */
    public class DiscordRpc : Object {
        public const int RETRY_INTERVAL_MS = 5000;

        private string _client_id;
        private SocketConnection? _conn = null;
        private bool _ready = false;
        private bool _connecting = false;
        private bool _sending = false;
        private string? _pending = null;
        private int64 _last_attempt = 0;
        private uint _nonce = 0;

        /** Discord closed the connection. */
        public signal void disconnected ();

        public DiscordRpc (string client_id) {
            _client_id = client_id;
        }

        public bool connected {
            get {
                return _ready;
            }
        }

        private static GenericArray<string> candidate_paths () {
            var paths = new GenericArray<string> ();
            var runtime = Environment.get_variable ("XDG_RUNTIME_DIR") ?? "";
            for (var i = 0; i < 10; i++) {
                if (runtime.length > 0) {
                    paths.add (@"$runtime/discord-ipc-$i");
                    paths.add (@"$runtime/app/com.discordapp.Discord/discord-ipc-$i");   // Flatpak
                    paths.add (@"$runtime/snap.discord/discord-ipc-$i");                 // Snap
                }
                paths.add (@"/tmp/discord-ipc-$i");
            }
            return paths;
        }

        public static string json_string (string s, int max_chars = 0) {
            var sb = new StringBuilder ("\"");
            var count = 0;
            for (var i = 0; i < s.length; ) {
                unichar c;
                s.get_next_char (ref i, out c);
                if (max_chars > 0 && ++count > max_chars)
                    break;
                switch (c) {
                    case '"': sb.append ("\\\""); break;
                    case '\\': sb.append ("\\\\"); break;
                    case '\n': sb.append ("\\n"); break;
                    case '\r': sb.append ("\\r"); break;
                    case '\t': sb.append ("\\t"); break;
                    default:
                        if (c < 0x20)
                            sb.append ("\\u%04x".printf ((uint) c));
                        else
                            sb.append_unichar (c);
                        break;
                }
            }
            sb.append_c ('"');
            return sb.str;
        }

        //  Discord needs 2..128 characters for text fields
        private static string field (string s) {
            var t = s.strip ();
            return t.char_count () < 2 ? t + "\u00a0\u00a0" : t;
        }

        public async bool connect_async () {
            if (_ready)
                return true;
            var now = get_monotonic_time () / 1000;
            if (_connecting || (_last_attempt != 0 && now - _last_attempt < RETRY_INTERVAL_MS))
                return false;
            _connecting = true;
            _last_attempt = now;
            foreach (var path in candidate_paths ()) {
                if (!FileUtils.test (path, FileTest.EXISTS))
                    continue;
                try {
                    var conn = yield new SocketClient ().connect_async (new UnixSocketAddress (path));
                    yield write_frame (conn, 0, "{\"v\":1,\"client_id\":%s}".printf (json_string (_client_id)));
                    var reply = yield read_frame (conn);
                    if (reply == null) {
                        conn.close ();   // e.g. an invalid application id
                        continue;
                    }
                    _conn = conn;
                    _ready = true;
                    read_loop.begin (conn);
                    break;
                } catch (Error e) {
                    debug ("Discord IPC %s: %s", path, e.message);
                }
            }
            _connecting = false;
            return _ready;
        }

        /** Show "Listening to …". end <= 0 hides the progress bar. */
        public async void set_listening (string title, string artist, string album, int64 start_ms, int64 end_ms) {
            var sb = new StringBuilder ();
            sb.append ("{\"type\":2,\"status_display_type\":2");
            sb.append (",\"details\":" + json_string (field (title), 128));
            if (artist.strip ().length > 0)
                sb.append (",\"state\":" + json_string (field (artist), 128));
            if (album.strip ().length > 0)
                sb.append (",\"assets\":{\"large_text\":" + json_string (field (album), 128) + "}");
            if (start_ms > 0) {
                sb.append (",\"timestamps\":{\"start\":%lld".printf (start_ms));
                if (end_ms > start_ms)
                    sb.append (",\"end\":%lld".printf (end_ms));
                sb.append ("}");
            }
            sb.append ("}");
            yield send_activity (sb.str);
        }

        public async void clear () {
            if (_ready)
                yield send_activity (null);
        }

        public void close () {
            _ready = false;
            _pending = null;
            try {
                _conn?.close ();
            } catch (Error e) {
            }
            _conn = null;
        }

        private async void send_activity (string? activity_json) {
            if (!_ready && !(yield connect_async ()))
                return;
            var cmd = "{\"cmd\":\"SET_ACTIVITY\",\"args\":{\"pid\":%d%s},\"nonce\":\"%u\"}".printf (
                get_pid (), activity_json != null ? ",\"activity\":" + (!) activity_json : "", ++_nonce);
            if (_sending) {
                _pending = cmd;   // keep only the latest update
                return;
            }
            _sending = true;
            var next = (string?) cmd;
            while (next != null && _ready) {
                try {
                    yield write_frame ((!) _conn, 1, (!) next);
                } catch (Error e) {
                    warning ("Discord update failed: %s", e.message);
                    close ();
                    break;
                }
                next = _pending;
                _pending = null;
            }
            _sending = false;
        }

        private static int get_pid () {
            try {
                return int.parse (FileUtils.read_link ("/proc/self"));
            } catch (FileError e) {
                return 1;
            }
        }

        //  frame = 4 bytes opcode + 4 bytes length (little endian) + JSON
        private async void write_frame (SocketConnection conn, uint32 opcode, string payload) throws Error {
            var body = payload.data;
            var frame = new uint8[8 + body.length];
            var len = (uint32) body.length;
            for (var i = 0; i < 4; i++) {
                frame[i] = (uint8) ((opcode >> (8 * i)) & 0xff);
                frame[4 + i] = (uint8) ((len >> (8 * i)) & 0xff);
            }
            Memory.copy ((uint8*) frame + 8, body, body.length);
            size_t written;
            yield conn.output_stream.write_all_async (frame, Priority.DEFAULT, null, out written);
        }

        private async string? read_frame (SocketConnection conn) throws Error {
            var header = new uint8[8];
            size_t n;
            yield conn.input_stream.read_all_async (header, Priority.DEFAULT, null, out n);
            if (n < 8)
                return null;
            uint32 len = 0;
            for (var i = 0; i < 4; i++)
                len |= ((uint32) header[4 + i]) << (8 * i);
            if (len > 1024 * 1024)
                return null;
            var body = new uint8[len + 1];
            if (len > 0) {
                yield conn.input_stream.read_all_async (body[0:len], Priority.DEFAULT, null, out n);
                if (n < len)
                    return null;
            }
            body[len] = 0;
            return (string) body;
        }

        //  Keep draining Discord's replies, and notice when Discord closes the socket.
        private async void read_loop (SocketConnection conn) {
            try {
                while (_ready && conn == _conn) {
                    if ((yield read_frame (conn)) == null)
                        break;
                }
            } catch (Error e) {
            }
            if (conn == _conn) {
                _ready = false;
                _conn = null;
                disconnected ();
            }
        }
    }

    /** The user's own application ID if set, otherwise the one built into this release. */
    public string discord_client_id (Settings settings) {
        var custom = settings.get_string ("discord-client-id").strip ();
        return custom.length > 0 ? custom : DISCORD_DEFAULT_CLIENT_ID;
    }

    public enum DiscordStatus {
        OFF,
        NO_ID,          // switched on, but there is no application ID
        NOT_FOUND,      // Discord is not running (or its socket was not found)
        CONNECTED
    }

    /** Publishes the playing song to Discord while enabled in the settings. */
    public class DiscordPresence : Object {
        public DiscordStatus status { get; private set; default = DiscordStatus.OFF; }
        public signal void status_changed ();

        private Application _app;
        private DiscordRpc? _rpc = null;
        private string _rpc_client_id = "";
        private uint _timer = 0;
        private int64 _duration_ms = 0;
        private int64 _last_start = 0;

        public DiscordPresence (Application app) {
            _app = app;
            var player = app.player;
            app.music_changed.connect (schedule_update);
            player.state_changed.connect (schedule_update);
            player.duration_changed.connect ((d) => {
                _duration_ms = d == Gst.CLOCK_TIME_NONE ? 0 : (int64) (d / Gst.MSECOND);
                schedule_update ();
            });
            player.position_updated.connect (on_position_updated);
            app.settings.changed["discord-presence"].connect (schedule_update);
            app.settings.changed["discord-client-id"].connect (schedule_update);
            schedule_update ();
        }

        private bool enabled {
            get {
                return _app.settings.get_boolean ("discord-presence")
                    && discord_client_id (_app.settings).length > 0;
            }
        }

        //  seeking changes the implied start time: refresh when it jumps
        private void on_position_updated (Gst.ClockTime position) {
            if (_last_start == 0 || !enabled)
                return;
            var start = get_real_time () / 1000 - (int64) (position / Gst.MSECOND);
            if ((start - _last_start).abs () > 3000)
                schedule_update ();
        }

        private void apply_status (DiscordStatus value) {
            if (status != value) {
                status = value;
                message ("Discord presence: %s", value.to_string ());
                status_changed ();
            }
        }

        public void refresh () {
            schedule_update ();
        }

        //  Make one update from a series of quick changes. Do not start the timer again while it runs:
        //  position_updated comes every 100 ms, and a timer that starts again each time never ends.
        private void schedule_update () {
            if (_timer != 0)
                return;
            _timer = Timeout.add (400, () => {
                _timer = 0;
                run_update.begin ();
                return Source.REMOVE;
            });
        }

        private uint _retry_timer = 0;

        private void schedule_retry () {
            if (_retry_timer != 0)
                return;
            _retry_timer = Timeout.add (DiscordRpc.RETRY_INTERVAL_MS + 100, () => {
                _retry_timer = 0;
                schedule_update ();
                return Source.REMOVE;
            });
        }

        private bool _updating = false;
        private bool _update_again = false;

        //  Do one update at a time. If a change comes during an update, do one more update after it.
        private async void run_update () {
            if (_updating) {
                _update_again = true;
                return;
            }
            _updating = true;
            do {
                _update_again = false;
                yield update ();
            } while (_update_again);
            _updating = false;
        }

        private async void update () {
            if (!enabled) {
                apply_status (_app.settings.get_boolean ("discord-presence") ? DiscordStatus.NO_ID : DiscordStatus.OFF);
                if (_rpc != null) {
                    yield ((!) _rpc).clear ();
                    ((!) _rpc).close ();
                    _rpc = null;
                }
                _last_start = 0;
                return;
            }

            var client_id = discord_client_id (_app.settings);
            if (_rpc == null || _rpc_client_id != client_id) {
                _rpc?.close ();
                _rpc = new DiscordRpc (client_id);
                _rpc_client_id = client_id;
                //  For example, if Discord starts again, connect again and show the status again
                ((!) _rpc).disconnected.connect (schedule_retry);
            }
            var rpc = (!) _rpc;

            //  connect even while paused so the settings dialog can tell the user what is wrong
            var ok = yield rpc.connect_async ();
            apply_status (ok ? DiscordStatus.CONNECTED : DiscordStatus.NOT_FOUND);
            if (!ok) {
                schedule_retry ();   // Discord can start later, or it can close the connection
                return;
            }

            var music = _app.current_music;
            if (music == null || _app.player.state != Gst.State.PLAYING) {
                _last_start = 0;
                yield rpc.clear ();   // paused or stopped: remove the status
                return;
            }

            var m = (!) music;
            var title = m.title.strip ().length > 0 ? m.title : (File.new_for_uri (m.uri).get_basename () ?? m.uri);
            var position_ms = (int64) (_app.player.position / Gst.MSECOND);
            var start = get_real_time () / 1000 - position_ms;
            var end = _duration_ms > 0 ? start + _duration_ms : 0;
            _last_start = start;
            yield rpc.set_listening (title, m.artist, m.album, start, end);
        }
    }

    public class DiscordSettingsWindow : Adw.PreferencesWindow {
        private static void update_status (Adw.ActionRow row, DiscordStatus status) {
            switch (status) {
                case DiscordStatus.CONNECTED:
                    row.subtitle = _("Connected to Discord");
                    break;
                case DiscordStatus.NOT_FOUND:
                    row.subtitle = _("Discord not found. Is the Discord desktop app running?");
                    break;
                case DiscordStatus.NO_ID:
                    row.subtitle = _("Enter an application ID to continue");
                    break;
                default:
                    row.subtitle = _("Off");
                    break;
            }
        }

        public DiscordSettingsWindow (Application app, Gtk.Window? parent) {
            this.title = _("Discord Presence");
            this.modal = true;
            if (parent != null)
                this.transient_for = (!) parent;
            this.search_enabled = false;
            this.default_width = 480;

            var page = new Adw.PreferencesPage ();
            var group = new Adw.PreferencesGroup ();
            var built_in = DISCORD_DEFAULT_CLIENT_ID.length > 0;
            group.description = built_in
                ? _("Show the song you are playing on your Discord profile. The Discord desktop app must be running.")
                : _("Show the song you are playing on your Discord profile. Create an application at discord.com/developers/applications, name it as you want it to appear after \"Listening to\", and paste its Application ID below. The Discord desktop app must be running.");

            var switch_row = new Adw.ActionRow ();
            switch_row.title = _("Show what I'm listening to");
            var toggle = new Gtk.Switch ();
            toggle.valign = Gtk.Align.CENTER;
            switch_row.add_suffix (toggle);
            switch_row.activatable_widget = toggle;
            group.add (switch_row);

            var id_row = new Adw.EntryRow ();
            id_row.title = built_in ? _("Custom Application ID (optional)") : _("Application ID");
            id_row.input_purpose = Gtk.InputPurpose.DIGITS;
            group.add (id_row);

            var status_row = new Adw.ActionRow ();
            status_row.title = _("Status");
            status_row.subtitle_selectable = true;
            group.add (status_row);
            var discord = app.discord;
            if (discord != null) {
                var d = (!) discord;
                update_status (status_row, d.status);
                d.status_changed.connect (() => update_status (status_row, d.status));
                d.refresh ();
            }
            page.add (group);
            this.add (page);

            app.settings.bind ("discord-presence", toggle, "active", SettingsBindFlags.DEFAULT);
            app.settings.bind ("discord-client-id", id_row, "text", SettingsBindFlags.DEFAULT);
        }
    }
}
