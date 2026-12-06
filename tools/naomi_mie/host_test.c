/* host_test.c: mie.c on the PC, its registers as arrays, fed frames like the BIOS's (gcc host_test.c && ./a.out) */
#include <stdio.h>
#include <string.h>
#define MIE_HOST
static unsigned char fin_mem[1024], ee_mem[128];
static unsigned int fout_mem[256], io_st, io_p, io_c, io_ch;
#define FIN   ((const unsigned char *)fin_mem)
#define FOUT  (fout_mem)
#define EE    (ee_mem)
#define IO_ST io_st
#define IO_P  io_p
#define IO_C  io_c
#define IO_CH io_ch
#include "mie.c"

static void run(const char *what, const unsigned char *f, int n)
{
	memset(fin_mem, 0, sizeof fin_mem);
	memcpy(fin_mem, f, n);
	frame((n + 3) / 4);
	printf("%-22s ->", what);
	for (unsigned i = 0; i < io_st * 4; i++) printf("%s%02x", (i % 4) ? "" : " ", ((unsigned char *)fout_mem)[i]);
	printf("\n");
}

int main(void)
{
	memset(ee_mem, 0xff, sizeof ee_mem);
	io_p = (1u << 15) | (1u << 9);          /* P1 start and button 1 */
	unsigned char devreq[] = { 0x01, 0x20, 0x00, 0x00 };
	unsigned char getid[] = { 0x82, 0x20, 0x00, 0x00 };
	unsigned char dip[] = { 0x86, 0x20, 0x00, 0x01, 0x31, 0, 0, 0 };
	unsigned char rd_ee[] = { 0x86, 0x20, 0x00, 0x01, 0x03, 0x00, 0x00, 0x00 };
	unsigned char fw[] = { 0x80, 0x20, 0x00, 0x08, 0x00, 0x00, 0x00, 0x10, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24 };
	/* 0x17: send without repeat; bytes 5 channel, 6 node, 7 length, 8.. the packet's commands */
	unsigned char reset[] = { 0x86, 0x20, 0x00, 0x03, 0x17, 0, 0, 0, 0, 0, 0xff, 2, 0xf0, 0xd9, 0, 0 };
	unsigned char setad[] = { 0x86, 0x20, 0x00, 0x03, 0x17, 0, 0, 0, 0, 0, 0xff, 2, 0xf1, 0x01, 0, 0 };
	unsigned char recv[] = { 0x86, 0x20, 0x00, 0x01, 0x15, 0x00, 0, 0 };
	unsigned char id[] = { 0x86, 0x20, 0x00, 0x03, 0x17, 0, 0, 0, 0, 0, 0x01, 1, 0x10, 0, 0, 0 };
	unsigned char feat[] = { 0x86, 0x20, 0x00, 0x03, 0x17, 0, 0, 0, 0, 0, 0x01, 1, 0x14, 0, 0, 0 };
	unsigned char sw[] = { 0x86, 0x20, 0x00, 0x04, 0x17, 0, 0, 0, 0, 0, 0x01, 5, 0x20, 0x02, 0x02, 0x21, 0x02, 0, 0, 0 };
	run("device request", devreq, sizeof devreq);
	run("get ID", getid, sizeof getid);
	run("firmware chunk", fw, sizeof fw);
	run("DIP switches", dip, sizeof dip);
	run("EEPROM read", rd_ee, sizeof rd_ee);
	run("JVS reset (all)", reset, sizeof reset);
	run("receive", recv, sizeof recv);
	run("JVS set address 1", setad, sizeof setad);
	run("receive", recv, sizeof recv);
	run("JVS ID", id, sizeof id);
	run("receive", recv, sizeof recv);
	run("JVS features", feat, sizeof feat);
	run("receive", recv, sizeof recv);
	io_c = 1;                               /* a coin */
	run("JVS switches, coins", sw, sizeof sw);
	run("receive", recv, sizeof recv);
	return 0;
}
