//  Copyright (C) 2026 Rodimus
// Based on MAME berzerk.cpp (Zsolt Vasvari, Aaron Giles, R. Belmont, Jonathan Gevaryahu, BSD-3-Clause)
// Based on MAME exidysound.cpp (Aaron Giles, BSD-3-Clause)
//
// Berzerk / Frenzy sound: the Exidy effects circuit (6840 PTM + 3 volume latches + noise LFSR, = the effects section of
// the Exidy sound board, rtl/boards/exidy_sound) driven straight by the main Z80, plus the S14001A speech chip.
// Main CPU I/O 40-47: 4 = speech (write D7-6 = 0: word D5-0 + START pulse; 1: volume D5-3, clock divisor 16 - D2-0;
// read D6 = not busy), 6 = sfx control latch (D7-6 = register: 0 control, 1-3 channel volume D2-0), others = 6840.
// The 6840 is clocked by its own E (3.579545 MHz / 4); a Z80 access is latched and replayed on the next E.
// Speech clock = 2.5 MHz / (9..16) / 8 (two LS161s): s14001a ce = one per divided clock.

module berzerk_snd
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic        cen_p,          // main Z80 clock enable, 2.5 MHz

    input  logic        aud_wr,
    input  logic        aud_rd,
    input  logic  [2:0] aud_a,
    input  logic  [7:0] din,
    output logic  [7:0] aud_q,

    input  logic  [3:0] vol_sfx,
    input  logic  [3:0] vol_speech,

    output logic [11:0] spch_a,
    input  logic  [7:0] spch_q,

    output chip_pool_pkg::ptm6840_i_t   ptm6840_i,
    input  chip_pool_pkg::ptm6840_o_t   ptm6840_o,
    output chip_pool_pkg::s14001a_i_t   s14001a_i,
    input  chip_pool_pkg::s14001a_o_t   s14001a_o,

    output logic signed [15:0] audio
);

/////////////////////////////  6840 E clock: 3.579545 MHz / 4  /////////////////////////////

localparam logic [26:0] CK_INC = 27'd3579545;
localparam logic [26:0] CK_MOD = 27'd45156000;
logic [26:0] ck_acc;
logic        e_ph, e_ce;
wire  [26:0] ck_nxt = ck_acc + CK_INC;
always_ff @(posedge clk) begin
    if (reset) begin
        ck_acc <= 27'd0; e_ph <= 1'b0; e_ce <= 1'b0;
    end else begin
        e_ce <= 1'b0;
        if (pause) ;
        else if (ck_nxt >= CK_MOD) begin
            ck_acc <= ck_nxt - CK_MOD;
            e_ph   <= ~e_ph;
            e_ce   <= e_ph;
        end
        else ck_acc <= ck_nxt;
    end
end

/////////////////////////////  6840 bus  /////////////////////////////

wire  ptm_sel = (aud_a != 3'd4) && (aud_a != 3'd6);
logic pend_w, pend_r;
logic [2:0] p_rs;
logic [7:0] p_d;
always_ff @(posedge clk) begin
    if (reset) begin
        pend_w <= 1'b0; pend_r <= 1'b0; p_rs <= 3'd0; p_d <= 8'd0;
    end else begin
        if (e_ce) begin pend_w <= 1'b0; pend_r <= 1'b0; end
        if (aud_wr && ptm_sel) begin pend_w <= 1'b1; p_rs <= aud_a; p_d <= din; end
        if (aud_rd && ptm_sel) begin pend_r <= 1'b1; p_rs <= aud_a; end
    end
end

logic [127:0] lfsr;
logic         oldxor, o1_d;
wire          noise_tap = lfsr[64];

assign ptm6840_i.rst = reset;
assign ptm6840_i.ce  = e_ce;
assign ptm6840_i.cs  = pend_w | pend_r;
assign ptm6840_i.rw  = ~pend_w;
assign ptm6840_i.rs  = (pend_w | pend_r) ? p_rs : aud_a;
assign ptm6840_i.din = p_d;
assign ptm6840_i.cx  = {3{noise_tap}};
wire [2:0] ptm_o = ptm6840_o.o;

/////////////////////////////  sfx control / volume latches, noise  /////////////////////////////

logic [1:0] sfxctrl;
logic [2:0] lvl1, lvl2, lvl3;
always_ff @(posedge clk) begin
    if (reset) begin
        sfxctrl <= 2'b00; lvl1 <= 3'd0; lvl2 <= 3'd0; lvl3 <= 3'd0;
    end else if (aud_wr && aud_a == 3'd6) begin
        case (din[7:6])
            2'd0: sfxctrl <= din[1:0];
            2'd1: lvl1    <= din[2:0];
            2'd2: lvl2    <= din[2:0];
            default: lvl3 <= din[2:0];
        endcase
    end
end

wire noise_step = e_ce & (~sfxctrl[0] | (o1_d & ~ptm_o[0]));
wire newxor     = lfsr[127] ^ lfsr[95];
always_ff @(posedge clk) begin
    if (reset) begin
        lfsr <= {128{1'b1}}; oldxor <= 1'b0; o1_d <= 1'b0;
    end else begin
        if (e_ce) o1_d <= ptm_o[0];
        if (noise_step) begin
            lfsr   <= {lfsr[126:0], newxor ^ oldxor};
            oldxor <= newxor;
        end
    end
end
wire [2:0] ch_gate = {ptm_o[2], ptm_o[1], ptm_o[0] & ~sfxctrl[1]};

logic signed [15:0] sfx;
exidy_snd_mixer mixer
(
    .clk(clk), .rst(reset), .ce(e_ce), .mtrap(1'b0),
    .gate(ch_gate), .lvl1(lvl1), .lvl2(lvl2), .lvl3(lvl3), .filt(8'h00),
    .music(3'b000), .speech_on(1'b0), .speech(24'sd0), .tms_on(1'b0), .tms(16'sd0),
    .vol_music(4'd0), .vol_sfx(vol_sfx), .vol_speech(4'd0),
    .audio(sfx)
);

/////////////////////////////  S14001A  /////////////////////////////

logic [5:0] word;
logic       start;
logic [2:0] svol;
logic [4:0] sdiv;                       // 16 - D2-0 = 9..16
logic [7:0] scnt;
logic       sce;
always_ff @(posedge clk) begin
    start <= 1'b0;
    sce   <= 1'b0;
    if (reset) begin                    // reset: speech volume 0, divisor 16
        word <= 6'd0; svol <= 3'd0; sdiv <= 5'd16; scnt <= 8'd0;
    end else begin
        if (aud_wr && aud_a == 3'd4) begin
            if (din[7:6] == 2'd0) begin word <= din[5:0]; start <= 1'b1; end
            if (din[7:6] == 2'd1) begin svol <= din[5:3]; sdiv <= 5'd16 - {2'b00, din[2:0]}; end
        end
        if (cen_p) begin
            if (scnt >= {sdiv, 3'b000} - 8'd1) begin scnt <= 8'd0; sce <= 1'b1; end
            else scnt <= scnt + 8'd1;
        end
    end
end

assign s14001a_i.rst   = reset;
assign s14001a_i.ce    = sce;
assign s14001a_i.word  = word;
assign s14001a_i.start = start;
assign s14001a_i.rom_q = spch_q;
assign spch_a          = s14001a_o.rom_a;

always_comb begin
    case (aud_a)
        3'd4:    aud_q = s14001a_o.busy ? 8'h00 : 8'h40;
        3'd6:    aud_q = 8'h00;
        default: aud_q = ptm6840_o.dout;
    endcase
end

/////////////////////////////  Mix  /////////////////////////////
// Levels: speech (dout - 7) / 8 x 0.5 x volume / 7, effects x 0.33 (three channels at full = 0.165). The mixer's
// effects full scale at default volume (8) is 6144, so speech peaks at ~3x that: (dout - 7) x vol x vol_speech x 41.

wire signed  [4:0] sp_c  = $signed({1'b0, s14001a_o.dout}) - 5'sd7;
wire signed  [8:0] sp_v  = sp_c * $signed({1'b0, svol});
wire signed [19:0] sp_s  = sp_v * $signed({1'b0, vol_speech}) * 20'sd41;
wire signed [20:0] mix   = {{5{sfx[15]}}, sfx} + {sp_s[19], sp_s};
always_ff @(posedge clk)
    audio <= (mix > 21'sd32767) ? 16'sd32767 : (mix < -21'sd32768) ? -16'sd32768 : mix[15:0];

endmodule
