`timescale 1ns / 1ps

module mvs_gamebub_top (
  input  logic               clock,
  input  logic               reset,
  input  logic               clocks_clockIn50M,
  output logic               clocks_clockOutSystem,
  output logic               clocks_clockOutDisplay,
  output logic               clocks_clockOutSpi,
  output logic               clocks_locked,
  output logic        [4:0]  video_data_r,
  output logic        [4:0]  video_data_g,
  output logic        [4:0]  video_data_b,
  output logic               video_dataEnable,
  output logic               video_vblank,
  output logic               video_hblank,
  input  logic               host_mem_enable,
  input  logic               host_mem_write,
  output logic               host_mem_done,
  input  logic        [31:0] host_mem_address,
  output logic        [31:0] host_mem_dataRead,
  input  logic        [31:0] host_mem_dataWrite,
  input  logic               host_commandHost_request,
  output logic               host_commandHost_busy,
  output logic               host_commandHost_done,
  output logic               host_commandHost_error,
  output logic               host_commandCore_request,
  input  logic               host_commandCore_busy,
  input  logic               host_commandCore_done,
  input  logic               host_commandCore_error,
  output logic signed [15:0] audio_left,
  output logic signed [15:0] audio_right,
  input  logic               input_buttons_a,
  input  logic               input_buttons_b,
  input  logic               input_buttons_x,
  input  logic               input_buttons_y,
  input  logic               input_buttons_up,
  input  logic               input_buttons_down,
  input  logic               input_buttons_left,
  input  logic               input_buttons_right,
  input  logic               input_buttons_l,
  input  logic               input_buttons_r,
  input  logic               input_buttons_start,
  input  logic               input_buttons_select,
  output logic               sdram_clock,
  output logic        [1:0]  sdram_cke,
  output logic        [1:0]  sdram_cs,
  output logic               sdram_ras,
  output logic               sdram_cas,
  output logic               sdram_we,
  output logic        [1:0]  sdram_dqm,
  output logic        [1:0]  sdram_bank,
  output logic        [12:0] sdram_address,
  input  logic        [15:0] sdram_dataIn,
  output logic        [15:0] sdram_dataOut,
  output logic               sdram_dataDir,
  output logic               sram_ceN,
  output logic               sram_weN,
  output logic               sram_oeN,
  output logic        [1:0]  sram_writeMaskN,
  output logic        [17:0] sram_address,
  input  logic        [15:0] sram_dataIn,
  output logic        [15:0] sram_dataOut,
  output logic               sram_dataDir
);

  // =========================================================================
  // 1. MMCM Clock Tree (50 MHz -> VCO 960 MHz -> 96 / 48 / 33.1 / 192 MHz)
  // =========================================================================
  wire clk_fb, clk_96_raw, clk_48_raw, clk_33_raw, clk_192_raw, clk_sdram_raw;
  wire pll_locked;

  MMCME2_BASE #(
    .BANDWIDTH("OPTIMIZED"),
    .CLKFBOUT_MULT_F(57.625),
    .CLKIN1_PERIOD(20.0),
    .CLKOUT0_DIVIDE_F(10.0),
    .CLKOUT1_DIVIDE(20),
    .CLKOUT2_DIVIDE(29),
    .CLKOUT3_DIVIDE(5),
    .CLKOUT5_DIVIDE(10),
    .CLKOUT5_PHASE(-90.0),
    .DIVCLK_DIVIDE(3)
  ) u_mmcm (
    .CLKOUT0(clk_96_raw),
    .CLKOUT1(clk_48_raw),
    .CLKOUT2(clk_33_raw),
    .CLKOUT3(clk_192_raw),
    .CLKOUT4(),
    .CLKOUT5(clk_sdram_raw),
    .CLKFBOUT(clk_fb),
    .LOCKED(pll_locked),
    .CLKIN1(clocks_clockIn50M),
    .PWRDWN(1'b0),
    .RST(1'b0),
    .CLKFBIN(clk_fb)
  );

  wire clk96, clk48;
  BUFG bufg_96    (.I(clk_96_raw),    .O(clk96));
  BUFG bufg_48    (.I(clk_48_raw),    .O(clk48));
  BUFG bufg_dpi   (.I(clk_33_raw),    .O(clocks_clockOutDisplay));
  BUFG bufg_spi   (.I(clk_192_raw),   .O(clocks_clockOutSpi));
  BUFG bufg_sdram (.I(clk_sdram_raw), .O(sdram_clock));

  assign clocks_clockOutSystem = clk48;
  assign clocks_locked         = pll_locked;

  reg [3:0] rst96_sr = 4'hF;
  reg [3:0] rst48_sr = 4'hF;
  always @(posedge clk96) rst96_sr <= {rst96_sr[2:0], reset | ~pll_locked};
  always @(posedge clk48) rst48_sr <= {rst48_sr[2:0], reset | ~pll_locked};
  wire rst96 = rst96_sr[3];
  wire rst48 = rst48_sr[3];

  // =========================================================================
  // 2. Game Bub HostV0 Command & Memory Bridge (48 MHz)
  // =========================================================================
  reg        core_running   = 1'b0;
  reg        dl_active_r    = 1'b0;
  reg  [2:0] host_status_r  = 3'd2; // 2=StatusSetup, 3=CoreHalt, 4=CoreRun
  reg [31:0] cmd_mem [0:15];
  reg [31:0] user_reg_0     = 32'd1; // bit0=1: MVS mode default
  reg [31:0] user_reg_2000  = 32'd0;
  reg  [7:0] soft_rst_cnt   = 8'd0;

  reg        mem_done_r     = 1'b0;
  reg [31:0] mem_rdata_r    = 32'd0;
  reg        loader_wr_start= 1'b0;
  reg        loader_busy    = 1'b0;
  wire       loader_wr_done;

  reg  [1:0] cmd_state      = 2'd0;
  reg        cmd_busy_r     = 1'b0;
  reg        cmd_done_r     = 1'b0;
  reg        cmd_err_r      = 1'b0;
  integer    ci;

  always @(posedge clk48) begin
    if (rst48) begin
      core_running    <= 1'b0;
      dl_active_r     <= 1'b0;
      host_status_r   <= 3'd2;
      user_reg_0      <= 32'd1;
      user_reg_2000   <= 32'd0;
      soft_rst_cnt    <= 8'd0;
      mem_done_r      <= 1'b0;
      loader_wr_start <= 1'b0;
      loader_busy     <= 1'b0;
      cmd_state       <= 2'd0;
      cmd_busy_r      <= 1'b0;
      cmd_done_r      <= 1'b0;
      cmd_err_r       <= 1'b0;
      for (ci = 0; ci < 16; ci = ci + 1) cmd_mem[ci] <= 32'd0;
    end else begin
      mem_done_r      <= 1'b0;
      loader_wr_start <= 1'b0;
      if (soft_rst_cnt != 8'd0) soft_rst_cnt <= soft_rst_cnt - 8'd1;

      if (loader_busy) begin
        if (loader_wr_done) begin
          loader_busy <= 1'b0;
          mem_done_r  <= 1'b1;
        end
      end else if (host_mem_enable && !mem_done_r) begin
        if (host_mem_write) begin
          if ((host_mem_address[31:28] == 4'h1) || (host_mem_address[31:28] == 4'h2)) begin
            // 0x1000_0000 (.neo) / 0x2000_0000 (BIOS) / 0x2100_0000 (SFIX) / 0x2200_0000 (000-LO)
            dl_active_r     <= 1'b1;
            loader_wr_start <= 1'b1;
            loader_busy     <= 1'b1;
          end else if (host_mem_address[31:12] == 20'hF0000) begin
            mem_done_r <= 1'b1;
            cmd_mem[host_mem_address[5:2]] <= host_mem_dataWrite;
          end else begin
            mem_done_r <= 1'b1;
            if (host_mem_address[15:0] == 16'h0000) begin
              user_reg_0 <= host_mem_dataWrite;
            end else if (host_mem_address[15:0] == 16'h2000) begin
              user_reg_2000 <= host_mem_dataWrite;
              if (host_mem_dataWrite[0]) soft_rst_cnt <= 8'hFF;
            end
          end
        end else begin
          mem_done_r <= 1'b1;
          if (host_mem_address[31:12] == 20'hF0000) begin
            mem_rdata_r <= cmd_mem[host_mem_address[5:2]];
          end else if (host_mem_address[15:0] == 16'h0000) begin
            mem_rdata_r <= user_reg_0;
          end else if (host_mem_address[15:0] == 16'h2000) begin
            mem_rdata_r <= user_reg_2000;
          end else begin
            mem_rdata_r <= {29'd0, host_status_r};
          end
        end
      end

      case (cmd_state)
        2'd0: begin
          cmd_done_r <= 1'b0;
          cmd_err_r  <= 1'b0;
          if (host_commandHost_request) begin
            cmd_busy_r <= 1'b1;
            cmd_state  <= 2'd1;
          end
        end
        2'd1: begin
          case (cmd_mem[0][15:0])
            16'h0000: cmd_mem[0] <= {29'd0, host_status_r};
            16'h0100: begin // CoreRun
              dl_active_r   <= 1'b0;
              core_running  <= 1'b1;
              host_status_r <= 3'd4;
            end
            16'h0101: begin // CoreHalt
              core_running  <= 1'b0;
              host_status_r <= 3'd3;
            end
            16'h0102: begin // SetupComplete
              dl_active_r   <= 1'b0;
              core_running  <= 1'b0;
              host_status_r <= 3'd3;
            end
            16'h0300: dl_active_r <= 1'b1; // FileWriteStart
            16'h0301: dl_active_r <= 1'b0; // FileWriteEnd
            16'h0302: cmd_mem[0]  <= 32'd0;
            default: ;
          endcase
          cmd_busy_r <= 1'b0;
          cmd_done_r <= 1'b1;
          cmd_state  <= 2'd2;
        end
        2'd2: begin
          if (!host_commandHost_request) begin
            cmd_done_r <= 1'b0;
            cmd_state  <= 2'd0;
          end
        end
        default: cmd_state <= 2'd0;
      endcase
    end
  end

  assign host_mem_done            = mem_done_r;
  assign host_mem_dataRead        = mem_rdata_r;
  assign host_commandHost_busy    = cmd_busy_r;
  assign host_commandHost_done    = cmd_done_r;
  assign host_commandHost_error   = cmd_err_r;
  assign host_commandCore_request = 1'b0;

  // =========================================================================
  // 3. Multi-Slot & .neo Streaming Loader
  // =========================================================================
  wire        sdram_dl_wr, sdram_dl_ready;
  wire [25:1] sdram_dl_addr;
  wire [15:0] sdram_dl_data;
  wire  [1:0] sdram_dl_bs;

  wire        sram_dl_we;
  wire [17:0] sram_dl_addr;
  wire [15:0] sram_dl_data;
  wire  [1:0] sram_dl_bs;

  wire        lo_dl_we;
  wire [15:0] lo_dl_addr;
  wire  [7:0] lo_dl_data;

  wire [25:0] p1_mask, p2_mask, crom_base, crom_mask, v1_base, v1_mask, v2_base, v2_mask;
  wire [18:0] m1_mask;
  wire [31:0] cart_cfg;
  wire        rom_loaded;

  neo_loader u_loader (
    .clk48          (clk48),
    .rst48          (rst48),
    .clk96          (clk96),
    .rst96          (rst96),
    .host_wr_start  (loader_wr_start),
    .host_wr_addr   (host_mem_address),
    .host_wr_data   (host_mem_dataWrite),
    .host_wr_done   (loader_wr_done),
    .dl_active      (dl_active_r),
    .sdram_dl_wr    (sdram_dl_wr),
    .sdram_dl_addr  (sdram_dl_addr),
    .sdram_dl_data  (sdram_dl_data),
    .sdram_dl_bs    (sdram_dl_bs),
    .sdram_dl_ready (sdram_dl_ready),
    .sram_dl_we     (sram_dl_we),
    .sram_dl_addr   (sram_dl_addr),
    .sram_dl_data   (sram_dl_data),
    .sram_dl_bs     (sram_dl_bs),
    .lo_dl_we       (lo_dl_we),
    .lo_dl_addr     (lo_dl_addr),
    .lo_dl_data     (lo_dl_data),
    .p1_mask        (p1_mask),
    .p2_mask        (p2_mask),
    .crom_base      (crom_base),
    .crom_mask      (crom_mask),
    .v1_base        (v1_base),
    .v1_mask        (v1_mask),
    .v2_base        (v2_base),
    .v2_mask        (v2_mask),
    .m1_mask        (m1_mask),
    .cart_cfg       (cart_cfg),
    .rom_loaded     (rom_loaded)
  );

  // =========================================================================
  // 4. Dual-Chip 64 MiB SDRAM Controller & MVS Arbiter (96 MHz)
  // =========================================================================
  wire        sdram_wr, sdram_rd, sdram_rfsh, sdram_ready;
  wire [25:1] sdram_addr;
  wire [15:0] sdram_din, sdram_dout;
  wire  [1:0] sdram_bs;

  mvs_sdram64 #(.CAS_LATENCY(3'd2)) u_sdram64 (
    .init          (rst96),
    .clk           (clk96),
    .sdram_cke     (sdram_cke),
    .sdram_cs      (sdram_cs),
    .sdram_ras     (sdram_ras),
    .sdram_cas     (sdram_cas),
    .sdram_we      (sdram_we),
    .sdram_dqm     (sdram_dqm),
    .sdram_bank    (sdram_bank),
    .sdram_address (sdram_address),
    .sdram_dataIn  (sdram_dataIn),
    .sdram_dataOut (sdram_dataOut),
    .sdram_dataDir (sdram_dataDir),
    .addr          (sdram_addr),
    .din           (sdram_din),
    .dout          (sdram_dout),
    .bs            (sdram_bs),
    .wr            (sdram_wr),
    .rd            (sdram_rd),
    .refresh       (sdram_rfsh),
    .ready         (sdram_ready)
  );

  // Cross-clock resets & download enable
  reg [1:0] dl_sync_96     = 2'b0;
  reg [1:0] nreset_sync_96 = 2'b0;
  wire      mvs_nreset_out;
  always @(posedge clk96) begin
    dl_sync_96     <= {dl_sync_96[0], dl_active_r};
    nreset_sync_96 <= {nreset_sync_96[0], mvs_nreset_out & ~dl_active_r};
  end

  // MVS <-> SDRAM Mux signals
  wire        mvs_nsystem_g;
  wire [20:1] mvs_m68k_addr;
  wire        mvs_nas, mvs_nromoe, mvs_nportoe, mvs_nsromoe;
  wire [25:0] mvs_p2rom_addr;
  wire [15:0] mvs_prom_data;
  wire        mvs_prom_ready;
  wire        mvs_pck1, mvs_pck2;
  wire [15:0] mvs_s_latch;
  wire  [1:0] mvs_fix_bank;
  wire [15:0] mvs_srom_data;
  wire [25:0] mvs_crom_addr;
  wire [63:0] mvs_cr_double;
  wire        mvs_adpcma_req, mvs_adpcma_ack;
  wire [25:0] mvs_adpcma_addr;
  wire  [7:0] mvs_adpcma_data;
  wire        mvs_adpcmb_req, mvs_adpcmb_ack;
  wire [25:0] mvs_adpcmb_addr;
  wire  [7:0] mvs_adpcmb_data;
  wire        mvs_rfsh;

  mvs_sdram_mux u_sdram_mux (
    .CLK             (clk96),
    .nRESET          (nreset_sync_96[1]),
    .nSYSTEM_G       (mvs_nsystem_g),
    .M68K_ADDR       (mvs_m68k_addr),
    .nAS             (mvs_nas),
    .nROMOE          (mvs_nromoe),
    .nPORTOE         (mvs_nportoe),
    .nSROMOE         (mvs_nsromoe),
    .P1ROM_MASK      (p1_mask),
    .P2ROM_ADDR      (mvs_p2rom_addr),
    .PROM_DATA       (mvs_prom_data),
    .PROM_DATA_READY (mvs_prom_ready),
    .PCK2            (mvs_pck2),
    .S_LATCH         (mvs_s_latch),
    .FIX_BANK        (mvs_fix_bank),
    .SROM_DATA       (mvs_srom_data),
    .PCK1            (mvs_pck1),
    .CROM_ADDR       (mvs_crom_addr),
    .CR_DOUBLE       (mvs_cr_double),
    .ADPCMA_REQ      (mvs_adpcma_req),
    .ADPCMA_ACK      (mvs_adpcma_ack),
    .ADPCMA_ADDR     (mvs_adpcma_addr),
    .ADPCMA_DATA     (mvs_adpcma_data),
    .ADPCMB_REQ      (mvs_adpcmb_req),
    .ADPCMB_ACK      (mvs_adpcmb_ack),
    .ADPCMB_ADDR     (mvs_adpcmb_addr),
    .ADPCMB_DATA     (mvs_adpcmb_data),
    .REFRESH_EN      (mvs_rfsh),
    .DL_EN           (dl_sync_96[1]),
    .DL_ADDR         (sdram_dl_addr),
    .DL_DATA         (sdram_dl_data),
    .DL_BS           (sdram_dl_bs),
    .DL_WR           (sdram_dl_wr),
    .DL_READY        (sdram_dl_ready),
    .SDRAM_WR        (sdram_wr),
    .SDRAM_RD        (sdram_rd),
    .SDRAM_ADDR      (sdram_addr),
    .SDRAM_DOUT      (sdram_dout),
    .SDRAM_DIN       (sdram_din),
    .SDRAM_READY     (sdram_ready),
    .SDRAM_BS        (sdram_bs),
    .SDRAM_RFSH      (sdram_rfsh)
  );

  // =========================================================================
  // 5. Onboard 512 KiB Async SRAM Mux (Loader Write <-> Z80 M1 Read)
  // =========================================================================
  wire [18:0] m1_byte_addr;
  wire  [7:0] m1_rom_data = m1_byte_addr[0] ? sram_dataIn[15:8] : sram_dataIn[7:0];

  assign sram_ceN        = 1'b0;
  assign sram_weN        = dl_active_r ? ~sram_dl_we : 1'b1;
  assign sram_oeN        = dl_active_r ? 1'b1        : 1'b0;
  assign sram_writeMaskN = dl_active_r ? ~sram_dl_bs : 2'b00;
  assign sram_address    = dl_active_r ? sram_dl_addr : m1_byte_addr[18:1];
  assign sram_dataOut    = sram_dl_data;
  assign sram_dataDir    = dl_active_r;

  // =========================================================================
  // 6. Pure Neo Geo MVS Core (48 MHz)
  // =========================================================================
  // Input mapping: Y=A, B=B, X=C, A=D, L=A+B, R=C+D, Select=Coin1/Select
  wire btn_a = input_buttons_y | input_buttons_l;
  wire btn_b = input_buttons_b | input_buttons_l;
  wire btn_c = input_buttons_x | input_buttons_r;
  wire btn_d = input_buttons_a | input_buttons_r;

  // P1_IN active-low: {Select, Start, D, C, B, A, Right, Left, Down, Up}
  wire [9:0] p1_in_n = ~{
    input_buttons_select,
    input_buttons_start,
    btn_d, btn_c, btn_b, btn_a,
    input_buttons_right,
    input_buttons_left,
    input_buttons_down,
    input_buttons_up
  };
  wire coin1_n = ~input_buttons_select;

  wire        mvs_run_enable = ~rst48 & core_running & ~dl_active_r & rom_loaded & (soft_rst_cnt == 8'd0);
  wire        mvs_ce_pix, mvs_hblank, mvs_vblank;
  wire  [4:0] mvs_r5, mvs_g5, mvs_b5;
  wire signed [15:0] mvs_snd_l, mvs_snd_r;

  mvs_system u_mvs (
    .CLK_48M         (clk48),
    .RUN_EN          (mvs_run_enable),
    .SYSTEM_MVS      (user_reg_0[0]),
    .DIPSW           ({1'b1, ~user_reg_0[11], 5'b11111, ~user_reg_0[10]}),
    .CART_CFG        (cart_cfg),
    .P2_MASK         (p2_mask),
    .CROM_BASE       (crom_base),
    .CROM_MASK       (crom_mask),
    .V1_BASE         (v1_base),
    .V1_MASK         (v1_mask),
    .V2_BASE         (v2_base),
    .V2_MASK         (v2_mask),
    .M1_MASK         (m1_mask),
    .LO_DL_WE        (lo_dl_we),
    .LO_DL_ADDR      (lo_dl_addr),
    .LO_DL_DATA      (lo_dl_data),
    .M1_ADDR         (m1_byte_addr),
    .M1_DATA         (m1_rom_data),
    .nRESET_OUT      (mvs_nreset_out),
    .nSYSTEM_G       (mvs_nsystem_g),
    .M68K_ADDR_OUT   (mvs_m68k_addr),
    .nAS_OUT         (mvs_nas),
    .nROMOE_OUT      (mvs_nromoe),
    .nPORTOE_OUT     (mvs_nportoe),
    .nSROMOE_OUT     (mvs_nsromoe),
    .P2ROM_ADDR_OUT  (mvs_p2rom_addr),
    .PROM_DATA       (mvs_prom_data),
    .PROM_DATA_READY (mvs_prom_ready),
    .PCK1_OUT        (mvs_pck1),
    .PCK2_OUT        (mvs_pck2),
    .S_LATCH_OUT     (mvs_s_latch),
    .FIX_BANK_OUT    (mvs_fix_bank),
    .SROM_DATA       (mvs_srom_data),
    .CROM_ADDR_OUT   (mvs_crom_addr),
    .CR_DOUBLE       (mvs_cr_double),
    .ADPCMA_REQ      (mvs_adpcma_req),
    .ADPCMA_ACK      (mvs_adpcma_ack),
    .ADPCMA_ADDR     (mvs_adpcma_addr),
    .ADPCMA_DATA     (mvs_adpcma_data),
    .ADPCMB_REQ      (mvs_adpcmb_req),
    .ADPCMB_ACK      (mvs_adpcmb_ack),
    .ADPCMB_ADDR     (mvs_adpcmb_addr),
    .ADPCMB_DATA     (mvs_adpcmb_data),
    .RFSH_OUT        (mvs_rfsh),
    .P1_IN_N         (p1_in_n),
    .P2_IN_N         (10'h3FF),
    .COIN1_N         (coin1_n),
    .COIN2_N         (1'b1),
    .CE_PIX          (mvs_ce_pix),
    .HBLANK          (mvs_hblank),
    .VBLANK          (mvs_vblank),
    .R5              (mvs_r5),
    .G5              (mvs_g5),
    .B5              (mvs_b5),
    .SND_LEFT        (mvs_snd_l),
    .SND_RIGHT       (mvs_snd_r)
  );

  // =========================================================================
  // 7. VideoV0 (320x224 RGB555, Clamped) & AudioV0 Output (48 MHz)
  // =========================================================================
  reg [8:0] vid_x = 9'd0;
  reg [8:0] vid_y = 9'd0;
  reg       hb_prev = 1'b1;
  reg       vb_prev = 1'b1;

  always @(posedge clk48) begin
    if (!mvs_run_enable) begin
      vid_x   <= 9'd0;
      vid_y   <= 9'd0;
      hb_prev <= 1'b1;
      vb_prev <= 1'b1;
    end else if (mvs_ce_pix) begin
      hb_prev <= mvs_hblank;
      vb_prev <= mvs_vblank;
      if (mvs_vblank) begin
        vid_y <= 9'd0;
      end else if (!hb_prev && mvs_hblank) begin
        vid_y <= vid_y + 9'd1;
      end
      if (mvs_hblank) begin
        vid_x <= 9'd0;
      end else begin
        vid_x <= vid_x + 9'd1;
      end
    end
  end

  wire active_320x224 = mvs_ce_pix && !mvs_hblank && !mvs_vblank && (vid_x < 9'd320) && (vid_y < 9'd224);

  assign video_data_r     = mvs_r5;
  assign video_data_g     = mvs_g5;
  assign video_data_b     = mvs_b5;
  assign video_dataEnable = active_320x224;
  assign video_hblank     = mvs_hblank;
  assign video_vblank     = mvs_vblank;

  assign audio_left       = mvs_run_enable ? mvs_snd_l : 16'sd0;
  assign audio_right      = mvs_run_enable ? mvs_snd_r : 16'sd0;

endmodule
