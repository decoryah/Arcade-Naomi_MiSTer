// naomi_cart.sv: the NAOMI ROM board as a plain M2 cartridge, and its G1 DMA, as Flycast's NaomiCartridge and
// M2Cartridge (naomi_cart.cpp) and naomiDmaSched (naomi.cpp) do them (docs/naomi.md).
//
// The cartridge image lies in DDR3 at CART_BASE as MAME's "rom_board" region (byte 0 = offset 0), `rom_size` bytes.
// Registers (aw_bus dev 1, 0x005F7000-0x005F70FF; 16-bit, the low half of each longword):
//   0x00 ROM_OFFSETH  PIO offset bits 30:16 (14:0), auto-increment (15)      0x04 ROM_OFFSETL  bits 15:0
//   0x08 ROM_DATA     read: the 16-bit word at the PIO offset (+2 with auto-increment), FFFF past the end. With
//                     offset bit 30 set it is the 315-5881's channel (m2crypt.sv): a read at 4001FFFE gives the next
//                     decrypted word (anything else 0); writes at 1FFF8, 1FFFA, 1FFFC set its address's low and high
//                     halves and its subkey, writes with bit 17 set go to the board's 64 KB RAM (CRAM_BASE in DDR3)
//   0x0C DMA_OFFSETH  bits 30:16 (14:0)                                     0x10 DMA_OFFSETL  bits 15:0
//   0x14 DMA_COUNT    kept, read back
//   0x18-0x28 the communication board, idle (Flycast's NaomiM3Comm after reset: control C000, the rest 0)
//   0x3C-0x48 DIMM registers FFFF, 0x4C DIMM status 7FFF; 0x50, 0x54 multiboard offset and data 1
//   0x78 BOARDID_WRITE the ROM board's X76F100 (SDA 0, SCL 1, CS 2, RST 3); reads 1   0x7C BOARDID_READ  SDA at bit 15
//   anything else reads FFFF and ignores writes.
// The M2's 4 MB mode: while the PIO offset's bit 29 is clear an offset o reads at (o & 0x103FFFFF) | ((o & 0x07C00000)
// << 1), for PIO and DMA alike (the BIOS sets bit 29 for the games whose header asks: all three wanted ones). Not with
// `dimm` (a netboot image): the DIMM board has no 4 MB mode, and the Ikaruga port's GD-ROM layer writes the offset with
// bit 29 clear (`& 0x1FFF`), so its reads past 4 MB came from the wrong place (the board drew nothing; Flycast, whose
// loose .bin is a plain cartridge, runs it).
//
// G1 DMA (holly_sb gd_start; SB_GDSTAR, SB_GDLEN rounded up to 32 bytes): 32 bytes a chunk from the DMA offset (an even
// byte offset) to SB_GDSTAR: main RAM, video memory or sound RAM (aw_pkg::ddr_map; elsewhere the chunk is dropped). The
// Capcom games stream their music so, from the cartridge straight into sound RAM (Capcom vs. SNK: 8 KB to 0x00FCFE00,
// 0x00FD3E40, 0x00FD1E00, 0x00FD5E40 in turn, MAME); words past the end of the image are zeros; the DMA offset advances. No
// speed limit (Flycast paces it at 20 MB/s; this runs at DDR3's speed). A chunk that crosses a 4 MB boundary in the
// 4 MB mode is read as if it did not (Flycast splits it); an odd DMA offset is read from the even byte below it.
// dbg_prot: the protection channel was used (the simulation reports it).
`default_nettype none
module naomi_cart
	import aw_pkg::*;
(
	input  logic        clk,
	input  logic        rst,
	input  logic [31:0] rom_size,       // bytes
	input  logic [31:0] key,            // the 315-5881's game key
	input  logic        dimm,           // a netboot image (the DIMM board): no 4 MB mode

	// registers
	input  logic        r_req,
	input  logic        r_we,
	input  logic [7:0]  r_addr,         // byte offset in the block
	input  logic [15:0] r_wdata,
	output logic        r_ack,
	output logic [31:0] r_rdata,

	// the ROM board's serial chip: its image (132 bytes) while the machine is held
	input  logic        id_ld_we,
	input  logic [7:0]  id_ld_a,
	input  logic [7:0]  id_ld_d,

	// G1 DMA (holly_sb)
	input  logic        gd_start,
	input  logic [31:0] gdstar,
	input  logic [31:0] gdlen,
	output logic        gd_done,

	// DDR3
	output logic        m_rd,
	output logic        m_we,
	output logic [25:0] m_addr,
	output logic [7:0]  m_burst,
	output logic [63:0] m_wdata,
	output logic [7:0]  m_be,
	output logic        m_snd,          // the access is sound RAM's (a G1 DMA chunk there), straight from the address's
	output logic [SND_W-1:0] m_soff,    // bits, and its word in sound RAM: not from m_addr (two adders: timing)
	input  logic        m_busy,
	input  logic        m_rvalid,
	input  logic [63:0] m_rdata,

	output logic        dbg_prot
);
	logic [30:0] pio;
	logic        autoinc;
	logic [30:0] dma_offset;
	logic [15:0] dma_count;
	logic [15:0] comm_ctrl, comm_offset, comm_st1, comm_st2;
	logic        id_ev, id_cs, id_rst, id_scl, id_sda, id_out;

	// The ROM board's X76F100 only with NAOMI_ROMID (Naomi.qsf): a game reads it only when its header's byte 42C is 1,
	// and none of the core's games does (Capcom vs. SNK, Guilty Gear X, MvC2, Puyo Puyo Da!: all 0). Without it SDA
	// reads 1, as with no chip on the line (144 ALMs saved).
`ifdef NAOMI_ROMID
	x76f100 u_id (.clk, .rst, .ev(id_ev), .cs_i(id_cs), .rst_i(id_rst), .scl_i(id_scl), .sda_i(id_sda), .sda_o(id_out),
		.ld_we(id_ld_we), .ld_a(id_ld_a), .ld_d(id_ld_d));
`else
	assign id_out = 1'b1;
`endif

	// the 315-5881
	logic        cr_lo, cr_hi, cr_sub, cr_rd, cr_done, cr_freq, cr_fack;
	logic [15:0] cr_wd, cr_data, cr_fdata;
	logic [31:0] cr_faddr;
	m2crypt u_crypt (.clk, .rst, .key, .set_lo(cr_lo), .set_hi(cr_hi), .set_sub(cr_sub), .wdata(cr_wd), .rd(cr_rd),
		.rd_done(cr_done), .rd_data(cr_data), .f_req(cr_freq), .f_addr(cr_faddr), .f_ack(cr_fack), .f_data(cr_fdata));

	// an offset as the board reads it: the 4 MB mode while the PIO offset's bit 29 is clear; then bits 28:0
	function automatic logic [31:0] mapo(input logic [30:0] o, input logic big);
		logic [31:0] m;
		m = {1'b0, o};
		if (!big) m = (m & 32'h103F_FFFF) | ((m & 32'h07C0_0000) << 1);
		return m & 32'h1FFF_FFFF;
	endfunction

	typedef enum logic [3:0] { S_IDLE, S_RD, S_RDW, S_DMA, S_DMARD, S_DMAGET, S_DMAWR, S_DONE,
		S_RAMW, S_CRYPT, S_CRD, S_CRDW } st_t;
	st_t st;
	logic        req_p, gd_p;
	logic [31:0] ro;                    // the PIO read's byte offset (mapped)
	logic [31:0] d_dst;                 // the next chunk's address (physical)
	wire  [26:0] d_map = ddr_map(d_dst[28:0]);   // {it is in DDR3, its word}
	logic [31:0] d_left;                // bytes still to write
	logic [31:0] d_src;                 // the chunk's first byte in the image (mapped)
	// the chunk's five DDR3 beats and its sixteen words in LUT RAM (MLAB) rather than 576 flip-flops (room: the NAOMI
	// fills the chip); the words in four lanes, so that a beat's four words are read at once
	(* ramstyle = "MLAB, no_rw_check" *) logic [63:0] d_in [0:7];
	logic [2:0]  d_n;
	(* ramstyle = "MLAB, no_rw_check" *) logic [15:0] d_w0 [0:3];
	(* ramstyle = "MLAB, no_rw_check" *) logic [15:0] d_w1 [0:3];
	(* ramstyle = "MLAB, no_rw_check" *) logic [15:0] d_w2 [0:3];
	(* ramstyle = "MLAB, no_rw_check" *) logic [15:0] d_w3 [0:3];
	logic [4:0]  d_i;
	logic [1:0]  d_wb;

	wire rd_take = m_rd && !m_busy;
	wire wr_take = m_we && !m_busy;
	logic [25:0] rd_addr;
	logic [2:0]  rd_len;
	logic [15:0] ram_wd;                // a write to the board's RAM: its 16 bits, byte offset
	logic [15:0] ram_a;
	logic [31:0] cfo;                   // the ciphered word's byte offset in the image (or the RAM)
	logic        cf_ram;

	always_comb
	begin
		m_rd = (st == S_RD || st == S_DMARD || st == S_CRD) && !rst;
		m_we = (st == S_DMAWR && d_map[26]) || st == S_RAMW;
		m_addr = (st == S_DMAWR) ? d_map[25:0] :
		         (st == S_RAMW) ? CRAM_BASE + 26'(ram_a[15:3]) : rd_addr;
		m_burst = (st == S_DMAWR) ? 8'd4 : (st == S_RAMW) ? 8'd1 : {5'd0, rd_len};
		m_wdata = (st == S_RAMW) ? {4{ram_wd}} :
		          {d_w3[d_wb], d_w2[d_wb], d_w1[d_wb], d_w0[d_wb]};
		m_be = (st == S_RAMW) ? (8'h03 << {ram_a[2:1], 1'b0}) : 8'hFF;
		// as ddr_map's sound RAM case (aw_pkg.sv)
		m_snd = st == S_DMAWR && d_dst[28:26] == 3'd0 && d_dst[24:23] == 2'b01;
		m_soff = d_dst[SND_W+2:3];
	end

	always_ff @(posedge clk)
	begin
		r_ack <= 1'b0;
		gd_done <= 1'b0;
		id_ev <= 1'b0;
		dbg_prot <= 1'b0;
		cr_lo <= 1'b0; cr_hi <= 1'b0; cr_sub <= 1'b0; cr_rd <= 1'b0; cr_fack <= 1'b0;
		if (r_req) req_p <= 1'b1;
		if (gd_start) gd_p <= 1'b1;
		case (st)
			S_IDLE:
				if (r_req || req_p)
				begin
					req_p <= 1'b0;
					if (r_we)
					begin
						case (r_addr[7:2])
							6'h00: begin autoinc <= r_wdata[15]; pio[30:16] <= r_wdata[14:0]; end
							6'h01: pio[15:0] <= r_wdata;
							6'h02:                      // the protection channel's side (else nothing)
							begin
								if (pio[30])
								begin
									dbg_prot <= 1'b1;
									cr_wd <= r_wdata;
									if (pio[17]) begin ram_a <= pio[15:0]; ram_wd <= r_wdata; end
									else if (pio[16:0] == 17'h1FFF8) cr_lo <= 1'b1;
									else if (pio[16:0] == 17'h1FFFA) cr_hi <= 1'b1;
									else if (pio[16:0] == 17'h1FFFC) cr_sub <= 1'b1;
								end
								if (autoinc) pio <= pio + 31'd2;
							end
							6'h03: dma_offset[30:16] <= r_wdata[14:0];
							6'h04: dma_offset[15:0] <= r_wdata;
							6'h05: dma_count <= r_wdata;
							6'h06: comm_ctrl <= r_wdata;
							6'h07: comm_offset <= r_wdata;
							6'h09: comm_st1 <= r_wdata;
							6'h0A: comm_st2 <= r_wdata;
							6'h1E:
							begin
								id_sda <= r_wdata[0]; id_scl <= r_wdata[1]; id_cs <= r_wdata[2]; id_rst <= r_wdata[3];
								id_ev <= 1'b1;
							end
							default: ;
						endcase
						if (r_addr[7:2] == 6'h02 && pio[30] && pio[17]) st <= S_RAMW;      // answered when written
						else r_ack <= 1'b1;
					end
					else
					begin
						logic [15:0] v;
						v = 16'hFFFF;
						case (r_addr[7:2])
							6'h00: v = {autoinc, pio[30:16]};
							6'h01: v = pio[15:0];
							6'h03: v = {1'b0, dma_offset[30:16]};
							6'h04: v = dma_offset[15:0];
							6'h05: v = dma_count;
							6'h06: v = comm_ctrl;
							6'h07: v = comm_offset;
							6'h08: v = 16'd0;
							6'h09: v = comm_st1;
							6'h0A: v = comm_st2;
							6'h13: v = 16'h7FFF;            // 0x4C DIMM status
							6'h14, 6'h15: v = 16'd1;        // 0x50, 0x54 multiboard
							6'h1E: v = 16'd1;
							6'h1F: v = {id_out, 15'd0};
							default: ;
						endcase
						if (r_addr[7:2] == 6'h02)
						begin
							// PIO data
							logic [31:0] o;
							o = mapo(pio, pio[29] || dimm);
							if (autoinc) pio <= pio + 31'd2;
							if (pio[30])
							begin
								dbg_prot <= 1'b1;
								if (pio == 31'h4001_FFFE) begin cr_rd <= 1'b1; st <= S_CRYPT; end
								else begin r_rdata <= 32'd0; r_ack <= 1'b1; end
							end
							else if (o + 32'd2 > rom_size)
							begin
								r_rdata <= 32'h0000_FFFF; r_ack <= 1'b1;
							end
							else
							begin
								ro <= o;
								rd_addr <= CART_BASE + 26'(o[28:3]); rd_len <= 3'd1;
								st <= S_RD;
							end
						end
						else
						begin
							r_rdata <= {16'd0, v}; r_ack <= 1'b1;
						end
					end
				end
				else if (gd_start || gd_p)
				begin
					gd_p <= 1'b0;
					d_dst <= {gdstar[31:5], 5'd0};
					d_left <= {gdlen[31:5] + {26'd0, |gdlen[4:0]}, 5'd0};
					st <= S_DMA;
				end
			S_RD:
				if (rd_take) st <= S_RDW;
			S_RDW:
				if (m_rvalid)
				begin
					logic [15:0] w;
					case (ro[2:1])
						2'd0: w = m_rdata[15:0]; 2'd1: w = m_rdata[31:16];
						2'd2: w = m_rdata[47:32]; default: w = m_rdata[63:48];
					endcase
					r_rdata <= {16'd0, w}; r_ack <= 1'b1;
					st <= S_IDLE;
				end
			S_DMA:                                      // the next chunk: 32 bytes from the DMA offset
				if (d_left == 32'd0)
					st <= S_DONE;
				else
				begin
					logic [31:0] o;
					o = mapo(dma_offset, pio[29] || dimm);
					d_src <= o;
					// the words o/2 .. +15, from the 64-bit word holding the first (5 beats)
					rd_addr <= CART_BASE + 26'(o[28:3]);
					rd_len <= 3'd5;
					d_n <= 3'd0;
					d_i <= 5'd0;
					st <= S_DMARD;
				end
			S_DMARD:
				if (rd_take) st <= S_DMAGET;
			S_DMAGET:
			begin
				if (m_rvalid)
				begin
					d_in[d_n] <= m_rdata;
					d_n <= d_n + 3'd1;
				end
				if (d_n == 3'd5)
				begin
					// one word a clock: word i of the chunk is the image's word at byte d_src + 2i, zero past its end
					logic [5:0] p;
					logic [63:0] b;
					logic [15:0] c;
					logic [31:0] bo;
					p = 6'(d_src[2:1]) + 6'(d_i);
					b = d_in[p[4:2]];
					case (p[1:0])
						2'd0: c = b[15:0]; 2'd1: c = b[31:16]; 2'd2: c = b[47:32]; default: c = b[63:48];
					endcase
					bo = {d_src[31:1], 1'b0} + {26'd0, d_i[3:0], 1'b0};
					case (d_i[1:0])
						2'd0: d_w0[d_i[3:2]] <= (bo + 32'd2 <= rom_size) ? c : 16'd0;
						2'd1: d_w1[d_i[3:2]] <= (bo + 32'd2 <= rom_size) ? c : 16'd0;
						2'd2: d_w2[d_i[3:2]] <= (bo + 32'd2 <= rom_size) ? c : 16'd0;
						default: d_w3[d_i[3:2]] <= (bo + 32'd2 <= rom_size) ? c : 16'd0;
					endcase
					d_i <= d_i + 5'd1;
					if (d_i == 5'd15)
					begin
						d_wb <= 2'd0;
						st <= S_DMAWR;
					end
				end
			end
			S_DMAWR:
				if (wr_take || !d_map[26])
				begin
					d_wb <= d_wb + 2'd1;
					if (d_wb == 2'd3)
					begin
						dma_offset <= dma_offset + 31'd32;
						d_dst <= d_dst + 32'd32;
						d_left <= d_left - 32'd32;
						st <= S_DMA;
					end
				end
			S_DONE:
			begin
				gd_done <= 1'b1;
				st <= S_IDLE;
			end
			S_RAMW: if (wr_take) begin r_ack <= 1'b1; st <= S_IDLE; end
			// a read of the protection channel: the 315-5881 asks for ciphered words until it has the answer
			S_CRYPT:
				if (cr_done) begin r_rdata <= {16'd0, cr_data}; r_ack <= 1'b1; st <= S_IDLE; end
				else if (cr_freq && !cr_fack)
				begin
					// Flycast's ReadCipheredData: the board's RAM for 0x0100xxxx (word & 0x7FFF), else the image's word
					logic [31:0] o;
					o = (cr_faddr[31:16] == 16'h0100) ? {16'd0, cr_faddr[14:0], 1'b0} : {cr_faddr[30:0], 1'b0};
					cf_ram <= cr_faddr[31:16] == 16'h0100;
					cfo <= o;
					if (cr_faddr[31:16] != 16'h0100 && o + 32'd2 > rom_size)
					begin
						cr_fdata <= 16'hFFFF; cr_fack <= 1'b1;
					end
					else
					begin
						rd_addr <= (cr_faddr[31:16] == 16'h0100) ? CRAM_BASE + 26'(o[15:3]) : CART_BASE + 26'(o[28:3]);
						rd_len <= 3'd1;
						st <= S_CRD;
					end
				end
			S_CRD: if (rd_take) st <= S_CRDW;
			S_CRDW:
				if (m_rvalid)
				begin
					logic [15:0] w;
					case (cfo[2:1])
						2'd0: w = m_rdata[15:0]; 2'd1: w = m_rdata[31:16];
						2'd2: w = m_rdata[47:32]; default: w = m_rdata[63:48];
					endcase
					cr_fdata <= {w[7:0], w[15:8]};          // byte-swapped, as Flycast reads it
					cr_fack <= 1'b1;
					st <= S_CRYPT;
				end
			default: st <= S_IDLE;
		endcase
		if (rst)
		begin
			st <= S_IDLE;
			req_p <= 1'b0; gd_p <= 1'b0;
			pio <= '0; autoinc <= 1'b0; dma_offset <= '0; dma_count <= 16'hFFFF;
			comm_ctrl <= 16'hC000; comm_offset <= '0; comm_st1 <= '0; comm_st2 <= '0;
			id_sda <= 1'b0; id_scl <= 1'b0; id_cs <= 1'b0; id_rst <= 1'b0;
		end
	end
endmodule
`default_nettype wire
