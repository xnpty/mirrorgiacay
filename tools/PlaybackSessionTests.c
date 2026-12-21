// Copyright © 2026 xnpty
// Exercise the receiver's RTSP handlers with in-memory streams and plists.
// No network listener, user media, device, or audio output is involved.
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "raop.c"
#include "raop_rtp.c"
// The two transport units normally have independent static helper names.
#define raop_rtp_parse_remote raop_mirror_parse_remote
#include "raop_rtp_mirror.c"
#undef raop_rtp_parse_remote

static int failures;
#define CHECK(condition, name) do { if (!(condition)) { \
    fprintf(stderr, "FAIL   %s\n", name); ++failures; } } while (0)

static bool ended_audio, ended_video;
static audio_format_info last_format;
static unsigned int configurations;

static void teardown(void *ctx, bool *audio, bool *video, raop_connection_t *connection) {
    ended_audio = *audio;
    ended_video = *video;
}
static void configure(void *ctx, audio_format_info *format, raop_connection_t *connection) {
    last_format = *format;
    ++configurations;
}

static http_response_t *request(raop_conn_t *conn, const char *method, bool audio, bool video, int ct) {
    plist_t root = plist_new_dict();
    plist_t streams = plist_new_array();
    plist_dict_set_item(root, "streams", streams);
    if (audio) {
        plist_t stream = plist_new_dict();
        plist_dict_set_item(stream, "type", plist_new_uint(96));
        if (ct) plist_dict_set_item(stream, "ct", plist_new_uint(ct));
        if (ct == 4) {
            plist_dict_set_item(stream, "controlPort", plist_new_uint(8050));
            plist_dict_set_item(stream, "sr", plist_new_uint(48000));
            plist_dict_set_item(stream, "spf", plist_new_uint(1024));
            plist_dict_set_item(stream, "audioFormat", plist_new_uint(0x800000));
            plist_dict_set_item(stream, "isMedia", plist_new_bool(1));
            plist_dict_set_item(stream, "usingScreen", plist_new_bool(1));
        }
        plist_array_append_item(streams, stream);
    }
    if (video) {
        plist_t stream = plist_new_dict();
        plist_dict_set_item(stream, "type", plist_new_uint(110));
        plist_array_append_item(streams, stream);
    }
    uint32_t size = 0;
    char *body = NULL;
    if (audio || video) plist_to_bin(root, &body, &size);
    plist_free(root);
    assert(((!audio && !video) || (body && size)) && size < 2000);
    char bytes[4096];
    int header = snprintf(bytes, sizeof(bytes), "%s rtsp://localhost/1 RTSP/1.0\r\nCSeq: 42\r\n"
                          "Content-Type: application/x-apple-binary-plist\r\nContent-Length: %u\r\n\r\n", method, size);
    if (size) memcpy(bytes + header, body, size);
    free(body);
    http_request_t *req = http_request_init();
    http_request_add_data(req, bytes, (int)size + header);
    assert(http_request_is_complete(req) && !http_request_has_error(req));
    http_response_t *response = NULL;
    conn_request(conn, req, &response);
    http_request_destroy(req);
    assert(response != NULL);
    CHECK(!http_response_get_disconnect(response), "valid request handled without a forced disconnect");
    return response;
}

static bool closes(http_response_t *response) {
    int length = 0;
    const char *bytes = http_response_get_data(response, &length);
    assert(bytes && length > 0);
    bool result = memmem(bytes, length, "Connection: close", 17) != NULL;
    http_response_destroy(response);
    return result;
}

static plist_t setup_result(http_response_t *reply) {
    int length = 0;
    const char *bytes = http_response_get_data(reply, &length);
    CHECK(!memmem(bytes, length, "Connection: close", 17), "SETUP keeps the connection open");
    const char *body = memmem(bytes, length, "\r\n\r\n", 4);
    assert(body);
    body += 4;
    plist_t root = NULL;
    plist_from_bin(body, (uint32_t)(bytes + length - body), &root);
    assert(root);
    http_response_destroy(reply);
    return root;
}

static void check_audio_setup(raop_conn_t *conn, unsigned int ct) {
    unsigned int count = configurations;
    plist_t root = setup_result(request(conn, "SETUP", true, false, ct));
    plist_t result = plist_array_get_item(plist_dict_get_item(root, "streams"), 0);
    uint64_t data = 0, control = 0;
    plist_get_uint_val(plist_dict_get_item(result, "dataPort"), &data);
    plist_get_uint_val(plist_dict_get_item(result, "controlPort"), &control);
    CHECK(data == 8001 && control == 8002, "active audio SETUP returns the existing ports");
    CHECK(configurations == count + (ct != 0), "a port-only refresh preserves the current decoder");
    if (ct) CHECK(last_format.ct == ct, "a change of compression type reaches the player");
    if (ct == 4) {
        CHECK(last_format.sr == 48000 && last_format.spf == 1024, "AAC media packet timing");
        CHECK(last_format.isMedia && last_format.usingScreen && last_format.audioFormat == 0x800000,
              "media and screen flags passed to the player");
    } else if (ct) {
        CHECK(last_format.sr == 0 && last_format.spf == 0 && !last_format.isMedia &&
              !last_format.usingScreen && !last_format.audioFormat, "omitted audio fields use codec defaults");
    }
    plist_free(root);
}

static void check_video_retry(raop_conn_t *conn) {
    plist_t root = setup_result(request(conn, "SETUP", false, true, 0));
    plist_t result = plist_array_get_item(plist_dict_get_item(root, "streams"), 0);
    uint64_t port = 0, type = 0;
    plist_get_uint_val(plist_dict_get_item(result, "dataPort"), &port);
    plist_get_uint_val(plist_dict_get_item(result, "type"), &type);
    CHECK(type == 110 && port == 8003, "screen SETUP retry reuses the active session");
    plist_free(root);
}

static void check_direct_play(raop_conn_t *conn, const char *query, const char *status) {
    http_request_t *request = http_request_init();
    http_request_add_data(request, query, (int)strlen(query));
    assert(http_request_is_complete(request) && !http_request_has_error(request));
    http_response_t *reply = NULL;
    conn_request(conn, request, &reply);
    http_request_destroy(request);
    CHECK(reply, "direct playback requests always receive an answer");
    if (!reply) return;
    int length = 0;
    const char *data = http_response_get_data(reply, &length);
    CHECK(length > (int)strlen(status) && !memcmp(data, status, strlen(status)),
          "unsupported direct video is never acknowledged as playing");
    CHECK(memmem(data, length, "Content-Length: 0", 17), "empty response has an explicit length");
    CHECK(!http_response_get_disconnect(reply) && !closes(reply), "unsupported route leaves mirroring open");
}

int main(void) {
    logger_t *log = logger_init();
    logger_set_level(log, LOGGER_ERR);
    raop_t server = { .logger = log };
    server.callbacks.conn_teardown = teardown;
    server.callbacks.audio_get_format = configure;
    raop_rtp_t audio = { .logger = log, .running = 1, .data_lport = 8001, .control_lport = 8002 };
    raop_rtp_mirror_t video = { .logger = log, .running = 1, .mirror_data_lport = 8003 };
    MUTEX_CREATE(audio.run_mutex);
    MUTEX_CREATE(video.run_mutex);
    raop_conn_t session = { .raop = &server, .raop_rtp = &audio, .raop_rtp_mirror = &video };
    uint64_t features = strtoull(AIRPLAY_FEATURES, NULL, 0);
    CHECK(features == strtoull(RAOP_FT, NULL, 0), "discovery agrees on capabilities");
    CHECK((features & 0x280) == 0x280, "screen mirroring and audio remain available");
    CHECK(!(features & 0x1d), "no direct video or HLS capabilities");
    check_direct_play(&session, "POST /play HTTP/1.1\r\nContent-Length: 0\r\n\r\n", "HTTP/1.1 501 ");
    check_direct_play(&session, "GET /playback-info HTTP/1.1\r\n\r\n", "HTTP/1.1 501 ");
    check_direct_play(&session, "POST /play RTSP/1.0\r\nCSeq: 15\r\nContent-Length: 0\r\n\r\n", "RTSP/1.0 501 ");
    CHECK(video.running && audio.running && !ended_audio && !ended_video, "route probe preserves both streams");
    unsigned short port = 0;
    raop_rtp_start_mirror(&video, 1, &port, 0);
    CHECK(port == 8003, "active video SETUP returns the existing port");
    for (int i = 0; i < 100; ++i) {
        check_audio_setup(&session, 8);
        check_audio_setup(&session, 4);
        check_audio_setup(&session, 0);
        check_video_retry(&session);
    }
    // Mark fake workers joined so no pthread or socket operation is needed.
    audio.joined = video.joined = 1;
    CHECK(!closes(request(&session, "TEARDOWN", true, false, 0)), "audio transition preserves the RTSP connection");
    CHECK(ended_audio && !ended_video && video.running, "audio transition preserves video");
    unsigned int before_resume = configurations;
    plist_t resumed = setup_result(request(&session, "SETUP", true, false, 0));
    plist_free(resumed);
    CHECK(configurations == before_resume + 1 && last_format.ct == 4 && last_format.sr == 48000,
          "an audio-only pause restores the last format even on a port-only SETUP");
    raop_conn_t other = { .raop = &server, .raop_rtp = &audio, .raop_rtp_mirror = &video };
    check_audio_setup(&other, 0);
    CHECK(closes(request(&session, "TEARDOWN", true, true, 0)), "full teardown closes the session");
    CHECK(ended_audio && ended_video, "full teardown notifies both streams");
    CHECK(closes(request(&session, "TEARDOWN", false, true, 0)), "ending video closes the session");
    session.raop_rtp_mirror = NULL;
    CHECK(closes(request(&session, "TEARDOWN", true, false, 0)), "standalone audio can close normally");
    session.raop_rtp = NULL;
    CHECK(closes(request(&session, "TEARDOWN", false, false, 0)), "bodyless teardown closes normally");
    CHECK(!ended_audio && !ended_video, "bodyless teardown resets the whole session");
    MUTEX_DESTROY(video.run_mutex);
    MUTEX_DESTROY(audio.run_mutex);
    logger_destroy(log);
    if (failures) return 1;
    puts("PASS   AirPlay playback transitions, active ports, audio defaults and independent teardown");
    return 0;
}
