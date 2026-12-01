// Game Bub Rev4 Neo Geo MVS SDRAM Arbiter (64 MiB Dual-Chip, ADPCM-A/B Integrated)
module mvs_sdram_mux (
    input  wire        CLK,             // 96 MHz
    input  wire        nRESET,
    input  wire        nSYSTEM_G,

    // 68000 Program / BIOS reads
    input  wire [20:1] M68K_ADDR,
    input  wire        nAS,
    input  wire        nROMOE,
    input  wire        nPORTOE,
    input  wire        nSROMOE,
    input  wire [25:0] P1ROM_MASK,
    input  wire [25:0] P2ROM_ADDR,      // Already masked by P2ROM_MASK
    output reg  [15:0] PROM_DATA,
    output reg         PROM_DATA_READY,

    // Fix layer (SFIX / S1) reads
    input  wire        PCK2,
    input  wire [15:0] S_LATCH,
    input  wire  [1:0] FIX_BANK,
    output reg  [15:0] SROM_DATA,

    // Sprite layer (C-ROM) 4-word burst reads
    input  wire        PCK1,
    input  wire [25:0] CROM_ADDR,       // Full byte address = CROM_BASE + (raw & CROM_MASK)
    output reg  [63:0] CR_DOUBLE,

    // YM2610 ADPCM-A / ADPCM-B reads (replaces MiSTer ddram.sv)
    input  wire        ADPCMA_REQ,
    output reg         ADPCMA_ACK,
    input  wire [25:0] ADPCMA_ADDR,     // Full byte address = V1_BASE + (raw & V1_MASK)
    output reg   [7:0] ADPCMA_DATA,

    input  wire        ADPCMB_REQ,
    output reg         ADPCMB_ACK,
    input  wire [25:0] ADPCMB_ADDR,     // Full byte address = V2_BASE/V1_BASE + masked
    output reg   [7:0] ADPCMB_DATA,

    // Refresh trigger from video timing
    input  wire        REFRESH_EN,

    // ROM download write port (96 MHz domain)
    input  wire        DL_EN,
    input  wire [25:1] DL_ADDR,
    input  wire [15:0] DL_DATA,
    input  wire  [1:0] DL_BS,
    input  wire        DL_WR,
    output wire        DL_READY,

    // Dual-chip 64 MiB SDRAM controller interface
    output reg         SDRAM_WR,
    output reg         SDRAM_RD,
    output reg  [25:1] SDRAM_ADDR,
    input  wire [15:0] SDRAM_DOUT,
    output reg  [15:0] SDRAM_DIN,
    input  wire        SDRAM_READY,
    output reg   [1:0] SDRAM_BS,
    output reg         SDRAM_RFSH
);
    // Compact 64 MiB SDRAM layout
    localparam [25:0] P1ROM_OFFSET = 26'h0100000;
    localparam [25:0] P2ROM_OFFSET = 26'h0200000;

    wire SDRAM_M68K_SIG = ~&{nSROMOE, nROMOE, nPORTOE};

    reg SDRAM_M68K_SIG_SR;
    reg SDRAM_CROM_SIG_SR;
    reg SDRAM_SROM_SIG_SR;

    wire REQ_M68K_RD = (~SDRAM_M68K_SIG_SR & SDRAM_M68K_SIG);
    wire REQ_CROM_RD = ( SDRAM_CROM_SIG_SR & ~PCK1) & ~REFRESH_EN;
    wire REQ_SROM_RD = ( SDRAM_SROM_SIG_SR & ~PCK2) & ~REFRESH_EN;
    wire REQ_RFSH    = ( SDRAM_CROM_SIG_SR & ~PCK1) &  REFRESH_EN;

    reg M68K_RD_RUN, SFIX_RD_RUN, CROM_RD_RUN, ADPCMA_RD_RUN, ADPCMB_RD_RUN;
    reg M68K_RD_REQ, SROM_RD_REQ, CROM_RD_REQ, RFSH_REQ;
    reg adpcma_byte_sel, adpcmb_byte_sel;
    reg nAS_PREV, old_ready;
    reg [8:0] refresh_cnt;
    reg [1:0] cr_shift;

    // Synchronize toggle requests from 48 MHz domain
    reg [1:0] adpcma_req_s, adpcmb_req_s;
    wire adpcma_pending = (adpcma_req_s[1] ^ ADPCMA_ACK) & ~ADPCMA_RD_RUN;
    wire adpcmb_pending = (adpcmb_req_s[1] ^ ADPCMB_ACK) & ~ADPCMB_RD_RUN;

    assign DL_READY = SDRAM_READY & ~SDRAM_WR & ~SDRAM_RD;

    always @(posedge CLK) begin
        old_ready    <= SDRAM_READY;
        adpcma_req_s <= {adpcma_req_s[0], ADPCMA_REQ};
        adpcmb_req_s <= {adpcmb_req_s[0], ADPCMB_REQ};

        if (old_ready & ~SDRAM_READY) begin
            SDRAM_WR <= 1'b0;
            SDRAM_RD <= 1'b0;
        end

        // 4-word sequential burst capture for C-ROM (64-bit sprite sliver)
        if (~&cr_shift) begin
            CR_DOUBLE[(2'd3 - cr_shift)*16 +: 16] <= SDRAM_DOUT;
            cr_shift <= cr_shift - 2'd1;
        end

        nAS_PREV          <= nAS;
        SDRAM_M68K_SIG_SR <= SDRAM_M68K_SIG;
        SDRAM_CROM_SIG_SR <= PCK1;
        SDRAM_SROM_SIG_SR <= PCK2;
        refresh_cnt       <= refresh_cnt + 9'd1;

        if (!nRESET) begin
            CROM_RD_REQ     <= 1'b0;
            SROM_RD_REQ     <= 1'b0;
            M68K_RD_REQ     <= 1'b0;
            RFSH_REQ        <= 1'b0;
            CROM_RD_RUN     <= 1'b0;
            SFIX_RD_RUN     <= 1'b0;
            M68K_RD_RUN     <= 1'b0;
            ADPCMA_RD_RUN   <= 1'b0;
            ADPCMB_RD_RUN   <= 1'b0;
            PROM_DATA_READY <= 1'b0;
            ADPCMA_ACK      <= adpcma_req_s[1];
            ADPCMB_ACK      <= adpcmb_req_s[1];
            cr_shift        <= 2'b11;

            if (DL_EN) begin
                if (DL_WR && SDRAM_READY && !SDRAM_WR && !SDRAM_RD) begin
                    SDRAM_ADDR <= DL_ADDR;
                    SDRAM_DIN  <= DL_DATA;
                    SDRAM_BS   <= DL_BS;
                    SDRAM_WR   <= 1'b1;
                end else if (!refresh_cnt && SDRAM_READY && !SDRAM_WR && !SDRAM_RD) begin
                    SDRAM_RFSH <= ~SDRAM_RFSH;
                end
            end else begin
                SDRAM_WR <= 1'b0;
                SDRAM_RD <= 1'b0;
                if (!refresh_cnt) SDRAM_RFSH <= ~SDRAM_RFSH;
            end
        end else begin
            if (~nAS_PREV & nAS) PROM_DATA_READY <= 1'b0;

            if (REQ_M68K_RD) M68K_RD_REQ <= 1'b1;
            if (REQ_CROM_RD) CROM_RD_REQ <= 1'b1;
            if (REQ_SROM_RD) SROM_RD_REQ <= 1'b1;
            if (REQ_RFSH)    RFSH_REQ    <= 1'b1;

            if (SDRAM_READY & ~SDRAM_RD & ~SDRAM_WR) begin
                // Finish active transaction
                if (SFIX_RD_RUN) begin
                    SROM_DATA   <= SDRAM_DOUT;
                    SFIX_RD_RUN <= 1'b0;
                end
                if (M68K_RD_RUN) begin
                    PROM_DATA       <= SDRAM_DOUT;
                    PROM_DATA_READY <= 1'b1;
                    M68K_RD_RUN     <= 1'b0;
                end
                if (CROM_RD_RUN) begin
                    CR_DOUBLE[15:0]  <= SDRAM_DOUT;
                    CROM_RD_RUN      <= 1'b0;
                    cr_shift         <= 2'd2;
                end
                if (ADPCMA_RD_RUN) begin
                    ADPCMA_DATA   <= adpcma_byte_sel ? SDRAM_DOUT[15:8] : SDRAM_DOUT[7:0];
                    ADPCMA_ACK    <= adpcma_req_s[1];
                    ADPCMA_RD_RUN <= 1'b0;
                end
                if (ADPCMB_RD_RUN) begin
                    ADPCMB_DATA   <= adpcmb_byte_sel ? SDRAM_DOUT[15:8] : SDRAM_DOUT[7:0];
                    ADPCMB_ACK    <= adpcmb_req_s[1];
                    ADPCMB_RD_RUN <= 1'b0;
                end

                // Issue next transaction by strict priority: M68K > CROM > SROM > ADPCM-A > ADPCM-B > RFSH
                if (M68K_RD_REQ | REQ_M68K_RD) begin
                    M68K_RD_REQ <= 1'b0;
                    M68K_RD_RUN <= 1'b1;
                    SDRAM_RD    <= 1'b1;
                    casez ({~nROMOE, ~nPORTOE})
                        // P1 ROM $0100000 ~ $01FFFFF (masked for 512KB P1 games)
                        2'b1?: SDRAM_ADDR <= P1ROM_OFFSET[25:1] + {6'd0, (M68K_ADDR[19:1] & P1ROM_MASK[19:1])};
                        // P2 ROM $0200000 ~ ... (bankswitched)
                        2'b01: SDRAM_ADDR <= P2ROM_OFFSET[25:1] + P2ROM_ADDR[25:1];
                        // System BIOS $0000000 ~ $001FFFF (128 KiB)
                        default: SDRAM_ADDR <= {9'd0, M68K_ADDR[16:1]};
                    endcase
                end else if (CROM_RD_REQ | REQ_CROM_RD) begin
                    CROM_RD_REQ <= 1'b0;
                    CROM_RD_RUN <= 1'b1;
                    SDRAM_RD    <= 1'b1;
                    SDRAM_ADDR  <= CROM_ADDR[25:1];
                end else if (SROM_RD_REQ | REQ_SROM_RD) begin
                    SROM_RD_REQ <= 1'b0;
                    SFIX_RD_RUN <= 1'b1;
                    SDRAM_RD    <= 1'b1;
                    // S1 ROM: $0080000~$00FFFFF (nSYSTEM_G=1) | SFIX: $0020000~$003FFFF (nSYSTEM_G=0)
                    SDRAM_ADDR  <= nSYSTEM_G
                                 ? {5'b0_0001, FIX_BANK, S_LATCH[15:4], S_LATCH[2:0], ~S_LATCH[3]}
                                 : {7'b0_0000_01,         S_LATCH[15:4], S_LATCH[2:0], ~S_LATCH[3]};
                end else if (adpcma_pending) begin
                    ADPCMA_RD_RUN   <= 1'b1;
                    adpcma_byte_sel <= ADPCMA_ADDR[0];
                    SDRAM_RD        <= 1'b1;
                    SDRAM_ADDR      <= ADPCMA_ADDR[25:1];
                end else if (adpcmb_pending) begin
                    ADPCMB_RD_RUN   <= 1'b1;
                    adpcmb_byte_sel <= ADPCMB_ADDR[0];
                    SDRAM_RD        <= 1'b1;
                    SDRAM_ADDR      <= ADPCMB_ADDR[25:1];
                end else if (RFSH_REQ | REQ_RFSH) begin
                    RFSH_REQ   <= 1'b0;
                    SDRAM_RFSH <= ~SDRAM_RFSH;
                end
            end
        end
    end
endmodule
