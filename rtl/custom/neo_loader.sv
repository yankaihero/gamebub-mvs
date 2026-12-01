// Game Bub Rev4 Neo Geo MVS Multi-Slot & .neo Streaming Loader
// Maps:
//   0x1000_0000 -> .neo cartridge (4KB header + P + S + M1->SRAM + V1 + V2 + C)
//   0x2000_0000 -> System BIOS (128 KiB -> SDRAM 0x0000000)
//   0x2100_0000 -> System SFIX (128 KiB -> SDRAM 0x0020000, hardware tile-row swizzle)
//   0x2200_0000 -> 000-LO ROM  (64 KiB  -> internal BRAM)
module neo_loader (
    input  wire        clk48,
    input  wire        rst48,
    input  wire        clk96,
    input  wire        rst96,

    // HostV0 memory write request (48 MHz domain, 32-bit word writes)
    input  wire        host_wr_start,
    input  wire [31:0] host_wr_addr,
    input  wire [31:0] host_wr_data,
    output reg         host_wr_done,

    // Reset loader state when FileWriteStart arrives or reset
    input  wire        dl_active,

    // SDRAM write port (96 MHz domain -> mvs_sdram_mux)
    output reg         sdram_dl_wr,
    output reg  [25:1] sdram_dl_addr,
    output reg  [15:0] sdram_dl_data,
    output reg   [1:0] sdram_dl_bs,
    input  wire        sdram_dl_ready,

    // Onboard 512 KiB Async SRAM write port (48 MHz domain -> M1 ROM)
    output reg         sram_dl_we,
    output reg  [17:0] sram_dl_addr,
    output reg  [15:0] sram_dl_data,
    output reg   [1:0] sram_dl_bs,

    // Internal 64 KiB 000-LO BRAM write port (48 MHz domain)
    output reg         lo_dl_we,
    output reg  [15:0] lo_dl_addr,
    output reg   [7:0] lo_dl_data,

    // Parsed cartridge geometry & config (latched in 48 MHz domain)
    output reg  [25:0] p1_mask,
    output reg  [25:0] p2_mask,
    output reg  [25:0] crom_base,
    output reg  [25:0] crom_mask,
    output reg  [25:0] v1_base,
    output reg  [25:0] v1_mask,
    output reg  [25:0] v2_base,
    output reg  [25:0] v2_mask,
    output reg  [18:0] m1_mask,
    output reg  [31:0] cart_cfg,
    output reg         rom_loaded
);
    // Helper: round value up to next power-of-two mask (size -> mask = 2^ceil(log2(size)) - 1)
    function automatic [25:0] size_to_mask(input [25:0] sz);
        reg [25:0] m;
        begin
            if (sz == 26'd0) begin
                size_to_mask = 26'd0;
            end else begin
                m = sz - 26'd1;
                m = m | (m >> 1);
                m = m | (m >> 2);
                m = m | (m >> 4);
                m = m | (m >> 8);
                m = m | (m >> 16);
                size_to_mask = m;
            end
        end
    endfunction

    // Align address up to 64 KiB boundary
    function automatic [25:0] align64k(input [25:0] a);
        begin
            align64k = (a + 26'h000FFFF) & 26'h3FF0000;
        end
    endfunction

    // .neo header fields
    reg [25:0] neo_p_size  = 26'd0;
    reg [25:0] neo_s_size  = 26'd0;
    reg [25:0] neo_m_size  = 26'd0;
    reg [25:0] neo_v1_size = 26'd0;
    reg [25:0] neo_v2_size = 26'd0;
    reg [25:0] neo_c_size  = 26'd0;
    reg        neo_has_mvsc = 1'b0;

    // Region boundaries in .neo byte offset (starting after 0x1000 header)
    wire [26:0] b_p_start  = 27'h0001000;
    wire [26:0] b_s_start  = b_p_start  + {1'b0, neo_p_size};
    wire [26:0] b_m_start  = b_s_start  + {1'b0, neo_s_size};
    wire [26:0] b_v1_start = b_m_start  + {1'b0, neo_m_size};
    wire [26:0] b_v2_start = b_v1_start + {1'b0, neo_v1_size};
    wire [26:0] b_c_start  = b_v2_start + {1'b0, neo_v2_size};

    // Cross-clock handshake: 48 MHz -> 96 MHz single SDRAM write
    reg        req_tog_48  = 1'b0;
    reg [25:1] req_addr_48 = 25'd0;
    reg [15:0] req_data_48 = 16'd0;
    reg  [1:0] req_bs_48   = 2'b11;

    reg  [2:0] req_sync_96 = 3'b0;
    reg        ack_tog_96  = 1'b0;
    reg  [1:0] wr96_st     = 2'd0;

    always @(posedge clk96) begin
        if (rst96) begin
            req_sync_96 <= 3'b0;
            ack_tog_96  <= 1'b0;
            sdram_dl_wr <= 1'b0;
            wr96_st     <= 2'd0;
        end else begin
            req_sync_96 <= {req_sync_96[1:0], req_tog_48};
            sdram_dl_wr <= 1'b0;
            case (wr96_st)
                2'd0: begin
                    if (req_sync_96[2] ^ req_sync_96[1]) begin
                        sdram_dl_addr <= req_addr_48;
                        sdram_dl_data <= req_data_48;
                        sdram_dl_bs   <= req_bs_48;
                        wr96_st       <= 2'd1;
                    end
                end
                2'd1: begin
                    if (sdram_dl_ready) begin
                        sdram_dl_wr <= 1'b1;
                        wr96_st     <= 2'd2;
                    end
                end
                2'd2: begin
                    // Wait 1 cycle for mux to accept write, then wait ready again
                    wr96_st <= 2'd3;
                end
                2'd3: begin
                    if (sdram_dl_ready) begin
                        ack_tog_96 <= ~ack_tog_96;
                        wr96_st    <= 2'd0;
                    end
                end
            endcase
        end
    end

    reg [2:0] ack_sync_48 = 3'b0;
    wire      sdram_ack_48 = ack_sync_48[2] ^ ack_sync_48[1];

    // 48 MHz unpack state machine
    localparam [2:0] ST_IDLE       = 3'd0,
                     ST_SDRAM_WORD = 3'd1,
                     ST_SDRAM_WAIT = 3'd2,
                     ST_FIX_BYTE   = 3'd3,
                     ST_FIX_WAIT   = 3'd4,
                     ST_LO_BYTE    = 3'd5,
                     ST_SRAM_WORD  = 3'd6,
                     ST_SRAM_HOLD  = 3'd7;

    reg  [2:0] st         = ST_IDLE;
    reg  [1:0] sub_idx    = 2'd0;
    reg [31:0] lat_addr   = 32'd0;
    reg [31:0] lat_data   = 32'd0;
    reg [25:0] target_base= 26'd0; // base byte address in SDRAM or SRAM
    reg [25:0] rel_off    = 26'd0; // byte offset inside current section

    reg  [7:0] cur_byte;
    reg [25:0] cur_fix_off;
    reg [25:0] p_span, c_base_calc, v1_base_calc, v2_base_calc;

    always @(*) begin
        case (sub_idx)
            2'd0: cur_byte = lat_data[7:0];
            2'd1: cur_byte = lat_data[15:8];
            2'd2: cur_byte = lat_data[23:16];
            default: cur_byte = lat_data[31:24];
        endcase
    end

    wire [25:0] crom_raw_off = host_wr_addr[25:0] - b_c_start[25:0];

    always @(posedge clk48) begin
        if (rst48) begin
            st           <= ST_IDLE;
            host_wr_done <= 1'b0;
            sram_dl_we   <= 1'b0;
            lo_dl_we     <= 1'b0;
            ack_sync_48  <= 3'b0;
            p1_mask      <= 26'h00FFFFF;
            p2_mask      <= 26'h0000000;
            crom_base    <= 26'h0300000;
            crom_mask    <= 26'h07FFFFF;
            v1_base      <= 26'h1000000;
            v1_mask      <= 26'h03FFFFF;
            v2_base      <= 26'h1400000;
            v2_mask      <= 26'h0000000;
            m1_mask      <= 19'h7FFFF;
            cart_cfg     <= 32'h0080_0000; // default use_pcm=1
            rom_loaded   <= 1'b0;
            neo_has_mvsc <= 1'b0;
        end else begin
            ack_sync_48  <= {ack_sync_48[1:0], ack_tog_96};
            host_wr_done <= 1'b0;
            sram_dl_we   <= 1'b0;
            lo_dl_we     <= 1'b0;

            case (st)
                ST_IDLE: begin
                    if (host_wr_start) begin
                        lat_addr <= host_wr_addr;
                        lat_data <= host_wr_data;
                        sub_idx  <= 2'd0;

                        if (host_wr_addr[31:24] == 8'h20) begin
                            // System BIOS -> SDRAM 0x0000000 (max 128 KiB)
                            target_base <= 26'h0000000;
                            rel_off     <= {9'd0, host_wr_addr[16:0]};
                            st          <= ST_SDRAM_WORD;
                        end else if (host_wr_addr[31:24] == 8'h21) begin
                            // System SFIX -> SDRAM 0x0020000 (hardware tile-row swizzle)
                            target_base <= 26'h0020000;
                            rel_off     <= {9'd0, host_wr_addr[16:0]};
                            st          <= ST_FIX_BYTE;
                        end else if (host_wr_addr[31:24] == 8'h22) begin
                            // 000-LO ROM -> internal 64 KiB BRAM
                            if (host_wr_addr[16] == 1'b0) begin
                                rel_off <= {10'd0, host_wr_addr[15:0]};
                                st      <= ST_LO_BYTE;
                            end else begin
                                host_wr_done <= 1'b1;
                            end
                        end else if (host_wr_addr[31:26] == 6'b0001_00) begin
                            // 0x1000_0000: .neo cartridge file (up to 64 MiB)
                            rom_loaded <= 1'b1;
                            if (host_wr_addr[25:12] == 14'd0) begin
                                // 4 KB .neo header parsing
                                case (host_wr_addr[11:2])
                                    10'h000: neo_has_mvsc <= 1'b0;
                                    10'h001: neo_p_size   <= host_wr_data[25:0];
                                    10'h002: neo_s_size   <= host_wr_data[25:0];
                                    10'h003: neo_m_size   <= host_wr_data[25:0];
                                    10'h004: neo_v1_size  <= host_wr_data[25:0];
                                    10'h005: neo_v2_size  <= host_wr_data[25:0];
                                    10'h006: neo_c_size   <= host_wr_data[25:0];
                                    10'h01F: neo_has_mvsc <= (host_wr_data == 32'h4353564D); // "MVSC"
                                    10'h020: if (neo_has_mvsc) cart_cfg <= host_wr_data;
                                    10'h3FF: begin
                                        // Finalize masks & SDRAM bases at end of 4KB header
                                        p1_mask <= (neo_p_size <= 26'h0080000) ? 26'h007FFFF : 26'h00FFFFF;
                                        p2_mask <= (neo_p_size >  26'h0100000) ? size_to_mask(neo_p_size - 26'h0100000) : 26'd0;
                                        m1_mask <= (neo_m_size >  26'd0) ? size_to_mask(neo_m_size) : 19'h1FFFF;

                                        p_span       = (neo_p_size < 26'h0100000) ? 26'h0100000 : neo_p_size;
                                        c_base_calc  = align64k(26'h0100000 + p_span);
                                        v1_base_calc = align64k(c_base_calc + neo_c_size);
                                        v2_base_calc = align64k(v1_base_calc + neo_v1_size);

                                        crom_base <= c_base_calc;
                                        crom_mask <= size_to_mask(neo_c_size);
                                        v1_base   <= v1_base_calc;
                                        v1_mask   <= size_to_mask(neo_v1_size);
                                        v2_base   <= v2_base_calc;
                                        v2_mask   <= size_to_mask(neo_v2_size);
                                        if (!neo_has_mvsc) begin
                                            // Standard .neo: use_pcm=1 when no separate V2 ROM
                                            cart_cfg <= {8'd0, (neo_v2_size == 26'd0), 23'd0};
                                        end
                                    end
                                    default: ;
                                endcase
                                host_wr_done <= 1'b1;
                            end else if ({1'b0, host_wr_addr[25:0]} < b_s_start) begin
                                // P1+P2 ROM -> SDRAM 0x0100000
                                target_base <= 26'h0100000;
                                rel_off     <= host_wr_addr[25:0] - 26'h0001000;
                                st          <= ST_SDRAM_WORD;
                            end else if ({1'b0, host_wr_addr[25:0]} < b_m_start) begin
                                // S1 ROM -> SDRAM 0x0080000 (hardware tile-row swizzle)
                                target_base <= 26'h0080000;
                                rel_off     <= host_wr_addr[25:0] - b_s_start[25:0];
                                st          <= ST_FIX_BYTE;
                            end else if ({1'b0, host_wr_addr[25:0]} < b_v1_start) begin
                                // M1 ROM -> Onboard 512 KiB Async SRAM (0x00000..0x7FFFF)
                                rel_off     <= host_wr_addr[25:0] - b_m_start[25:0];
                                st          <= ST_SRAM_WORD;
                            end else if ({1'b0, host_wr_addr[25:0]} < b_v2_start) begin
                                // V1 ROM -> SDRAM v1_base
                                target_base <= v1_base;
                                rel_off     <= host_wr_addr[25:0] - b_v1_start[25:0];
                                st          <= ST_SDRAM_WORD;
                            end else if ({1'b0, host_wr_addr[25:0]} < b_c_start) begin
                                // V2 ROM -> SDRAM v2_base
                                target_base <= v2_base;
                                rel_off     <= host_wr_addr[25:0] - b_v2_start[25:0];
                                st          <= ST_SDRAM_WORD;
                            end else begin
                                // C-ROM -> SDRAM crom_base
                                target_base <= crom_base;
                                rel_off     <= {crom_raw_off[25:7], crom_raw_off[5:2], crom_raw_off[6], crom_raw_off[1:0]};
                                st          <= ST_SDRAM_WORD;
                            end
                        end else begin
                            host_wr_done <= 1'b1;
                        end
                    end
                end

                // Write 2 x 16-bit words to SDRAM
                ST_SDRAM_WORD: begin
                    req_addr_48 <= target_base[25:1] + rel_off[25:1] + {24'd0, sub_idx[0]};
                    req_data_48 <= sub_idx[0] ? lat_data[31:16] : lat_data[15:0];
                    req_bs_48   <= 2'b11;
                    req_tog_48  <= ~req_tog_48;
                    st          <= ST_SDRAM_WAIT;
                end

                ST_SDRAM_WAIT: begin
                    if (sdram_ack_48) begin
                        if (sub_idx[0] == 1'b1) begin
                            host_wr_done <= 1'b1;
                            st           <= ST_IDLE;
                        end else begin
                            sub_idx <= 2'd1;
                            st      <= ST_SDRAM_WORD;
                        end
                    end
                end

                // Write 4 x 8-bit swizzled fix bytes to SDRAM (SFIX / S1)
                ST_FIX_BYTE: begin
                    cur_fix_off = rel_off + {24'd0, sub_idx};
                    // Word addr inside fix area = {tile[18:5], row[2:0], ~col_half[4]}
                    req_addr_48 <= target_base[25:1] + {7'd0, cur_fix_off[18:5], cur_fix_off[2:0], ~cur_fix_off[4]};
                    req_data_48 <= {cur_byte, cur_byte};
                    req_bs_48   <= cur_fix_off[3] ? 2'b10 : 2'b01;
                    req_tog_48  <= ~req_tog_48;
                    st          <= ST_FIX_WAIT;
                end

                ST_FIX_WAIT: begin
                    if (sdram_ack_48) begin
                        if (sub_idx == 2'd3) begin
                            host_wr_done <= 1'b1;
                            st           <= ST_IDLE;
                        end else begin
                            sub_idx <= sub_idx + 2'd1;
                            st      <= ST_FIX_BYTE;
                        end
                    end
                end

                // Write 4 x 8-bit bytes to internal 64 KiB 000-LO BRAM
                ST_LO_BYTE: begin
                    lo_dl_we   <= 1'b1;
                    lo_dl_addr <= rel_off[15:0] + {14'd0, sub_idx};
                    lo_dl_data <= cur_byte;
                    if (sub_idx == 2'd3) begin
                        host_wr_done <= 1'b1;
                        st           <= ST_IDLE;
                    end else begin
                        sub_idx <= sub_idx + 2'd1;
                    end
                end

                // Write 2 x 16-bit words to onboard 512 KiB Async SRAM (with 1-cycle weN recovery)
                ST_SRAM_WORD: begin
                    sram_dl_we   <= 1'b1;
                    sram_dl_addr <= rel_off[18:1] + {17'd0, sub_idx[0]};
                    sram_dl_data <= sub_idx[0] ? lat_data[31:16] : lat_data[15:0];
                    sram_dl_bs   <= 2'b11;
                    st           <= ST_SRAM_HOLD;
                end

                ST_SRAM_HOLD: begin
                    // sram_dl_we deasserts here while addr/data stay held stable
                    if (sub_idx[0] == 1'b1) begin
                        host_wr_done <= 1'b1;
                        st           <= ST_IDLE;
                    end else begin
                        sub_idx <= 2'd1;
                        st      <= ST_SRAM_WORD;
                    end
                end

                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
