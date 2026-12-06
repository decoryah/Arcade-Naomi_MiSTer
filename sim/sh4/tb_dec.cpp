// tb_dec: every 16-bit opcode through the SH-4 core (trace_top), one reset each: does it retire or raise an exception?
#include "Vtrace_top.h"
#include "verilated.h"
#include "busmodel.h"
#include <cstdio>
typedef uint32_t u32;
static u32 X;
static u32 mem16(u32 a) {
	a = (a & 0x1FFFFFFF) - 0x00E00000;
	static const u32 pre[6] = {0xE040, 0x4028, 0x4018, 0x400E, 0x0009, 0x0009};
	if (a < 12) return pre[a >> 1];
	if (a == 12) return X;
	return 0x0009;
}
int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	for (X = 0; X < 0x10000; X++) {
		Vtrace_top *top = new Vtrace_top;
		BusModel bus;
		bus.read = [](u32 a, u32) { a &= ~3u; return mem16(a) | (mem16(a + 2) << 16); };
		bus.write = [](u32, u32, u32, u32) {};
		top->clk = 0; top->rst_n = 0; top->req_ready = 0; top->rsp_valid = 0; top->hold_d = 0; top->int_valid = 0;
		for (int i = 0; i < 4; i++) { top->clk = !top->clk; top->eval(); }
		top->rst_n = 1; top->req_ready = 1;
		int res = -1; u32 cause = 0, pc = 0;
		for (int c = 0; c < 400 && res < 0; c++) {
			const bool bValid = top->req_valid, bWrite = top->req_write, bBurst = top->req_burst, bReady = top->rsp_ready;
			const u32 bAddr = top->req_addr, bData = top->req_wdata, bStrb = top->req_wstrb, bSize = top->req_size;
			top->clk = 1; top->eval();
			if (top->exc_valid) { res = 1; cause = top->exc_cause; pc = top->exc_pc; }
			else if (top->ret_valid && (top->ret_pc & 0x1FFFFFFF) == 0x00E0000C && !top->ret_part) res = 0;
			bus.edge(bValid, bWrite, bBurst, bAddr, bData, bStrb, bSize, bReady);
			top->rsp_valid = bus.rspValid; top->rsp_rdata = bus.rdata;
			top->clk = 0; top->eval();
			top->req_ready = bus.reqReady; top->eval();
		}
		printf("%04X %d %u %08X\n", X, res, cause, pc);
		top->final(); delete top;
	}
	return 0;
}
