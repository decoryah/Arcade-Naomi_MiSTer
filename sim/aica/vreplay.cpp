// vreplay.cpp: voice.h against Flycast on an AICA trace (../work/awprof/tool, AWPROF_AICA_TRACE; the trace holds the game's
// sound RAM: never commit one). The model starts from the trace's sound RAM and registers, applies every register
// write and sound RAM write where the trace has it, and at every sample compares its voice output (the direct mix
// left and right, and the DSP's 16 inputs) with Flycast's.
//
// usage: vreplay <trace.bin> [-n samples] [-v]
#include "voice.h"
#include <cstdio>
#include <cstdlib>

int main(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "usage: vreplay <trace.bin> [-n samples] [-v]\n"); return 2; }
    long maxSamples = -1;
    bool verbose = false;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "-n")) maxSamples = atol(argv[++i]);
        else if (!strcmp(argv[i], "-v")) verbose = true;
    }
    FILE *f = fopen(argv[1], "rb");
    uint32_t head[4], nreg;
    if (!f || fread(head, 4, 4, f) != 4 || head[0] != 0x31565741) { fprintf(stderr, "not an AICA trace\n"); return 2; }
    static aicav::Chip chip;
    chip.ram.resize(head[2]);
    chip.dspEnabled = head[3] & 1;
    if (fread(chip.ram.data(), 1, chip.ram.size(), f) != chip.ram.size() || fread(&nreg, 4, 1, f) != 1 || nreg > 0x8000) return 2;
    if (fread(chip.reg, 1, nreg, f) != nreg) return 2;
    chip.init();
    long samples = 0, bad = 0, active = 0, regWrites = 0, ramWrites = 0;
    static long cover[11];
    static const char *coverName[11] = { "PCM16", "PCM8", "ADPCM", "ADPCM long", "noise", "filter on", "pitch LFO",
                                         "amplitude LFO", "looping", "in attack", "DSP send" };
    uint32_t sample = head[1];
    for (;;) {
        int t = fgetc(f);
        uint32_t n, v[32];
        if (t == EOF || fread(&n, 4, 1, f) != 1 || n > 32 || fread(v, 4, n, f) != n) break;
        if (t == 'K') sample = v[0];
        else if (t == 'G') { chip.regWrite(v[0], v[1], v[2]); regWrites++; }
        else if (t == 'W') {
            const uint32_t a = v[0] & (chip.ram.size() - 1);
            for (uint32_t b = 0; b < v[1]; b++) chip.ram[(a + b) & (chip.ram.size() - 1)] = (uint8_t)(v[2] >> (8 * b));
            ramWrites++;
        } else if (t == 'V') {
            int32_t l, r, mixs[16];
            chip.step(l, r, mixs);
            bool ok = (uint32_t)l == v[0] && (uint32_t)r == v[1];
            for (int i = 0; i < 16; i++) ok = ok && (uint32_t)mixs[i] == v[2 + i];
            int on = 0;
            for (auto& c : chip.v) {
                on += c.enabled;
                if (!c.enabled) continue;
                cover[c.fmt]++;                         // PCM16, PCM8, ADPCM, ADPCM long, noise
                cover[5] += c.fegActive;
                cover[6] += c.PLFOS() != 0;
                cover[7] += c.ALFOS() != 0;
                cover[8] += c.LPCTL();
                cover[9] += c.aegState == aicav::ATTACK;
                cover[10] += c.ISEL != 0 || c.DSPAtt < 255;
            }
            active += on > 0;
            if (!ok) {
                if (bad < 8) {
                    printf("sample %u: model %d %d, Flycast %d %d;", sample, l, r, (int32_t)v[0], (int32_t)v[1]);
                    for (int i = 0; i < 16; i++) if ((uint32_t)mixs[i] != v[2 + i]) printf(" MIXS%d %d/%d", i, mixs[i], (int32_t)v[2 + i]);
                    printf("; %d voices on\n", on);
                }
                bad++;
            } else if (verbose && on) printf("sample %u: %d %d (%d voices)\n", sample, l, r, on);
            if (++samples == maxSamples) break;
        }
    }
    fclose(f);
    printf("%ld samples (%ld with a voice playing), %ld register writes, %ld sound RAM writes; %ld differ\n", samples, active,
           regWrites, ramWrites, bad);
    printf("voice-samples:");
    for (int i = 0; i < 11; i++) printf(" %s %ld%s", coverName[i], cover[i], i < 10 ? "," : "\n");
    return bad ? 1 : 0;
}
