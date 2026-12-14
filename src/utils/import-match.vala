namespace G4 {

    /**
     * Rules that decide which YouTube video or which local file is the song of a Spotify playlist.
     * They only work with text and numbers, so they know nothing about the rest of the program.
     */

    /** A video or a file with at least this score is taken without asking, below it the row is marked. */
    public const int MATCH_GOOD_SCORE = 60;
    /** A local song with at least this score is taken instead of searching YouTube. */
    public const int MATCH_LOCAL_SCORE = 75;

    /** Words that make a video or a file another version of the song than the one that is wanted. */
    private const string[] VERSION_WORDS = {
        "live", "cover", "karaoke", "instrumental", "remix", "reaction", "slowed", "sped",
        "nightcore", "reverb", "8d", "acoustic", "mashup", "tutorial", "lesson", "piano"
    };

    /** Words after a dash in a title that only describe the edition: "Song - 2011 Remaster". */
    private const string[] EDITION_WORDS = {
        "remaster", "remastered", "version", "edit", "mix", "mono", "stereo", "single", "radio",
        "deluxe", "bonus", "anniversary", "expanded", "album", "explicit", "clean"
    };

    /** Lower case words of a text, without accents and punctuation: "Beyoncé — Halo!" gives beyonce, halo. */
    public GenericArray<string> text_words (string text) {
        var words = new GenericArray<string> ();
        var sb = new StringBuilder ();
        var decomposed = text.normalize (-1, NormalizeMode.ALL);
        unichar c;
        for (var i = 0; decomposed.get_next_char (ref i, out c);) {
            if (c.type () == UnicodeType.NON_SPACING_MARK)
                continue;
            if (c.isalnum ()) {
                sb.append_unichar (c.tolower ());
            } else if (sb.len > 0) {
                words.add (sb.str);
                sb.truncate (0);
            }
        }
        if (sb.len > 0)
            words.add (sb.str);
        return words;
    }

    private bool contains_word (GenericArray<string> words, string word) {
        for (var i = 0; i < words.length; i++) {
            if (words[i] == word)
                return true;
        }
        return false;
    }

    private bool contains_any_word (GenericArray<string> words, string[] list) {
        foreach (var word in list) {
            if (contains_word (words, word))
                return true;
        }
        return false;
    }

    private bool has_year (GenericArray<string> words) {
        for (var i = 0; i < words.length; i++) {
            var w = words[i];
            if (w.length == 4 && (w.has_prefix ("19") || w.has_prefix ("20")) && int.parse (w) > 0)
                return true;
        }
        return false;
    }

    /** The text without what is in (...), [...] and {...}. */
    private string remove_brackets (string text) {
        var sb = new StringBuilder ();
        var depth = 0;
        unichar c;
        for (var i = 0; text.get_next_char (ref i, out c);) {
            if (c == '(' || c == '[' || c == '{') {
                depth++;
            } else if (c == ')' || c == ']' || c == '}') {
                if (depth > 0)
                    depth--;
            } else if (depth == 0) {
                sb.append_unichar (c);
            }
        }
        return sb.str;
    }

    /**
     * The name of the song without what was added to it: "Halo (feat. X)" and "Halo - 2011 Remaster" are "Halo".
     * A title that would be empty without it is kept as it is.
     */
    public string core_title (string title) {
        var core = remove_brackets (title);
        var dash = core.index_of (" - ");
        if (dash > 0) {
            var tail = text_words (core.substring (dash + 3));
            if (contains_any_word (tail, EDITION_WORDS) || has_year (tail) || contains_word (tail, "live"))
                core = core.substring (0, dash);
        }
        core = core.strip ();
        return core.length > 0 ? core : title.strip ();
    }

    /** "Daft Punk, Pharrell Williams" gives "Daft Punk". */
    public string first_artist (string artists) {
        var end = artists.length;
        foreach (var separator in new string[] { ",", " & ", ";", " feat", " ft.", " x ", " and " }) {
            var pos = artists.index_of (separator);
            if (pos > 0 && pos < end)
                end = pos;
        }
        return artists.substring (0, end).strip ();
    }

    /** All the words of a text as one word, to find "theweeknd" in "TheWeekndVEVO". */
    private string squash (GenericArray<string> words) {
        return string.joinv ("", words.data);
    }

    /** Words in brackets that only advertise the video: "(Official Video)", "[Lyrics]", "(HD)". */
    private const string[] ADVERT_WORDS = {
        "official", "video", "audio", "lyrics", "lyric", "visualizer", "visualiser", "hd", "hq", "4k", "mv",
        "music", "videoclip", "clip", "explicit", "version"
    };

    /** Words that can stand next to the advert words: "(Official Video Remastered 2011)". */
    private const string[] FILLER_WORDS = {
        "remastered", "remaster", "full", "new", "the", "with", "and", "of", "a", "on", "youtube", "in"
    };

    /** A bracket group that has nothing but this kind of words (and maybe a year), and at least one advert word. */
    private bool is_advert_group (string inner) {
        var words = text_words (inner);
        var advert = false;
        for (var i = 0; i < words.length; i++) {
            var word = words[i];
            if (word_in (word, ADVERT_WORDS))
                advert = true;
            else if (!word_in (word, FILLER_WORDS) && !(word.length == 4 && int.parse (word) > 0))
                return false;
        }
        return advert;
    }

    private bool word_in (string word, string[] list) {
        foreach (var item in list) {
            if (item == word)
                return true;
        }
        return false;
    }

    /** The text without the groups in (...) and [...] that only advertise: "Halo (Official Video)" is "Halo". */
    private string remove_adverts (string text) {
        var sb = new StringBuilder ();
        var i = 0;
        unichar c;
        while (text.get_next_char (ref i, out c)) {
            if (c == '(' || c == '[') {
                var close = c == '(' ? ')' : ']';
                var end = text.index_of_char (close, i);
                if (end > 0 && is_advert_group (text.substring (i, end - i))) {
                    i = end + 1;
                    continue;
                }
            }
            sb.append_unichar (c);
        }
        //  "Song | Official Video" and "Song // Lyrics"
        var result = sb.str.strip ();
        foreach (var separator in new string[] { " | ", " // " }) {
            var pos = result.index_of (separator);
            if (pos > 0 && is_advert_group (result.substring (pos + separator.length)))
                result = result.substring (0, pos).strip ();
        }
        return result;
    }

    /**
     * Guesses the title and the artist of a song from the title and the channel of its video:
     *   "The Weeknd - Blinding Lights (Official Audio)" on any channel -> Blinding Lights, The Weeknd
     *   "Blinding Lights" on "The Weeknd - Topic"                      -> Blinding Lights, The Weeknd
     *   "Hey Jude" on "The Beatles"                                    -> Hey Jude, The Beatles
     * It is only a guess. The user can correct it in the review window.
     */
    public void guess_song_info (string video_title, string uploader, out string title, out string artist) {
        var channel = uploader.strip ();
        var from_topic = channel.has_suffix (" - Topic");
        if (from_topic)
            channel = channel.substring (0, channel.length - " - Topic".length).strip ();
        else if (channel.length > 4 && channel.has_suffix ("VEVO"))
            channel = channel.substring (0, channel.length - 4).strip ();

        var text = remove_adverts (video_title);
        title = text;
        artist = channel;

        if (!from_topic) {
            //  "Artist - Title". Not if the part after the dash only names an edition ("Song - 2011 Remaster").
            foreach (var dash in new string[] { " - ", " – ", " — " }) {
                var pos = text.index_of (dash);
                if (pos <= 0)
                    continue;
                var left = text.substring (0, pos).strip ();
                var right = text.substring (pos + dash.length).strip ();
                var right_words = text_words (right);
                if (left.length == 0 || right.length == 0 || contains_any_word (right_words, EDITION_WORDS)
                    || has_year (right_words))
                    break;
                artist = left;
                title = right;
                break;
            }
        }
        if (title.length == 0)
            title = video_title.strip ();
    }

    /** How much of `wanted` is in `have`: 0.0 to 1.0. */
    private double word_share (GenericArray<string> wanted, GenericArray<string> have) {
        if (wanted.length == 0)
            return 0;
        var found = 0;
        for (var i = 0; i < wanted.length; i++) {
            if (contains_word (have, wanted[i]))
                found++;
        }
        return (double) found / wanted.length;
    }

    /** How much the two lists have in common compared to all their words: 0.0 to 1.0. */
    private double word_similarity (GenericArray<string> a, GenericArray<string> b) {
        if (a.length == 0 || b.length == 0)
            return 0;
        var common = 0;
        for (var i = 0; i < a.length; i++) {
            if (contains_word (b, a[i]))
                common++;
        }
        var total = a.length + b.length - common;
        return (double) common / total;
    }

    /** The artist is in the title or in the name of the channel. */
    private double artist_share (string artist, GenericArray<string> in_words, string in_squashed) {
        var words = text_words (first_artist (artist));
        if (words.length == 0)
            return 0;
        var squashed = squash (words);
        if (squashed.length >= 3 && in_squashed.contains (squashed))
            return 1.0;
        return word_share (words, in_words);
    }

    /** Penalty for words like "live" or "remix" in the found text, if the wanted title does not have them. */
    private int version_penalty (GenericArray<string> wanted_words, GenericArray<string> found_words, int per_word = 20) {
        var penalty = 0;
        foreach (var word in VERSION_WORDS) {
            if (contains_word (found_words, word) && !contains_word (wanted_words, word))
                penalty += per_word;
        }
        return int.min (penalty, per_word * 2);
    }

    /**
     * How well a YouTube video fits a song, 0 to 100. The title of the song, its artist and its length all
     * count, the videos of "Artist - Topic" channels (the audio that YouTube makes itself) get a bonus.
     */
    public int score_video (string want_title, string want_artist, int want_seconds,
                            string video_title, string uploader, int video_seconds) {
        var want_words = text_words (want_title);
        var title_words = text_words (core_title (want_title));
        var video_words = text_words (video_title);
        var uploader_words = text_words (uploader);

        var all_words = new GenericArray<string> ();
        all_words.extend (video_words, (src) => src);
        all_words.extend (uploader_words, (src) => src);

        double score = word_share (title_words, video_words) * 45;
        score += artist_share (want_artist, all_words, squash (all_words)) * 25;

        if (uploader.has_suffix (" - Topic"))
            score += 10;
        if (contains_word (video_words, "official") && contains_word (video_words, "audio"))
            score += 3;

        if (want_seconds > 0 && video_seconds > 0) {
            var diff = (int) Math.fabs ((double) (want_seconds - video_seconds));
            if (diff <= 2)
                score += 25;
            else if (diff <= 5)
                score += 20;
            else if (diff <= 10)
                score += 12;
            else if (diff > 45)
                score -= 30;
            else if (diff > 20)
                score -= 15;
        }
        score -= version_penalty (want_words, video_words);
        return (int) score.clamp (0, 100);
    }

    /**
     * How well a song of the library fits, 0 to 100: the title counts most, then the artist.
     * A song without an artist can still match by its title.
     */
    public int score_local (string want_title, string want_artist, string have_title, string have_artist) {
        var want_core = text_words (core_title (want_title));
        var have_core = text_words (core_title (have_title));

        double score = word_similarity (want_core, have_core) * 60;

        var have_artist_words = text_words (have_artist);
        if (have_artist_words.length == 0 || have_artist == UNKNOWN_ARTIST) {
            score += 15;
        } else {
            score += artist_share (want_artist, have_artist_words, squash (have_artist_words)) * 40;
        }
        //  a file of another version is only taken if the user says so
        score -= version_penalty (text_words (want_title), text_words (have_title), 35);
        return (int) score.clamp (0, 100);
    }
}
