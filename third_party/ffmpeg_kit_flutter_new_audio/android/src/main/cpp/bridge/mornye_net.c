/*
 * What FFaudio does not do for a network source: give up on it in bounded time (FFmpeg's retry loops
 * nest, and a silent server is waited for again and again), say that it was given up (FFaudio ends such a
 * stream as finished, since avio_feof() is true after an I/O error too), end a response without a length
 * when it ends (FFmpeg's reconnects would start it again from the beginning), and ask again for an HLS
 * segment or key that fails, going on where it broke off (FFmpeg's decryption takes that for its end).
 * Linked into libffaudio with --wrap on the avformat calls below.
 * Copyright (c) 2026 Mornye. GPL-3.0-or-later.
 */
#include "mornye_net.h"

#include <ffaudio.h>
#include <libavformat/avformat.h>
#include <libavutil/opt.h>
#include <libavutil/time.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

/* The engine has a playing and a queued track; the rest is room for decoders. */
#define KEPT 8

/*
 * Microseconds without any progress after which a source is lost. A file heals after an outage of up
 * to about 10 s: FFmpeg asks again after 0, 1, 3 and 7 s, and a silent connection is replaced after
 * 10 s. An HLS segment is asked for again here (TRY_*).
 */
#define GIVE_UP 15000000
/* A live HLS playlist is read again only about once per segment. */
#define GIVE_UP_HLS 35000000
/* The app's relay retries a station itself and ends the response when it gives up; its word counts. */
#define GIVE_UP_RELAY 90000000

/* HLS playlists (variants) of a source that are told apart. */
#define PLAYLISTS 32
/* Segments and keys of a source that are open at once: two inputs per playlist, and a few more. */
#define PARTS (2 * PLAYLISTS + 8)

/*
 * Microseconds after it first failed in which an HLS segment or key is asked for again, after 0, 1 and
 * then every 3 s. TRY_SHORT: a key or playlist, or a segment that does not open in a variant of which
 * one already failed while the source was opened (a dead backup playlist must not use up the time of the
 * whole source). TRY_OPEN: any other that does not open, and one that breaks off in such a variant.
 * TRY_READ: one that breaks off while it is read, which an outage of about 11 s must not cost; also while
 * the source is opened, when any variant may turn out to be the one that plays. It counts anew once a try
 * has brought a quarter of the segment or ENOUGH bytes, so that ever smaller pieces are not asked for.
 *
 * LOST_MOST: what a segment may cost in reads that fail, tries, and reads over what was given already,
 * however much comes in between. One that brings a little and goes silent on every connection, or that
 * starts again from its beginning at a crawl, is given up by it; one that is merely slow loses nothing.
 */
#define TRY_SHORT 2000000
#define TRY_OPEN 5000000
#define TRY_READ 17000000
#define LOST_MOST 35000000
#define ENOUGH (64 * 1024)
/* FFmpeg waits for a silent connection of an encrypted segment twice. */
#define SILENT_ENCRYPTED 5000000
/* An AES-128 key, and how much longer a body may be and still be taken for one (a line end). */
#define KEY_BYTES 16
#define KEY_SPARE 2

/* A segment or key that is being read; what it lacks is judged when it is closed. */
typedef struct {
    AVIOContext *pb;
    char *url;
    int64_t offset;
    int after;                        /* see Deadline.playlist */
    uintptr_t at;                     /* for a key or playlist: where it was opened into (see is_local) */
    uintptr_t into;                   /* where it was opened into */
    int encrypted;                    /* decrypted */
    /* Of one with a known size, which piece_read goes on with: how it was opened, */
    AVDictionary *options;
    int flags;
    int64_t whole;                    /* the bytes it has at least, else 0 */
    int64_t got, skip;                /* bytes that were given, and that are read again */
    int64_t broke;                    /* what got was when it last failed */
    int64_t since;                    /* when it failed, 0 once enough more of it came */
    int64_t lost;                     /* the time that reads that failed and tries took, see LOST_MOST */
    int tries, stale;                 /* since then; and from its start without anything more */
    int lacking;                      /* given up */
} Part;

/* The deadline of one network source; it sits in front of FFaudio's own interrupt callback. */
typedef struct {
    AVIOInterruptCB caller;
    AVFormatContext *ic;
    int64_t limit, since, bytes; /* since: when the present wait began, 0 when nothing is waited for */
    int expired;                 /* until a seek */
    int opening, chosen;         /* inside avformat_open_input; the played streams are known */
    int seeking;                 /* what a seek closes is left unread, not lost */
    /* Where FFmpeg's HLS reader opens each playlist's segments, and the last stream made before that playlist. */
    struct { uintptr_t at; int after; } playlist[PLAYLISTS];
    int playlists;
    Part part[PARTS];
    uintptr_t playlists_at;           /* where FFmpeg's HLS reader opens the variant playlists into */
    int unreachable;                  /* a seek in the source failed while it was opened */
    int last;                         /* the playlist of the last segment that was opened or closed */
    uintptr_t failed[PLAYLISTS];      /* where segments are opened into that failed while it was opened */
    int failures;
    int64_t (*seek)(void *, int64_t, int); /* the source's own, while it is opened */
} Deadline;

static int waited_too_long(void *opaque) {
    Deadline *d = opaque;
    if (d->caller.callback && d->caller.callback(d->caller.opaque)) return 1;
    if (d->expired) return 1;
    const int64_t now = av_gettime_relative();
    const int64_t bytes = d->ic->pb ? d->ic->pb->bytes_read : 0;
    if (bytes != d->bytes || !d->since) {
        d->bytes = bytes;
        d->since = now;
    } else if (now - d->since > d->limit) {
        d->expired = 1;
    }
    return d->expired;
}

static Deadline *deadline_of(const AVFormatContext *ic) {
    return ic && ic->interrupt_callback.callback == waited_too_long ? ic->interrupt_callback.opaque : NULL;
}

static void waiting(Deadline *d) {
    if (d && !d->since) d->since = av_gettime_relative();
}

static void progressed(Deadline *d) {
    if (d) d->since = 0;
}

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
/*
 * A segment or key that is lacking, and the playlist it belongs to (see Deadline; INT_MAX: a played one).
 * Variants may share an address: each playlist has its own entry.
 * at: of a key or playlist, where it was opened into (see is_local); 0 for a segment.
 */
typedef struct { char *url; int64_t offset; int after; uintptr_t at; } Missed;
/* failed holds MORNYE_NET_SEGMENT only for segments that there was no memory to list. */
static struct { char *url; int failed, count, room; Missed *missed; } kept[KEPT];
static int next;
static int (*default_open)(AVFormatContext *, AVIOContext **, const char *, int, AVDictionary **);
static int (*default_close)(AVFormatContext *, AVIOContext *);

static int find(const char *url) {
    for (int i = 0; i < KEPT; i++) {
        if (kept[i].url && strcmp(kept[i].url, url) == 0) return i;
    }
    return -1;
}

static void forget(int i, int segment) {
    free(kept[i].missed[segment].url);
    kept[i].missed[segment] = kept[i].missed[--kept[i].count];
}

static void release(int i) {
    while (kept[i].count) forget(i, 0);
    free(kept[i].missed);
    free(kept[i].url);
    kept[i].missed = NULL;
    kept[i].room = 0;
    kept[i].url = NULL;
    kept[i].failed = 0;
}

/* The place kept for this source, which it takes from the oldest if it has none. Under the lock. */
static int place(const char *url) {
    int i = find(url);
    if (i >= 0) return i;
    i = next;
    next = (next + 1) % KEPT;
    release(i);
    kept[i].url = strdup(url);
    return i;
}

static void mark(const char *url, int what, int failed) {
    pthread_mutex_lock(&lock);
    const int i = failed ? place(url) : find(url);
    if (i >= 0) {
        kept[i].failed = failed ? kept[i].failed | what : kept[i].failed & ~what;
        if (!failed && (what & MORNYE_NET_SEGMENT)) {
            while (kept[i].count) forget(i, 0);
        }
    }
    pthread_mutex_unlock(&lock);
}

static int is_at(const Missed *missed, const char *url, int64_t offset) {
    return missed->offset == offset && strcmp(missed->url, url) == 0;
}

static int missed_at(int i, const char *url, int64_t offset, int after) {
    for (int m = 0; m < kept[i].count; m++) {
        if (kept[i].missed[m].after == after && is_at(&kept[i].missed[m], url, offset)) return m;
    }
    return -1;
}

static void miss(const char *source, const char *url, int64_t offset, int after, uintptr_t at) {
    pthread_mutex_lock(&lock);
    const int i = place(source);
    if (missed_at(i, url, offset, after) < 0) {
        if (kept[i].count == kept[i].room) {
            Missed *more = realloc(kept[i].missed, (kept[i].room + 16) * sizeof(*more));
            if (more) {
                kept[i].missed = more;
                kept[i].room += 16;
            }
        }
        if (kept[i].count < kept[i].room) {
            kept[i].missed[kept[i].count++] = (Missed){strdup(url), offset, after, at};
        } else {
            kept[i].failed |= MORNYE_NET_SEGMENT;
        }
    }
    pthread_mutex_unlock(&lock);
}

/*
 * It was read on a later try: nothing of it is missing. A segment is that of one playlist; a playlist is
 * the same one whoever asks.
 */
static void found(const char *source, const char *url, int64_t offset, int after) {
    pthread_mutex_lock(&lock);
    const int i = find(source);
    for (int m = i < 0 ? -1 : kept[i].count - 1; m >= 0; m--) {
        const Missed *missed = &kept[i].missed[m];
        if ((missed->at || missed->after == after) && is_at(missed, url, offset)) forget(i, m);
    }
    pthread_mutex_unlock(&lock);
}

/* Whether any stream of the playlist that was read after stream `after` is played; true if unknown. */
static int is_played(const AVFormatContext *ic, int after) {
    int playlist = INT_MAX, played = 0;
    for (unsigned int i = 0; i < ic->nb_streams; i++) {
        const AVStream *stream = ic->streams[i];
        if (stream->id <= after || stream->id > playlist) continue;
        if (stream->id < playlist) played = 0;
        playlist = stream->id;
        if (stream->discard != AVDISCARD_ALL) played = 1;
    }
    return playlist == INT_MAX || played;
}

/*
 * A master playlist's other variants are read while it opens: what they lack is not missed. One that did
 * not open is told from a key, if its address does not say what it is, by where it was opened into: the
 * same place as the variants that did.
 */
static void drop_unplayed(const AVFormatContext *ic, uintptr_t playlists_at) {
    pthread_mutex_lock(&lock);
    const int i = find(ic->url);
    /* A playlist that did not open has no streams, so it is not the one that plays. */
    if (i >= 0) kept[i].failed &= ~MORNYE_NET_OPEN;
    for (int m = i < 0 ? -1 : kept[i].count - 1; m >= 0; m--) {
        const int after = kept[i].missed[m].after;
        if ((after != INT_MAX && !is_played(ic, after))
                || (after < 0 && playlists_at && kept[i].missed[m].at == playlists_at)) forget(i, m);
    }
    pthread_mutex_unlock(&lock);
}

/* FFmpeg's HLS reader keeps a playlist's fields that segments are opened into a few words apart. */
static int is_near(uintptr_t a, uintptr_t b) {
    return (a > b ? a - b : b - a) < 256;
}

static int failed_here(const Deadline *d, uintptr_t into) {
    for (int i = 0; i < d->failures; i++) {
        if (is_near(into, d->failed[i])) return 1;
    }
    return 0;
}

static void failed_at(Deadline *d, uintptr_t into) {
    if (d->opening && d->failures < PLAYLISTS && !failed_here(d, into)) d->failed[d->failures++] = into;
}

/*
 * The playlist whose reader opens a segment into pb. FFmpeg's HLS reader keeps two such fields per
 * playlist, a few words apart, and reads each playlist first right after the streams of the ones before.
 */
static int playlist_of(Deadline *d, AVIOContext *const *pb, int opened) {
    const uintptr_t at = (uintptr_t)pb;
    int i = 0;
    while (i < d->playlists && !is_near(at, d->playlist[i].at)) i++;
    if (i < d->playlists) return d->playlist[i].after;
    if (!d->opening) return INT_MAX;
    const int after = d->ic->nb_streams ? d->ic->streams[d->ic->nb_streams - 1]->id : -1;
    /* A key is opened from elsewhere, so only a segment says where its playlist reads. */
    if (opened && i < PLAYLISTS) {
        d->playlist[i].at = at;
        d->playlist[i].after = after;
        d->playlists++;
    }
    return after;
}

int mornye_net_take_lost(const char *url) {
    pthread_mutex_lock(&lock);
    const int i = find(url);
    int failed = 0;
    if (i >= 0) {
        failed = kept[i].failed | (kept[i].count ? MORNYE_NET_SEGMENT : 0);
        release(i);
    }
    pthread_mutex_unlock(&lock);
    return failed;
}

/*
 * An http response without a length that is not a station's: its end is the end of the source. Not one of a
 * server with ranges, which also a part of unstated total (`bytes 0-199/*`) is: FFmpeg goes on with that
 * one, and says when it breaks off.
 */
static int ends_with_its_body(AVIOContext *pb) {
    uint8_t *icy = NULL;
    if (!pb || avio_size(pb) >= 0 || (pb->seekable & AVIO_SEEKABLE_NORMAL) ||
        av_opt_get(pb, "icy_metadata_headers", AV_OPT_SEARCH_CHILDREN, &icy) < 0) return 0;
    const int station = icy && icy[0];
    av_free(icy);
    return !station;
}

/* StreamRelay.isLiveAddress: http://127.0.0.1:<port>/<32 hex digits>/live.<extension> */
static int is_relayed_station(const char *url) {
    static const char host[] = "http://127.0.0.1:";
    if (strncmp(url, host, sizeof(host) - 1) != 0) return 0;
    const char *path = strchr(url + sizeof(host) - 1, '/');
    return path && strspn(path + 1, "0123456789abcdef") == 32 && strncmp(path + 33, "/live.", 6) == 0;
}

static int is_playlist(const char *url) {
    const size_t length = strcspn(url, "?#");
    return (length > 5 && strncasecmp(url + length - 5, ".m3u8", 5) == 0)
            || (length > 4 && strncasecmp(url + length - 4, ".m3u", 4) == 0);
}

/*
 * Whether pb is a local of FFmpeg's HLS reader, a few frames up this thread's stack: it opens keys and
 * playlists into one, and segments into a field of their playlist.
 */
static int is_local(AVIOContext *const *pb) {
    return (uintptr_t)pb - (uintptr_t)__builtin_frame_address(0) < 65536;
}

/* A failure that no status code explains: what FFmpeg calls a network error. */
static int is_network_error(int error) {
    switch (error) {
    case AVERROR_HTTP_BAD_REQUEST:
    case AVERROR_HTTP_UNAUTHORIZED:
    case AVERROR_HTTP_FORBIDDEN:
    case AVERROR_HTTP_NOT_FOUND:
    case AVERROR_HTTP_TOO_MANY_REQUESTS:
    case AVERROR_HTTP_OTHER_4XX:
    case AVERROR_HTTP_SERVER_ERROR:
    case AVERROR_EXIT:
    case AVERROR(EINVAL):
    case AVERROR(ENOMEM):
        return 0;
    default:
        return error < 0;
    }
}

/*
 * Whether a segment or key that was not given is asked for again. Not a part from the middle of a file that
 * fails with EIO: that is FFmpeg's answer to a server that sends the file from its start.
 */
static int is_worth_another(int error, int64_t offset) {
    return (error == AVERROR_HTTP_SERVER_ERROR || is_network_error(error))
            && !(offset && error == AVERROR(EIO));
}

static int is_stopped(const AVFormatContext *ic) {
    return ic->interrupt_callback.callback && ic->interrupt_callback.callback(ic->interrupt_callback.opaque);
}

static int rest(const AVFormatContext *ic, int seconds) {
    for (int i = 0; !is_stopped(ic); i++) {
        if (i >= seconds * 10) return 1;
        av_usleep(100000);
    }
    return 0;
}

/* Waits for the next try, if there is time for one. */
static int may_try(const AVFormatContext *ic, int64_t *since, int *tries, int64_t budget) {
    const int wait = *tries == 0 ? 0 : *tries == 1 ? 1 : 3;
    const int64_t now = av_gettime_relative();
    if (!*since) *since = now;
    if (now - *since + wait * INT64_C(1000000) > budget) return 0;
    ++*tries;
    return rest(ic, wait);
}

/* A segment or key that the network did not give is asked for again. */
static int open_piece(AVFormatContext *ic, AVIOContext **pb, const char *url, int flags, AVDictionary **options,
                      int64_t offset, int64_t budget) {
    AVDictionary *asked = NULL;
    if (options) av_dict_copy(&asked, *options, 0);
    int result = default_open(ic, pb, url, flags, options);
    int64_t since = 0;
    int tries = 0;
    while (is_worth_another(result, offset) && may_try(ic, &since, &tries, budget)) {
        AVDictionary *again = NULL;
        av_dict_copy(&again, asked, 0);
        result = default_open(ic, pb, url, flags, &again);
        av_dict_free(&again);
    }
    av_dict_free(&asked);
    return result;
}

/* The source whose FFmpeg call runs on this thread. */
static __thread Deadline *current;
/*
 * FFmpeg's reader of a connection, which piece_read stands in front of. It is one function for every
 * connection, but the threads that open sources store it while others read it.
 */
static int (*_Atomic url_read)(void *, uint8_t *, int);

/* Closes the connection of pb, which stays: the server may have only this one for what is asked next. */
static void hang_up(AVIOContext *pb) {
    uint8_t *buffer = pb->opaque ? av_malloc(1) : NULL;
    AVIOContext *other = buffer ? avio_alloc_context(buffer, 1, 0, pb->opaque, NULL, NULL, NULL) : NULL;
    if (!other) {
        av_free(buffer);
        return;
    }
    avio_close(other);
    pb->opaque = NULL;
    pb->seek = NULL;
}

static int reopen(AVFormatContext *ic, const Part *part, int64_t from, AVIOContext **pb) {
    AVDictionary *options = NULL;
    av_dict_copy(&options, part->options, 0);
    av_dict_set_int(&options, "offset", part->offset + from, 0);
    const int result = default_open(ic, pb, part->url, part->flags, &options);
    av_dict_free(&options);
    return result;
}

/*
 * Gives part->pb a new connection for the rest of what broke off. It is asked for from where it broke off;
 * if the server has no such part, and for what is decrypted (only whole), from its start, and what was
 * given already is read over. A server that breaks off at the same place every time is given up.
 */
static int resume(Deadline *d, Part *part) {
    AVFormatContext *ic = d->ic;
    AVIOContext *pb = part->pb;
    hang_up(pb);
    if (pb->opaque || part->stale >= 2) return 0;
    part->broke = part->got;
    const int64_t budget = part->at ? TRY_SHORT
            : d->opening && failed_here(d, part->into) ? TRY_OPEN : TRY_READ;
    const int64_t began = av_gettime_relative();
    while (part->lost + (av_gettime_relative() - began) < LOST_MOST
            && may_try(ic, &part->since, &part->tries, budget)) {
        /* The tries have their own time: they do not use up what an opening has without progress. */
        progressed(d);
        /* A playlist may come compressed, whose bytes are not those that are counted. */
        int64_t from = part->encrypted || part->at ? 0 : part->got;
        AVIOContext *other = NULL;
        int result = reopen(ic, part, from, &other);
        if (from && result < 0 && result != AVERROR_EXIT
                && (result == AVERROR(EIO) || !is_worth_another(result, 0))) {
            from = 0;
            result = reopen(ic, part, from, &other);
        }
        if (result >= 0) {
            pb->opaque = other->opaque;
            pb->seek = other->seek;
            other->opaque = NULL;
            default_close(ic, other);
            part->skip = part->got - from;
            if (!from && part->got) part->stale++;
            progressed(d);
            part->lost += av_gettime_relative() - began;
            return 1;
        }
        if (!is_worth_another(result, part->offset)) return 0;
    }
    return 0;
}

/* Reads a segment or key, and goes on with one that breaks off, so that FFmpeg does not see it did. */
static int piece_read(void *opaque, uint8_t *buf, int size) {
    if (!opaque) return AVERROR(EIO);
    Deadline *d = current;
    Part *part = NULL;
    for (int i = 0; d && !part && i < PARTS; i++) {
        if (d->part[i].pb && d->part[i].whole && d->part[i].pb->opaque == opaque) part = &d->part[i];
    }
    if (!part) return url_read(opaque, buf, size);
    for (;;) {
        const int64_t asked = av_gettime_relative();
        int n = url_read(part->pb->opaque, buf,
                         part->skip && part->skip < size ? (int)part->skip : size);
        if (n > 0 && !part->skip) {
            part->got += n;
            part->stale = 0;
            if (part->got - part->broke >= FFMIN(part->whole / 4, ENOUGH)) part->since = part->tries = 0;
            return n;
        }
        if (n == AVERROR_EXIT) return n;
        if (n <= 0 && part->got >= part->whole) return AVERROR_EOF;
        part->lost += av_gettime_relative() - asked;
        if (n > 0) {
            /* Reading over what was given already is no progress: it costs like the failure before it. */
            part->skip -= n;
            if (part->lost < LOST_MOST) continue;
            n = AVERROR(ETIMEDOUT);
        }
        if (!resume(d, part)) {
            if (is_stopped(d->ic)) return AVERROR_EXIT;
            part->lacking = 1;
            failed_at(d, part->into);
            return n;
        }
    }
}

static Part *watch(Deadline *d, const Part *part) {
    for (int i = 0; d && i < PARTS; i++) {
        if (d->part[i].pb) continue;
        d->part[i] = *part;
        d->part[i].url = strdup(part->url);
        if (d->part[i].url) return &d->part[i];
        d->part[i].pb = NULL;
        break;
    }
    return NULL;
}

static void unwatch(Part *part) {
    free(part->url);
    av_dict_free(&part->options);
    part->pb = NULL;
}

/*
 * Whether a segment that is closed lacks its end. FFmpeg's HLS reader goes on to the next one without a
 * word. One with a known size was gone on with by piece_read, or given up.
 */
static int is_cut_short(AVIOContext *pb, const Part *part) {
    if (part->whole) return part->lacking;
    const int error = pb->error;
    if (error >= 0 || error == AVERROR_EOF || error == AVERROR_EXIT || error == AVERROR(EAGAIN)) return 0;
    /* FFmpeg calls the end of a response without a length an I/O error. */
    return !(error == AVERROR(EIO) && avio_size(pb) < 0);
}

static void judge(const AVFormatContext *ic, Deadline *d, AVIOContext *pb, const Part *part) {
    if (!part->at) {
        /* Once the played streams are known, what another variant lacks is not missed. */
        if (is_cut_short(pb, part) && !(d->chosen && !is_played(ic, part->after))) {
            miss(ic->url, part->url, part->offset, part->after, 0);
        }
        return;
    }
    /* A key is read for its 16 bytes and no further; a playlist is read to its end. */
    const int64_t read = avio_tell(pb);
    if (read > KEY_BYTES) {
        if (d->opening && part->after < 0) d->playlists_at = part->at;
        found(ic->url, part->url, part->offset, part->after);
    } else if (read < KEY_BYTES || avio_size(pb) > KEY_BYTES + KEY_SPARE) {
        miss(ic->url, part->url, part->offset, part->after, part->at);
    }
}

static int close_source(AVFormatContext *ic, AVIOContext *pb) {
    Deadline *d = deadline_of(ic);
    for (int i = 0; d && pb && i < PARTS; i++) {
        if (d->part[i].pb != pb) continue;
        if (!d->part[i].at) d->last = d->part[i].after;
        if (ic->url && !d->seeking) judge(ic, d, pb, &d->part[i]);
        unwatch(&d->part[i]);
    }
    return default_close(ic, pb);
}

/* A failed seek while a source is opened: what then cannot be read is lost, not unknown. */
static int64_t watched_seek(void *opaque, int64_t offset, int whence) {
    Deadline *d = current;
    const int64_t result = d->seek(opaque, offset, whence);
    if (result < 0 && whence != AVSEEK_SIZE && result != AVERROR(ENOSYS) && result != AVERROR_EXIT) {
        d->unreachable = 1;
    }
    return result;
}

/* Every source a network track opens, its HLS segments included. */
static int open_source(AVFormatContext *ic, AVIOContext **pb, const char *url, int flags,
                       AVDictionary **options) {
    /* The part of a segment file that is one segment. */
    const AVDictionaryEntry *from = options ? av_dict_get(*options, "offset", NULL, 0) : NULL;
    const int64_t offset = from ? strtoll(from->value, NULL, 10) : 0;
    const AVDictionaryEntry *to = options ? av_dict_get(*options, "end_offset", NULL, 0) : NULL;
    Deadline *deadline = deadline_of(ic);
    const int64_t length = to ? strtoll(to->value, NULL, 10) - offset : 0;
    Part part = {
        .offset = offset,
        .at = is_local(pb) ? (uintptr_t)pb : 0,
        .into = (uintptr_t)pb,
        .encrypted = strncmp(url, "crypto", 6) == 0,
        .flags = flags,
    };
    const int source = ic->url && strcmp(url, ic->url) == 0;
    /* A segment, a key, or a playlist whose address does not say so. */
    const int piece = ic->url && !source && !is_playlist(url);
    int result;
    if (piece && options) {
        /* What fails is asked for again here: FFmpeg's retry would start a decrypted or unranged one over. */
        av_dict_set(options, "reconnect", "0", 0);
        av_dict_set(options, "reconnect_streamed", "0", 0);
        av_dict_set(options, "reconnect_on_network_error", "0", 0);
        av_dict_set(options, "reconnect_on_http_error", NULL, 0);
        av_dict_set(options, "seekable", "1", 0);
        if (part.encrypted) av_dict_set_int(options, "rw_timeout", SILENT_ENCRYPTED, 0);
        av_dict_copy(&part.options, *options, 0);
        const int64_t budget = part.at || (deadline && deadline->opening && failed_here(deadline, part.into))
                ? TRY_SHORT : TRY_OPEN;
        result = open_piece(ic, pb, url, flags, options, offset, budget);
    } else {
        result = default_open(ic, pb, url, flags, options);
    }
    if (ic->url && result != AVERROR_EXIT) {
        if (!piece) {
            /* A playlist is asked for again. */
            mark(ic->url, MORNYE_NET_OPEN, result < 0);
            if (deadline && deadline->opening && !source && !ic->nb_streams && part.at && result >= 0) {
                deadline->playlists_at = part.at;
            }
        } else {
            /*
             * FFmpeg asks for a segment's key just before the segment, after the segment before it: while
             * the source is opened, after the streams of the playlists before.
             */
            part.after = !deadline ? INT_MAX
                    : part.at && !deadline->opening ? deadline->last
                    : playlist_of(deadline, pb, result >= 0 && !part.at);
            if (deadline && !part.at) deadline->last = part.after;
            if (result < 0) {
                if (deadline && !part.at) failed_at(deadline, part.into);
                miss(ic->url, url, offset, part.after, part.at);
            } else {
                /* A key that comes later does not bring back the segment it cost, so only its close tells. */
                if (!part.at) found(ic->url, url, offset, part.after);
                part.pb = *pb;
                part.url = (char *)url;
                const int64_t size = part.options ? avio_size(*pb) : -1;
                /* A reply that states no total size leaves a byte range segment its length. */
                const int64_t bytes = size < 0 ? length
                        : length && length < size - offset ? length : size - offset;
                const int64_t whole = bytes - (part.encrypted ? KEY_BYTES : 0);
                part.whole = whole > 0 ? whole : 0;
                Part *watched = watch(deadline, &part);
                if (watched) {
                    part.options = NULL; /* it is the watched one's now */
                    if (watched->whole && (*pb)->read_packet != piece_read) {
                        url_read = (*pb)->read_packet;
                        (*pb)->read_packet = piece_read;
                    }
                }
            }
        }
    }
    av_dict_free(&part.options);
    if (result >= 0) progressed(deadline);
    /* FFmpeg asks for a range from the start, so a body without a length is from a server that has none. */
    if (result >= 0 && !piece && ends_with_its_body(*pb)) {
        av_opt_set(*pb, "reconnect", "0", AV_OPT_SEARCH_CHILDREN);
        av_opt_set(*pb, "reconnect_streamed", "0", AV_OPT_SEARCH_CHILDREN);
    }
    if (result >= 0 && source && deadline && deadline->opening && (*pb)->seek) {
        deadline->seek = (*pb)->seek;
        (*pb)->seek = watched_seek;
    }
    return result;
}

static void discard(Deadline *d) {
    for (int i = 0; d && i < PARTS; i++) {
        if (d->part[i].pb) unwatch(&d->part[i]);
    }
    free(d);
}

static int is_web_url(const char *url) {
    return strncasecmp(url, "http://", 7) == 0 || strncasecmp(url, "https://", 8) == 0;
}

int __real_avformat_open_input(AVFormatContext **ic, const char *url, const AVInputFormat *format,
                               AVDictionary **options);

int __wrap_avformat_open_input(AVFormatContext **ic, const char *url, const AVInputFormat *format,
                               AVDictionary **options) {
    Deadline *deadline = NULL;
    if (ic && *ic && url && au_is_network_url(url)) {
        deadline = calloc(1, sizeof(*deadline));
        if (!deadline) return AVERROR(ENOMEM);
        deadline->caller = (*ic)->interrupt_callback;
        deadline->ic = *ic;
        deadline->limit = GIVE_UP;
        deadline->last = INT_MAX;
        /* Before the open: every connection keeps its own copy of the callback. */
        (*ic)->interrupt_callback = (AVIOInterruptCB){waited_too_long, deadline};
        if (options && is_relayed_station(url)) {
            deadline->limit = GIVE_UP_RELAY;
            av_dict_set(options, "reconnect", "0", 0);
            av_dict_set(options, "reconnect_streamed", "0", 0);
            av_dict_set(options, "reconnect_max_retries", "0", 0);
            av_dict_set(options, "reconnect_on_http_error", NULL, 0);
            av_dict_set_int(options, "rw_timeout", GIVE_UP_RELAY, 0);
            av_dict_set_int(options, "timeout", GIVE_UP_RELAY, 0);
        }
        pthread_mutex_lock(&lock);
        default_open = (*ic)->io_open;
        pthread_mutex_unlock(&lock);
        (*ic)->io_open = open_source;
        pthread_mutex_lock(&lock);
        default_close = (*ic)->io_close2;
        pthread_mutex_unlock(&lock);
        (*ic)->io_close2 = close_source;
        /* FFmpeg 9.1 aborts in hls.c when a reused connection loses the last segments. */
        if (options) av_dict_set(options, "http_persistent", "0", 0);
        /*
         * HLS segments need not be named like media. This drops only FFmpeg's check of their names, and only
         * for a web source: what a playlist may open is still held to FFaudio's protocol list.
         */
        if (options && is_web_url(url)) av_dict_set(options, "extension_picky", "0", 0);
    }
    waiting(deadline);
    if (deadline) deadline->opening = 1;
    Deadline *const outer = current;
    current = deadline;
    int result = __real_avformat_open_input(ic, url, format, options);
    current = outer;
    if (!deadline) return result;
    if (result >= 0) {
        deadline->opening = 0;
        if ((*ic)->pb && (*ic)->pb->seek == watched_seek) (*ic)->pb->seek = deadline->seek;
        progressed(deadline);
        if (strstr((*ic)->iformat->name, "hls")) deadline->limit = GIVE_UP_HLS;
        return result;
    }
    if (deadline->expired || (deadline->unreachable && result == AVERROR_INVALIDDATA)) {
        result = AVERROR(ETIMEDOUT);
    }
    discard(deadline); /* the failed open has freed the context */
    return result;
}

int __real_avformat_find_stream_info(AVFormatContext *ic, AVDictionary **options);

int __wrap_avformat_find_stream_info(AVFormatContext *ic, AVDictionary **options) {
    Deadline *deadline = deadline_of(ic);
    waiting(deadline);
    Deadline *const outer = current;
    current = deadline;
    const int result = __real_avformat_find_stream_info(ic, options);
    current = outer;
    if (!deadline) return result;
    /* A stream that stalled or broke here may look like a format that is not known. */
    const int error = ic->pb ? ic->pb->error : 0;
    if (ic->url && (deadline->expired || (error < 0 && error != AVERROR_EOF && error != AVERROR_EXIT
            && !(error == AVERROR(EIO) && ends_with_its_body(ic->pb))))) {
        mark(ic->url, MORNYE_NET_PROBE, 1);
    }
    if (deadline->expired) return result < 0 ? AVERROR(ETIMEDOUT) : result;
    progressed(deadline);
    return result;
}

int __real_avformat_seek_file(AVFormatContext *ic, int stream, int64_t min, int64_t ts, int64_t max, int flags);

int __wrap_avformat_seek_file(AVFormatContext *ic, int stream, int64_t min, int64_t ts, int64_t max, int flags) {
    Deadline *deadline = deadline_of(ic);
    if (deadline) {
        /* Another part of the source: it gets its own time, and what failed before no longer counts. */
        deadline->expired = 0;
        deadline->since = av_gettime_relative();
    }
    if (ic->url) mark(ic->url, MORNYE_NET_READ | MORNYE_NET_OPEN | MORNYE_NET_SEGMENT, 0);
    if (deadline) deadline->seeking = 1;
    Deadline *const outer = current;
    current = deadline;
    const int result = __real_avformat_seek_file(ic, stream, min, ts, max, flags);
    current = outer;
    if (deadline) deadline->seeking = 0;
    if (deadline && !deadline->expired) progressed(deadline);
    return result;
}

void __real_avformat_close_input(AVFormatContext **ic);

void __wrap_avformat_close_input(AVFormatContext **ic) {
    Deadline *deadline = ic ? deadline_of(*ic) : NULL;
    __real_avformat_close_input(ic);
    discard(deadline);
}

int __real_av_read_frame(AVFormatContext *ic, AVPacket *packet);

/* The source whose last read on this thread failed although there was no I/O error. */
static __thread const AVFormatContext *failing;

int __wrap_av_read_frame(AVFormatContext *ic, AVPacket *packet) {
    Deadline *deadline = deadline_of(ic);
    if (deadline && !deadline->chosen && ic->url) {
        /* FFaudio has discarded the streams it does not play before it first reads. */
        deadline->chosen = 1;
        drop_unplayed(ic, deadline->playlists_at);
    }
    waiting(deadline);
    Deadline *const outer = current;
    current = deadline;
    const int result = __real_av_read_frame(ic, packet);
    current = outer;
    if (result >= 0 || result == AVERROR(EAGAIN)) progressed(deadline);
    if (!ic->url) return result;
    if (result < 0 && deadline && deadline->expired) {
        /* FFmpeg may call the interrupted read an end of file. */
        if (ic->pb) ic->pb->error = AVERROR(ETIMEDOUT);
        mark(ic->url, MORNYE_NET_READ, 1);
        return AVERROR(ETIMEDOUT);
    }
    if (result >= 0) {
        if (failing == ic) {
            failing = NULL;
            mark(ic->url, MORNYE_NET_READ, 0);
        }
        /* It reads again (a later retry worked, or a seek). avio keeps the old error, which would count as a
           new one at the end. While eof_reached is set, these are packets from before the failure. */
        if (ic->pb && ic->pb->error && !ic->pb->eof_reached) {
            ic->pb->error = 0;
            mark(ic->url, MORNYE_NET_READ, 0);
        }
        return result;
    }
    const int error = ic->pb ? ic->pb->error : 0;
    if (error == 0 && result != AVERROR_EOF && result != AVERROR_EXIT && result != AVERROR(EAGAIN)
            && ic->pb && !ic->pb->eof_reached) {
        /* The data itself cannot be read: not an I/O failure, and not a file that is short. */
        failing = ic;
        mark(ic->url, MORNYE_NET_READ, 1);
        return result;
    }
    if (error >= 0 || error == AVERROR_EOF || error == AVERROR_EXIT || error == AVERROR(EAGAIN)) return result;
    /* FFmpeg calls the end of a response without a length an I/O error. A reset or a timeout has its own. */
    if (error == AVERROR(EIO) && ends_with_its_body(ic->pb)) {
        ic->pb->error = 0;
        return AVERROR_EOF;
    }
    mark(ic->url, MORNYE_NET_READ, 1);
    return result;
}
