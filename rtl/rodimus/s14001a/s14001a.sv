// SSi / TSI S14001A ("CRC", Custom ROM Controller) speech synthesizer.
// Copyright (C) 2026 Rodimus
// Own design, written from the behaviour of MAME's s14001a_device (src/devices/sound/s14001a.cpp, BSD-3-Clause,
// copyright-holders Ed Bernard, Jonathan Gevaryahu, hap; thanks-to Kevin Horton), which models the chip's two-phase
// state machine register by register.
//
// The chip plays 2-bit delta-modulated speech from an external 4K x 8 ROM: a word number (C0-C5) selects a word
// table entry, each entry points to a list of syllables, each syllable is a control byte plus delta data played in
// quarter pitch periods (voiced data is mirrored on alternate quarters, every second half period is silent).
// Output = 4-bit DAC code 0..15 (7 = rest level).
//
// Timing contract:
//   ce      one strobe per half cycle of the chip clock (= one call of MAME's Clock(), whose stream runs at the
//           device clock). The internal phase toggles on every ce: phase 1 runs the state machine, phase 2 copies
//           its results to the output registers. MAME's device clock on Berzerk = 2.5 MHz / (9..16) / 8.
//   word    C0-C5 level, read during the WORDWAIT state (the board keeps its latch).
//   start   START pin level. A rising edge forces the state machine to WORDWAIT at once (MAME start_w); while start
//           stays high the chip keeps re-reading the word. A ce in the same clk as the edge is processed first,
//           with the previous start level (MAME updates its stream before taking the write).
//   rom_a   ROM address pins (they change on phase 2). rom_q must hold the byte at rom_a by the next ce
//           (any synchronous ROM works: ce is never in back-to-back clocks on a real board clock).
//   busy    BUSY pin, active high here (the chip's /BUSY is active low, -10 V when idle).
//   dout    the DAC code (changes on phase 2), also the chip's DIGITAL OUT 0-3.
//   romen   ROM /EN: high during phase 1 (MAME romen_r).

module s14001a
(
    input  logic        clk,
    input  logic        rst,
    input  logic        ce,
    input  logic  [5:0] word,
    input  logic        start,
    output logic [11:0] rom_a,
    input  logic  [7:0] rom_q,
    output logic        busy,
    output logic  [3:0] dout,
    output logic        romen
);

localparam logic [2:0] S_IDLE = 3'd0, S_WORDWAIT = 3'd1, S_CWARMSB = 3'd2, S_CWARLSB = 3'd3, S_DARMSB = 3'd4,
                       S_CTRLBITS = 3'd5, S_PLAY = 3'd6, S_DELAY = 3'd7;

logic        phase1;
logic  [2:0] state1, state2;
logic  [8:0] dar_hi1, dar_hi2;          // DAR bits 13-05 (9-bit counter, +1 = ROM address + 8)
logic  [4:0] dar_lo1, dar_lo2;          // DAR bits 04-00 (2 LSBs pick the delta inside the byte)
logic [15:0] cwar1, cwar2;              // control word address (12 bits on the chip; MAME's u16 never masks it)
logic        stop1, stop2, voiced1, voiced2, silence1, silence2;
logic  [6:0] len1, len2;                // [1:0] pitch period quarter, [3:2] repeat, [6:4] length
logic  [1:0] xrep1, xrep2;
logic  [1:0] dold1, dold2;              // previous delta
logic  [3:0] out1, out2;
logic [15:0] radr1, radr2;              // ROM address (MAME u16; the pins carry bits 11-0)
logic        cy_dar, cy_ppq, cy_rep, cy_len;
logic        start_q;
logic        busy1;

assign rom_a = radr2[11:0];
assign busy  = busy1;
assign dout  = out2;
assign romen = phase1;

// phase 2 copies MAME keeps but never reads (state, DAR high, repeat, length high bits, PPQ carry: logging only)
wire unused = &{1'b0, state2, dar_hi2, len2[6:2], xrep2, radr2[15:12], cy_ppq};

// ---------------------------------------------------------------- PLAY datapath (from the phase 2 registers)
wire [1:0] ppq     = len2[1:0];
wire       mirror  = ppq[0];
wire       pp_start = (dar_lo2 == 5'd0);
wire [1:0] dadr    = (voiced2 && mirror) ? (dar_lo2[1:0] ^ 2'b11) : dar_lo2[1:0];
wire [1:0] delta   = rom_q[{~dadr, 1'b1} -: 2];          // big endian: delta address 0 = bits 7-6
wire [1:0] dold_in = (ppq == 2'd0 && pp_start) ? 2'd2 : dold2;

function automatic [1:0] inc_tab(input [1:0] row, input [1:0] col);
    case ({row, col})
        4'b00_00, 4'b00_01: inc_tab = 2'd3;
        4'b00_10, 4'b00_11: inc_tab = 2'd1;
        4'b01_00, 4'b01_01: inc_tab = 2'd1;
        4'b01_10, 4'b01_11: inc_tab = 2'd0;
        4'b10_00, 4'b10_01: inc_tab = 2'd0;
        4'b10_10, 4'b10_11: inc_tab = 2'd1;
        4'b11_00, 4'b11_01: inc_tab = 2'd1;
        default:            inc_tab = 2'd3;              // 11_10, 11_11
    endcase
endfunction

wire       mir_path = voiced2 && mirror;
wire [1:0] inc_raw  = mir_path ? inc_tab(dold_in, delta) : inc_tab(delta, dold_in);
wire       add      = mir_path ? (dold_in < 2'd2) : (delta >= 2'd2);
wire [1:0] incr     = (voiced2 && pp_start && mirror) ? 2'd0 : inc_raw;

wire [3:0] lout     = (ppq == 2'd0 && pp_start) ? 4'd7 : out2;
wire [3:0] lout_x   = add ? lout : ~lout;
wire [4:0] sum      = {1'b0, lout_x} + {3'd0, incr};
wire [3:0] sum_c    = sum[4] ? 4'd15 : sum[3:0];
wire [3:0] play_out = (silence2 || (voiced2 && ppq[1])) ? 4'd7 : (add ? sum_c : ~sum_c);

// ---------------------------------------------------------------- state machine
always_ff @(posedge clk) begin : sm
    logic [4:0]  dl;
    logic [6:0]  ln;
    logic [8:0]  dh;
    logic [2:0]  ra;
    logic [2:0]  nx;

    if (rst) begin
        phase1  <= 1'b0;
        state1  <= S_IDLE;   state2  <= S_IDLE;
        dar_hi1 <= '0;       dar_hi2 <= '0;
        dar_lo1 <= '0;       dar_lo2 <= '0;
        cwar1   <= '0;       cwar2   <= '0;
        stop1   <= 1'b0;     stop2   <= 1'b0;
        voiced1 <= 1'b0;     voiced2 <= 1'b0;
        silence1 <= 1'b0;    silence2 <= 1'b0;
        len1    <= '0;       len2    <= '0;
        xrep1   <= '0;       xrep2   <= '0;
        dold1   <= '0;       dold2   <= '0;
        out1    <= 4'd7;     out2    <= 4'd7;
        radr1   <= '0;       radr2   <= '0;
        cy_dar  <= 1'b0;     cy_ppq  <= 1'b0;   cy_rep <= 1'b0;   cy_len <= 1'b0;
        busy1   <= 1'b0;
        start_q <= 1'b0;
    end
    else begin
        if (ce) begin
            if (phase1) begin
                // phase 1 -> phase 2: outputs and copies, carries from the copied values
                phase1   <= 1'b0;
                state2   <= state1;
                dar_hi2  <= dar_hi1;
                dar_lo2  <= dar_lo1;
                cwar2    <= cwar1;
                stop2    <= stop1;
                voiced2  <= voiced1;
                silence2 <= silence1;
                len2     <= len1;
                xrep2    <= xrep1;
                dold2    <= dold1;
                out2     <= out1;
                radr2    <= radr1;
                cy_dar   <= (dar_lo1 == 5'h1F);
                cy_ppq   <= (dar_lo1 == 5'h1F) && (len1[1:0] == 2'b11);
                cy_rep   <= (dar_lo1 == 5'h1F) && (len1[3:0] == 4'hF);
                cy_len   <= (dar_lo1 == 5'h1F) && (len1 == 7'h7F);
            end
            else begin
                phase1 <= 1'b1;
                case (state1)
                    S_IDLE: begin
                        out1  <= 4'd7;
                        if (start_q) state1 <= S_WORDWAIT;
                        busy1 <= 1'b0;
                    end

                    S_WORDWAIT: begin
                        dh = {5'd0, word[5:2]};
                        dl = {word[1:0], 3'b000};
                        dar_hi1 <= dh;
                        dar_lo1 <= dl;
                        radr1   <= {4'd0, dh, dl[4:2]};
                        out1    <= 4'd7;
                        state1  <= start_q ? S_WORDWAIT : S_CWARMSB;
                        busy1   <= 1'b1;
                    end

                    S_CWARMSB: begin
                        cwar1   <= {4'd0, rom_q, 4'd0};
                        dl       = dar_lo1 + 5'd4;
                        dar_lo1 <= dl;
                        radr1   <= {4'd0, dar_hi1, dl[4:2]};
                        out1    <= 4'd7;
                        state1  <= start_q ? S_WORDWAIT : S_CWARLSB;
                    end

                    S_CWARLSB: begin
                        cwar1   <= cwar2 | {12'd0, rom_q[7:4]};
                        radr1   <= cwar2 | {12'd0, rom_q[7:4]};
                        out1    <= 4'd7;
                        state1  <= start_q ? S_WORDWAIT : S_DARMSB;
                    end

                    S_DARMSB: begin
                        dar_hi1 <= {rom_q, 1'b0};
                        dar_lo1 <= 5'd0;
                        cwar1   <= cwar1 + 16'd1;
                        radr1   <= cwar1 + 16'd1;
                        out1    <= 4'd7;
                        state1  <= start_q ? S_WORDWAIT : S_CTRLBITS;
                    end

                    S_CTRLBITS: begin
                        stop1    <= rom_q[7];
                        voiced1  <= rom_q[6];
                        silence1 <= rom_q[5];
                        xrep1    <= rom_q[1:0];
                        len1     <= {rom_q[4:0], 2'b00};
                        dar_lo1  <= 5'd0;
                        cwar1    <= cwar1 + 16'd1;
                        radr1    <= {4'd0, dar_hi1, 3'b000};
                        out1     <= 4'd7;
                        state1   <= start_q ? S_WORDWAIT : S_PLAY;
                    end

                    S_PLAY: begin
                        dold1 <= delta;
                        out1  <= play_out;
                        dl = dar_lo1 + 5'd1;
                        ln = len1;
                        dh = dar_hi1;
                        if (cy_dar) begin
                            dl = 5'd0;
                            ln = ln + 7'd1;
                        end
                        if (voiced2 && cy_rep) begin
                            ln = {ln[6:4], xrep1, ln[1:0] & 2'b00};
                            dh = dh + 9'd1;
                        end
                        if (!voiced2 && cy_dar) dh = dh + 9'd1;
                        dar_lo1 <= dl;
                        len1    <= ln;
                        dar_hi1 <= dh;
                        ra = (voiced2 && ln[0]) ? (dl[4:2] ^ 3'b111) : dl[4:2];
                        if (start_q)                nx = S_WORDWAIT;
                        else if (stop2 && cy_len)   nx = S_DELAY;
                        else if (cy_len)            nx = S_DARMSB;
                        else                        nx = S_PLAY;
                        state1 <= nx;
                        radr1  <= (!start_q && !stop2 && cy_len) ? cwar1 : {4'd0, dh, ra};
                    end

                    default: begin                              // S_DELAY
                        out1   <= 4'd7;
                        state1 <= start_q ? S_WORDWAIT : S_IDLE;
                    end
                endcase
            end
        end

        // START pin (after this clock's ce step, as MAME takes the write after its stream update)
        start_q <= start;
        if (start && !start_q) state1 <= S_WORDWAIT;
    end
end

endmodule
