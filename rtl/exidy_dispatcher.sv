//  Copyright (C) 2026 Rodimus

module exidy_dispatcher
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] variant,
    input  logic  [7:0] board_cfg,
    input  logic  [7:0] board_cfg2,
    input  logic [23:0] col_init,
    output logic        ce_pix,

    input  logic  [7:0] in0,
    input  logic  [7:0] dsw,
    input  logic  [7:0] in2,
    input  logic  [7:0] intsrc,
    input  logic  [7:0] coin,           // [0] coin 1, [1] coin 2 (active high)
    input  logic  [7:0] in3,
    input  logic  [7:0] in4,
    input  logic  [7:0] in5,
    input  logic  [7:0] dial,
    input  logic  [7:0] dial2,
    input  logic  [7:0] dial3,
    input  logic  [7:0] dial4,
    input  logic  [7:0] paddle,
    input  logic  [7:0] stick_x,
    input  logic  [7:0] stick_y,
    input  logic  [7:0] throttle,
    input  logic  [5:0] pad1,
    input  logic  [5:0] pad2,

    input  logic [24:0] ioctl_addr,
    input  logic  [7:0] ioctl_dout,
    input  logic        ioctl_wr0,

    input  logic        crt_flip,
    input  logic        overlay_en,
    input  logic        mon_el,
    input  logic  [3:0] h_adj,
    input  logic  [3:0] v_adj,

    input  logic  [3:0] vol_music,
    input  logic  [3:0] vol_sfx,
    input  logic  [3:0] vol_speech,
    input  logic        ds_wr,
    input  logic [12:0] ds_addr,
    input  logic  [7:0] ds_data,
    input  logic        ds_on,
    input  logic [15:0] ds_caps,        // {src7, src6} (tools/dsnd.py)

    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,
    output logic        vblank_raw,

    output logic signed [15:0] audio,
    output logic signed [15:0] audio_r,
    input  logic        nv_wr,
    input  logic  [7:0] nv_din,
    output logic  [7:0] nv_dout,
    input  logic        nv_saved,
    output logic        nv_dirty,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output logic        q_byte_en,
    output logic [24:0] q_byte_addr,
    input  logic  [7:0] q_byte_q,
    input  logic        q_byte_rdy
);

/////////////////////////////  Clock enables  /////////////////////////////

logic [1:0] ph = 2'd0;
logic [4:0] cdiv = 5'd0;
always_ff @(posedge clk) begin
    ph   <= ph + 2'd1;
    cdiv <= cdiv + 5'd1;
end
wire   ce_exi  = (ph == 2'd3);
wire   main_ce = (cdiv == 5'd31) & ~pause;
logic  cpu_ce;
wire   circus  = (variant == 8'd7);
wire   sf      = (variant == 8'd8) || (variant == 8'd9);
wire   vic     = (variant == 8'd10);
wire   pal9    = sf | vic;
wire   cp      = (variant == 8'd11);
wire   bz      = (variant == 8'd12) || (variant == 8'd13);   // Stern Berzerk / Frenzy (13 = Moon War)
logic [4:0] cp_div = 5'd0;
always_ff @(posedge clk) cp_div <= (cp_div == 5'd23) ? 5'd0 : cp_div + 5'd1;
wire   cp_ce   = (cp_div == 5'd23) & ~pause;
logic  sf_ce_pix, sf_cen_p, sf_cen_n, b_ce_pix, b_cen_p, b_cen_n;
assign ce_pix  = sf ? sf_ce_pix : bz ? b_ce_pix : ce_exi;
logic  ce_d = 1'b0;
always_ff @(posedge clk) ce_d <= ce_pix;

logic [8:0] s_pix_x, s_pix_y, s_pal_rq;
logic       s_pix_on;
logic [5:0] s_pix_pen;
logic       s_vblank_raw;
logic [7:0] fb_q;
logic [8:0] v_pix_x, v_pix_y, v_pal_rq;
logic       v_pix_on;
logic [5:0] v_pix_pen;
logic       v_vblank_raw;
logic [16:0] v_fga_addr, v_fgb_addr;
logic  [7:0] v_fga_d, v_fga_q;
logic        v_fga_we;
logic [7:0]  p_di;
logic        p_irq_n, p_vblank_raw;
logic [10:0] p_spr_a;
logic [8:0]  p_pix_x, p_pix_y;
logic [4:0]  p_pix_idx;
logic [23:0] p_pix_rgb, p_pal_rq;
logic        v_snd_wr, v_snd_rd;
logic  [7:0] v_snd_resp;
logic  [1:0] v_snd_status;
logic [15:0] z_a;
logic  [8:0] b_pix_x, b_pix_y;
logic [23:0] b_pix_rgb, b_pal_rq;
logic  [3:0] b_pix_pen;
logic        b_vblank_raw;
logic  [7:0] b_hs_dout;
logic [11:0] b_spch_a;

/////////////////////////////  ROMs  /////////////////////////////

wire load_main = ioctl_wr0 && ioctl_addr < 25'h08000;
wire load_spr  = ioctl_wr0 && ioctl_addr[24:11] == 14'h0028;

logic [15:0] m_a;
logic  [7:0] rom_d, spr_d;
logic [10:0] spr_a;

dpram_dc #(.widthad_a(15)) rom_main
(
    .clock_a(clk), .address_a(ioctl_addr[14:0]), .data_a(ioctl_dout), .wren_a(load_main),
    .clock_b(clk), .address_b((sf | vic) ? z_a[14:0] : bz ? {z_a[15], z_a[13:0]} : cp ? {3'b111, m_a[11:0]} : circus ? {3'b000, m_a[11:0]} : (board_cfg2[1] & m_a[15]) ? {1'b0, m_a[13:0]} : m_a[14:0]), .q_b(rom_d)
);

dpram_dc #(.widthad_a(11)) rom_spr
(
    .clock_a(clk), .address_a(ioctl_addr[10:0]), .data_a(ioctl_dout), .wren_a(load_spr),
    .clock_b(clk), .address_b(spr_a), .q_b(spr_d)
);

//   rom_cp0,  2K at 0x15800: Circus-family character PROM (port B) | Car Polo goal ROM, first 256 B (ports A and B)
//   rom_cp1,  1K at 0x16000: Circus-family line PROMs 4D / 5D (port B) | Car Polo alphanumeric ROM, first 512 B (port A)
//   rom_snd, 16K at 0x0C000: sound board 6502 ROM (CPU 4000-7FFF) | Berzerk / Frenzy S14001A speech ROM (4K)
//   rom_cvsd, 16K at 0x10000: Mouse Trap CVSD Z80 ROM | Victory main ROM 8000-BFFF (same pooled Z80)
logic [10:0] c_chr_a;
logic  [9:0] c_lp_a;
logic  [7:0] p_goal_sa, p_goal_ca;
logic  [8:0] p_alpha_a;
logic [13:0] sb_snd_rom_a, sb_cvsd_rom_a;
logic  [7:0] rom_cp0_qa, rom_cp0_qb, rom_cp1_qa, rom_cp1_qb, rom_snd_q, rom_cvsd_q;
wire load_cp0  = ioctl_wr0 && ioctl_addr[24:11] == 14'h2B;
wire load_cp1  = ioctl_wr0 && ioctl_addr[24:10] == 15'h58;
wire load_snd  = ioctl_wr0 && ioctl_addr[24:14] == 11'd3;
wire load_cvsd = ioctl_wr0 && ioctl_addr[24:14] == 11'd4;

dpram_dc #(.widthad_a(11)) rom_cp0
(
    .clock_a(clk), .address_a(ioctl_wr0 ? ioctl_addr[10:0] : {3'd0, p_goal_sa}), .data_a(ioctl_dout), .wren_a(load_cp0),
    .q_a(rom_cp0_qa),
    .clock_b(clk), .address_b(cp ? {3'd0, p_goal_ca} : c_chr_a), .data_b(8'h00), .wren_b(1'b0), .q_b(rom_cp0_qb)
);
dpram_dc #(.widthad_a(10)) rom_cp1
(
    .clock_a(clk), .address_a(ioctl_wr0 ? ioctl_addr[9:0] : {1'b0, p_alpha_a}), .data_a(ioctl_dout), .wren_a(load_cp1),
    .q_a(rom_cp1_qa),
    .clock_b(clk), .address_b(c_lp_a), .data_b(8'h00), .wren_b(1'b0), .q_b(rom_cp1_qb)
);
dpram_dc #(.widthad_a(14)) rom_snd
(
    .clock_a(clk), .address_a(ioctl_addr[13:0]), .data_a(ioctl_dout), .wren_a(load_snd), .q_a(),
    .clock_b(clk), .address_b(bz ? {2'b00, b_spch_a} : sb_snd_rom_a), .data_b(8'h00), .wren_b(1'b0), .q_b(rom_snd_q)
);
dpram_dc #(.widthad_a(14)) rom_cvsd
(
    .clock_a(clk), .address_a(ioctl_addr[13:0]), .data_a(ioctl_dout), .wren_a(load_cvsd), .q_a(),
    .clock_b(clk), .address_b(sb_cvsd_rom_a), .data_b(8'h00), .wren_b(1'b0), .q_b(rom_cvsd_q)
);

/////////////////////////////  Shared CPU / sound chip pool  /////////////////////////////

// t65_0: main 6502 (Venture / Pepper II / Mouse Trap / Teeter / Fax logic boards, gen-1, Circus family, Car Polo)
logic  [7:0] m_do, m_di;
logic        m_rw, m_irq_n, m_sync, m_nmi_n;
chip_pool_pkg::t65_i_t t65_0_i;
chip_pool_pkg::t65_o_t t65_0_o;
logic [23:0] t65_0_a24;
assign t65_0_i.res_n  = ~(reset | sf | vic | bz);
assign t65_0_i.enable = cp ? cp_ce : cpu_ce;
assign t65_0_i.rdy    = 1'b1;
assign t65_0_i.irq_n  = m_irq_n;
assign t65_0_i.nmi_n  = m_nmi_n;
assign t65_0_i.di     = m_di;
t65sv_T65 t65_0
(
    .Mode(2'b00), .Res_n(t65_0_i.res_n), .Enable(t65_0_i.enable), .Clk(clk), .Rdy(t65_0_i.rdy), .Abort_n(1'b1),
    .IRQ_n(t65_0_i.irq_n), .NMI_n(t65_0_i.nmi_n), .SO_n(1'b1), .R_W_n(t65_0_o.rw), .Sync(m_sync),
    .EF(), .MF(), .XF(), .ML_n(), .VP_n(), .VDA(), .VPA(), .A(t65_0_a24), .DI(t65_0_i.di), .DO(t65_0_o.dout), .Regs(),
    .NMI_ack()
);
assign t65_0_o.a = t65_0_a24[15:0];
assign m_a  = t65_0_o.a;
assign m_do = t65_0_o.dout;
assign m_rw = t65_0_o.rw;
assign t65_0_o.sync = m_sync;

//   pia6821[0] / [1]: Venture-type sound board main-side / sound-side PIA (variants 0-4, 10) | Car Polo pia0 / pia1 (11)
//   pit8253_0:        sound board music 8253 | Fire One music 8253 (variants 8 / 9; Star Fire leaves it idle)
//   ptm6840_0:        Venture-type sound board | Berzerk / Frenzy effects (variants 12 / 13)
//   riot6532_0, mc3417_0, tms5220rsws_0: Venture-type sound board only
//   s14001a_0:        Berzerk / Frenzy speech
chip_pool_pkg::pia6821_i_t [1:0] sb_pia6821_i, cp_pia6821_i, pia6821_i;
chip_pool_pkg::pia6821_o_t [1:0] pia6821_o;
chip_pool_pkg::pit8253_i_t       sb_pit8253_i, sf_pit8253_i, pit8253_0_i;
chip_pool_pkg::pit8253_o_t       pit8253_0_o;
chip_pool_pkg::riot6532_i_t      riot6532_0_i;
chip_pool_pkg::riot6532_o_t      riot6532_0_o;
chip_pool_pkg::ptm6840_i_t       sb_ptm6840_i, bz_ptm6840_i, ptm6840_0_i;
chip_pool_pkg::ptm6840_o_t       ptm6840_0_o;
chip_pool_pkg::mc3417_i_t        mc3417_0_i;
chip_pool_pkg::mc3417_o_t        mc3417_0_o;
chip_pool_pkg::tms5220rsws_i_t   tms5220rsws_0_i;
chip_pool_pkg::tms5220rsws_o_t   tms5220rsws_0_o;
assign pia6821_i   = cp ? cp_pia6821_i : sb_pia6821_i;
assign pit8253_0_i = sf ? sf_pit8253_i : sb_pit8253_i;
assign ptm6840_0_i = bz ? bz_ptm6840_i : sb_ptm6840_i;

genvar pi;
generate
    for (pi = 0; pi < 2; pi++) begin : g_pia6821
        pia6821 u
        (
            .clk(clk), .rst(pia6821_i[pi].rst), .ce(pia6821_i[pi].ce), .cs(pia6821_i[pi].cs), .rw(pia6821_i[pi].rw),
            .rs(pia6821_i[pi].rs), .din(pia6821_i[pi].din), .dout(pia6821_o[pi].dout),
            .irqa(pia6821_o[pi].irqa), .irqb(pia6821_o[pi].irqb),
            .pa_i(pia6821_i[pi].pa_i), .pa_pins(pia6821_i[pi].pa_pins), .pa_o(pia6821_o[pi].pa_o), .pa_oe(pia6821_o[pi].pa_oe),
            .ca1(pia6821_i[pi].ca1), .ca2_i(pia6821_i[pi].ca2_i), .ca2_o(pia6821_o[pi].ca2_o), .ca2_oe(pia6821_o[pi].ca2_oe),
            .pb_i(pia6821_i[pi].pb_i), .pb_o(pia6821_o[pi].pb_o), .pb_oe(pia6821_o[pi].pb_oe),
            .cb1(pia6821_i[pi].cb1), .cb2_i(pia6821_i[pi].cb2_i), .cb2_o(pia6821_o[pi].cb2_o), .cb2_oe(pia6821_o[pi].cb2_oe)
        );
    end
endgenerate

pit8253 pit8253_0
(
    .clk(clk), .rst(pit8253_0_i.rst), .cs(1'b1), .wr(pit8253_0_i.wr_en), .rd(1'b0), .a(pit8253_0_i.a), .din(pit8253_0_i.din), .dout(),
    .clk_ce({3{pit8253_0_i.clk_ce}}), .gate(pit8253_0_i.gate), .out(pit8253_0_o.out)
);

riot6532 riot6532_0
(
    .clk(clk), .rst(riot6532_0_i.rst), .ce(riot6532_0_i.ce), .ram_cs(riot6532_0_i.ram_cs), .io_cs(riot6532_0_i.io_cs),
    .rw(riot6532_0_i.rw), .a(riot6532_0_i.a), .din(riot6532_0_i.din), .dout(riot6532_0_o.dout), .irq(riot6532_0_o.irq),
    .pa_i(riot6532_0_i.pa_i), .pa_pins(riot6532_0_o.pa_pins), .pb_i(riot6532_0_i.pb_i), .pb_pins(riot6532_0_o.pb_pins)
);

ptm6840 ptm6840_0
(
    .clk(clk), .rst(ptm6840_0_i.rst), .ce(ptm6840_0_i.ce), .cs(ptm6840_0_i.cs), .rw(ptm6840_0_i.rw), .rs(ptm6840_0_i.rs),
    .din(ptm6840_0_i.din), .dout(ptm6840_0_o.dout), .cx(ptm6840_0_i.cx), .o(ptm6840_0_o.o), .irq(ptm6840_0_o.irq)
);

logic signed [23:0] mc3417_0_integ;
mc3417 mc3417_0
(
    .clk(clk), .rst(mc3417_0_i.rst), .bclk(mc3417_0_i.bclk), .din(mc3417_0_i.din), .integ(mc3417_0_integ)
);
assign mc3417_0_o.integ = mc3417_0_integ;

chip_pool_pkg::s14001a_i_t       s14001a_0_i;
chip_pool_pkg::s14001a_o_t       s14001a_0_o;
s14001a s14001a_0
(
    .clk(clk), .rst(s14001a_0_i.rst), .ce(s14001a_0_i.ce), .word(s14001a_0_i.word), .start(s14001a_0_i.start),
    .rom_a(s14001a_0_o.rom_a), .rom_q(s14001a_0_i.rom_q), .busy(s14001a_0_o.busy), .dout(s14001a_0_o.dout), .romen()
);

logic signed [15:0] tms5220rsws_0_audio;
tms5220_rsws #(.CLK_HZ(22578000), .TMS_HZ(640000)) tms5220rsws_0
(
    .clk(clk), .reset(tms5220rsws_0_i.reset), .pause(tms5220rsws_0_i.pause),
    .rs_n(tms5220rsws_0_i.rs_n), .ws_n(tms5220rsws_0_i.ws_n), .d_in(tms5220rsws_0_i.d_in), .d_out(tms5220rsws_0_o.d_out),
    .ready_n(tms5220rsws_0_o.ready_n), .int_n(tms5220rsws_0_o.int_n), .audio(tms5220rsws_0_audio)
);
assign tms5220rsws_0_o.audio = tms5220rsws_0_audio;

/////////////////////////////  Teeter Torture: NMI + dial  /////////////////////////////

wire        teeter = (variant == 8'd3);
logic [15:0] nmi_div = 16'd0;
always_ff @(posedge clk) if (!pause) nmi_div <= (nmi_div == 16'd37629) ? 16'd0 : nmi_div + 16'd1;
assign m_nmi_n = ~(teeter && nmi_div < 16'd64);

logic [7:0] dial_last = 8'd0;
logic       in0_rd;
wire  [7:0] dial_diff = dial - dial_last;
wire        dial_up   = ~dial_diff[7];
wire  [7:0] in0_b     = teeter ? {in0[7], dial_diff != 8'd0, in0[5:3], dial_up & (dial_diff != 8'd0), in0[1:0]} : in0;
always_ff @(posedge clk)
    if (reset) dial_last <= dial;
    else if (in0_rd && dial_diff != 8'd0) dial_last <= dial_up ? dial_last + 8'd1 : dial_last - 8'd1;

/////////////////////////////  Fax question ROMs  /////////////////////////////

logic [17:0] qrom_a;
logic  [7:0] qrom_d, q0_d, q1_d;

logic       fga_hi = 1'b0, fgb_hi = 1'b0;
always_ff @(posedge clk) begin
    fga_hi <= v_fga_addr[15];
    fgb_hi <= v_fgb_addr[15];
end

/////////////////////////////  Shared RAM pool  /////////////////////////////
//   block 0, 32K: Victory foreground planes R / G (addr bit 15 = 0)   | Star Fire vram_e | Berzerk video RAM (8K)
//   block 1, 16K: Victory foreground plane B (addr bit 15 = 1)         | Star Fire vram_o
//   block 2,  8K: Victory char RAM | Star Fire cram_e | logic-board char plane 0 (its index-0 preload always wins)
//   block 3,  8K: Victory work / CMOS RAM | Star Fire cram_o | logic-board char plane 1
//   block 4,  2K: Victory tile RAM | Car Polo work RAM | logic-board work RAM (port B = hiscore) | Berzerk colour RAM
//                 | Circus work RAM (512 B, port B = hiscore)
//   block 5,  1K: Victory sound-board RAM 0080-00FF | Circus screen RAM | Car Polo alpha RAM | logic-board screen RAM
//                 | Berzerk NVRAM
//   block 6, 64:  Star Fire / Victory palette bits 7-0 (A = read, B = write)
//   block 7, 64:  Star Fire / Victory palette bit 8
// Star Fire and Victory take all 8 blocks; the other boards take blocks 0-5 (ports [5:0]).
localparam RAM_BLOCKS = 8;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] sf_pr_i, vic_pr_i, pool_i;
ram_pool_pkg::pram_i_t [5:0]            e_pr_i, c_pr_i, cp_pr_i, sb_pr_i, vpl_pr_i, bz_pr_i;
ram_pool_pkg::pram_o_t [RAM_BLOCKS-1:0] pool_o;
logic e_cram_load;

assign vpl_pr_i[0].a_addr = {1'b0, v_fga_addr[14:0]};
assign vpl_pr_i[0].a_d    = v_fga_d;
assign vpl_pr_i[0].a_we   = vic & v_fga_we & ~v_fga_addr[15];
assign vpl_pr_i[0].b_addr = {1'b0, v_fgb_addr[14:0]};
assign vpl_pr_i[0].b_d    = 8'h00;
assign vpl_pr_i[0].b_we   = 1'b0;
assign vpl_pr_i[1].a_addr = {2'b0, v_fga_addr[13:0]};
assign vpl_pr_i[1].a_d    = v_fga_d;
assign vpl_pr_i[1].a_we   = vic & v_fga_we & v_fga_addr[15];
assign vpl_pr_i[1].b_addr = {2'b0, v_fgb_addr[13:0]};
assign vpl_pr_i[1].b_d    = 8'h00;
assign vpl_pr_i[1].b_we   = 1'b0;
assign vpl_pr_i[5:2] = '0;
assign v_fga_q = fga_hi ? pool_o[1].a_q : pool_o[0].a_q;
assign q0_d    = fgb_hi ? pool_o[1].b_q : pool_o[0].b_q;

assign pool_i[0] = sf ? sf_pr_i[0] : bz ? bz_pr_i[0] : vpl_pr_i[0];
assign pool_i[1] = sf ? sf_pr_i[1] : vpl_pr_i[1];
assign pool_i[2] = e_cram_load ? e_pr_i[2] : sf ? sf_pr_i[2] : vic ? vic_pr_i[2] : e_pr_i[2];
assign pool_i[3] = sf ? sf_pr_i[3] : vic ? vic_pr_i[3] : e_pr_i[3];
assign pool_i[4] = vic ? vic_pr_i[4] : cp ? cp_pr_i[4] : bz ? bz_pr_i[4] : circus ? c_pr_i[4] : e_pr_i[4];
assign pool_i[5] = vic ? sb_pr_i[5] : circus ? c_pr_i[5] : cp ? cp_pr_i[5] : bz ? bz_pr_i[5] : e_pr_i[5];
assign pool_i[6] = sf ? sf_pr_i[6] : vic_pr_i[6];
assign pool_i[7] = sf ? sf_pr_i[7] : vic_pr_i[7];

genvar rp;
generate
    for (rp = 0; rp < RAM_BLOCKS; rp++) begin : rpool
        localparam int AW = (rp == 0) ? 15 : (rp == 1) ? 14 : (rp < 4) ? 13 : (rp == 4) ? 11 : (rp == 5) ? 10 : 6;
        dpram_dc #(.widthad_a(AW)) ram
        (
            .clock_a(clk), .address_a(pool_i[rp].a_addr[AW-1:0]), .data_a(pool_i[rp].a_d), .wren_a(pool_i[rp].a_we),
            .q_a(pool_o[rp].a_q),
            .clock_b(clk), .address_b(pool_i[rp].b_addr[AW-1:0]), .data_b(pool_i[rp].b_d), .wren_b(pool_i[rp].b_we),
            .q_b(pool_o[rp].b_q)
        );
    end
endgenerate

logic [7:0] z_rom_q;
assign q1_d = z_rom_q;

wire q_unpop = qrom_a[17:16] == 2'b11;
wire q_read  = !(circus || sf || vic || cp) && board_cfg[6] && m_rw && m_a[15:13] == 3'b001 && !q_unpop;
assign q_byte_en   = q_read;
assign q_byte_addr = 25'h20000 + {7'd0, qrom_a};
assign qrom_d      = q_unpop ? 8'hFF : q_byte_q;
assign cpu_ce      = main_ce & ~(q_read & ~q_byte_rdy);

/////////////////////////////  Logic board  /////////////////////////////

logic        pia_cs;
logic  [7:0] pia_dout;
logic  [8:0] pix_x, pix_y, e_pix_x, e_pix_y, c_pix_x, c_pix_y;
logic  [2:0] pix_rgb, e_pix_rgb, c_pix_rgb;
logic  [7:0] e_di, c_di, e_hs_dout, c_hs_dout, s_hs_dout;
logic        e_irq_n, c_irq_n, e_vblank_raw, c_vblank_raw;
logic [10:0] e_spr_a, c_spr_a;

exidy_main main_b
(
    .clk(clk), .reset(reset), .ph(ph), .ce_pix(ce_exi), .cfg(board_cfg), .cfg2(board_cfg2), .col_init(col_init),
    .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout), .ioctl_wr0(ioctl_wr0),
    .cpu_ce(cpu_ce), .cpu_a(m_a), .cpu_do(m_do), .cpu_rw(m_rw), .cpu_di(e_di), .cpu_irq_n(e_irq_n),
    .rom_d(rom_d), .qrom_a(qrom_a), .qrom_d(qrom_d), .spr_a(e_spr_a), .spr_d(spr_d),
    .pia_cs(pia_cs), .pia_dout(pia_dout),
    .in0(in0_b), .dsw(dsw), .in2(in2), .intsrc(intsrc), .in3(in3), .in4(in4), .in0_rd(in0_rd),
    .coin1(coin[0]), .coin2(coin[1]),
    .pix_x(e_pix_x), .pix_y(e_pix_y), .pix_rgb(e_pix_rgb), .vbl_irq_raw(e_vblank_raw),
    .hs_a(hs_address[9:0]), .hs_din(hs_data_in), .hs_dout(e_hs_dout),
    .hs_we(hs_write && hs_address[15:10] == 6'd0 && !circus),
    .pr_i(e_pr_i), .pr_o(pool_o[5:0]), .cram_load(e_cram_load)
);

/////////////////////////////  Circus-family logic board  /////////////////////////////

logic [7:0] c_latch;
logic       c_latch_wr;

circus_main circus_b
(
    .clk(clk), .reset(reset), .ph(ph), .ce_pix(ce_exi), .cfg(board_cfg),
    .cpu_ce(main_ce), .cpu_a(m_a), .cpu_do(m_do), .cpu_rw(m_rw), .cpu_di(c_di), .cpu_irq_n(c_irq_n),
    .rom_d(rom_d), .spr_a(c_spr_a), .spr_d(spr_d),
    .in0(in0), .dsw(dsw), .paddle(paddle),
    .out_latch(c_latch), .out_wr(c_latch_wr),
    .pix_x(c_pix_x), .pix_y(c_pix_y), .pix_rgb(c_pix_rgb), .vbl_irq_raw(c_vblank_raw),
    .hs_a(hs_address[9:0]), .hs_din(hs_data_in), .hs_dout(c_hs_dout),
    .hs_we(hs_write && hs_address[15:10] == 6'd0 && circus),
    .pr_i(c_pr_i), .pr_o(pool_o[5:0]),
    .chr_rom_a(c_chr_a), .chr_rom_q(rom_cp0_qb), .lp_rom_a(c_lp_a), .lp_rom_q(rom_cp1_qb)
);

assign m_di        = cp ? p_di    : circus ? c_di        : e_di;
assign m_irq_n     = cp ? p_irq_n : circus ? c_irq_n     : e_irq_n;
assign spr_a       = cp ? p_spr_a : circus ? c_spr_a     : e_spr_a;
assign pix_x       = sf ? s_pix_x : bz ? b_pix_x : vic ? v_pix_x : cp ? p_pix_x : circus ? c_pix_x : e_pix_x;
assign pix_y       = sf ? s_pix_y : bz ? b_pix_y : vic ? v_pix_y : cp ? p_pix_y : circus ? c_pix_y : e_pix_y;
assign pix_rgb     = circus ? c_pix_rgb   : e_pix_rgb;
assign vblank_raw  = sf ? s_vblank_raw : bz ? b_vblank_raw : vic ? v_vblank_raw : cp ? p_vblank_raw : circus ? c_vblank_raw : e_vblank_raw;
assign hs_data_out = sf ? s_hs_dout : bz ? b_hs_dout : circus ? c_hs_dout : e_hs_dout;

/////////////////////////////  Audio / colour board  /////////////////////////////

wire         gen1    = (variant == 8'd5) || (variant == 8'd6);
wire         snd_rst = reset | gen1 | circus | sf | cp | bz;
logic signed [15:0] sndbd_audio, gen1_audio, circus_audio, sf_audio_l, sf_audio_r;
logic [7:0]  g1_lat0, g1_lat1, sf_lat0, sf_lat1;
logic        g1_tone, g1_mus;
logic [2:0]  sf_pit;
logic [31:0] cp_snd;
logic        ds_sample;
logic signed [15:0] ds_l, ds_r;
logic        snd_ce, snd_rw, snd_irq_n;
logic [23:0] snd_a24;
logic  [7:0] snd_do, snd_di;

chip_pool_pkg::t65_i_t t65_1_i;
chip_pool_pkg::t65_o_t t65_1_o;
assign t65_1_i.res_n  = ~snd_rst;
assign t65_1_i.enable = snd_ce;
assign t65_1_i.rdy    = 1'b1;
assign t65_1_i.irq_n  = snd_irq_n;
assign t65_1_i.nmi_n  = 1'b1;
assign t65_1_i.di     = snd_di;
t65sv_T65 t65_1
(
    .Mode(2'b00), .Res_n(t65_1_i.res_n), .Enable(t65_1_i.enable), .Clk(clk), .Rdy(t65_1_i.rdy), .Abort_n(1'b1),
    .IRQ_n(t65_1_i.irq_n), .NMI_n(t65_1_i.nmi_n), .SO_n(1'b1), .R_W_n(t65_1_o.rw), .Sync(t65_1_o.sync), .EF(), .MF(), .XF(),
    .ML_n(), .VP_n(), .VDA(), .VPA(), .A(snd_a24), .DI(t65_1_i.di), .DO(t65_1_o.dout), .Regs(), .NMI_ack()
);
assign t65_1_o.a = snd_a24[15:0];
assign snd_do    = t65_1_o.dout;
assign snd_rw    = t65_1_o.rw;

logic        z_cen_p, z_cen_n, z_reset_n;
logic  [7:0] z_do, z_di, snd_z_di, sf_z_di, v_z_di;
logic        z_mreq_n, z_iorq_n, z_rd_n, z_wr_n, z_m1_n, sf_nmi_n;
logic        v_cen_p, v_cen_n, v_int_n, v_wait_n;
logic        b_int_n, b_nmi_n;
logic  [7:0] b_z_di;

chip_pool_pkg::z80pa_i_t z80pa_0_i;
chip_pool_pkg::z80pa_o_t z80pa_0_o;
assign z80pa_0_i.reset_n = (sf | vic | bz) ? ~reset : z_reset_n;
assign z80pa_0_i.cen_p   = sf ? sf_cen_p : vic ? v_cen_p : bz ? b_cen_p : z_cen_p;
assign z80pa_0_i.cen_n   = sf ? sf_cen_n : vic ? v_cen_n : bz ? b_cen_n : z_cen_n;
assign z80pa_0_i.wait_n  = vic ? v_wait_n : 1'b1;
assign z80pa_0_i.int_n   = vic ? v_int_n : bz ? b_int_n : 1'b1;
assign z80pa_0_i.nmi_n   = sf ? sf_nmi_n : bz ? b_nmi_n : 1'b1;
assign z80pa_0_i.di      = z_di;
t80sv_T80pa #(.Mode(0)) z80pa_0
(
    .RESET_n(z80pa_0_i.reset_n), .CLK(clk), .CEN_p(z80pa_0_i.cen_p), .CEN_n(z80pa_0_i.cen_n),
    .WAIT_n(z80pa_0_i.wait_n), .INT_n(z80pa_0_i.int_n), .NMI_n(z80pa_0_i.nmi_n),
    .BUSRQ_n(1'b1), .M1_n(z80pa_0_o.m1_n), .MREQ_n(z80pa_0_o.mreq_n), .IORQ_n(z80pa_0_o.iorq_n), .RD_n(z80pa_0_o.rd_n),
    .WR_n(z80pa_0_o.wr_n), .RFSH_n(z80pa_0_o.rfsh_n), .HALT_n(), .BUSAK_n(), .OUT0(1'b0), .A(z80pa_0_o.a),
    .DI(z80pa_0_i.di), .DO(z80pa_0_o.dout), .R800_mode(1'b0), .REG(), .DIRSet(1'b0), .DIR(212'd0)
);
assign z_a      = z80pa_0_o.a;
assign z_do     = z80pa_0_o.dout;
assign z_m1_n   = z80pa_0_o.m1_n;
assign z_mreq_n = z80pa_0_o.mreq_n;
assign z_iorq_n = z80pa_0_o.iorq_n;
assign z_rd_n   = z80pa_0_o.rd_n;
assign z_wr_n   = z80pa_0_o.wr_n;

exidy_sndbd snd_b
(
    .clk(clk), .reset(snd_rst), .pause(pause), .cvsd_en(variant == 8'd1),
    .main_ce(main_ce), .main_pia_cs(pia_cs), .main_rw(m_rw), .main_a(m_a[1:0]), .main_din(m_do), .main_dout(pia_dout),
    .snd_ce(snd_ce), .snd_a(t65_1_o.a), .snd_dout(snd_do), .snd_rw(snd_rw), .snd_din(snd_di), .snd_irq_n(snd_irq_n),
    .z80_cen_p(z_cen_p), .z80_cen_n(z_cen_n), .z80_reset_n(z_reset_n),
    .z_a(z_a), .z_dout(z_do), .z_mreq_n(z_mreq_n), .z_iorq_n(z_iorq_n), .z_rd_n(z_rd_n), .z_wr_n(z_wr_n), .z_m1_n(z_m1_n),
    .z_din(snd_z_di),
    .victory(vic), .vic_cmd_wr(v_snd_wr), .vic_cmd(z_do), .vic_resp_rd(v_snd_rd), .vic_resp(v_snd_resp),
    .vic_status(v_snd_status),
    .vol_music(vol_music), .vol_sfx(vol_sfx), .vol_speech(vol_speech),
    .z_rom_q(z_rom_q),
    .pr_i(sb_pr_i), .pr_o(pool_o[5:0]),
    .snd_rom_a(sb_snd_rom_a), .snd_rom_q(rom_snd_q), .cvsd_rom_a(sb_cvsd_rom_a), .cvsd_rom_q(rom_cvsd_q),
    .pia6821_i(sb_pia6821_i), .pia6821_o(pia6821_o), .pit8253_i(sb_pit8253_i), .pit8253_o(pit8253_0_o),
    .riot6532_i(riot6532_0_i), .riot6532_o(riot6532_0_o), .ptm6840_i(sb_ptm6840_i), .ptm6840_o(ptm6840_0_o),
    .mc3417_i(mc3417_0_i), .mc3417_o(mc3417_0_o), .tms5220rsws_i(tms5220rsws_0_i), .tms5220rsws_o(tms5220rsws_0_o),
    .audio(sndbd_audio)
);

exidy_gen1snd gen1_b
(
    .clk(clk), .reset(reset), .spectar(variant == 8'd6),
    .cpu_ce(main_ce), .wr(main_ce & ~m_rw & (m_a[15:8] == 8'h52) & ~m_a[4]), .a0(m_a[0]), .din(m_do),
    .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout), .ioctl_wr0(ioctl_wr0),
    .vol_music(vol_music), .vol_sfx(vol_sfx),
    .audio(gen1_audio), .lat0(g1_lat0), .lat1(g1_lat1), .tone(g1_tone), .mus(g1_mus)
);

circus_snd circus_s
(
    .clk(clk), .reset(reset), .game(board_cfg2[2:0]), .ce(main_ce),
    .latch(c_latch), .latch_wr(c_latch_wr),
    .vol_music(vol_music), .vol_sfx(vol_sfx),
    .audio(circus_audio)
);

assign z_di    = sf ? sf_z_di : vic ? v_z_di : bz ? b_z_di : snd_z_di;
logic signed [15:0] bz_audio;
wire signed [15:0] brd_l = bz ? bz_audio : (sf | cp | circus | gen1) ? 16'sd0 : sndbd_audio;
wire signed [15:0] brd_r = brd_l;
wire unused_fallback = &{1'b0, sf_audio_l, sf_audio_r, circus_audio, gen1_audio};
assign audio   = ds_on ? ds_l : brd_l;
assign audio_r = ds_on ? ds_r : brd_r;

/////////////////////////////  Discrete sound engine (MRA index 5)  /////////////////////////////

wire        c_mus = (board_cfg2[2:0] == 3'd2) ? c_latch[3] : (c_latch[6:4] == 3'b001);
wire  [2:0] bx_in = gen1 ? {1'b0, g1_mus, g1_tone} : circus ? {2'b00, c_mus} : sf_pit;
wire        bx_ce = (gen1 | circus) ? main_ce : sf_cen_p;
logic [7:0] bx_acc [3] = '{8'd0, 8'd0, 8'd0}, bx_q [3] = '{8'd0, 8'd0, 8'd0};
always_ff @(posedge clk)
    for (int i = 0; i < 3; i++)
        if (ds_sample) begin
            bx_q[i]   <= bx_acc[i] + {7'd0, bx_ce & bx_in[i]};
            bx_acc[i] <= 8'd0;
        end
        else if (bx_ce) bx_acc[i] <= bx_acc[i] + {7'd0, bx_in[i]};

logic [1:0] cp_bs_acc = 2'b00, cp_bs_q = 2'b00;
always_ff @(posedge clk)
    if (ds_sample) begin
        cp_bs_q   <= cp_bs_acc | ~cp_snd[7:6];
        cp_bs_acc <= 2'b00;
    end
    else cp_bs_acc <= cp_bs_acc | ~cp_snd[7:6];

logic [39:0] ds_board;
always_comb
    if (cp)          ds_board = {8'd0, cp_snd[31:8], ~cp_bs_q, cp_snd[5:0]};
    else if (gen1)   ds_board = {8'd0, bx_q[1], bx_q[0], g1_lat1, g1_lat0};
    else if (sf)     ds_board = {bx_q[2], bx_q[1], bx_q[0], sf_lat1, sf_lat0};
    else if (circus) ds_board = {24'd0, bx_q[0], c_latch};
    else             ds_board = 40'd0;

chip_pool_pkg::dsnd_i_t dsnd_0_i;
chip_pool_pkg::dsnd_o_t dsnd_0_o;
assign dsnd_0_i.src = {ds_caps, vol_music, vol_sfx, ds_board};
dsnd_engine dsnd_0
(
    .clk(clk), .reset(reset), .pause(pause),
    .prog_wr(ds_wr), .prog_addr(ds_addr), .prog_data(ds_data),
    .src(dsnd_0_i.src),
    .out(dsnd_0_o.out), .out_r(dsnd_0_o.out_r), .sample(dsnd_0_o.sample)
);
assign ds_l      = dsnd_0_o.out;
assign ds_r      = dsnd_0_o.out_r;
assign ds_sample = dsnd_0_o.sample;

/////////////////////////////  Star Fire / Fire One  /////////////////////////////

logic       sf_tie_n, sf_laser_n, sf_psel, sf_snd_wr, sf_snd_a0, sf_mus_wr;
logic [1:0] sf_mus_a;

// palette RAM (pool blocks 6-7) has one read port: the CRT Flip buffer's pen inside the 256 x 256 window, else the live
// pen (registered with the pixel, so the colour is ready by the next ce_pix as the old pix_rgb was)
wire s_pal_flip = crt_flip && (s_pix_x < 9'd256) && (s_pix_y < 9'd256);
wire v_pal_flip = crt_flip && (v_pix_x < 9'd256) && (v_pix_y < 9'd256);

starfire_main starfire_b
(
    .clk(clk), .reset(reset | ~sf), .pause(pause), .fireone(variant == 8'd9),
    .ce_pix(sf_ce_pix), .cen_p(sf_cen_p), .cen_n(sf_cen_n),
    .z_a(z_a), .z_do(z_do), .z_mreq_n(z_mreq_n), .z_rd_n(z_rd_n), .z_wr_n(z_wr_n), .z_di(sf_z_di), .z_nmi_n(sf_nmi_n),
    .rom_d(rom_d),
    .dsw(dsw), .sys_in(in0), .p1_in(in2), .p2_in(in3),
    .stick_x(stick_x), .stick_y(stick_y), .throttle(throttle), .pad1(pad1), .pad2(pad2),
    .tie_on_n(sf_tie_n), .laser_on_n(sf_laser_n), .player_sel(sf_psel),
    .snd_wr(sf_snd_wr), .snd_a0(sf_snd_a0), .music_wr(sf_mus_wr), .music_a(sf_mus_a),
    .pix_x(s_pix_x), .pix_y(s_pix_y), .pix_on(s_pix_on), .pix_pen(s_pix_pen),
    .pal_ri(s_pal_flip ? fb_q[5:0] : s_pix_pen), .pal_rq(s_pal_rq), .vbl_raw(s_vblank_raw),
    .hs_a(hs_address), .hs_din(hs_data_in), .hs_dout(s_hs_dout), .hs_we(hs_write && sf),
    .pr_i(sf_pr_i), .pr_o(pool_o)
);

starfire_snd starfire_s
(
    .clk(clk), .reset(reset | ~sf), .fireone(variant == 8'd9), .cpu_ce(sf_cen_p),
    .snd_wr(sf_snd_wr), .snd_a0(sf_snd_a0), .music_wr(sf_mus_wr), .music_a(sf_mus_a), .din(z_do),
    .tie_on_n(sf_tie_n), .laser_on_n(sf_laser_n), .player_sel(sf_psel),
    .vol_music(vol_music), .vol_sfx(vol_sfx),
    .audio_l(sf_audio_l), .audio_r(sf_audio_r), .lat0(sf_lat0), .lat1(sf_lat1), .pit_q(sf_pit),
    .pit8253_i(sf_pit8253_i), .pit8253_o(pit8253_0_o)
);

/////////////////////////////  Victory  /////////////////////////////

victory_main victory_b
(
    .clk(clk), .reset(reset | ~vic), .pause(pause), .ce_pix(ce_exi), .cen_p(v_cen_p), .cen_n(v_cen_n),
    .z_a(z_a), .z_do(z_do), .z_mreq_n(z_mreq_n), .z_iorq_n(z_iorq_n), .z_rd_n(z_rd_n), .z_wr_n(z_wr_n), .z_m1_n(z_m1_n),
    .z_di(v_z_di), .z_int_n(v_int_n), .z_wait_n(v_wait_n),
    .rom_d(z_a[15] ? q1_d : rom_d),
    .fg_a_addr(v_fga_addr), .fg_a_d(v_fga_d), .fg_a_we(v_fga_we), .fg_a_q(v_fga_q),
    .fg_b_addr(v_fgb_addr), .fg_b_q(q0_d),
    .dsw(dsw), .buttons(in0), .coin(coin), .dial(dial),
    .snd_wr(v_snd_wr), .snd_rd(v_snd_rd), .snd_resp(v_snd_resp), .snd_status(v_snd_status),
    .pix_x(v_pix_x), .pix_y(v_pix_y), .pix_on(v_pix_on), .pix_pen(v_pix_pen),
    .pal_ri(v_pal_flip ? fb_q[5:0] : v_pix_pen), .pal_rq(v_pal_rq), .vbl_raw(v_vblank_raw),
    .nv_wr(nv_wr), .nv_addr(ioctl_addr[10:0]), .nv_din(nv_din), .nv_dout(nv_dout),
    .nv_saved(nv_saved), .nv_dirty(nv_dirty),
    .pr_i(vic_pr_i), .pr_o(pool_o)
);

/////////////////////////////  Car Polo  /////////////////////////////

carpolo_main carpolo_b
(
    .clk(clk), .reset(reset | ~cp), .ce_pix(ce_exi), .cpu_ce(cp_ce),
    .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout), .ioctl_wr0(ioctl_wr0),
    .cpu_a(m_a), .cpu_do(m_do), .cpu_rw(m_rw), .cpu_di(p_di), .cpu_irq_n(p_irq_n), .rom_d(rom_d),
    .spr_a(p_spr_a), .spr_d(spr_d),
    .in0(in0), .dsw(dsw), .in2(in2), .pedals(intsrc), .dial1(dial), .dial2(dial2), .dial3(dial3), .dial4(dial4),
    .pix_x(p_pix_x), .pix_y(p_pix_y), .pix_idx(p_pix_idx), .pix_rgb(p_pix_rgb),
    .pal_ri(fb_q[4:0]), .pal_rq(p_pal_rq), .vbl_raw(p_vblank_raw), .snd(cp_snd),
    .pia6821_i(cp_pia6821_i), .pia6821_o(pia6821_o),
    .pr_i(cp_pr_i), .pr_o(pool_o[5:0]),
    .goal_rom_sa(p_goal_sa), .goal_rom_sq(rom_cp0_qa), .goal_rom_ca(p_goal_ca), .goal_rom_cq(rom_cp0_qb),
    .alpha_rom_a(p_alpha_a), .alpha_rom_q(rom_cp1_qa)
);

/////////////////////////////  Stern Berzerk / Frenzy / Moon War  /////////////////////////////

logic       b_aud_wr, b_aud_rd;
logic [2:0] b_aud_a;
logic [7:0] b_aud_q;

berzerk_main berzerk_b
(
    .clk(clk), .reset(reset | ~bz), .pause(pause), .frenzy(board_cfg[0]), .moonwarp(variant == 8'd13), .mon_el(mon_el),
    .ce_pix(b_ce_pix), .cen_p(b_cen_p), .cen_n(b_cen_n),
    .z_a(z_a), .z_do(z_do), .z_mreq_n(z_mreq_n), .z_iorq_n(z_iorq_n), .z_rd_n(z_rd_n), .z_wr_n(z_wr_n), .z_m1_n(z_m1_n),
    .z_di(b_z_di), .z_int_n(b_int_n), .z_nmi_n(b_nmi_n),
    .rom_d(rom_d),
    .sys_in(in0), .p1_in(in2), .p2_in(in3), .f2_in(dsw), .f3_in(intsrc), .f4_in(coin), .f5_in(in4), .f6_in(in5),
    .dial1(dial), .dial2(dial2),
    .aud_wr(b_aud_wr), .aud_rd(b_aud_rd), .aud_a(b_aud_a), .aud_q(b_aud_q),
    .pix_x(b_pix_x), .pix_y(b_pix_y), .pix_rgb(b_pix_rgb), .pix_pen(b_pix_pen),
    .pal_ri(fb_q[3:0]), .pal_rq(b_pal_rq), .vbl_raw(b_vblank_raw),
    .hs_a(hs_address), .hs_din(hs_data_in), .hs_dout(b_hs_dout), .hs_we(hs_write && bz),
    .pr_i(bz_pr_i), .pr_o(pool_o[5:0])
);

berzerk_snd berzerk_s
(
    .clk(clk), .reset(reset | ~bz), .pause(pause), .cen_p(b_cen_p),
    .aud_wr(b_aud_wr), .aud_rd(b_aud_rd), .aud_a(b_aud_a), .din(z_do), .aud_q(b_aud_q),
    .vol_sfx(vol_sfx), .vol_speech(vol_speech),
    .spch_a(b_spch_a), .spch_q(rom_snd_q),
    .ptm6840_i(bz_ptm6840_i), .ptm6840_o(ptm6840_0_o), .s14001a_i(s14001a_0_i), .s14001a_o(s14001a_0_o),
    .audio(bz_audio)
);

/////////////////////////////  CRT Flip + video out  /////////////////////////////

logic       wbuf = 1'b0;
wire        pix_vis = (pix_x < 9'd256) && (pix_y < 9'd256);
wire [16:0] fb_wa = {wbuf, pix_y[7:0], pix_x[7:0]};
wire [16:0] fb_ra = {~wbuf, ((sf | bz) ? 8'd31 : 8'd255) - pix_y[7:0], (circus ? 8'd7 : cp ? 8'd239 : 8'd255) - pix_x[7:0]};

always_ff @(posedge clk)
    if (ce_pix && pix_x == 9'd0 && pix_y == 9'd256) wbuf <= ~wbuf;

dpram_dc #(.widthad_a(17)) flip_fb
(
    .clock_a(clk), .address_a(fb_wa),
    .data_a(sf ? {2'd0, s_pix_pen} : vic ? {2'd0, v_pix_pen} : cp ? {3'd0, p_pix_idx} : bz ? {4'd0, b_pix_pen} : {5'd0, pix_rgb}),
    .wren_a(!reset && ce_d && pix_vis),
    .clock_b(clk), .address_b(fb_ra), .q_b(fb_q)
);

logic [2:0]  rgb_o;
logic [8:0]  rgb9_o;
logic [23:0] rgb24_o;
logic [8:0] ox, oy;
always_ff @(posedge clk) begin
    if (ce_pix) begin
        rgb_o  <= (crt_flip && pix_vis) ? fb_q[2:0] : pix_rgb;
        rgb9_o <= sf  ? ((s_pal_flip || s_pix_on) ? s_pal_rq : 9'd0) :
                  vic ? ((v_pal_flip || v_pix_on) ? v_pal_rq : 9'd0) : 9'd0;
        rgb24_o <= bz ? ((crt_flip && pix_vis) ? b_pal_rq : b_pix_rgb) : ((crt_flip && pix_vis) ? p_pal_rq : p_pix_rgb);
        ox     <= pix_x;
        oy     <= pix_y;
    end
end

wire [8:0] hs_beg = ((sf | bz) ? 9'd280 : 9'h120) + {{5{h_adj[3]}}, h_adj};
wire [8:0] hs_len = (sf | bz) ? 9'd24 : 9'd32;
wire [8:0] vs_beg = ((sf | bz) ? 9'd11 : 9'd256) + {{5{v_adj[3]}}, v_adj};
wire [8:0] vs_len = (sf | bz) ? 9'd4 : 9'd8;

wire  [7:0] px = ox[7:0] - 8'd8;
logic [23:0] tint;
always_comb begin
    tint = 24'hFFFFFF;
    case (board_cfg2[5:4])
        2'd1: if      (oy >= 9'd20 && oy < 9'd36) tint = 24'h36A5E9;
              else if (oy >= 9'd36 && oy < 9'd49) tint = 24'h52FF52;
              else if (oy >= 9'd49 && oy < 9'd65) tint = 24'hFFFF52;
        2'd2: tint = (px >= 8'd87 && px < 8'd160 && oy >= 9'd86 && oy < 9'd169) ? 24'h66FF99 : 24'h66F2FF;
        2'd3: tint = (px >= 8'd81 && px < 8'd167 && oy >= 9'd88 && oy < 9'd167) ? 24'h66FF99 : 24'h66F2FF;
        default: ;
    endcase
end
wire use_tint = circus && overlay_en;

assign video_r      = (cp | bz) ? rgb24_o[23:16] : pal9 ? {rgb9_o[8:6], rgb9_o[8:6], rgb9_o[8:7]} :
                      use_tint ? (rgb_o[2] ? tint[23:16] : 8'd0) : {8{rgb_o[2]}};
assign video_g      = (cp | bz) ? rgb24_o[15:8] : pal9 ? {rgb9_o[5:3], rgb9_o[5:3], rgb9_o[5:4]} :
                      use_tint ? (rgb_o[1] ? tint[15:8]  : 8'd0) : {8{rgb_o[1]}};
assign video_b      = (cp | bz) ? rgb24_o[7:0] : pal9 ? {rgb9_o[2:0], rgb9_o[2:0], rgb9_o[2:1]} :
                      use_tint ? (rgb_o[0] ? tint[7:0]   : 8'd0) : {8{rgb_o[0]}};
assign video_hblank = (ox >= 9'd256) || (circus && ox < 9'd8) || (cp && ox >= 9'd240);
assign video_vblank = (oy >= 9'd256) || ((sf | bz) && oy < 9'd32);
assign video_hs     = (ox >= hs_beg) && (ox < hs_beg + hs_len);
assign video_vs     = (oy >= vs_beg) && (oy < vs_beg + vs_len);

endmodule
