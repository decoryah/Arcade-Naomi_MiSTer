// tb_m2crypt.cpp: rtl/m2crypt.sv (the 315-5881's read side) against Flycast's decrypt.cpp, compiled from the local
// Flycast checkout (run_m2crypt.sh). Random game keys, subkeys, addresses and ciphered data (a hash of the word
// address, the same on both sides); each test sets the address and subkey and reads words, every word compared.
#include "Vm2crypt.h"
#include "Vm2crypt___024root.h"
#include "verilated.h"
#include "naomi_cart.h"
#include <cstdio>
#include <cstdlib>
void cryptoReset(); void cyptoSetKey(u32); void cyptoSetLowAddr(u16); void cyptoSetHighAddr(u16);
void cyptoSetSubkey(u16); u16 cryptoDecrypt();
void *CurrentCartridge;
static u32 salt;
static u16 cipher(u32 a) { u32 x = (a ^ salt) * 2654435761u; x ^= x >> 15; x *= 2246822519u; x ^= x >> 13; return (u16)x; }
u16 M2Cartridge::ReadCipheredData(u32 offset) { return cipher(offset); }

static Vm2crypt *t;
static unsigned long long clk;
static void tick() { t->clk = 0; t->eval(); t->clk = 1; t->eval(); clk++;
	if (t->f_req && !t->f_ack) { t->f_ack = (rand() % 4) == 0; t->f_data = cipher(t->f_addr); } else t->f_ack = 0; }
static void pulse(unsigned char *sig, u16 v) { t->wdata = v; *sig = 1; tick(); *sig = 0; }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	int tests = argc > 1 ? atoi(argv[1]) : 200, words = argc > 2 ? atoi(argv[2]) : 600, bad = 0, skipped = 0;
	long checked = 0;
	srand(5881);
	t = new Vm2crypt;
	t->rst = 1; for (int i = 0; i < 4; i++) tick(); t->rst = 0;
	cryptoReset();
	for (int n = 0; n < tests && bad < 10; n++)
	{
		const u32 key = (u32)rand() * 2654435761u ^ rand();
		salt = rand();
		t->key = key;
		const u16 sub = rand(), lo = rand(), hi = rand() & 0x3f;
		pulse(&t->set_sub, sub); cyptoSetSubkey(sub);
		pulse(&t->set_lo, lo); cyptoSetLowAddr(lo);
		pulse(&t->set_hi, hi); cyptoSetHighAddr(hi);
		for (int w = 0; w < words && bad < 10; w++)
		{
			cyptoSetKey(key);
			const u16 want = cryptoDecrypt();
			t->rd = 1; tick(); t->rd = 0;
			int k = 0;
			while (!t->rd_done && k < 200000) { tick(); k++; }
			if (!t->rd_done) { printf("test %d word %d: no answer\n", n, w); bad++; break; }
			if ((t->rootp->m2crypt__DOT__hdr & 0x20000) && (t->rootp->m2crypt__DOT__lbsize & 1))
			{	// a compressed block with an odd line length: Flycast then reads past its 512-byte line buffer into the
				// next array (undefined; real data has even lines): the rest of this test is not compared
				skipped++;
				break;
			}
			if (t->rd_data != want)
			{
				printf("test %d (key %08X sub %04X addr %04X%04X) word %d: %04X, want %04X (header %08X, line at %u of %u bytes, block %u)\n",
					n, key, sub, hi, lo, w, t->rd_data, want, t->rootp->m2crypt__DOT__hdr, t->rootp->m2crypt__DOT__lbpos,
					t->rootp->m2crypt__DOT__lbsize, t->rootp->m2crypt__DOT__blkpos);
				bad++;
			}
			checked++;
		}
	}
	printf("%s: %ld words checked, %d differ, %d tests stopped at an odd compressed line, %llu clocks\n",
		bad ? "FAIL" : "PASS", checked, bad, skipped, clk);
	delete t;
	return bad != 0;
}
