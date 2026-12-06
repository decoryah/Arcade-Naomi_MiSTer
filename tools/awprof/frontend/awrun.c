// awrun: minimal headless libretro frontend for the awprof Flycast build.
// Loads an Atomiswave romset, runs N frames with a scripted input sequence and exits.
//
// usage: awrun <core.so> <rom.zip> <frames> <attract_frames> <system_dir> <save_dir>
//
// Input script: no input for <attract_frames> (boot + attract mode), then a repeating
// 600-frame cycle: coin, start, then a punch/kick/direction pattern so fighting and
// action games reach and stay in gameplay.
#include <dlfcn.h>
#include <math.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "libretro.h"

static const char *sysdir, *savedir;
static unsigned inputMask;
static int verbose;

static void log_cb(enum retro_log_level level, const char *fmt, ...)
{
	if (level < RETRO_LOG_WARN && !verbose)
		return;
	va_list ap;
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
}

static const char *option(const char *key)
{
	if (!strcmp(key, "flycast_threaded_rendering")) return "disabled";
	if (!strcmp(key, "flycast_enable_rttb")) return "disabled";
	if (!strcmp(key, "flycast_internal_resolution")) return "640x480";
	return NULL;
}

static bool env_cb(unsigned cmd, void *data)
{
	switch (cmd)
	{
	case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
		((struct retro_log_callback *)data)->log = log_cb;
		return true;
	case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
		*(const char **)data = sysdir;
		return true;
	case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
		*(const char **)data = savedir;
		return true;
	case RETRO_ENVIRONMENT_GET_VARIABLE:
	{
		struct retro_variable *v = (struct retro_variable *)data;
		v->value = option(v->key);
		return v->value != NULL;
	}
	case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
		*(bool *)data = false;
		return true;
	case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT:
	case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
	case RETRO_ENVIRONMENT_SET_VARIABLES:
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
	case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
	case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
	case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
	case RETRO_ENVIRONMENT_SET_GEOMETRY:
	case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
	case RETRO_ENVIRONMENT_SET_MESSAGE:
	case RETRO_ENVIRONMENT_SET_ROTATION:
		return true;
	case RETRO_ENVIRONMENT_GET_CAN_DUPE:
		*(bool *)data = true;
		return true;
	default:
		return false;
	}
}

static void video_cb(const void *data, unsigned w, unsigned h, size_t pitch) { (void)data; (void)w; (void)h; (void)pitch; }
static void audio_cb(int16_t l, int16_t r) { (void)l; (void)r; }
static size_t audio_batch_cb(const int16_t *data, size_t frames) { (void)data; return frames; }
static void input_poll_cb(void) {}

static unsigned curFrame;

static int16_t input_state_cb(unsigned port, unsigned device, unsigned index, unsigned id)
{
	if (port != 0)
		return 0;
	switch (device & RETRO_DEVICE_MASK)
	{
	case RETRO_DEVICE_JOYPAD:
		if (id == RETRO_DEVICE_ID_JOYPAD_MASK)
			return (int16_t)inputMask;
		return (inputMask >> id) & 1;
	case RETRO_DEVICE_LIGHTGUN:
		switch (id)
		{
		case RETRO_DEVICE_ID_LIGHTGUN_SELECT: return (inputMask >> RETRO_DEVICE_ID_JOYPAD_SELECT) & 1;
		case RETRO_DEVICE_ID_LIGHTGUN_START: return (inputMask >> RETRO_DEVICE_ID_JOYPAD_START) & 1;
		case RETRO_DEVICE_ID_LIGHTGUN_TRIGGER: return (inputMask >> RETRO_DEVICE_ID_JOYPAD_A) & 1;
		case RETRO_DEVICE_ID_LIGHTGUN_SCREEN_X: return (int16_t)(sin(curFrame * 0.031) * 20000);
		case RETRO_DEVICE_ID_LIGHTGUN_SCREEN_Y: return (int16_t)(cos(curFrame * 0.023) * 15000);
		default: return 0;
		}
	case RETRO_DEVICE_ANALOG:
		// accelerator for driving games while the play script is active
		if (index == RETRO_DEVICE_INDEX_ANALOG_BUTTON && id == RETRO_DEVICE_ID_JOYPAD_R2)
			return (inputMask >> RETRO_DEVICE_ID_JOYPAD_R2) & 1 ? 0x7fff : 0;
		if (index == RETRO_DEVICE_INDEX_ANALOG_LEFT && id == RETRO_DEVICE_ID_ANALOG_X)
			return (int16_t)(sin(curFrame * 0.02) * 12000);
		return 0;
	default:
		return 0;
	}
}

#define BIT(b) (1u << RETRO_DEVICE_ID_JOYPAD_##b)

static unsigned scriptInput(unsigned frame, unsigned attract)
{
	if (frame < attract)
		return 0;
	const unsigned t = (frame - attract) % 600;
	if (t < 6) return BIT(SELECT);					// coin
	if (t >= 60 && t < 66) return BIT(START);
	if (t >= 300 && t < 306) return BIT(START);
	if (t < 120) return 0;
	const unsigned p = t % 40;
	unsigned m = 0;
	if (p < 4) m |= BIT(A);
	else if (p >= 10 && p < 14) m |= BIT(B);
	else if (p >= 20 && p < 24) m |= BIT(Y);
	else if (p >= 30 && p < 34) m |= BIT(X);
	m |= ((t / 80) & 1) ? BIT(RIGHT) : BIT(LEFT);
	m |= BIT(R2);	// accelerator (driving games)
	return m;
}

#define SYM(name) \
	name##_t p_##name = (name##_t)dlsym(core, #name); \
	if (p_##name == NULL) { fprintf(stderr, "missing symbol %s\n", #name); return 1; }

typedef void (*retro_set_environment_t)(retro_environment_t);
typedef void (*retro_set_video_refresh_t)(retro_video_refresh_t);
typedef void (*retro_set_audio_sample_t)(retro_audio_sample_t);
typedef void (*retro_set_audio_sample_batch_t)(retro_audio_sample_batch_t);
typedef void (*retro_set_input_poll_t)(retro_input_poll_t);
typedef void (*retro_set_input_state_t)(retro_input_state_t);
typedef void (*retro_init_t)(void);
typedef void (*retro_deinit_t)(void);
typedef bool (*retro_load_game_t)(const struct retro_game_info *);
typedef void (*retro_unload_game_t)(void);
typedef void (*retro_run_t)(void);

// Microseconds, as an integer. The run loop uses no floating point at all: Flycast's ARM32
// recompiler does not preserve the callee-saved VFP registers (d8-d15) across retro_run, and the
// compiler keeps doubles and even hoisted constants there.
static unsigned long long nowUs(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (unsigned long long)ts.tv_sec * 1000000ull + (unsigned long long)ts.tv_nsec / 1000u;
}

static int cmpFloat(const void *a, const void *b)
{
	const float x = *(const float *)a, y = *(const float *)b;
	return (x > y) - (x < y);
}

// Speed of a span of vblanks as a percentage of real time (100 = full speed at 60 Hz).
static double speedPct(const float *ms, unsigned from, unsigned to)
{
	double sum = 0;
	for (unsigned i = from; i < to; i++)
		sum += ms[i];
	return sum > 0 ? (to - from) * (1000.0 / 60.0) / sum * 100.0 : 0;
}

// <file>: one line per vblank (frame,ms). <file>.summary: one line of totals.
// The first 600 vblanks (boot) are left out of the summary.
static void writeTimes(const char *path, const float *ms, unsigned frames, unsigned attract)
{
	FILE *f = fopen(path, "w");
	if (f == NULL)
		return;
	fprintf(f, "frame,ms\n");
	for (unsigned i = 0; i < frames; i++)
		fprintf(f, "%u,%.3f\n", i, ms[i]);
	fclose(f);

	const unsigned skip = frames > 1200 ? 600 : 0;
	const unsigned n = frames - skip;
	float *sorted = (float *)malloc(n * sizeof(float));
	memcpy(sorted, ms + skip, n * sizeof(float));
	qsort(sorted, n, sizeof(float), cmpFloat);
	unsigned slow = 0;
	for (unsigned i = skip; i < frames; i++)
		slow += ms[i] > 1000.0f / 60.0f;
	double worst = 1e9;	// slowest second (60 vblanks)
	for (unsigned i = skip; i + 60 <= frames; i += 10)
	{
		const double s = speedPct(ms, i, i + 60);
		if (s < worst)
			worst = s;
	}
	const unsigned a = attract > skip && attract < frames ? attract : skip;
	char name[1024];
	snprintf(name, sizeof(name), "%s.summary", path);
	f = fopen(name, "w");
	if (f != NULL)
	{
		fprintf(f, "speed_all_pct=%.0f speed_attract_pct=%.0f speed_play_pct=%.0f worst_second_pct=%.0f "
				"ms_p50=%.1f ms_p99=%.1f slow_vblanks_pct=%.0f\n",
				speedPct(ms, skip, frames), a > skip ? speedPct(ms, skip, a) : 0.0, speedPct(ms, a, frames),
				worst, sorted[n / 2], sorted[(unsigned)(n * 0.99)], 100.0 * slow / n);
		fclose(f);
	}
	free(sorted);
}

int main(int argc, char **argv)
{
	if (argc < 7)
	{
		fprintf(stderr, "usage: %s <core.so> <rom.zip> <frames> <attract_frames> <system_dir> <save_dir>\n", argv[0]);
		return 2;
	}
	const unsigned frames = (unsigned)atoi(argv[3]);
	const unsigned attract = (unsigned)atoi(argv[4]);
	sysdir = argv[5];
	savedir = argv[6];
	verbose = getenv("AWRUN_VERBOSE") != NULL;
	// The core reports fatal errors on stdout right before aborting: don't lose them in a buffer.
	setvbuf(stdout, NULL, _IONBF, 0);

	void *core = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
	if (core == NULL)
	{
		fprintf(stderr, "dlopen: %s\n", dlerror());
		return 1;
	}
	SYM(retro_set_environment) SYM(retro_set_video_refresh) SYM(retro_set_audio_sample)
	SYM(retro_set_audio_sample_batch) SYM(retro_set_input_poll) SYM(retro_set_input_state)
	SYM(retro_init) SYM(retro_deinit) SYM(retro_load_game) SYM(retro_unload_game) SYM(retro_run)

	p_retro_set_environment(env_cb);
	p_retro_set_video_refresh(video_cb);
	p_retro_set_audio_sample(audio_cb);
	p_retro_set_audio_sample_batch(audio_batch_cb);
	p_retro_set_input_poll(input_poll_cb);
	p_retro_set_input_state(input_state_cb);
	p_retro_init();

	struct retro_game_info info = { argv[2], NULL, 0, NULL };
	if (!p_retro_load_game(&info))
	{
		fprintf(stderr, "retro_load_game failed for %s\n", argv[2]);
		p_retro_deinit();
		return 1;
	}
	// With the cartridge in a file mapping, write it out now so that the write-back does not run
	// during the timed loop and the pages can be dropped when memory is short.
	if (getenv("AWPROF_ROM_FILE") != NULL)
		sync();
	// Frames are vblanks as counted by the profiler when available, else retro_run calls.
	typedef unsigned long long (*frame_fn_t)(void);
	frame_fn_t vblanks = (frame_fn_t)dlsym(core, "retro_awprof_frame");
	// AWRUN_TIMES=<file>: wall-clock time of every vblank, to measure emulation speed on the host
	// (run the core with AWPROF_DYNAREC=1 and without AWPROF_OUT for that).
	const char *timesPath = getenv("AWRUN_TIMES");
	unsigned *vbUs = timesPath != NULL ? (unsigned *)calloc(frames + 1, sizeof(unsigned)) : NULL;
	const unsigned long long t0 = nowUs();
	unsigned long long tPrev = t0;
	unsigned runs = 0, lastReport = 0;
	for (;;)
	{
		const unsigned f = vblanks != NULL ? (unsigned)vblanks() : runs;
		if (f >= frames || runs > frames * 4 + 1000)
			break;
		inputMask = scriptInput(f, attract);
		curFrame = f;
		p_retro_run();
		runs++;
		if (vbUs != NULL)
		{
			// one retro_run can cover several vblanks (or none): spread its time over them
			const unsigned f1 = vblanks != NULL ? (unsigned)vblanks() : runs;
			const unsigned long long t = nowUs();
			for (unsigned i = f; i < f1 && i < frames; i++)
				vbUs[i] = (unsigned)((t - tPrev) / (f1 - f));
			if (f1 > f)
				tPrev = t;
		}
		if (f / 600 != lastReport)
		{
			lastReport = f / 600;
			fprintf(stderr, "awrun: %u/%u frames, %u s\n", f, frames, (unsigned)((nowUs() - t0) / 1000000u));
		}
	}
	fprintf(stderr, "awrun: done, %u frames (%u retro_run calls) in %u s\n",
			vblanks != NULL ? (unsigned)vblanks() : runs, runs, (unsigned)((nowUs() - t0) / 1000000u));
	if (vbUs != NULL)
	{
		float *vbMs = (float *)calloc(frames + 1, sizeof(float));
		for (unsigned i = 0; i < frames; i++)
			vbMs[i] = vbUs[i] / 1000.0f;
		writeTimes(timesPath, vbMs, frames, attract);
		free(vbMs);
	}
	p_retro_unload_game();
	p_retro_deinit();
	return 0;
}
