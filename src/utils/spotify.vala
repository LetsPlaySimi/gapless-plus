namespace G4 {

    /**
     * Reads a public Spotify playlist (or album) from its link, for "Import from Spotify".
     *
     * No Spotify account and no developer app are needed: the "embed" page that Spotify makes for every
     * public playlist (the one that is used to show a playlist on other web sites) has the song list in it.
     * The price is that Spotify only puts the first 100 songs on that page.
     */

    public errordomain SpotifyError {
        BAD_LINK,
        NOT_FOUND,
        FAILED
    }

    /** The embed page of Spotify lists this many songs at most. */
    public const int SPOTIFY_EMBED_LIMIT = 100;

    private const string SPOTIFY_USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0";

    /** One song of a Spotify playlist. */
    public class SpotifyTrack : Object {
        public string title = "";
        public string artist = "";   // all artists, as Spotify shows them: "A, B"
        public int duration = 0;     // in seconds, 0 if not known
    }

    /** A playlist or an album of Spotify. */
    public class SpotifyList : Object {
        public string kind = "playlist";
        public string id = "";
        public string name = "";
        public GenericArray<SpotifyTrack> tracks = new GenericArray<SpotifyTrack> ();

        /** Spotify stopped at its limit, so the real list may be longer. */
        public bool maybe_truncated {
            get {
                return tracks.length >= SPOTIFY_EMBED_LIMIT;
            }
        }
    }

    private bool is_spotify_id (string id) {
        if (id.length < 10 || id.length > 40)
            return false;
        for (var i = 0; i < id.length; i++) {
            if (!id[i].isalnum ())
                return false;
        }
        return true;
    }

    private bool is_supported_kind (string kind) {
        return kind == "playlist" || kind == "album";
    }

    /**
     * Finds the kind ("playlist" or "album") and the id in a Spotify link. These all work:
     *   https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc
     *   https://open.spotify.com/intl-de/playlist/37i9dQZF1DXcBWIGoYBM5M
     *   https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M
     *   spotify:playlist:37i9dQZF1DXcBWIGoYBM5M
     */
    public bool parse_spotify_link (string text, out string kind, out string id) {
        kind = "";
        id = "";
        var link = text.strip ();

        if (link.has_prefix ("spotify:")) {
            //  "spotify:playlist:<id>" or "spotify:user:<name>:playlist:<id>"
            var parts = link.split (":");
            if (parts.length >= 3 && is_supported_kind (parts[parts.length - 2]) && is_spotify_id (parts[parts.length - 1])) {
                kind = parts[parts.length - 2];
                id = parts[parts.length - 1];
                return true;
            }
            return false;
        }

        if (link.has_prefix ("open.spotify.com/"))
            link = "https://" + link;
        if (!link.has_prefix ("https://") && !link.has_prefix ("http://"))
            return false;

        string host, path;
        try {
            var uri = Uri.parse (link, UriFlags.NONE);
            host = uri.get_host () ?? "";
            path = uri.get_path ();
        } catch (Error e) {
            return false;
        }
        if (host != "open.spotify.com" && host != "play.spotify.com" && host != "embed.spotify.com")
            return false;

        //  "/intl-de/playlist/<id>", "/embed/playlist/<id>", "/user/<name>/playlist/<id>"
        var segments = path.split ("/");
        for (var i = 0; i + 1 < segments.length; i++) {
            if (is_supported_kind (segments[i]) && is_spotify_id (segments[i + 1])) {
                kind = segments[i];
                id = segments[i + 1];
                return true;
            }
        }
        return false;
    }

    /** True for a link that is a Spotify link, but not one of a playlist or an album (a song or an artist). */
    public bool is_other_spotify_link (string text) {
        var link = text.strip ();
        return link.has_prefix ("spotify:") || link.contains ("spotify.com/") || link.contains ("spotify.link/");
    }

    private unowned Json.Object? find_track_list_owner (Json.Node node, int depth = 0) {
        if (depth > 14)
            return null;
        switch (node.get_node_type ()) {
            case Json.NodeType.OBJECT:
                unowned var obj = (!) node.get_object ();
                var list_node = obj.get_member ("trackList");
                if (list_node != null && ((!) list_node).get_node_type () == Json.NodeType.ARRAY)
                    return obj;
                List<unowned string>? names = obj.get_members ();
                for (unowned List<unowned string>? it = names; it != null; it = ((!) it).next) {
                    unowned var name = ((!) it).data;
                    var child = obj.get_member (name);
                    if (child == null)
                        continue;
                    unowned var found = find_track_list_owner ((!) child, depth + 1);
                    if (found != null)
                        return found;
                }
                break;
            case Json.NodeType.ARRAY:
                unowned var array = (!) node.get_array ();
                for (var i = 0; i < array.get_length (); i++) {
                    unowned var found = find_track_list_owner (array.get_element (i), depth + 1);
                    if (found != null)
                        return found;
                }
                break;
            default:
                break;
        }
        return null;
    }

    /** "Artist One, Artist Two": Spotify uses no-break spaces. */
    private string clean_artists (string text) {
        return text.replace ("\xc2\xa0", " ").replace ("\xe2\x80\x89", " ").strip ();
    }

    /**
     * Reads the embed page: its data is a JSON text in a script element (`__NEXT_DATA__`). The place of the song
     * list inside of it has moved before, so it is searched for instead of followed along a fixed path.
     */
    public SpotifyList parse_spotify_embed (string html, string kind = "playlist", string id = "") throws Error {
        var marker = html.index_of ("id=\"__NEXT_DATA__\"");
        if (marker < 0)
            throw new SpotifyError.FAILED (_("Spotify answered with a page that is not understood"));
        var start = html.index_of_char ('>', marker);
        var end = start < 0 ? -1 : html.index_of ("</script>", start);
        if (start < 0 || end < 0)
            throw new SpotifyError.FAILED (_("Spotify answered with a page that is not understood"));

        var parser = new Json.Parser ();
        try {
            parser.load_from_data (html.substring (start + 1, end - start - 1));
        } catch (Error e) {
            throw new SpotifyError.FAILED (_("Spotify answered with a page that is not understood"));
        }
        var root = parser.get_root ();
        unowned Json.Object? found_entity = root != null ? find_track_list_owner ((!) root) : null;
        if (found_entity == null)
            throw new SpotifyError.NOT_FOUND (_("This list is private, does not exist, or is made by Spotify for you alone"));
        unowned var entity = (!) found_entity;

        var list = new SpotifyList ();
        list.kind = kind;
        list.id = id;
        list.name = entity.get_string_member_with_default ("name", "").strip ();
        if (list.name.length == 0)
            list.name = entity.get_string_member_with_default ("title", "").strip ();

        var maybe_items = entity.get_array_member ("trackList");
        if (maybe_items == null)
            throw new SpotifyError.NOT_FOUND (_("There are no songs in this list"));
        unowned var items = (!) maybe_items;
        for (var i = 0; i < items.get_length (); i++) {
            var node = items.get_element (i);
            if (node.get_node_type () != Json.NodeType.OBJECT)
                continue;
            unowned var item = (!) node.get_object ();
            var uri = item.get_string_member_with_default ("uri", "");
            var title = item.get_string_member_with_default ("title", "").strip ();
            if (title.length == 0 || uri.has_prefix ("spotify:episode:"))
                continue;

            var track = new SpotifyTrack ();
            track.title = title;
            track.artist = clean_artists (item.get_string_member_with_default ("subtitle", ""));
            var millis = item.get_int_member_with_default ("duration", 0);
            track.duration = millis > 0 ? (int) ((millis + 500) / 1000) : 0;
            list.tracks.add (track);
        }
        if (list.tracks.length == 0)
            throw new SpotifyError.NOT_FOUND (_("There are no songs in this list"));
        return list;
    }

    /** Downloads the embed page of a playlist or album and reads the songs from it. */
    public async SpotifyList fetch_spotify_list_async (string kind, string id, Cancellable? cancellable = null) throws Error {
        var session = new Soup.Session ();
        session.timeout = 20;
        session.user_agent = SPOTIFY_USER_AGENT;
        var message = new Soup.Message ("GET", "https://open.spotify.com/embed/%s/%s".printf (kind, id));
        message.request_headers.append ("Accept-Language", "en");

        Bytes bytes;
        try {
            bytes = yield session.send_and_read_async (message, Priority.DEFAULT, cancellable);
        } catch (Error e) {
            if (e is IOError.CANCELLED)
                throw e;
            throw new SpotifyError.FAILED (_("Can't reach Spotify: %s").printf (e.message));
        }

        var status = message.status_code;
        if (status == 404 || status == 403)
            throw new SpotifyError.NOT_FOUND (_("This list is private, does not exist, or is made by Spotify for you alone"));
        if (status != 200)
            throw new SpotifyError.FAILED (_("Spotify answered with an error (%u)").printf (status));

        unowned var data = bytes.get_data ();
        var text = new StringBuilder.sized (data.length);
        text.append_len ((string) data, data.length);
        return parse_spotify_embed (text.str, kind, id);
    }
}
