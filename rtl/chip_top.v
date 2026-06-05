`timescale 1ns/1ps
// bfloat16 Arithmetic Chip with SPI Interface
// Yesid Alejandro Yela Ruiz
// Workshop IC Design UTP - 2026
//
// Black-box interface:
//   MOSI, MISO, CLK (sys), SCK (SPI), SS (active low)
//
// SPI Protocol (Mode 0, LSB first, 16-bit words):
//   First word  : instruction  {X[15:8], OP[7:4], ACC_INIT[3:0]}
//   Next words  : operands in bfloat16
//   MISO always : current ACC value (from previous result)
//
// Operations (OP field bits[7:4]):
//   0000 SUM : ACC = ACC + operand
//   1000 SUB : ACC = ACC - operand
//   0001 MPY : ACC = ACC * operand
//   0010 DIV : ACC = ACC / operand
//   0011 MAC : ACC = ACC + A*B  (operands in pairs A,B,A,B,...)
//   1011 MAS : ACC = ACC - A*B
//
// ACC init (bits[3:0]):
//   0000 : ACC = 0
//   0001 : ACC = 1.0 (0x3F80)
//   001x : ACC unchanged

module chip_top (
    input  clk,
    input  rst,
    input  sck,
    input  ss,
    input  mosi,
    output miso
);

// ============================================================
// CONSTANTS
// ============================================================
localparam BF16_ZERO = 16'h0000;
localparam BF16_ONE  = 16'h3F80; // 1.0 in bfloat16

// Operation codes  (bits [7:4] of instruction word)
localparam OP_SUM = 4'b0000;
localparam OP_SUB = 4'b1000;
localparam OP_MPY = 4'b0001;
localparam OP_DIV = 4'b0010;
localparam OP_MAC = 4'b0011;
localparam OP_MAS = 4'b1011;

// ACC init codes (bits [3:0] of instruction word)
localparam INIT_ZERO = 4'b0000;
localparam INIT_ONE  = 4'b0001;

// FSM states
localparam S_IDLE       = 3'd0; // waiting for SS assert
localparam S_WAIT_FIRST = 3'd1; // receiving instruction word
localparam S_WAIT_OP    = 3'd2; // receiving operand words
localparam S_COMPUTE    = 3'd3; // arithmetic pipeline running
localparam S_MAC_CHAIN  = 3'd4; // MAC/MAS: mul done, feeding addsub

// ============================================================
// REGISTERS
// ============================================================
reg [2:0]  state;
reg [15:0] acc;
reg [15:0] reg_a;           // saves first operand for MAC/MAS
reg [3:0]  current_op;
reg        mac_a_received;  // 1 = reg_a already holds operand A

// ============================================================
// SS EDGE DETECTION (for abort on SS deassert)
// ============================================================
reg [2:0] ss_sync_r;
always @(posedge clk or posedge rst)
    if (rst) ss_sync_r <= 3'b111;
    else     ss_sync_r <= {ss_sync_r[1:0], ss};

wire ss_active_int   = ~ss_sync_r[1];
wire ss_deasserted   = (ss_sync_r[2:1] == 2'b01); // SS went high = end of transaction

// ============================================================
// SPI SLAVE
// ============================================================
wire [15:0] rx_word;
wire        word_done;

spi_slave spi_u (
    .sys_clk  (clk),
    .rst      (rst),
    .sck      (sck),
    .ss       (ss),
    .mosi     (mosi),
    .miso     (miso),
    .tx_data  (acc),       // always transmit current ACC
    .rx_data  (rx_word),
    .word_done(word_done)
);

// ============================================================
// ARITHMETIC UNIT CONTROL SIGNALS
// ============================================================
reg  [15:0] addsub_x1, addsub_x2;
reg         addsub_add_sub;
reg         en_addsub;

reg  [15:0] mul_x1, mul_x2;
reg         en_mul;

reg  [15:0] div_x1, div_x2;
reg         en_div;

// ============================================================
// ADDER / SUBTRACTOR
// ============================================================
wire [15:0] addsub_y;
wire        addsub_ready;

fp16sum_res_pipe addsub_u (
    .x1      (addsub_x1),
    .x2      (addsub_x2),
    .clk     (clk),
    .rst     (rst),
    .add_sub (addsub_add_sub),
    .en      (en_addsub),
    .ready   (addsub_ready),
    .y       (addsub_y)
);

// ============================================================
// MULTIPLIER
// ============================================================
wire [15:0] mul_y;
wire        mul_ready;

fpmul mul_u (
    .x1    (mul_x1),
    .x2    (mul_x2),
    .clk   (clk),
    .rst   (rst),
    .en    (en_mul),
    .ready (mul_ready),
    .y     (mul_y)
);

// ============================================================
// DIVIDER
// ============================================================
wire [15:0] div_y;
wire        div_ready;

fpdiv div_u (
    .x1    (div_x1),
    .x2    (div_x2),
    .clk   (clk),
    .rst   (rst),
    .en    (en_div),
    .ready (div_ready),
    .y     (div_y)
);

// ============================================================
// CONTROL FSM
// ============================================================
always @(posedge clk or posedge rst) begin
    if (rst) begin
        state          <= S_IDLE;
        acc            <= BF16_ZERO;
        reg_a          <= BF16_ZERO;
        current_op     <= OP_SUM;
        mac_a_received <= 1'b0;
        en_addsub      <= 1'b0;
        en_mul         <= 1'b0;
        en_div         <= 1'b0;
        addsub_x1      <= BF16_ZERO;
        addsub_x2      <= BF16_ZERO;
        addsub_add_sub <= 1'b0;
        mul_x1         <= BF16_ZERO;
        mul_x2         <= BF16_ZERO;
        div_x1         <= BF16_ZERO;
        div_x2         <= BF16_ZERO;
    end else begin
        // Default: de-assert all enables (1-cycle pulse only)
        en_addsub <= 1'b0;
        en_mul    <= 1'b0;
        en_div    <= 1'b0;

        // Abort if master deasserts SS mid-operation
        if (ss_deasserted) begin
            state          <= S_IDLE;
            mac_a_received <= 1'b0;

        end else begin
            case (state)

            // ------------------------------------------------
            S_IDLE: begin
                mac_a_received <= 1'b0;
                if (ss_active_int)
                    state <= S_WAIT_FIRST;
            end

            // ------------------------------------------------
            // First word: decode instruction, optionally init ACC
            S_WAIT_FIRST: begin
                if (word_done) begin
                    current_op     <= rx_word[7:4];
                    mac_a_received <= 1'b0;
                    // ACC initialisation
                    case (rx_word[3:0])
                        INIT_ZERO: acc <= BF16_ZERO;
                        INIT_ONE:  acc <= BF16_ONE;
                        default:   ;   // 001x: keep ACC
                    endcase
                    state <= S_WAIT_OP;
                end
            end

            // ------------------------------------------------
            // Subsequent words: operands
            S_WAIT_OP: begin
                if (word_done) begin
                    case (current_op)

                        OP_SUM: begin
                            addsub_x1      <= acc;
                            addsub_x2      <= rx_word;
                            addsub_add_sub <= 1'b0;
                            en_addsub      <= 1'b1;
                            state          <= S_COMPUTE;
                        end

                        OP_SUB: begin
                            addsub_x1      <= acc;
                            addsub_x2      <= rx_word;
                            addsub_add_sub <= 1'b1;
                            en_addsub      <= 1'b1;
                            state          <= S_COMPUTE;
                        end

                        OP_MPY: begin
                            mul_x1  <= acc;
                            mul_x2  <= rx_word;
                            en_mul  <= 1'b1;
                            state   <= S_COMPUTE;
                        end

                        OP_DIV: begin
                            div_x1  <= acc;
                            div_x2  <= rx_word;
                            en_div  <= 1'b1;
                            state   <= S_COMPUTE;
                        end

                        OP_MAC, OP_MAS: begin
                            if (!mac_a_received) begin
                                // First operand of the pair: save as A
                                reg_a          <= rx_word;
                                mac_a_received <= 1'b1;
                                // Stay in S_WAIT_OP waiting for B
                            end else begin
                                // Second operand: start multiply A * B
                                mul_x1         <= reg_a;
                                mul_x2         <= rx_word;
                                en_mul         <= 1'b1;
                                mac_a_received <= 1'b0;
                                state          <= S_MAC_CHAIN;
                            end
                        end

                        default: ; // unknown opcode: ignore

                    endcase
                end
            end

            // ------------------------------------------------
            // MAC/MAS stage 1: wait for multiplier, then feed addsub
            S_MAC_CHAIN: begin
                if (mul_ready) begin
                    addsub_x1      <= acc;
                    addsub_x2      <= mul_y;
                    addsub_add_sub <= (current_op == OP_MAS) ? 1'b1 : 1'b0;
                    en_addsub      <= 1'b1;
                    state          <= S_COMPUTE;
                end
            end

            // ------------------------------------------------
            // Wait for arithmetic result and update ACC
            S_COMPUTE: begin
                case (current_op)
                    OP_SUM, OP_SUB,
                    OP_MAC, OP_MAS: begin
                        if (addsub_ready) begin
                            acc   <= addsub_y;
                            state <= S_WAIT_OP;
                        end
                    end
                    OP_MPY: begin
                        if (mul_ready) begin
                            acc   <= mul_y;
                            state <= S_WAIT_OP;
                        end
                    end
                    OP_DIV: begin
                        if (div_ready) begin
                            acc   <= div_y;
                            state <= S_WAIT_OP;
                        end
                    end
                    default: state <= S_WAIT_OP;
                endcase
            end

            default: state <= S_IDLE;
            endcase
        end
    end
end

endmodule
