// Pure Neo Geo MVS / AES System Core for Game Bub Rev4 (No CD, No DDRAM)
// 68000 (FX68K) + Z80 (T80) + LSPC2-A2 + YM2610 (JT10) + Special Cart Mappers
module mvs_system (
    input  wire        CLK_48M,
    input  wire        RUN_EN,          // 1 = run core, 0 = hold in reset
    input  wire        SYSTEM_MVS,
    input  logic [7:0]  DIPSW,      // 1 = MVS (Arcade), 0 = AES (Console)
    input  wire [31:0] CART_CFG,

    // Cartridge geometry from neo_loader
    input  wire [25:0] P2_MASK,
    input  wire [25:0] CROM_BASE,
    input  wire [25:0] CROM_MASK,
    input  wire [25:0] V1_BASE,
    input  wire [25:0] V1_MASK,
    input  wire [25:0] V2_BASE,
    input  wire [25:0] V2_MASK,
    input  wire [18:0] M1_MASK,

    // 000-LO BRAM download port
    input  wire        LO_DL_WE,
    input  wire [15:0] LO_DL_ADDR,
    input  wire  [7:0] LO_DL_DATA,

    // Onboard 512 KiB SRAM Z80 M1 ROM port (zero-wait)
    output wire [18:0] M1_ADDR,
    input  wire  [7:0] M1_DATA,

    // Interface to mvs_sdram_mux (96 MHz)
    output wire        nRESET_OUT,
    output wire        nSYSTEM_G,
    output wire [20:1] M68K_ADDR_OUT,
    output wire        nAS_OUT,
    output wire        nROMOE_OUT,
    output wire        nPORTOE_OUT,
    output wire        nSROMOE_OUT,
    output wire [25:0] P2ROM_ADDR_OUT,
    input  wire [15:0] PROM_DATA,
    input  wire        PROM_DATA_READY,

    output wire        PCK1_OUT,
    output wire        PCK2_OUT,
    output wire [15:0] S_LATCH_OUT,
    output wire  [1:0] FIX_BANK_OUT,
    input  wire [15:0] SROM_DATA,
    output wire [25:0] CROM_ADDR_OUT,
    input  wire [63:0] CR_DOUBLE,

    output reg         ADPCMA_REQ,
    input  wire        ADPCMA_ACK,
    output reg  [25:0] ADPCMA_ADDR,
    input  wire  [7:0] ADPCMA_DATA,

    output reg         ADPCMB_REQ,
    input  wire        ADPCMB_ACK,
    output reg  [25:0] ADPCMB_ADDR,
    input  wire  [7:0] ADPCMB_DATA,

    output reg         RFSH_OUT,

    // Controls (active-low)
    input  wire  [9:0] P1_IN_N,
    input  wire  [9:0] P2_IN_N,
    input  wire        COIN1_N,
    input  wire        COIN2_N,

    // Video & Audio outputs (48 MHz domain)
    output reg         CE_PIX,
    output wire        HBLANK,
    output wire        VBLANK,
    output wire  [4:0] R5,
    output wire  [4:0] G5,
    output wire  [4:0] B5,
    output wire signed [15:0] SND_LEFT,
    output wire signed [15:0] SND_RIGHT
);
    // -------------------------------------------------------------------------
    // Cartridge Config Bits (compatible with MiSTer NeoGeo cfg word)
    // -------------------------------------------------------------------------
    wire       ms5p_bank  = CART_CFG[17];
    wire       xram       = CART_CFG[18];
    wire       adpcma_ext = CART_CFG[19];
    wire [2:0] cart_pchip = CART_CFG[22:20];
    wire       use_pcm    = CART_CFG[23];
    wire [1:0] cart_chip  = CART_CFG[25:24]; // 0=none, 1=PRO-CT0, 2=Link MCU
    wire [1:0] cmc_chip   = CART_CFG[27:26]; // 0=none, 1/2=CMC type
    wire       rom_wait   = CART_CFG[28];
    wire [1:0] p_wait     = CART_CFG[30:29];

    // -------------------------------------------------------------------------
    // 24 MHz Clock Enables & Power-on WorkRAM Trash Init
    // -------------------------------------------------------------------------
    reg CLK_EN_24M_N = 1'b0;
    reg CLK_EN_24M_P = 1'b0;
    always @(posedge CLK_48M) begin
        CLK_EN_24M_N <= ~CLK_EN_24M_N;
        CLK_EN_24M_P <=  CLK_EN_24M_N;
    end

    reg [14:0] TRASH_ADDR  = 15'd0;
    reg        rst_n_core  = 1'b0;
    reg        nRESET_CORE = 1'b0;
    always @(posedge CLK_48M) begin
        nRESET_CORE <= rst_n_core;
        rst_n_core  <= &TRASH_ADDR;
        if (CLK_EN_24M_N && ~&TRASH_ADDR)
            TRASH_ADDR <= TRASH_ADDR + 15'd1;
        if (!RUN_EN) begin
            TRASH_ADDR  <= 15'd0;
            rst_n_core  <= 1'b0;
            nRESET_CORE <= 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // Internal Buses & Signals
    // -------------------------------------------------------------------------
    wire        nRESET, nRESETP;
    wire        CLK_68KCLK, CLK_68KCLKB, CLK_EN_12M, CLK_EN_12M_N;
    wire        CLK_EN_6MB, CLK_EN_1HB, CLK_EN_4M_P, CLK_EN_4M_N;
    wire        CLK_EN_68K_P, CLK_EN_68K_N;

    wire [15:0] M68K_DATA;
    wire [23:1] M68K_ADDR;
    wire        A22Z, A23Z;
    wire        M68K_RW, nAS, nLDS, nUDS, nDTACK;
    wire [15:0] M68K_DATA_BYTE_MASK, FX68K_DATAIN, FX68K_DATAOUT;
    wire        IPL0, IPL1, FC0, FC1, FC2;
    reg   [3:0] P_BANK;

    wire        nSROMOEL, nSROMOEU, nSROMOE;
    wire        nROMOEL, nROMOEU, nROMOE;
    wire        nPORTOEL, nPORTOEU, nPORTWEL, nPORTWEU, nPORTADRS, nPORTOE;
    wire        nSRAMOEL, nSRAMOEU, nSRAMWEL, nSRAMWEU;
    wire        nWRL, nWRU, nWWL, nWWU;
    wire        nLSPOE, nLSPWE;
    wire        nPAL, nPAL_WE;
    wire        nBITW0, nBITW1, nBITWD0, nDIPRD0, nDIPRD1;
    wire        nSDROE, nSDPOE;
    wire        SHADOW, nVEC, nCARDWEN, CARDWENB, nREGEN, nSYSTEM, nSRAMWEN, PALBNK;

    wire  [7:0] WRAML_OUT, WRAMU_OUT;
    wire [15:0] SRAM_OUT;
    wire [23:0] CDA;
    wire  [2:0] BNK;
    wire  [7:0] CDD;
    wire        nCRDO, nCRDW, nCRDC, CARD_WE;

    wire  [7:0] SDD_IN, SDD_OUT, SDD_RD_C1, YM2610_DOUT, Z80_RAM_DATA;
    wire [15:0] SDA;
    wire        nSDRD, nSDWR, nMREQ, nIORQ, nBUSAK;
    wire        Z80_nINT, Z80_nNMI, nSDW, nSDZ80R, nSDZ80W, nSDZ80CLR;
    wire        nSDROM, nSDMRD, nSDMWR, SDRD0, SDRD1, nZRAMCS;
    wire        n2610CS, n2610RD, n2610WR;
    wire [18:11] MA;

    wire [23:0] PBUS;
    wire  [7:0] LO_ROM_DATA;
    wire        nPBUS_OUT_EN;
    wire [19:0] C_LATCH;
    reg   [3:0] C_LATCH_EXT;
    wire [15:0] S_LATCH;
    wire  [1:0] FIX_BANK;
    wire  [7:0] FIXD;
    wire [10:0] FIXMAP_ADDR;

    wire        CA4, S2H1, S1H1, LOAD, H, EVEN1, EVEN2;
    wire        PCK1, PCK2, PCK1_EN_N, PCK2_EN_N, PCK1_EN_P, PCK2_EN_P;
    wire        CHG, LD1, LD2, SS1, SS2, HSync, CHBL, nBNKB, VCS;
    wire  [3:0] WE, CK, GAD, GBD;
    wire        DOTA, DOTB;
    wire [14:0] SLOW_VRAM_ADDR;
    wire [15:0] SLOW_VRAM_DATA_IN, SLOW_VRAM_DATA_OUT;
    wire [10:0] FAST_VRAM_ADDR;
    wire [15:0] FAST_VRAM_DATA_IN, FAST_VRAM_DATA_OUT;
    wire        BOE, BWE, CWE;
    wire [11:0] PAL_RAM_ADDR;
    wire [15:0] PAL_RAM_DATA;

    wire        RTC_DOUT, RTC_DIN, RTC_CLK, RTC_STROBE, RTC_TP;
    wire  [2:0] P1_OUT, P2_OUT;

    // -------------------------------------------------------------------------
    // SDRAM Mux Output Assignments
    // -------------------------------------------------------------------------
    assign nROMOE  = nROMOEL  & nROMOEU;
    assign nPORTOE = nPORTOEL & nPORTOEU;

    assign nRESET_OUT    = nRESET;
    assign nSYSTEM_G     = SYSTEM_MVS ? nSYSTEM : 1'b1;
    assign M68K_ADDR_OUT = M68K_ADDR[20:1];
    assign nAS_OUT       = nAS | (FC1 == FC0);
    assign nROMOE_OUT    = nROMOE;
    assign nPORTOE_OUT   = nPORTOE;
    assign nSROMOE_OUT   = nSROMOE;
    assign PCK1_OUT      = PCK1;
    assign PCK2_OUT      = PCK2;
    assign S_LATCH_OUT   = S_LATCH;
    assign FIX_BANK_OUT  = FIX_BANK;

    wire [23:0] P2ROM_ADDR_PVC, P2ROM_ADDR_SMA;
    wire [23:0] P2ROM_ADDR = cart_pchip ? (P2ROM_ADDR_PVC | P2ROM_ADDR_SMA) : {P_BANK, M68K_ADDR[19:1], 1'b0};
    assign P2ROM_ADDR_OUT  = {2'b00, P2ROM_ADDR} & P2_MASK;
    assign CROM_ADDR_OUT   = CROM_BASE + ({C_LATCH_EXT[2:0], C_LATCH, 3'b000} & CROM_MASK);

    // -------------------------------------------------------------------------
    // NEO-D0: Clock Gen, Z80 Control & Reset Pulse
    // -------------------------------------------------------------------------
    neo_d0 D0 (
        .CLK(CLK_48M),
        .CLK_EN_24M_P(CLK_EN_24M_P),
        .CLK_EN_24M_N(CLK_EN_24M_N),
        .nRESET(nRESET),
        .nRESETP(nRESETP),
        .CLK_68KCLK(CLK_68KCLK),
        .CLK_68KCLKB(CLK_68KCLKB),
        .CLK_EN_12M(CLK_EN_12M),
        .CLK_EN_12M_N(CLK_EN_12M_N),
        .CLK_EN_6MB(CLK_EN_6MB),
        .CLK_EN_1HB(CLK_EN_1HB),
        .CLK_EN_68K_P(CLK_EN_68K_P),
        .CLK_EN_68K_N(CLK_EN_68K_N),
        .M68K_ADDR_A4(M68K_ADDR[4]),
        .M68K_DATA(M68K_DATA[5:0]),
        .nBITWD0(nBITWD0),
        .SDA_H(SDA[15:11]),
        .SDA_L(SDA[4:2]),
        .nSDRD(nSDRD), .nSDWR(nSDWR), .nMREQ(nMREQ), .nIORQ(nIORQ),
        .nZ80NMI(Z80_nNMI),
        .nSDW(nSDW), .nSDZ80R(nSDZ80R), .nSDZ80W(nSDZ80W), .nSDZ80CLR(nSDZ80CLR),
        .nSDROM(nSDROM), .nSDMRD(nSDMRD), .nSDMWR(nSDMWR), .nZRAMCS(nZRAMCS),
        .SDRD0(SDRD0), .SDRD1(SDRD1),
        .n2610CS(n2610CS), .n2610RD(n2610RD), .n2610WR(n2610WR),
        .P1_OUT(P1_OUT), .P2_OUT(P2_OUT),
        .BNK(BNK)
    );

    // -------------------------------------------------------------------------
    // Motorola 68000 (FX68K)
    // -------------------------------------------------------------------------
    wire nDTACK_ADJ = ~&{nSROMOE, nROMOE, nPORTOE} ? (~PROM_DATA_READY | nDTACK) : nDTACK;

    cpu_68k M68KCPU (
        .CLK(CLK_48M),
        .CLK_EN_68K_P(CLK_EN_68K_P),
        .CLK_EN_68K_N(CLK_EN_68K_N),
        .nRESET(nRESET),
        .M68K_ADDR(M68K_ADDR),
        .FX68K_DATAIN(FX68K_DATAIN),
        .FX68K_DATAOUT(FX68K_DATAOUT),
        .nLDS(nLDS), .nUDS(nUDS), .nAS(nAS), .M68K_RW(M68K_RW),
        .nDTACK(nDTACK_ADJ),
        .IPL2(1'b1), .IPL1(IPL1), .IPL0(IPL0),
        .FC2(FC2), .FC1(FC1), .FC0(FC0),
        .nBG(), .nBR(1'b1), .nBGACK(1'b1),
        .SYSTEM_CDx(1'b0)
    );

    assign M68K_DATA_BYTE_MASK = (~|{nLDS, nUDS}) ? M68K_DATA :
                                 (~nLDS)          ? {8'h00, M68K_DATA[7:0]} :
                                 (~nUDS)          ? {M68K_DATA[15:8], 8'h00} :
                                                    16'h0000;

    assign M68K_DATA    = M68K_RW ? 16'bzzzzzzzz_zzzzzzzz : FX68K_DATAOUT;
    assign FX68K_DATAIN = M68K_RW ? M68K_DATA_BYTE_MASK    : 16'h0000;
    assign FIXD         = S2H1 ? SROM_DATA[15:8] : SROM_DATA[7:0];

    assign M68K_DATA = (nROMOE & nSROMOE & |{nPORTOE, cart_chip, cart_pchip, xram}) ? 16'bzzzzzzzz_zzzzzzzz : PROM_DATA;

    // -------------------------------------------------------------------------
    // 68K Work RAM (64 KiB BRAM), MVS Backup RAM (64 KiB BRAM), Memcard (8 KiB)
    // -------------------------------------------------------------------------
    dpram #(15) WRAML (
        .clock_a(CLK_48M), .address_a(M68K_ADDR[15:1]), .data_a(M68K_DATA[7:0]),  .wren_a(~nWWL), .q_a(WRAML_OUT),
        .clock_b(CLK_48M), .address_b(TRASH_ADDR),      .data_b(TRASH_ADDR[7:0]), .wren_b(~nRESET_CORE), .q_b()
    );
    dpram #(15) WRAMU (
        .clock_a(CLK_48M), .address_a(M68K_ADDR[15:1]), .data_a(M68K_DATA[15:8]), .wren_a(~nWWU), .q_a(WRAMU_OUT),
        .clock_b(CLK_48M), .address_b(TRASH_ADDR),      .data_b(TRASH_ADDR[7:0]), .wren_b(~nRESET_CORE), .q_b()
    );
    assign M68K_DATA[7:0]  = nWRL ? 8'bzzzzzzzz : WRAML_OUT;
    assign M68K_DATA[15:8] = nWRU ? 8'bzzzzzzzz : WRAMU_OUT;

    wire nSRAMWEN_G = SYSTEM_MVS ? nSRAMWEN : 1'b1;
    wire nBWL = nSRAMWEL | nSRAMWEN_G;
    wire nBWU = nSRAMWEU | nSRAMWEN_G;

    backup BACKUP (
        .CLK(CLK_48M),
        .M68K_ADDR(M68K_ADDR[15:1]),
        .M68K_DATA(M68K_DATA),
        .nBWL(nBWL), .nBWU(nBWU),
        .SRAM_OUT(SRAM_OUT),
        .clk_sys(CLK_48M),
        .sram_addr(15'd0),
        .sram_wr(1'b0),
        .sd_buff_dout(16'd0),
        .sd_buff_din_sram()
    );
    assign M68K_DATA[7:0]  = (nSRAMOEL | ~SYSTEM_MVS) ? 8'bzzzzzzzz : SRAM_OUT[7:0];
    assign M68K_DATA[15:8] = (nSRAMOEU | ~SYSTEM_MVS) ? 8'bzzzzzzzz : SRAM_OUT[15:8];

    assign CARD_WE = (~nCARDWEN & CARDWENB) & ~nCRDW;
    memcard MEMCARD (
        .CLK(CLK_48M),
        .SYSTEM_CDx(1'b0),
        .CDA(CDA), .CDD(CDD),
        .CARD_WE(CARD_WE),
        .M68K_DATA(M68K_DATA[7:0]),
        .clk_sys(CLK_48M),
        .memcard_addr(12'd0),
        .memcard_wr(1'b0),
        .memcard_din(16'd0),
        .memcard_dout()
    );

    // -------------------------------------------------------------------------
    // Cartridge Special Mappers (P_BANK, PVC, SMA, XRAM, PRO-CT0, COM, CMC, ZMC)
    // -------------------------------------------------------------------------
    always @(posedge CLK_48M) begin
        reg nPORTWEL_d;
        nPORTWEL_d <= nPORTWEL;
        if (!nRESET) P_BANK <= 4'd0;
        else if (~nPORTWEL & nPORTWEL_d) begin
            if (~ms5p_bank) P_BANK <= M68K_DATA[3:0];
            else if (&M68K_ADDR[19:4] && M68K_ADDR[3:1] == 3'd2) P_BANK <= M68K_DATA[7:4] - 4'd1;
        end
    end

    neo_pvc u_pvc (
        .nRESET(nRESET), .CLK_48M(CLK_48M), .ENABLE(cart_pchip == 3'd2),
        .M68K_ADDR(M68K_ADDR), .M68K_DATA(M68K_DATA), .PROM_DATA(PROM_DATA),
        .nPORTOEL(nPORTOEL), .nPORTOEU(nPORTOEU), .nPORTWEL(nPORTWEL), .nPORTWEU(nPORTWEU),
        .P2_ADDR(P2ROM_ADDR_PVC)
    );

    neo_sma u_sma (
        .nRESET(nRESET), .CLK_48M(CLK_48M), .TYPE(cart_pchip),
        .M68K_ADDR(M68K_ADDR), .M68K_DATA(M68K_DATA), .PROM_DATA(PROM_DATA),
        .nPORTOEL(nPORTOEL), .nPORTOEU(nPORTOEU), .nPORTWEL(nPORTWEL), .nPORTWEU(nPORTWEU),
        .P2_ADDR(P2ROM_ADDR_SMA)
    );

    wire XRAM_CS = ~nPORTADRS && !M68K_ADDR[19:13] && xram;
    wire [15:0] XRAM_OUT;
    spram #(12) XRAML (.clock(CLK_48M), .address(M68K_ADDR[12:1]), .data(M68K_DATA[7:0]),  .wren(~nPORTWEL & XRAM_CS), .q(XRAM_OUT[7:0]));
    spram #(12) XRAMU (.clock(CLK_48M), .address(M68K_ADDR[12:1]), .data(M68K_DATA[15:8]), .wren(~nPORTWEU & XRAM_CS), .q(XRAM_OUT[15:8]));
    assign M68K_DATA[7:0]  = (XRAM_CS & ~nPORTOEL) ? XRAM_OUT[7:0]  : 8'bzzzzzzzz;
    assign M68K_DATA[15:8] = (XRAM_CS & ~nPORTOEU) ? XRAM_OUT[15:8] : 8'bzzzzzzzz;

    wire [3:0] GAD_SEC, GBD_SEC;
    reg nPORTWEL_D;
    always @(posedge CLK_48M) nPORTWEL_D <= nPORTWEL;
    zmc2_dot ZMC2DOT (
        .CLK(CLK_48M), .CLK_EN_12M_N(nPORTWEL_D & ~nPORTWEL),
        .EVEN(M68K_ADDR[2]), .LOAD(M68K_ADDR[1]), .H(M68K_ADDR[3]),
        .CR({
            M68K_ADDR[19], M68K_ADDR[15], M68K_ADDR[18], M68K_ADDR[14],
            M68K_ADDR[17], M68K_ADDR[13], M68K_ADDR[16], M68K_ADDR[12],
            M68K_ADDR[11], M68K_ADDR[7],  M68K_ADDR[10], M68K_ADDR[6],
            M68K_ADDR[9],  M68K_ADDR[5],  M68K_ADDR[8],  M68K_ADDR[4],
            M68K_DATA[15], M68K_DATA[11], M68K_DATA[14], M68K_DATA[10],
            M68K_DATA[13], M68K_DATA[9],  M68K_DATA[12], M68K_DATA[8],
            M68K_DATA[7],  M68K_DATA[3],  M68K_DATA[6],  M68K_DATA[2],
            M68K_DATA[5],  M68K_DATA[1],  M68K_DATA[4],  M68K_DATA[0]
        }),
        .GAD(GAD_SEC), .GBD(GBD_SEC)
    );
    assign M68K_DATA[7:0] = ((cart_chip == 2'd1) & ~nPORTOEL)
                          ? {GBD_SEC[1], GBD_SEC[0], GBD_SEC[3], GBD_SEC[2], GAD_SEC[1], GAD_SEC[0], GAD_SEC[3], GAD_SEC[2]}
                          : 8'bzzzzzzzz;

    wire [15:0] COM_DOUT;
    com COM (
        .nRESET(nRESET), .CLK_48M(CLK_48M),
        .nPORTOEL(nPORTOEL), .nPORTOEU(nPORTOEU), .nPORTWEL(nPORTWEL),
        .M68K_DIN(COM_DOUT)
    );
    assign M68K_DATA = (cart_chip == 2'd2) ? COM_DOUT : 16'bzzzzzzzz_zzzzzzzz;

    neo_273 NEO273 (
        .CLK(CLK_48M), .PBUS(PBUS[19:0]),
        .PCK1B_EN(PCK1_EN_N), .PCK2B_EN(PCK2_EN_N),
        .C_LATCH(C_LATCH), .S_LATCH(S_LATCH)
    );
    always @(posedge CLK_48M) if (PCK1_EN_N) C_LATCH_EXT <= PBUS[23:20];

    neo_cmc u_cmc (
        .CLK(CLK_48M), .PCK2B_EN(PCK2_EN_N), .PBUS(PBUS[14:0]),
        .TYPE(cmc_chip), .ADDR(FIXMAP_ADDR), .BANK(FIX_BANK)
    );

    zmc ZMC (
        .CLK(CLK_48M), .nRESET(nRESET), .nSDRD0(SDRD0),
        .SDA_L(SDA[1:0]), .SDA_U(SDA[15:8]), .MA(MA)
    );

    // -------------------------------------------------------------------------
    // System Custom Chips (Syslatch, E0, F0, RTC, G0, C1)
    // -------------------------------------------------------------------------
    syslatch SL (
        .nRESET(nRESET), .CLK(CLK_48M), .CLK_EN_68K_P(CLK_EN_68K_P),
        .M68K_ADDR(M68K_ADDR[4:1]), .nBITW1(nBITW1),
        .SHADOW(SHADOW), .nVEC(nVEC), .nCARDWEN(nCARDWEN), .CARDWENB(CARDWENB),
        .nREGEN(nREGEN), .nSYSTEM(nSYSTEM), .nSRAMWEN(nSRAMWEN), .PALBNK(PALBNK)
    );

    neo_e0 E0 (
        .M68K_ADDR(M68K_ADDR[23:1]), .BNK(BNK),
        .nSROMOEU(nSROMOEU), .nSROMOEL(nSROMOEL), .nSROMOE(nSROMOE),
        .nVEC(nVEC), .A23Z(A23Z), .A22Z(A22Z), .CDA(CDA)
    );

    neo_f0 F0 (
        .CLK(CLK_48M), .nRESET(nRESET),
        .nDIPRD0(nDIPRD0), .nDIPRD1(nDIPRD1),
        .nBITW0(nBITW0), .nBITWD0(nBITWD0),
        .DIPSW(DIPSW),
        .COIN1(COIN1_N), .COIN2(COIN2_N),
        .M68K_ADDR(M68K_ADDR[7:4]), .M68K_DATA(M68K_DATA[7:0]),
        .SYSTEMB(~nSYSTEM_G),
        .RTC_DOUT(RTC_DOUT), .RTC_TP(RTC_TP), .RTC_DIN(RTC_DIN), .RTC_CLK(RTC_CLK), .RTC_STROBE(RTC_STROBE),
        .SYSTEM_TYPE(SYSTEM_MVS)
    );

    uPD4990 RTC (
        .rtc(65'd0), .nRESET(nRESET), .CLK(CLK_48M), .CLK_EN_12M(CLK_EN_12M),
        .DATA_CLK(RTC_CLK), .STROBE(RTC_STROBE), .DATA_IN(RTC_DIN), .DATA_OUT(RTC_DOUT),
        .CS(1'b1), .OE(1'b1), .TP(RTC_TP)
    );

    neo_g0 G0 (
        .M68K_DATA(M68K_DATA), .G0(nCRDC), .G1(nPAL),
        .DIR(M68K_RW), .WE(nPAL_WE),
        .CDD({8'hFF, CDD}), .PC(PAL_RAM_DATA)
    );

    neo_c1 C1 (
        .CLK(CLK_48M),
        .M68K_ADDR(M68K_ADDR[21:17]), .M68K_DATA(M68K_DATA[15:8]),
        .A22Z(A22Z), .A23Z(A23Z),
        .nLDS(nLDS), .nUDS(nUDS), .RW(M68K_RW), .nAS(nAS),
        .nROMOEL(nROMOEL), .nROMOEU(nROMOEU),
        .nPORTOEL(nPORTOEL), .nPORTOEU(nPORTOEU), .nPORTWEL(nPORTWEL), .nPORTWEU(nPORTWEU),
        .nPORT_ZONE(nPORTADRS),
        .nWRL(nWRL), .nWRU(nWRU), .nWWL(nWWL), .nWWU(nWWU),
        .nSROMOEL(nSROMOEL), .nSROMOEU(nSROMOEU),
        .nSRAMOEL(nSRAMOEL), .nSRAMOEU(nSRAMOEU), .nSRAMWEL(nSRAMWEL), .nSRAMWEU(nSRAMWEU),
        .nLSPOE(nLSPOE), .nLSPWE(nLSPWE),
        .nCRDO(nCRDO), .nCRDW(nCRDW), .nCRDC(nCRDC),
        .nSDW(nSDW),
        .P1_IN(P1_IN_N), .P2_IN(P2_IN_N),
        .nCD1(1'b0), .nCD2(1'b0), .nWP(1'b0),
        .nROMWAIT(~rom_wait), .nPWAIT0(~p_wait[0]), .nPWAIT1(~p_wait[1]), .PDTACK(1'b1),
        .SDD_WR(SDD_OUT), .SDD_RD(SDD_RD_C1),
        .nSDZ80R(nSDZ80R), .nSDZ80W(nSDZ80W), .nSDZ80CLR(nSDZ80CLR),
        .CLK_EN_68K_P(CLK_EN_68K_P), .nDTACK(nDTACK),
        .nBITW0(nBITW0), .nBITW1(nBITW1),
        .nDIPRD0(nDIPRD0), .nDIPRD1(nDIPRD1),
        .nPAL_ZONE(nPAL),
        .SYSTEM_TYPE({1'b0, SYSTEM_MVS})
    );

    // -------------------------------------------------------------------------
    // Z80 Audio CPU (Zero-Wait M1 ROM on Board 512 KiB SRAM) + YM2610 (JT10)
    // -------------------------------------------------------------------------
    assign M1_ADDR = {MA & M1_MASK[18:11], SDA[10:0]};

    spram #(11) Z80RAM (
        .clock(CLK_48M), .address(SDA[10:0]), .data(SDD_OUT),
        .wren(~(nZRAMCS | nSDMWR)), .q(Z80_RAM_DATA)
    );

    assign SDD_IN = (~nSDZ80R)            ? SDD_RD_C1    :
                    (~nSDMRD & ~nSDROM)   ? M1_DATA      :
                    (~nSDMRD & ~nZRAMCS)  ? Z80_RAM_DATA :
                    (~n2610CS & ~n2610RD) ? YM2610_DOUT  :
                                            8'h00;

    cpu_z80 Z80CPU (
        .CLK(CLK_48M),
        .CLK4P_EN(CLK_EN_4M_P),
        .CLK4N_EN(CLK_EN_4M_N),
        .nRESET(nRESET),
        .SDA(SDA), .SDD_IN(SDD_IN), .SDD_OUT(SDD_OUT),
        .nIORQ(nIORQ), .nMREQ(nMREQ), .nRD(nSDRD), .nWR(nSDWR),
        .nBUSRQ(1'b1), .nBUSAK(nBUSAK),
        .nINT(Z80_nINT), .nNMI(Z80_nNMI), .nWAIT(1'b1)
    );

    // ADPCM-A / ADPCM-B Read Requests (48 MHz -> 96 MHz SDRAM Mux)
    wire [19:0] ADPCMA_RAW_ADDR;
    wire  [4:0] ADPCMA_BANK;
    wire [23:0] ADPCMB_RAW_ADDR;

    reg  [1:0] adpcma_oe_sr, adpcmb_oe_sr;
    reg  [1:0] adpcma_ack_s, adpcmb_ack_s;
    reg  [6:0] adpcma_cnt;
    reg  [9:0] adpcmb_cnt;

    wire [25:0] adpcmb_mask_eff = use_pcm ? V1_MASK : V2_MASK;
    wire [25:0] adpcmb_base_eff = use_pcm ? V1_BASE : V2_BASE;

    wire adpcma_ready = ~((ADPCMA_REQ ^ adpcma_ack_s[1]) & (adpcma_cnt == 7'd0));
    wire adpcmb_ready = ~((ADPCMB_REQ ^ adpcmb_ack_s[1]) & (adpcmb_cnt == 10'd0));

    always @(posedge CLK_48M) begin
        adpcma_ack_s <= {adpcma_ack_s[0], ADPCMA_ACK};
        adpcmb_ack_s <= {adpcmb_ack_s[0], ADPCMB_ACK};
        if (!nRESET) begin
            adpcma_oe_sr <= 2'b11;
            adpcmb_oe_sr <= 2'b11;
            ADPCMA_REQ   <= 1'b0;
            ADPCMB_REQ   <= 1'b0;
            adpcma_cnt   <= 7'd0;
            adpcmb_cnt   <= 10'd0;
        end else begin
            adpcma_oe_sr <= {adpcma_oe_sr[0], nSDROE};
            adpcmb_oe_sr <= {adpcmb_oe_sr[0], nSDPOE};
            if (adpcma_cnt != 7'd0)  adpcma_cnt <= adpcma_cnt - 7'd1;
            if (adpcmb_cnt != 10'd0) adpcmb_cnt <= adpcmb_cnt - 10'd1;

            if (adpcma_oe_sr == 2'b10) begin
                ADPCMA_REQ  <= ~ADPCMA_REQ;
                ADPCMA_ADDR <= V1_BASE + ({1'b0, ADPCMA_BANK, ADPCMA_RAW_ADDR} & V1_MASK);
                adpcma_cnt  <= 7'd64; // 64 cycles @ 48 MHz (~1.33us budget)
            end
            if (adpcmb_oe_sr == 2'b10) begin
                ADPCMB_REQ  <= ~ADPCMB_REQ;
                ADPCMB_ADDR <= adpcmb_base_eff + ({2'b00, ADPCMB_RAW_ADDR} & adpcmb_mask_eff);
                adpcmb_cnt  <= 10'd790; // 790 cycles @ 48 MHz (~16.4us budget)
            end
        end
    end

    reg       adpcm_en;
    reg [7:0] adpcma_d, adpcmb_d;
    always @(posedge CLK_48M) begin
        adpcm_en <= adpcma_ready & adpcmb_ready;
        adpcma_d <= (V1_MASK == 26'd0)        ? 8'h80 : ADPCMA_DATA;
        adpcmb_d <= (adpcmb_mask_eff == 26'd0) ? 8'h80 : ADPCMB_DATA;
    end

    jt10 YM2610 (
        .rst(~nRESET),
        .clk(CLK_48M),
        .cen((CLK_EN_4M_P | CLK_EN_4M_N) & adpcm_en),
        .addr(SDA[1:0]),
        .din(SDD_OUT), .dout(YM2610_DOUT),
        .cs_n(n2610CS), .wr_n(n2610WR),
        .irq_n(Z80_nINT),
        .adpcma_addr(ADPCMA_RAW_ADDR), .adpcma_bank(ADPCMA_BANK), .adpcma_roe_n(nSDROE), .adpcma_data(adpcma_d),
        .adpcmb_addr(ADPCMB_RAW_ADDR), .adpcmb_roe_n(nSDPOE), .adpcmb_data(adpcmb_d),
        .snd_left(SND_LEFT), .snd_right(SND_RIGHT),
        .snd_enable(4'hF), .ch_enable(6'h3F)
    );

    // -------------------------------------------------------------------------
    // Video Pipeline: ZMC2, LO-ROM, Fast/Slow VRAM, LSPC2-A2, NEO-B1, Palette
    // -------------------------------------------------------------------------
    zmc2_dot ZMC2 (
        .CLK(CLK_48M), .CLK_EN_12M_N(CLK_EN_12M_N),
        .EVEN(EVEN1), .LOAD(LOAD), .H(H),
        .CR(CA4 ? CR_DOUBLE[63:32] : CR_DOUBLE[31:0]),
        .GAD(GAD), .GBD(GBD), .DOTA(DOTA), .DOTB(DOTB)
    );

    dpram #(16) LO (
        .clock_a(CLK_48M), .address_a(LO_DL_ADDR), .data_a(LO_DL_DATA), .wren_a(LO_DL_WE), .q_a(),
        .clock_b(CLK_48M), .address_b(PBUS[15:0]), .data_b(8'd0),      .wren_b(1'b0),     .q_b(LO_ROM_DATA)
    );
    assign PBUS[23:16] = nPBUS_OUT_EN ? LO_ROM_DATA : 8'bzzzzzzzz;

    spram #(11, 16) UFV (.clock(CLK_48M), .address(FAST_VRAM_ADDR), .data(FAST_VRAM_DATA_OUT), .wren(~CWE), .q(FAST_VRAM_DATA_IN));
    spram #(15, 16) USV (.clock(CLK_48M), .address(SLOW_VRAM_ADDR), .data(SLOW_VRAM_DATA_OUT), .wren(~BWE), .q(SLOW_VRAM_DATA_IN));

    lspc2_a2_sync LSPC (
        .CLK(CLK_48M),
        .CLK_EN_24M_P(CLK_EN_24M_P), .CLK_EN_24M_N(CLK_EN_24M_N),
        .RESET(nRESET), .nRESETP(nRESETP),
        .LSPC_8M(), .LSPC_4M(),
        .LSPC_EN_4M_P(CLK_EN_4M_P), .LSPC_EN_4M_N(CLK_EN_4M_N),
        .M68K_ADDR(M68K_ADDR[3:1]), .M68K_DATA(M68K_DATA),
        .IPL0(IPL0), .IPL1(IPL1),
        .CD_VBLANK_IRQ_EN(1'b1), .CD_TIMER_IRQ_EN(1'b1),
        .LSPOE(nLSPOE), .LSPWE(nLSPWE),
        .PBUS_OUT(PBUS[15:0]), .PBUS_IO(PBUS[23:16]), .nPBUS_OUT_EN(nPBUS_OUT_EN),
        .DOTA(DOTA), .DOTB(DOTB),
        .CA4(CA4), .S2H1(S2H1), .S1H1(S1H1),
        .LOAD(LOAD), .H(H), .EVEN1(EVEN1), .EVEN2(EVEN2),
        .PCK1(PCK1), .PCK2(PCK2),
        .PCK1_EN_N(PCK1_EN_N), .PCK2_EN_N(PCK2_EN_N),
        .PCK1_EN_P(PCK1_EN_P), .PCK2_EN_P(PCK2_EN_P),
        .CHG(CHG), .LD1(LD1), .LD2(LD2),
        .WE(WE), .CK(CK), .SS1(SS1), .SS2(SS2),
        .HSYNC(HSync), .CHBL(CHBL), .BNKB(nBNKB), .VCS(VCS),
        .SVRAM_ADDR(SLOW_VRAM_ADDR), .SVRAM_DATA_IN(SLOW_VRAM_DATA_IN), .SVRAM_DATA_OUT(SLOW_VRAM_DATA_OUT),
        .BOE(BOE), .BWE(BWE),
        .FVRAM_ADDR(FAST_VRAM_ADDR), .FVRAM_DATA_IN(FAST_VRAM_DATA_IN), .FVRAM_DATA_OUT(FAST_VRAM_DATA_OUT),
        .CWE(CWE),
        .VMODE(1'b0),
        .FIXMAP_ADDR(FIXMAP_ADDR)
    );

    neo_b1 B1 (
        .CLK(CLK_48M), .CLK_EN_6MB(CLK_EN_6MB), .CLK_EN_1HB(CLK_EN_1HB),
        .S1H1(S1H1),
        .A23I(A23Z), .A22I(A22Z),
        .M68K_ADDR_U(M68K_ADDR[21:17]), .M68K_ADDR_L(M68K_ADDR[12:1]),
        .nLDS(nLDS), .RW(M68K_RW), .nAS(nAS),
        .PBUS(PBUS), .FIXD(FIXD),
        .PCK1_EN(PCK1_EN_P), .PCK2_EN(PCK2_EN_P),
        .CHBL(CHBL), .BNKB(nBNKB),
        .GAD(GAD), .GBD(GBD),
        .WE(WE), .CK(CK),
        .TMS0(CHG), .LD1(LD1), .LD2(LD2), .SS1(SS1), .SS2(SS2),
        .PA(PAL_RAM_ADDR),
        .EN_FIX(1'b1), .DOGE(1'b1),
        .nRST(nRESET_CORE), .nRESET(nRESET)
    );

    spram #(13, 16) PALRAM (
        .clock(CLK_48M), .address({PALBNK, PAL_RAM_ADDR}),
        .data(M68K_DATA), .wren(~nPAL_WE), .q(PAL_RAM_DATA)
    );

    // -------------------------------------------------------------------------
    // Palette DAC Decode (RGB555 + Dark Bit + Shadow) & SDRAM Refresh Window
    // -------------------------------------------------------------------------
    reg [15:0] PAL_RAM_REG = 16'h8000;
    reg  [2:0] HBlank_sr   = 3'b111;
    reg        old_hs      = 1'b0;
    reg        old_vbl     = 1'b0;
    reg  [7:0] vblcnt      = 8'd0;
    reg  [7:0] rfsh_cnt    = 8'd20;

    always @(posedge CLK_48M) begin
        CE_PIX <= 1'b0;
        if (CLK_EN_6MB) begin
            CE_PIX      <= 1'b1;
            PAL_RAM_REG <= nRESET ? PAL_RAM_DATA : 16'h8000;
        end
        if (CE_PIX) begin
            HBlank_sr <= {HBlank_sr[1:0], CHBL};
            old_hs    <= HSync;
            if (~old_hs & HSync) begin
                old_vbl <= nBNKB;
                if (~nBNKB) vblcnt <= vblcnt + 8'd1;
                if (old_vbl & ~nBNKB) vblcnt <= 8'd0;
                if (~old_vbl & nBNKB) rfsh_cnt <= vblcnt - 8'd2;
            end
            RFSH_OUT <= (vblcnt < rfsh_cnt);
        end
    end

    wire [6:0] R6 = {1'b0, PAL_RAM_REG[11:8], PAL_RAM_REG[14], PAL_RAM_REG[11]} - {6'd0, PAL_RAM_REG[15]};
    wire [6:0] G6 = {1'b0, PAL_RAM_REG[7:4],  PAL_RAM_REG[13], PAL_RAM_REG[7] } - {6'd0, PAL_RAM_REG[15]};
    wire [6:0] B6 = {1'b0, PAL_RAM_REG[3:0],  PAL_RAM_REG[12], PAL_RAM_REG[3] } - {6'd0, PAL_RAM_REG[15]};

    wire [7:0] R8 = R6[6] ? 8'd0 : {R6[5:0], R6[4:3]};
    wire [7:0] G8 = G6[6] ? 8'd0 : {G6[5:0], G6[4:3]};
    wire [7:0] B8 = B6[6] ? 8'd0 : {B6[5:0], B6[4:3]};

    wire [7:0] R8_s = ~SHADOW ? R8 : {1'b0, R8[7:1]};
    wire [7:0] G8_s = ~SHADOW ? G8 : {1'b0, G8[7:1]};
    wire [7:0] B8_s = ~SHADOW ? B8 : {1'b0, B8[7:1]};

    assign R5     = R8_s[7:3];
    assign G5     = G8_s[7:3];
    assign B5     = B8_s[7:3];
    assign HBLANK = HBlank_sr[0];
    assign VBLANK = ~nBNKB;
endmodule
