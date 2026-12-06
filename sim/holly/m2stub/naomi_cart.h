// naomi_cart.h: the little of Flycast's naomi_cart.h that its decrypt.cpp needs, for tb_m2crypt.cpp
#pragma once
#include <cstdint>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32;
class M2Cartridge { public: u16 ReadCipheredData(u32 offset); };
extern void *CurrentCartridge;
