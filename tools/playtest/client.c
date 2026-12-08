#define _POSIX_C_SOURCE 200809L
#include "Limelight.h"
#include <arpa/inet.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static atomic_uint frames;
static atomic_uint audio_packets;
static atomic_int terminated_code;
static atomic_llong connection_started_us;
static volatile sig_atomic_t stop_requested;
static FILE *timestamps;

static long long monotonic_microseconds(void) {
    struct timespec value;
    if (clock_gettime(CLOCK_MONOTONIC, &value)) return 0;
    return (long long)value.tv_sec * 1000000LL + value.tv_nsec / 1000;
}

static int frame(PDECODE_UNIT video) {
    (void)video;
    long long now = monotonic_microseconds();
    unsigned before = atomic_fetch_add(&frames, 1);
    if (!before) {
        long long started = atomic_load(&connection_started_us);
        fprintf(stderr, "first_video_ms=%.1f\n", (double)(now - started) / 1000.0);
    }
    if (timestamps) fprintf(timestamps, "%lld\n", now);
    return DR_OK;
}

static void audio(char *data, int length) {
    (void)data;
    (void)length;
    ++audio_packets;
}

static void log_message(const char *format, ...) {
    va_list args;
    va_start(args, format);
    vfprintf(stderr, format, args);
    va_end(args);
}

static void terminated(int code) {
    terminated_code = code;
    fprintf(stderr, "Connection terminated: %d\n", code);
}

static void stop_now(int signal_number) {
    (void)signal_number;
    stop_requested = 1;
}

int main(int argc, char **argv) {
    if (argc != 9) {
        fprintf(stderr, "usage: client HOST RTSP WIDTH HEIGHT FPS SECONDS COMMANDS TIMESTAMPS\n");
        return 2;
    }
    int duration = atoi(argv[6]);
    signal(SIGTERM, stop_now);
    signal(SIGINT, stop_now);
    char key[33];
    unsigned iv;
    if (scanf("%32s %u", key, &iv) != 2 || strlen(key) != 32) return 2;
    timestamps = fopen(argv[8], "w");
    if (!timestamps) return 3;
    setvbuf(timestamps, NULL, _IOFBF, 1 << 20);
    SERVER_INFORMATION server = {
        .address = argv[1],
        .serverInfoAppVersion = "7.1.431.-1",
        .serverInfoGfeVersion = "3.23.0.74",
        .rtspSessionUrl = argv[2],
        .serverCodecModeSupport = SCM_H264,
    };
    STREAM_CONFIGURATION stream = {
        .width = atoi(argv[3]), .height = atoi(argv[4]), .fps = atoi(argv[5]),
        .bitrate = 10000, .packetSize = 1024,
        .streamingRemotely = STREAM_CFG_LOCAL,
        .audioConfiguration = AUDIO_CONFIGURATION_STEREO,
        .supportedVideoFormats = VIDEO_FORMAT_H264,
    };
    for (int i = 0; i < 16; ++i) {
        unsigned byte;
        if (sscanf(key + 2 * i, "%2x", &byte) != 1) return 2;
        stream.remoteInputAesKey[i] = (char)byte;
    }
    memset(key, 0, sizeof(key));
    iv = htonl(iv);
    memcpy(stream.remoteInputAesIv, &iv, sizeof(iv));
    CONNECTION_LISTENER_CALLBACKS listener = {
        .logMessage = log_message, .connectionTerminated = terminated,
    };
    DECODER_RENDERER_CALLBACKS video = {.submitDecodeUnit = frame};
    AUDIO_RENDERER_CALLBACKS sound = {.decodeAndPlaySample = audio};
    atomic_store(&connection_started_us, monotonic_microseconds());
    int status = LiStartConnection(&server, &stream, &listener, &video, &sound, NULL, 0, NULL, 0);
    if (status) return 4;
    FILE *commands = fopen(argv[7], "r");
    if (!commands) {
        LiStopConnection();
        return 3;
    }
    time_t start = time(NULL);
    time_t last_print = 0;
    int state = 0, arrived = 0;
    short lx = 0, ly = 0, rx = 0, ry = 0;
    long remainder = 0;
    while (time(NULL) - start < duration && !atomic_load(&terminated_code) && !stop_requested) {
        long offset = ftell(commands);
        char line[128];
        if (remainder <= 0 && fgets(line, sizeof(line), commands) && strchr(line, '\n')) {
            int hold = 400, x = 0, y = 0, u = 0, v = 0;
            unsigned buttons = 0;
            if (sscanf(line, "%x %d %d %d %d %d", &buttons, &hold, &x, &y, &u, &v) >= 1) {
                state = (int)buttons;
                lx = (short)x; ly = (short)y; rx = (short)u; ry = (short)v;
                remainder = hold;
            }
        } else {
            clearerr(commands);
            fseek(commands, offset, SEEK_SET);
        }
        if (!arrived) {
            LiSendControllerArrivalEvent(0, 1, LI_CTYPE_XBOX, 0xffff, LI_CCAP_ANALOG_TRIGGERS);
            arrived = 1;
        }
        if (time(NULL) - start >= 2) LiSendControllerEvent(state, 0, 0, lx, ly, rx, ry);
        if (remainder > 0) {
            remainder -= 50;
            if (remainder <= 0) state = lx = ly = rx = ry = 0;
        }
        if ((time(NULL) - start) % 10 == 0 && time(NULL) != last_print) {
            last_print = time(NULL);
            fprintf(stderr, "elapsed=%ld video=%u audio=%u\n", last_print - start, frames, audio_packets);
        }
        struct timespec pause = {.tv_nsec = 50000000};
        nanosleep(&pause, NULL);
    }
    fclose(commands);
    fflush(timestamps);
    fclose(timestamps);
    timestamps = NULL;
    fprintf(stderr, "received video=%u audio=%u\n", frames, audio_packets);
    LiStopConnection();
    return atomic_load(&terminated_code) ? 5 : 0;
}
