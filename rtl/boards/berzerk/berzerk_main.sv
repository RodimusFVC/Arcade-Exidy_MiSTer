//  Copyright (C) 2026 Rodimus
// Based on MAME berzerk.cpp (Zsolt Vasvari, Aaron Giles, R. Belmont, Jonathan Gevaryahu, BSD-3-Clause)
//
// Stern Berzerk / Frenzy main board: Z80 at 2.5 MHz (10 MHz / 4), 256 x 256 1-bpp bitmap (lines 32-255 shown, 5 MHz
// pixel clock, 320 x 262), colour RAM = two 4-bit IRGB colours per byte, one byte per 8 x 4 pixels. CPU writes to
// 6000-7FFF go through the "magic RAM" path: shift right by 0-7 through the previous byte, optional bit flip, then two
// 74181s in logic mode combine it with the byte already in video RAM (result stored inverted); an AND of the shifted
// data with the old byte clears the intercept (collision) flip-flop. Two IRQs per frame (IM 2, vector FC), an NMI
// every 32 lines, both enabled by I/O writes.
//   frenzy   = Frenzy memory map (ROM 0000-3FFF + C000-CFFF, NVRAM F800-FBFF); 0 = Berzerk (ROM 0000-07FF + 1000-3FFF,
//              NVRAM 0800-0BFF)
//   moonwarp = Moon War: ports 48 / 4A read the spinner counters (74LS161 + direction latch) instead of P1 / P2
// Pool: video RAM = block 0 (8K of 32K), colour RAM = block 4 (2K), NVRAM = block 5 (1K). CPU on port A, video scan
// on port B. Hiscore (hiscore.dat ranges are in video RAM lines 0-31) uses port A of block 0 while paused.

module berzerk_main
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic        frenzy,
    input  logic        moonwarp,
    input  logic        mon_el,         // 1 = Electrohome monitor levels, 0 = Wells-Gardner

    output logic        ce_pix,
    output logic        cen_p,
    output logic        cen_n,

    input  logic [15:0] z_a,
    input  logic  [7:0] z_do,
    input  logic        z_mreq_n,
    input  logic        z_iorq_n,
    input  logic        z_rd_n,
    input  logic        z_wr_n,
    input  logic        z_m1_n,
    output logic  [7:0] z_di,
    output logic        z_int_n,
    output logic        z_nmi_n,

    input  logic  [7:0] rom_d,          // rom_main, addressed by exidy_dispatcher: {z_a[15], z_a[13:0]}

    input  logic  [7:0] sys_in,         // SYSTEM (49); [2] / [3] carry SW2 bit 0 / bit 7 (Berzerk / Frenzy)
    input  logic  [7:0] p1_in,          // P1 (48)
    input  logic  [7:0] p2_in,          // P2 (4A)
    input  logic  [7:0] f2_in,
    input  logic  [7:0] f3_in,
    input  logic  [7:0] f4_in,
    input  logic  [7:0] f5_in,
    input  logic  [7:0] f6_in,
    input  logic  [7:0] dial1,          // spinner positions (Moon War)
    input  logic  [7:0] dial2,

    output logic        aud_wr,         // I/O 40-47 write (one clk), aud_a = offset
    output logic        aud_rd,         // I/O 40-47 read: first clk of the cycle
    output logic  [2:0] aud_a,
    input  logic  [7:0] aud_q,

    output logic  [8:0] pix_x,
    output logic  [8:0] pix_y,
    output logic [23:0] pix_rgb,
    output logic  [3:0] pix_pen,
    input  logic  [3:0] pal_ri,
    output logic [23:0] pal_rq,
    output logic        vbl_raw,

    input  logic [15:0] hs_a,
    input  logic  [7:0] hs_din,
    output logic  [7:0] hs_dout,
    input  logic        hs_we,

    output ram_pool_pkg::pram_i_t [5:0] pr_i,
    input  ram_pool_pkg::pram_o_t [5:0] pr_o
);

localparam [8:0] H_TOTAL = 9'd320;
localparam [8:0] V_TOTAL = 9'd262;
localparam [8:0] V_START = 9'd32;

/////////////////////////////  Clocks: 5 MHz pixel, Z80 2.5 MHz  /////////////////////////////

logic [14:0] acc = 15'd0;
logic  [1:0] pause_dl = 2'd0;
always_ff @(posedge clk) pause_dl <= {pause_dl[0], pause};
wire         pause_d = |pause_dl;
wire  [15:0] acc_n = {1'b0, acc} + 16'd5000;
logic        cpu_ph = 1'b0;
always_ff @(posedge clk) begin
    ce_pix <= 1'b0;
    cen_p  <= 1'b0;
    cen_n  <= 1'b0;
    if (acc_n >= 16'd22578) begin
        acc    <= acc_n[14:0] - 15'd22578;
        ce_pix <= 1'b1;
        // pause holds the phase: the T80pa must always see CEN_p / CEN_n alternate
        if (!pause && !pause_d) begin
            cpu_ph <= ~cpu_ph;
            cen_p  <=  cpu_ph;
            cen_n  <= ~cpu_ph;
        end
    end
    else acc <= acc_n[14:0];
end

logic [8:0] hcnt = 9'd0, vcnt = 9'd0;
always_ff @(posedge clk) begin
    if (ce_pix) begin
        if (hcnt == H_TOTAL - 9'd1) begin
            hcnt <= 9'd0;
            vcnt <= (vcnt == V_TOTAL - 9'd1) ? 9'd0 : vcnt + 9'd1;
        end
        else hcnt <= hcnt + 9'd1;
    end
end
wire vis  = (hcnt < 9'd256) && (vcnt >= V_START) && (vcnt < 9'd256);
wire v256 = (vcnt < V_START) || (vcnt >= 9'd256);
assign vbl_raw = v256;

/////////////////////////////  Interrupts  /////////////////////////////
// IRQ at the vsync chain counts 80 (line 128) and DA with V256 (line 256): held until acknowledged.
// NMI when V16 clocks high: lines 16, 48, ..., 240 (counts 30-F0, and F0 with V256 = line 16).

logic irq_en = 1'b0, nmi_en = 1'b0, irq_pend = 1'b0;
logic [4:0] nmi_cnt = 5'd0;
wire  line_start = ce_pix && hcnt == 9'd0 && !pause;
wire  iack       = ~z_m1_n & ~z_iorq_n;
always_ff @(posedge clk) begin
    if (reset) begin
        irq_pend <= 1'b0;
        nmi_cnt  <= 5'd0;
    end
    else begin
        if (line_start && (vcnt == 9'd128 || vcnt == 9'd256) && irq_en) irq_pend <= 1'b1;
        else if (iack)                                                   irq_pend <= 1'b0;
        if (line_start && vcnt[4:0] == 5'd16 && vcnt < 9'd256 && nmi_en) nmi_cnt <= 5'd16;
        else if (cen_p && nmi_cnt != 5'd0)                                 nmi_cnt <= nmi_cnt - 5'd1;
    end
end
assign z_int_n = ~irq_pend;
assign z_nmi_n = (nmi_cnt == 5'd0);

/////////////////////////////  CPU bus  /////////////////////////////

wire mreq_wr = ~z_mreq_n & ~z_wr_n;
wire io_rd   = ~z_iorq_n & ~z_rd_n & z_m1_n;
wire io_wr   = ~z_iorq_n & ~z_wr_n & z_m1_n;
logic wr_d = 1'b0, iow_d = 1'b0, ior_d = 1'b0;
always_ff @(posedge clk) begin wr_d <= mreq_wr; iow_d <= io_wr; ior_d <= io_rd; end
wire wr_go  = mreq_wr & ~wr_d;
wire iow_go = io_wr & ~iow_d;
wire ior_go = io_rd & ~ior_d;
wire ior_end = ~io_rd & ior_d;

wire r_rom   = frenzy ? (z_a[15:14] == 2'b00 || z_a[15:12] == 4'hC)
                      : (z_a[15:11] == 5'b00000 || (z_a[15:14] == 2'b00 && z_a[13:12] != 2'b00));
wire r_nv    = frenzy ? (z_a[15:11] == 5'b11111) : (z_a[15:11] == 5'b00001);
wire r_vram  = (z_a[15:14] == 2'b01);
wire r_magic = (z_a[15:13] == 3'b011);
wire r_cram  = (z_a[15:14] == 2'b10);

// pause + hiscore owner of block 0 port A
logic hs_on;
always_ff @(posedge clk) hs_on <= pause && pause_dl[1];
wire  hs_vram = (hs_a[15:13] == 3'b010);
wire  hs_wr   = hs_on && hs_we && hs_vram;
assign hs_dout = pr_o[0].a_q;

// magic RAM: shift / flip / two 74181s in logic mode (M = 1: F = A' | B' terms below), stored inverted
logic [7:0] mctl = 8'd0;
logic [6:0] last_shift = 7'd0;
logic       intercept = 1'b0;
wire  [7:0] cur  = pr_o[0].a_q;
wire [14:0] shw  = {last_shift, z_do} >> mctl[2:0];
wire  [7:0] sh0  = shw[7:0];
wire  [7:0] shf  = mctl[3] ? {sh0[0], sh0[1], sh0[2], sh0[3], sh0[4], sh0[5], sh0[6], sh0[7]} : sh0;
wire  [3:0] s    = mctl[7:4];
wire  [7:0] ap   = ~(shf | (cur & {8{s[0]}}) | ({8{s[1]}} & ~cur));
wire  [7:0] bpn  = (~cur & {8{s[2]}} & shf) | (shf & cur & {8{s[3]}});
wire  [7:0] alu  = ap | bpn;

always_ff @(posedge clk) begin
    if (reset) begin
        mctl <= 8'd0; last_shift <= 7'd0; intercept <= 1'b0; irq_en <= 1'b0; nmi_en <= 1'b0;
    end
    else begin
        if (wr_go && r_magic) begin
            if (|(shf & cur)) intercept <= 1'b0;
            last_shift <= z_do[6:0];
        end
        if (iow_go) begin
            case (z_a[7:0])
                8'h4B: begin mctl <= z_do; last_shift <= 7'd0; intercept <= 1'b1; end
                8'h4C: nmi_en <= 1'b1;
                8'h4D: nmi_en <= 1'b0;
                8'h4F: irq_en <= z_do[0];
                default: ;
            endcase
        end
        if (ior_go) begin
            if (z_a[7:0] == 8'h4C) nmi_en <= 1'b1;
            if (z_a[7:0] == 8'h4D) nmi_en <= 1'b0;
        end
    end
end

assign aud_wr = iow_go && z_a[7:3] == 5'b01000;
assign aud_rd = ior_go && z_a[7:3] == 5'b01000;
assign aud_a  = z_a[2:0];

/////////////////////////////  RAM pool  /////////////////////////////

logic [12:0] scan_va;
logic [10:0] scan_ca;
assign pr_i[0].a_addr = {3'd0, hs_on ? hs_a[12:0] : z_a[12:0]};
assign pr_i[0].a_d    = hs_on ? hs_din : r_magic ? ~alu : z_do;
assign pr_i[0].a_we   = hs_on ? hs_wr : (wr_go && r_vram);
assign pr_i[0].b_addr = {3'd0, scan_va};
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;
assign pr_i[4].a_addr = {5'd0, z_a[10:0]};
assign pr_i[4].a_d    = z_do;
assign pr_i[4].a_we   = wr_go && r_cram;
assign pr_i[4].b_addr = {5'd0, scan_ca};
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;
assign pr_i[5].a_addr = {6'd0, z_a[9:0]};
assign pr_i[5].a_d    = z_do;
assign pr_i[5].a_we   = wr_go && r_nv;
assign pr_i[5].b_addr = '0;
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = 1'b0;
assign pr_i[1] = '0;
assign pr_i[2] = '0;
assign pr_i[3] = '0;

/////////////////////////////  Inputs  /////////////////////////////

// Moon War spinners: a 74LS161 counts the bars passed (mod 16) and a latch keeps the last direction (counter +=
// |delta| per read, direction 0x10 = positive). The read commits at the end of the cycle.
logic [7:0] d1_last = 8'd0, d2_last = 8'd0;
logic [3:0] d1_cnt = 4'd0, d2_cnt = 4'd0;
logic       d1_dir = 1'b0, d2_dir = 1'b0;
wire  [7:0] d1_dl  = dial1 - d1_last;
wire  [7:0] d2_dl  = dial2 - d2_last;
wire  [7:0] d1_abs = d1_dl[7] ? (8'd0 - d1_dl) : d1_dl;
wire  [7:0] d2_abs = d2_dl[7] ? (8'd0 - d2_dl) : d2_dl;
wire  [3:0] d1_nc  = d1_cnt + d1_abs[3:0];
wire  [3:0] d2_nc  = d2_cnt + d2_abs[3:0];
wire        d1_nd  = (d1_dl == 8'd0) ? d1_dir : ~d1_dl[7];
wire        d2_nd  = (d2_dl == 8'd0) ? d2_dir : ~d2_dl[7];
logic [7:0] io_a_q = 8'd0;
always_ff @(posedge clk) begin
    if (io_rd) io_a_q <= z_a[7:0];
    if (reset) begin
        d1_last <= dial1; d2_last <= dial2; d1_cnt <= 4'd0; d2_cnt <= 4'd0; d1_dir <= 1'b0; d2_dir <= 1'b0;
    end
    else if (ior_end && moonwarp) begin
        if (io_a_q == 8'h48) begin d1_last <= dial1; d1_cnt <= d1_nc; d1_dir <= d1_nd; end
        if (io_a_q == 8'h4A) begin d2_last <= dial2; d2_cnt <= d2_nc; d2_dir <= d2_nd; end
    end
end

// SW2 (free game bit 0, bookkeeping bit 7, active high; 1-6 idle high) rides in unused input bits: SYSTEM [2] / [3]
// (Berzerk / Frenzy, whose SYSTEM [3:2] read high), P1 [0] / [1] under the Moon War spinner bits
wire [7:0] sw2 = moonwarp ? {p1_in[1], 6'b111111, p1_in[0]} : {sys_in[3], 6'b111111, sys_in[2]};
wire [7:0] sys = moonwarp ? sys_in : {sys_in[7:4], 2'b11, sys_in[1:0]};

logic [7:0] io_q;
always_comb begin
    io_q = 8'h00;
    case (z_a[7:0])
        8'h40, 8'h41, 8'h42, 8'h43, 8'h44, 8'h45, 8'h46, 8'h47: io_q = aud_q;
        8'h48:         io_q = moonwarp ? {p1_in[7:5], d1_nd, d1_nc} : p1_in;
        8'h49:         io_q = sys;
        8'h4A:         io_q = moonwarp ? {p2_in[7:5], d2_nd, d2_nc} : p2_in;
        8'h4E:         io_q = {~intercept, 6'd0, v256};
        default:
            if (z_a[7:5] == 3'b011)
                case (z_a[2:0])
                    3'd0: io_q = f3_in;
                    3'd1: io_q = f2_in;
                    3'd2: io_q = f6_in;
                    3'd3: io_q = f5_in;
                    3'd4: io_q = f4_in;
                    3'd5: io_q = sw2;
                    default: io_q = 8'h00;
                endcase
    endcase
end

always_comb begin
    z_di = 8'h00;
    if (iack)                 z_di = 8'hFC;
    else if (!z_iorq_n)       z_di = io_q;
    else if (r_rom)           z_di = rom_d;
    else if (r_nv)            z_di = pr_o[5].a_q;
    else if (r_vram)          z_di = pr_o[0].a_q;
    else if (r_cram)          z_di = pr_o[4].a_q;
end

/////////////////////////////  Video  /////////////////////////////

wire [4:0] next_col  = (hcnt == H_TOTAL - 9'd3) ? 5'd0 : hcnt[7:3] + 5'd1;
wire [7:0] next_line = (hcnt == H_TOTAL - 9'd3) ? ((vcnt == V_TOTAL - 9'd1) ? 8'd0 : vcnt[7:0] + 8'd1) : vcnt[7:0];
logic [4:0] fcol;
logic [7:0] fline;
logic [7:0] sr, pend_v, pend_c, cur_c;
logic       fetch_d, fetch_d2;
logic [2:0] px;
assign scan_va = {fline, fcol};
assign scan_ca = {fline[7:2], fcol};
always_ff @(posedge clk) begin
    fetch_d  <= 1'b0;
    fetch_d2 <= fetch_d;
    if (ce_pix && hcnt[2:0] == 3'd5) begin fcol <= next_col; fline <= next_line; fetch_d <= 1'b1; end
    if (fetch_d2) begin
        pend_v <= pr_o[0].b_q;
        pend_c <= pr_o[4].b_q;
    end
    if (ce_pix) begin
        if (hcnt[2:0] == 3'd7) begin sr <= pend_v; cur_c <= pend_c; px <= 3'd0; end
        else begin sr <= {sr[6:0], 1'b0}; px <= px + 3'd1; end
    end
end

function automatic [23:0] pen_rgb(input [3:0] p, input el);
    logic [7:0] lo;
    lo = el ? 8'd82 : 8'd108;
    pen_rgb = {p[0] ? (p[3] ? 8'd255 : lo) : 8'd0,
               p[1] ? (p[3] ? 8'd255 : lo) : 8'd0,
               p[2] ? (p[3] ? 8'd255 : lo) : 8'd0};
endfunction

wire [3:0] pen = sr[7] ? (px[2] ? cur_c[3:0] : cur_c[7:4]) : 4'd0;
always_ff @(posedge clk) begin
    if (ce_pix) begin
        pix_x   <= hcnt;
        pix_y   <= vcnt;
        pix_pen <= vis ? pen : 4'd0;
        pix_rgb <= vis ? pen_rgb(pen, mon_el) : 24'd0;
    end
end
assign pal_rq = pen_rgb(pal_ri, mon_el);

wire unused = &{1'b0, z_a[11], hs_a[15:13], shw[14:8], d1_abs[7:4], d2_abs[7:4]};

endmodule
