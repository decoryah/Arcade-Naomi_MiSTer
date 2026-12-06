// voice.h: the AICA's 64 voices as Flycast computes them (core/hw/aica/sgc_if.cpp at 027b1054), written from a
// bit-level reading of it (../work/aica/voice_spec.md, section numbers below). The reference for the voice engine's
// RTL; checked against Flycast itself by vreplay.cpp on AICA traces.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

namespace aicav {

// ------------------------------------------------------------------------------------------------ tables (§12)
struct Tables {
    int32_t tl_lut[256];
    uint32_t att[64], dsr[64];
    int32_t plfo[8][256];
    Tables() {
        for (int i = 0; i < 256; i++) tl_lut[i] = (int32_t)((1 << 15) / pow(2.0, i / 16.0));
        static const float attT[64] = { -1, -1, 8100, 6900, 6000, 4800, 4000, 3400, 3000, 2400, 2000, 1700, 1500, 1200,
            1000, 860, 760, 600, 500, 430, 380, 300, 250, 220, 190, 150, 130, 110, 95, 76, 63, 55, 47, 38, 31, 27, 24, 19,
            15, 13, 12, 9.4f, 7.9f, 6.8f, 6.0f, 4.7f, 3.8f, 3.4f, 3.0f, 2.4f, 2.0f, 1.8f, 1.6f, 1.3f, 1.1f, 0.93f, 0.85f,
            0.65f, 0.53f, 0.44f, 0.40f, 0.35f, 0.0f, 0.0f };
        static const float dsrT[64] = { -1, -1, 118200, 101300, 88600, 70900, 59100, 50700, 44300, 35500, 29600, 25300,
            22200, 17700, 14800, 12700, 11100, 8900, 7400, 6300, 5500, 4400, 3700, 3200, 2800, 2200, 1800, 1600, 1400,
            1100, 920, 790, 690, 550, 460, 390, 340, 270, 230, 200, 170, 140, 110, 98, 85, 68, 57, 49, 43, 34, 28, 25, 22,
            18, 14, 12, 11, 8.5f, 7.1f, 6.1f, 5.4f, 4.3f, 3.6f, 3.1f };
        for (int i = 0; i < 64; i++) { att[i] = attackSteps(attT[i]); dsr[i] = egSteps(dsrT[i]); }
        static const float scale[8] = { 0.f, 3.61f, 7.22f, 14.44f, 28.88f, 57.75f, 115.5f, 231.f };
        for (int s = 0; s < 8; s++) {
            const float limit = scale[s];
            for (int i = -128; i < 128; i++) plfo[s][i + 128] = (int)(1024.f * powf(2.f, limit * i / 128.f / 1200.f));
        }
    }
    static uint32_t egSteps(float t) {
        const double all = 1024 * (1 << 16) - 1;
        if (t < 0) return 0;
        if (t == 0) return (uint32_t)all;
        double scnt = 44.1 * t;
        return (uint32_t)lround(all / scnt);
    }
    static uint32_t attackSteps(float t) {
        if (t < 0) return 0;
        if (t == 0) return 1 << 16;
        double scnt = 44.1 * t;
        return (uint32_t)lround((1.0 / (1.0 - 1.0 / pow(0x280, 1.0 / scnt))) * (1 << 16));
    }
};
static const Tables& tables() { static Tables t; return t; }
static const int32_t qtable[32] = { 2048, 1536, 1024, 512, 0, -256, -512, -768, -1024, -1280, -1536, -1792, -2048, -2176,
    -2304, -2432, -2560, -2688, -2816, -2944, -3072, -3136, -3200, -3264, -3328, -3392, -3456, -3520, -3584, -3648,
    -3712, -3776 };
static const int sendLevel[16] = { 255, 112, 104, 96, 88, 80, 72, 64, 56, 48, 40, 32, 24, 16, 8, 0 };
static const int adpcmScale[8] = { 1, 3, 5, 7, 9, 11, 13, 15 };
static const int adpcmQs[8] = { 0xE6, 0xE6, 0xE6, 0xE6, 0x133, 0x199, 0x200, 0x266 };

enum { ATTACK, DECAY1, DECAY2, RELEASE };
enum { PCM16, PCM8, ADPCM, ADPCM_LONG, NOISE };

struct Chip;

struct Voice {
    Chip *chip = nullptr;
    int idx = 0;
    // derived from the registers
    uint32_t SA = 0, update_rate = 0, LSA = 0, LEA = 0, alignedLEA = 0;
    int DLAtt = 0, DRAtt = 0, DSPAtt = 0, ISEL = 0;
    uint32_t attackRate = 0, d1Rate = 0, d2Rate = 0, relRate = 0, decay2Value = 0;
    uint32_t fegRate[4] = {};
    int32_t q = 0;
    bool fegActive = false;
    uint32_t lfoStart = 0, lfoCounter = 0;
    uint8_t lfoState = 0;
    int alfoShft = 8, alfo = 0, plfoStep = 1024;
    int fmt = PCM16;
    // kept from sample to sample
    uint32_t CA = 0, stepFull = 0;
    int32_t s0 = 0, s1 = 0;
    bool looped = false;
    uint32_t loopEnds = 0;      // (benches: loop ends counted, for the LP flag's read-and-clear)
    uint32_t keyOns = 0;        // (benches: key-ons done, which clear LP)
    int32_t lastQuant = 0, loopstartQuant = 0, loopstartPrev = 0;
    bool inLoop = false;
    uint32_t noise = 0;
    int32_t aegVal = 0;
    int aegState = 0;
    uint32_t fegValue = 0;
    int fegState = 0;
    int32_t prev1 = 0, prev2 = 0, fractSave = 0;
    bool enabled = false;

    uint16_t r(int off) const;                  // the channel's 16-bit register at off
    void setR(int off, uint16_t v);
    // register fields (§0)
    int PCMS() const { return (r(0) >> 7) & 3; }
    bool LPCTL() const { return (r(0) >> 9) & 1; }
    bool SSCTL() const { return (r(0) >> 10) & 1; }
    int AR() const { return r(0x10) & 31; }
    int D1R() const { return (r(0x10) >> 6) & 31; }
    int D2R() const { return (r(0x10) >> 11) & 31; }
    int RR() const { return r(0x14) & 31; }
    int DL() const { return (r(0x14) >> 5) & 31; }
    int KRS() const { return (r(0x14) >> 10) & 15; }
    bool LPSLNK() const { return (r(0x14) >> 14) & 1; }
    int FNS() const { return r(0x18) & 0x3ff; }
    int OCT() const { return (r(0x18) >> 11) & 15; }
    int ALFOS() const { return r(0x1c) & 7; }
    int ALFOWS() const { return (r(0x1c) >> 3) & 3; }
    int PLFOS() const { return (r(0x1c) >> 5) & 7; }
    int PLFOWS() const { return (r(0x1c) >> 8) & 3; }
    int LFOF() const { return (r(0x1c) >> 10) & 31; }
    bool LFORE() const { return (r(0x1c) >> 15) & 1; }
    int Q() const { return r(0x28) & 31; }
    bool LPOFF() const { return (r(0x28) >> 5) & 1; }
    bool VOFF() const { return (r(0x28) >> 6) & 1; }
    int TL() const { return (r(0x28) >> 8) & 255; }
    int FLV(int n) const { return r(0x2c + 4 * n) & 0x1fff; }

    // §8: the effective rate with key rate scaling
    int effRate(int R) const {
        if (hw()) {             // the chip: rate 0 holds; KRS + OCT below 0 adds nothing, above 15 counts as 15
            if (R == 0) return 0;
            const int k = KRS() + ((OCT() ^ 8) - 8);
            const int sc = KRS() == 0xF || k < 0 ? 0 : 2 * std::min(k, 15) + ((FNS() >> 9) & 1);
            return std::min(2 * R + sc, 63);
        }
        int eff = 2 * R;
        if (KRS() != 0xF) eff += ((FNS() >> 9) & 1) + std::max(0, 2 * (KRS() + ((OCT() ^ 8) - 8)));
        return std::min(eff, 63);
    }
    void updateSA() { SA = ((uint32_t)(r(0) & 0x7f) << 16) | r(4); if (PCMS() == 0) SA &= ~1u; }
    void updateLoop() { LSA = r(8); LEA = r(0xc); alignedLEA = (LEA + 3) & ~3u; }
    void updateStreamStep() { fmt = SSCTL() ? NOISE : PCMS(); }
    void updateAEG() {
        const Tables& t = tables();
        attackRate = t.att[effRate(AR())];
        d1Rate = t.dsr[effRate(D1R())]; d2Rate = t.dsr[effRate(D2R())]; relRate = t.dsr[effRate(RR())];
        decay2Value = DL() << 5;
    }
    void updateFEG() {
        bool any = false;
        for (int n = 0; n < 5; n++) any = any || FLV(n) < 0x1FF8;
        fegActive = !LPOFF() && (any || Q() != 4);
        if (fegActive) {
            q = qtable[Q()];
            const Tables& t = tables();
            fegRate[0] = t.dsr[effRate((r(0x40) >> 8) & 31)];    // FAR
            fegRate[1] = t.dsr[effRate(r(0x40) & 31)];           // FD1R
            fegRate[2] = t.dsr[effRate((r(0x44) >> 8) & 31)];    // FD2R
            fegRate[3] = t.dsr[effRate(r(0x44) & 31)];           // FRR
        }
    }
    void updatePitch() {
        update_rate = 1024 | FNS();
        if (OCT() & 8) update_rate >>= 16 - OCT(); else update_rate <<= OCT();
    }
    void updateAtts() {
        const int tl = VOFF() ? 0 : TL();
        const int full = tl + sendLevel[(r(0x24) >> 8) & 15];
        const int dipan = r(0x24) & 31;
        const int pan = full + sendLevel[(~dipan) & 15];
        if (dipan & 0x10) { DLAtt = full; DRAtt = pan; } else { DLAtt = pan; DRAtt = full; }
        DSPAtt = tl + sendLevel[(r(0x20) >> 4) & 15];
    }
    void updateDSPMix() { ISEL = r(0x20) & 15; }
    void lfoRecompute() {
        auto wave = [&](int ws) -> int {
            const uint32_t s = lfoState;
            switch (ws) {
            case 0: return (int)s;
            case 1: return (s & 0x80) ? 255 : 0;
            case 2: return (int)(((s & 0x7F) ^ ((s & 0x80) ? 0x7F : 0)) << 1);
            default: return (int)((s * 0x41C64E6Du + 0x3039u) & 0xFF);
            }
        };
        alfo = wave(ALFOWS()) >> alfoShft;
        plfoStep = tables().plfo[PLFOS()][wave(PLFOWS())];
    }
    void updateLFO() {
        if (ALFOWS() == 3 && PLFOWS() == 3) { lfoStart = 1; lfoCounter = 1; }
        else {
            const int N = LFOF(), S = N >> 2, M = (~N) & 3, G = 128 >> S, L = (G - 1) << 2, O = L + G * (M + 1);
            lfoStart = O; lfoCounter = O;
        }
        alfoShft = 8 - ALFOS();
        if (LFORE()) { lfoState = 0; lfoCounter = lfoStart; }
        lfoRecompute();
    }
    void lfoStep() { if (--lfoCounter == 0) { lfoState++; lfoCounter = lfoStart; lfoRecompute(); } }

    void setRelease() { aegState = RELEASE; setR(0, r(0) & ~(1 << 14)); }   // clears KYONB in the register
    void disable() { enabled = false; setRelease(); aegVal = 0x3FF << 16; CA = 0; }

    // §5
    uint16_t rd16(uint32_t a) const;
    uint8_t rd8(uint32_t a) const;
    bool hw() const;            // the chip's measured rules where Flycast differs (Chip::hwRules)
    int32_t adpcmDec(int n, int32_t prev, int32_t& quant) const {
        const int d = n & 7;
        // Flycast: (2n + 1) * step >> 3; the chip (caique-rtl's measurements): each term shifted on its own, up to 3 less
        int32_t diff = hw() ? (quant >> 3) + ((d & 1) ? quant >> 2 : 0) + ((d & 2) ? quant >> 1 : 0) + ((d & 4) ? quant : 0)
                            : (quant * adpcmScale[d]) >> 3;
        if (diff > 0x7FFF) diff = 0x7FFF;
        int32_t out = ((n & 8) ? -diff : diff) + prev;
        out = std::min(32767, std::max(-32768, out));
        quant = std::min(24576, std::max(127, (quant * adpcmQs[d]) >> 8));
        return out;
    }
    int nib(uint32_t a) const { return (rd8(SA + (a >> 1)) >> ((a & 1) * 4)) & 0xF; }
    void decode(uint32_t ca, bool last) {
        const uint32_t lea = fmt == ADPCM_LONG ? alignedLEA : LEA;
        uint32_t next = ca + 1;
        if (next >= lea && lea > LSA) next = LSA;
        switch (fmt) {
        case PCM16:
            if (last) { s0 = (int16_t)rd16(SA + ca * 2); s1 = (int16_t)rd16(SA + next * 2); }
            break;
        case PCM8:
            if (last) { s0 = (int8_t)rd8(SA + ca) << 8; s1 = (int8_t)rd8(SA + next) << 8; }
            break;
        case NOISE:
            if (last) {
                noise = noise * 0x41C64E6Du + 0x3039u; s0 = (int32_t)noise >> 16;
                noise = noise * 0x41C64E6Du + 0x3039u; s1 = (int32_t)noise >> 16;
            }
            break;
        default: {                                   // ADPCM, both modes
            int32_t qv = lastQuant, prev = s0;
            if (ca == LSA) {
                if (!inLoop) { inLoop = true; loopstartQuant = qv; loopstartPrev = prev; }
                else if (fmt == ADPCM) { qv = loopstartQuant; prev = loopstartPrev; }
            }
            s0 = adpcmDec(nib(ca), prev, qv);
            lastQuant = qv;
            if (last) {
                int32_t p = s0, ql = qv;
                if (fmt == ADPCM && next == LSA && inLoop) { ql = loopstartQuant; p = loopstartPrev; }
                s1 = adpcmDec(nib(next), p, ql);
            } else s1 = 0;
        }
        }
    }
    void keyOn() {
        if (aegState != RELEASE) return;
        enabled = true; keyOns++;
        aegState = ATTACK; aegVal = 0x280 << 16;
        fegState = ATTACK; fegValue = (uint32_t)FLV(0) << 16; prev1 = prev2 = fractSave = 0;
        CA = 0; stepFull = 0; looped = false;
        lastQuant = 127; loopstartQuant = 0; loopstartPrev = 0; inLoop = false; s0 = 0;
        decode(0, true);
    }
    void keyOff() { if (aegState == RELEASE) return; aegState = RELEASE; fegState = RELEASE; }

    // §2: a write to the channel's register at reg (offset 0..0x7f), size 1 or 2
    void regWrite(int reg, int size);

    // §7
    int32_t lpf(int32_t x) {
        if (!fegActive) return x;
        const uint32_t fv = fegValue >> 16;
        const int e = fv >> 9;
        const uint32_t m = (fv & 0x1FF) | 0x200;
        const int64_t a0 = (int64_t)(((((uint64_t)m << 30) >> (2 * (15 - e))) * ((m - 1) >> 3)) >> 17);
        int64_t f = (int64_t)m << (e + 5);
        f += ((int64_t)q * f) / 4096;
        const int64_t b1 = (1ll << 31) - (f + a0), b2 = (1ll << 30) - f;
        if (e == 0) fractSave = 0;
        const int64_t mac = -a0 * x + b1 * prev1 - b2 * prev2 - fractSave;     // under 2^52: no overflow
        int32_t y = (int32_t)(mac >> 30);
        fractSave = (int32_t)(((int64_t)y << 30) - mac);
        prev2 = prev1;
        y = std::min(524287, std::max(-524288, y));
        prev1 = y;
        return y;
    }
    void fegStep() {
        if (!fegActive) return;
        static const int tgtIdx[4] = { 1, 2, 3, 4 };
        const uint32_t delta = fegRate[fegState];
        const uint32_t tgt = (uint32_t)FLV(tgtIdx[fegState]) << 16;
        uint32_t& v = fegValue;
        if (v < tgt) v += std::min(delta, tgt - v);
        else if (v > tgt) v -= std::min(delta, v - tgt);
        else if (fegState < DECAY2) fegState++;
    }
    // §8
    void aegStep() {
        switch (aegState) {
        case ATTACK:
            if (attackRate != 0) {
                aegVal -= (int32_t)(((uint64_t)(uint32_t)aegVal << 16) / attackRate) + 1;
                if ((aegVal >> 16) <= 0) { if (!LPSLNK()) aegState = DECAY1; aegVal = 0; }
            }
            break;
        case DECAY1:
            aegVal += (int32_t)d1Rate;
            if ((uint32_t)(aegVal >> 16) >= decay2Value) aegState = DECAY2;
            break;
        case DECAY2:
            aegVal += (int32_t)d2Rate;
            if ((aegVal >> 16) >= 0x3FF) { aegVal = 0x3FF << 16; setRelease(); }
            break;
        default:
            aegVal += (int32_t)relRate;
            if ((aegVal >> 16) >= 0x3FF) disable();
        }
    }
    // §4
    void streamStep() {
        stepFull += (uint32_t)(update_rate * (uint32_t)plfoStep) >> 10;
        uint32_t n = stepFull >> 10;
        stepFull &= 1023;
        while (n--) {
            uint32_t ca = CA + 1;
            const uint32_t lea = fmt == ADPCM_LONG ? alignedLEA : LEA;
            if (LPSLNK() && aegState == ATTACK && ca >= LSA) aegState = DECAY1;
            if (ca >= lea) {
                if (LSA > lea) { if (ca >= LSA) { looped = true; loopEnds++; ca = 0; disable(); } }
                else { looped = true; loopEnds++; if (!LPCTL()) { ca = 0; disable(); } else ca = LSA; }
            }
            CA = ca;
            decode(CA, n == 0);
        }
    }
    // §3: one sample; adds to the mix
    void step(int32_t& mixl, int32_t& mixr, int32_t* mixs, bool dspEnabled) {
        int32_t oL = 0, oR = 0, oD = 0;
        if (enabled) {
            const uint32_t fp = stepFull & 1023;
            int32_t x = ((s0 * (int32_t)(1024 - fp)) >> 10) + ((s1 * (int32_t)fp) >> 10);
            x <<= 4;
            const int32_t y = lpf(x);
            const int ofs = VOFF() ? 0 : std::min(alfo + ((aegVal >> 16) >> 2), 255);
            const int32_t* lut = tables().tl_lut;
            const int iL = ofs + std::min(DLAtt, 255 - ofs), iR = ofs + std::min(DRAtt, 255 - ofs), iD = ofs + std::min(DSPAtt, 255 - ofs);
            oL = (int32_t)(((int64_t)y * lut[iL]) >> 19);
            oR = (int32_t)(((int64_t)y * lut[iR]) >> 19);
            oD = (int32_t)(((int64_t)y * lut[iD]) >> 15);
            aegStep();
            if (enabled) { fegStep(); streamStep(); lfoStep(); }
        }
        mixs[ISEL] += oD;
        if (oL + oR == 0 && !dspEnabled) oL = oR = oD >> 4;
        mixl += oL; mixr += oR;
    }
};

struct Chip {
    uint8_t reg[0x8000] = {};
    std::vector<uint8_t> ram;
    Voice v[64];
    bool dspEnabled = false;
    bool hwRules = false;       // ADPCM's step terms and key rate scaling as caique-rtl measured them on the chip (the RTL's)
    Chip() { for (int i = 0; i < 64; i++) { v[i].chip = this; v[i].idx = i; } }
    // after the registers are loaded: every channel as Flycast's Init leaves it (§1)
    void init() {
        for (Voice& c : v) {
            for (int i = 0; i < 0x80; i += 2) c.regWrite(i, 2);
            c.disable();
        }
    }
    void regWrite(uint32_t addr, uint32_t size, uint32_t value) {
        addr &= 0x7fff;
        if (size == 1) reg[addr] = (uint8_t)value;
        else { reg[addr] = (uint8_t)value; reg[addr + 1] = (uint8_t)(value >> 8); }
        if (addr < 0x2000) v[addr >> 7].regWrite(addr & 0x7f, (int)size);
    }
    void step(int32_t& mixl, int32_t& mixr, int32_t* mixs) {
        mixl = mixr = 0;
        for (int i = 0; i < 16; i++) mixs[i] = 0;
        for (Voice& c : v) c.step(mixl, mixr, mixs, dspEnabled);
    }
};

inline uint16_t Voice::r(int off) const { const uint8_t* p = &chip->reg[idx * 0x80 + off]; return (uint16_t)(p[0] | p[1] << 8); }
inline void Voice::setR(int off, uint16_t val) { uint8_t* p = &chip->reg[idx * 0x80 + off]; p[0] = (uint8_t)val; p[1] = (uint8_t)(val >> 8); }
inline uint16_t Voice::rd16(uint32_t a) const { a &= (uint32_t)chip->ram.size() - 1; a &= ~1u; return (uint16_t)(chip->ram[a] | chip->ram[a + 1] << 8); }
inline uint8_t Voice::rd8(uint32_t a) const { return chip->ram[a & (chip->ram.size() - 1)]; }
inline bool Voice::hw() const { return chip->hwRules; }

inline void Voice::regWrite(int reg, int size) {
    switch (reg) {
    case 0x00: case 0x01:
        updateStreamStep();
        if (reg == 0 || size == 2) updateSA();
        if ((reg == 1 || size == 2) && (r(0) & 0x8000)) {
            setR(0, r(0) & 0x7fff);                         // KYONEX clears itself
            for (Voice& c : chip->v) { if (c.r(0) & 0x4000) c.keyOn(); else c.keyOff(); }
        }
        break;
    case 0x04: case 0x05: updateSA(); break;
    case 0x08: case 0x09: case 0x0c: case 0x0d: updateLoop(); break;
    case 0x10: case 0x11: updateAEG(); break;
    case 0x14: case 0x15: updateStreamStep(); updateAEG(); break;
    case 0x18: case 0x19: updatePitch(); updateAEG(); updateFEG(); break;
    case 0x1c: case 0x1d: updateLFO(); break;
    case 0x20: updateDSPMix(); updateAtts(); break;
    case 0x24: case 0x25: updateAtts(); break;
    case 0x28: case 0x29: if (size == 2 || reg == 0x28) updateFEG(); updateAtts(); break;
    default: if (reg >= 0x2c && reg <= 0x45) updateFEG(); break;
    }
}

} // namespace aicav
