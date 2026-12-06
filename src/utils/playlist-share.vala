namespace G4 {

    public const string[] PLAYLIST_IMAGE_EXTS = { "jpg", "jpeg", "png", "webp" };

    /** The playlist file name without its extension, e.g. "Chill" for "Chill.m3u". */
    private string playlist_base_name (File list_file) {
        var name = list_file.get_basename () ?? "playlist";
        var dot = name.last_index_of_char ('.');
        return dot > 0 ? name.substring (0, dot) : name;
    }

    /**
     * The preview image of a playlist is a file next to the playlist file, with the same name
     * and an image extension, e.g. "Chill.jpg" for "Chill.m3u".
     */
    public File? find_playlist_image (string list_uri) {
        if (list_uri.length == 0)
            return null;
        var file = File.new_for_uri (list_uri);
        var parent = file.get_parent ();
        if (parent == null)
            return null;
        var base_name = playlist_base_name (file);
        foreach (var ext in PLAYLIST_IMAGE_EXTS) {
            var image = ((!) parent).get_child (base_name + "." + ext);
            if (image.query_exists ())
                return image;
        }
        return null;
    }

    /** Remove all preview images of a playlist. */
    public void remove_playlist_image (string list_uri) throws Error {
        File? image;
        while ((image = find_playlist_image (list_uri)) != null)
            ((!) image).delete ();
    }

    /** Copy an image file next to the playlist file and use it as the preview image. */
    public File set_playlist_image (string list_uri, File source) throws Error {
        var file = File.new_for_uri (list_uri);
        var parent = file.get_parent ();
        if (parent == null)
            throw new IOError.INVALID_ARGUMENT ("Playlist has no folder");

        var ext = ((string) (source.get_basename () ?? "")).down ();
        var dot = ext.last_index_of_char ('.');
        ext = dot >= 0 ? ext.substring (dot + 1) : "";
        if (!(ext in PLAYLIST_IMAGE_EXTS)) {
            var info = source.query_info (FileAttribute.STANDARD_CONTENT_TYPE, FileQueryInfoFlags.NONE);
            var mime = ContentType.get_mime_type (info.get_content_type () ?? "") ?? "";
            switch (mime) {
                case "image/png": ext = "png"; break;
                case "image/webp": ext = "webp"; break;
                case "image/jpeg": ext = "jpg"; break;
                default:
                    throw new IOError.NOT_SUPPORTED (_("Use a JPEG, PNG or WebP image file"));
            }
        }

        var target = ((!) parent).get_child (playlist_base_name (file) + "." + ext);
        //  Copy to a temporary file first, because the source can be the old preview image.
        var tmp = ((!) parent).get_child (".%s.tmp".printf (target.get_basename () ?? "image"));
        source.copy (tmp, FileCopyFlags.OVERWRITE);
        remove_playlist_image (list_uri);
        tmp.move (target, FileCopyFlags.OVERWRITE);
        return target;
    }

    /**
     * Writes a gzip-compressed tar archive. Names longer than the ustar limit or with
     * non-ASCII characters get a PAX header, which all common tar tools read.
     */
    public class TarGzWriter : Object {
        private OutputStream _out;
        private OutputStream _base;
        private int64 _mtime;

        public TarGzWriter (File target) throws Error {
            _base = target.replace (null, false, FileCreateFlags.REPLACE_DESTINATION);
            var gzip = new ZlibCompressor (ZlibCompressorFormat.GZIP, -1);
            _out = new ConverterOutputStream (_base, gzip);
            _mtime = new DateTime.now_utc ().to_unix ();
        }

        public void add_bytes (string name, uint8[] data) throws Error {
            write_header (name, data.length, '0');
            write_all (data);
            write_padding (data.length);
        }

        public void add_file (string name, File file, Cancellable? cancellable = null) throws Error {
            var info = file.query_info (FileAttribute.STANDARD_SIZE, FileQueryInfoFlags.NONE, cancellable);
            var size = info.get_size ();
            write_header (name, size, '0');
            var input = file.read (cancellable);
            var buffer = new uint8[256 * 1024];
            int64 copied = 0;
            while (copied < size) {
                var n = input.read (buffer, cancellable);
                if (n <= 0)
                    break;
                if (copied + n > size)
                    n = (ssize_t) (size - copied);
                write_all (buffer[0:n]);
                copied += n;
            }
            input.close ();
            if (copied < size)
                throw new IOError.PARTIAL_INPUT ("File changed while reading: %s", file.get_parse_name ());
            write_padding (size);
        }

        /** Write the end-of-archive marker and close the file. */
        public void finish () throws Error {
            write_all (new uint8[1024]);
            _out.close ();
        }

        private void write_all (uint8[] data) throws Error {
            size_t written;
            _out.write_all (data, out written);
        }

        private void write_padding (int64 size) throws Error {
            var rest = (int) (size % 512);
            if (rest > 0)
                write_all (new uint8[512 - rest]);
        }

        private static bool is_plain_ascii (string s) {
            for (var i = 0; i < s.length; i++) {
                if (s[i] < 0x20 || s[i] > 0x7e)
                    return false;
            }
            return true;
        }

        private void write_header (string name, int64 size, char type) throws Error {
            var header_name = name;
            if (name.length > 99 || !is_plain_ascii (name)) {
                //  PAX record: "<length> path=<name>\n", where <length> counts the whole record
                var body = " path=" + name + "\n";
                var len = body.length + 1;
                while ((len.to_string () + body).length != len)
                    len++;
                var record = len.to_string () + body;
                write_raw_header ("PaxHeader", record.length, 'x');
                write_all (record.data);
                write_padding (record.length);
                header_name = ascii_fallback (name);
            }
            write_raw_header (header_name, size, type);
        }

        //  A short ASCII name for tools that cannot read PAX headers
        private static string ascii_fallback (string name) {
            var sb = new StringBuilder ();
            for (var i = 0; i < name.length && sb.len < 99; i++) {
                var c = name[i];
                sb.append_c ((c >= 0x20 && c <= 0x7e) ? c : '_');
            }
            return sb.str;
        }

        private void write_raw_header (string name, int64 size, char type) throws Error {
            var h = new uint8[512];
            put_string (h, 0, 100, name);
            put_string (h, 100, 8, "0000644");
            put_string (h, 108, 8, "0000000");
            put_string (h, 116, 8, "0000000");
            put_string (h, 124, 12, "%011llo".printf ((uint64) size));
            put_string (h, 136, 12, "%011llo".printf ((uint64) _mtime));
            h[156] = (uint8) type;
            put_string (h, 257, 6, "ustar");
            put_string (h, 263, 2, "00");
            //  Calculate the checksum with spaces in the checksum field
            for (var i = 148; i < 156; i++)
                h[i] = ' ';
            uint sum = 0;
            foreach (var b in h)
                sum += b;
            put_string (h, 148, 6, "%06o".printf (sum));
            h[154] = 0;
            h[155] = ' ';
            write_all (h);
        }

        private static void put_string (uint8[] h, int offset, int max, string s) {
            var data = s.data;
            for (var i = 0; i < data.length && i < max; i++)
                h[offset + i] = data[i];
        }
    }

    /** A file name that is safe in an archive and on all common file systems. */
    public string safe_file_name (string name) {
        var sb = new StringBuilder ();
        unichar c;
        for (var i = 0; name.get_next_char (ref i, out c); ) {
            if (c < 0x20 || "/\\:*?\"<>|".index_of_char (c) >= 0)
                sb.append_c ('_');
            else
                sb.append_unichar (c);
        }
        var s = sb.str.strip ();
        return s.length > 0 && s != "." && s != ".." ? s : "playlist";
    }

    public class ShareResult {
        public int added = 0;
        public int skipped = 0;
    }

    /**
     * Package a playlist and all of its local songs (and its preview image) into a tar.gz archive.
     * In the archive all files are in one folder, named like the playlist, and the m3u file
     * refers to the songs by their names in that folder. Songs that are not local files are skipped.
     */
    public ShareResult share_playlist_to_archive (Playlist playlist, File target, Cancellable? cancellable = null) throws Error {
        var result = new ShareResult ();
        var folder = safe_file_name (playlist.title);
        var used = new GenericSet<string> (str_hash, str_equal);
        var list_name = folder + ".m3u";
        used.add (list_name.down ());

        var image = find_playlist_image (playlist.list_uri);
        string? image_name = null;
        if (image != null) {
            var ext = (((!) image).get_basename () ?? ".jpg");
            ext = ext.substring (ext.last_index_of_char ('.'));
            image_name = folder + ext;
            used.add (((!) image_name).down ());
        }

        var writer = new TarGzWriter (target);
        var m3u = new StringBuilder ("#EXTM3U\n");
        m3u.append (@"$(PLAYLIST_TIMESTAMP_TAG)$(new DateTime.now_utc ().format ("%Y-%m-%dT%H:%M:%SZ"))\n");
        m3u.append (@"#PLAYLIST:$(playlist.title)\n");
        if (image_name != null)
            m3u.append (@"#EXTIMG:$((!) image_name)\n");

        var entries = new GenericArray<string> ();
        var files = new GenericArray<File> ();
        foreach (var music in playlist.items) {
            var file = File.new_for_uri (music.uri);
            if (!file.is_native () || !file.query_exists (cancellable)) {
                result.skipped++;
                continue;
            }
            var name = safe_file_name (file.get_basename () ?? "song");
            var stem = name, ext = "";
            var dot = name.last_index_of_char ('.');
            if (dot > 0) {
                stem = name.substring (0, dot);
                ext = name.substring (dot);
            }
            for (var n = 2; used.contains (name.down ()); n++)
                name = "%s (%d)%s".printf (stem, n, ext);
            used.add (name.down ());
            entries.add (name);
            files.add (file);

            var artist = music.artist.strip ();
            var title = music.title.strip ();
            if (title.length == 0)
                title = stem;
            var label = artist.length > 0 && artist != UNKNOWN_ARTIST ? @"$artist - $title" : title;
            m3u.append (@"#EXTINF:-1,$label\n$name\n");
        }

        try {
            writer.add_bytes (folder + "/" + list_name, m3u.str.data);
            if (image != null)
                writer.add_file (folder + "/" + (!) image_name, (!) image, cancellable);
            for (var i = 0; i < files.length; i++) {
                writer.add_file (folder + "/" + entries[i], files[i], cancellable);
                result.added++;
            }
            writer.finish ();
        } catch (Error e) {
            try {
                target.delete ();
            } catch (Error e2) {
            }
            throw e;
        }
        return result;
    }
}
