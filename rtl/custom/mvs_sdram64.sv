// Game Bub Rev4 Dual-Chip 64 MiB SDRAM Controller (Shared Bus, Dual CS)
// Supports 4-word sequential burst read (C-ROM 64-bit sprites) & Auto-Precharge
module mvs_sdram64 #(
    parameter [2:0] CAS_LATENCY = 3'd2
)(
    input  wire        init,
    input  wire        clk,          // 96 MHz

    // Game Bub Rev4 SdramV0(chips=2) physical pins
    output wire  [1:0] sdram_cke,
    output reg   [1:0] sdram_cs,
    output wire        sdram_ras,
    output wire        sdram_cas,
    output wire        sdram_we,
    output reg   [1:0] sdram_dqm,
    output reg   [1:0] sdram_bank,
    output reg  [12:0] sdram_address,
    input  wire [15:0] sdram_dataIn,
    output reg  [15:0] sdram_dataOut,
    output reg         sdram_dataDir,

    // Core interface (25-bit word address = 64 MiB byte space)
    input  wire [25:1] addr,         // [25]=chip, [24:23]=bank, [22:10]=row, [9:1]=col
    input  wire [15:0] din,
    output reg  [15:0] dout,
    input  wire  [1:0] bs,           // bit1: high byte wr en, bit0: low byte wr en
    input  wire        wr,
    input  wire        rd,
    input  wire        refresh,
    output reg         ready
);
    localparam [2:0] BURST_CODE     = 3'b010; // Burst Length = 4 words (64-bit)
    localparam       ACCESS_TYPE    = 1'b0;   // Sequential
    localparam [1:0] OP_MODE        = 2'b00;
    localparam       NO_WRITE_BURST = 1'b1;   // Single write
    localparam [12:0] MODE          = {3'b000, NO_WRITE_BURST, OP_MODE, CAS_LATENCY, ACCESS_TYPE, BURST_CODE};

    localparam [13:0] STARTUP_CYCLES = 14'd12100; // >125us @ 96MHz
    localparam [13:0] STARTUP_MAX    = 14'h3FFF;

    localparam [2:0] CMD_NOP          = 3'b111;
    localparam [2:0] CMD_ACTIVE       = 3'b011;
    localparam [2:0] CMD_READ         = 3'b101;
    localparam [2:0] CMD_WRITE        = 3'b100;
    localparam [2:0] CMD_PRECHARGE    = 3'b010;
    localparam [2:0] CMD_AUTO_REFRESH = 3'b001;
    localparam [2:0] CMD_LOAD_MODE    = 3'b000;

    localparam [3:0] STATE_STARTUP = 4'd0,
                     STATE_WAIT    = 4'd1,
                     STATE_RW      = 4'd2,
                     STATE_IDLE    = 4'd3,
                     STATE_IDLE_1  = 4'd4,
                     STATE_IDLE_2  = 4'd5,
                     STATE_IDLE_3  = 4'd6,
                     STATE_IDLE_4  = 4'd7,
                     STATE_IDLE_5  = 4'd8,
                     STATE_IDLE_6  = 4'd9;

    reg  [2:0] command       = CMD_NOP;
    reg  [3:0] state         = STATE_STARTUP;
    reg [13:0] refresh_count = STARTUP_MAX - STARTUP_CYCLES;
    reg  [3:0] data_ready_delay = 4'd0;
    reg        saved_wr      = 1'b0;
    reg        chip_r        = 1'b0;
    reg  [8:0] col_r         = 9'd0;
    reg  [1:0] dqm_r         = 2'b00;
    reg [15:0] saved_data    = 16'd0;
    reg        refresh_old   = 1'b0;

    assign sdram_cke = 2'b11;
    assign sdram_ras = command[2];
    assign sdram_cas = command[1];
    assign sdram_we  = command[0];

    always @(posedge clk) begin
        dout          <= sdram_dataIn;
        command       <= CMD_NOP;
        sdram_dataDir <= 1'b0;
        sdram_dqm     <= 2'b00;

        data_ready_delay <= {1'b0, data_ready_delay[3:1]};
        if (data_ready_delay[0]) ready <= 1'b1;

        if (init) begin
            state            <= STATE_STARTUP;
            refresh_count    <= STARTUP_MAX - STARTUP_CYCLES;
            ready            <= 1'b0;
            sdram_cs         <= 2'b11;
            data_ready_delay <= 4'd0;
            refresh_old      <= refresh;
        end else begin
            case (state)
                STATE_STARTUP: begin
                    refresh_count <= refresh_count + 14'd1;
                    sdram_cs      <= 2'b00; // Broadcast init to both chips
                    sdram_address <= 13'd0;
                    sdram_bank    <= 2'b00;

                    if (refresh_count == STARTUP_MAX - 14'd48) begin
                        command          <= CMD_PRECHARGE;
                        sdram_address[10]<= 1'b1;
                    end else if (refresh_count == STARTUP_MAX - 14'd38) begin
                        command <= CMD_AUTO_REFRESH;
                    end else if (refresh_count == STARTUP_MAX - 14'd26) begin
                        command <= CMD_AUTO_REFRESH;
                    end else if (refresh_count == STARTUP_MAX - 14'd14) begin
                        command       <= CMD_LOAD_MODE;
                        sdram_address <= MODE;
                    end else if (refresh_count == STARTUP_MAX) begin
                        state <= STATE_IDLE;
                        ready <= 1'b1;
                    end
                end

                STATE_IDLE_6: state <= STATE_IDLE_5;
                STATE_IDLE_5: state <= STATE_IDLE_4;
                STATE_IDLE_4: state <= STATE_IDLE_3;
                STATE_IDLE_3: state <= STATE_IDLE_2;
                STATE_IDLE_2: state <= STATE_IDLE_1;
                STATE_IDLE_1: state <= STATE_IDLE;

                STATE_IDLE: begin
                    if (refresh ^ refresh_old) begin
                        // Broadcast refresh to both chips (7 cycles = 72.9ns > tRFC 66ns)
                        sdram_cs    <= 2'b00;
                        command     <= CMD_AUTO_REFRESH;
                        refresh_old <= refresh;
                        state       <= STATE_IDLE_6;
                    end else if (rd | wr) begin
                        chip_r        <= addr[25];
                        sdram_cs      <= addr[25] ? 2'b01 : 2'b10;
                        sdram_bank    <= addr[24:23];
                        sdram_address <= addr[22:10]; // 13-bit row
                        col_r         <= addr[9:1];   // 9-bit col
                        dqm_r         <= wr ? ~bs : 2'b00;
                        saved_data    <= din;
                        saved_wr      <= wr;
                        command       <= CMD_ACTIVE;
                        ready         <= 1'b0;
                        state         <= STATE_WAIT;
                    end
                end

                STATE_WAIT: state <= STATE_RW;

                STATE_RW: begin
                    sdram_cs      <= chip_r ? 2'b01 : 2'b10;
                    sdram_address <= {2'b00, 1'b1, 1'b0, col_r}; // A10=1 Auto-Precharge
                    sdram_dqm     <= dqm_r;
                    state         <= saved_wr ? STATE_IDLE_4 : STATE_IDLE_5;
                    if (saved_wr) begin
                        command       <= CMD_WRITE;
                        sdram_dataOut <= saved_data;
                        sdram_dataDir <= 1'b1;
                        ready         <= 1'b1;
                    end else begin
                        command                       <= CMD_READ;
                        data_ready_delay[CAS_LATENCY] <= 1'b1;
                    end
                end

                default: state <= STATE_IDLE;
            endcase
        end
    end
endmodule
