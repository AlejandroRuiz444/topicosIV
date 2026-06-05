`timescale 1ns/1ps
// SPI Slave - Mode 0 (CPOL=0, CPHA=0), LSB first, 16-bit words
// Yesid Alejandro Yela Ruiz
// Workshop IC Design UTP - 2026
//
// Protocol:
//   - SCK idles LOW
//   - MOSI sampled on SCK rising edge
//   - MISO shifted out on SCK falling edge
//   - Bits transmitted LSB first
//   - Each word is 16 bits; word_done pulses for 1 sys_clk cycle after the 16th bit
//   - tx_data is loaded into the TX shift register at the start of each new word
//     (when SS deasserts or immediately after the 16th bit is captured)

module spi_slave (
    input         sys_clk,
    input         rst,
    // SPI pins
    input         sck,
    input         ss,       // active low
    input         mosi,
    output        miso,
    // Internal interface
    input  [15:0] tx_data,  // value to transmit (must be stable before next word starts)
    output reg [15:0] rx_data,  // last received word
    output reg    word_done     // 1-cycle pulse: word captured
);

    // 3-FF synchronizers
    reg [2:0] sck_r, ss_r;
    reg [1:0] mosi_r;

    always @(posedge sys_clk or posedge rst) begin
        if (rst) begin
            sck_r  <= 3'b000;
            ss_r   <= 3'b111;
            mosi_r <= 2'b00;
        end else begin
            sck_r  <= {sck_r[1:0],  sck};
            ss_r   <= {ss_r[1:0],   ss};
            mosi_r <= {mosi_r[0],   mosi};
        end
    end

    wire sck_rise  = (sck_r[2:1] == 2'b01); // rising edge of SCK
    wire sck_fall  = (sck_r[2:1] == 2'b10); // falling edge of SCK
    wire ss_active = ~ss_r[1];               // high when slave selected

    reg [15:0] rx_sr; // RX shift register
    reg [15:0] tx_sr; // TX shift register
    reg [3:0]  bit_cnt;

    always @(posedge sys_clk or posedge rst) begin
        if (rst) begin
            rx_sr     <= 16'h0000;
            tx_sr     <= 16'h0000;
            bit_cnt   <= 4'd0;
            rx_data   <= 16'h0000;
            word_done <= 1'b0;
        end else begin
            word_done <= 1'b0;

            if (!ss_active) begin
                // SS deasserted: reset counter, preload TX with latest ACC
                bit_cnt <= 4'd0;
                tx_sr   <= tx_data;
            end else begin
                // ---- RX: sample MOSI on SCK rising edge ----
                // LSB first: first bit received goes to rx_sr[0]
                // Shift right, insert at MSB; after 16 bits rx_sr[0] = first bit = bit[0]
                if (sck_rise) begin
                    rx_sr <= {mosi_r[1], rx_sr[15:1]};

                    if (bit_cnt == 4'd15) begin
                        // Capture complete word
                        rx_data   <= {mosi_r[1], rx_sr[15:1]};
                        word_done <= 1'b1;
                        bit_cnt   <= 4'd0;
                        // Preload next TX word (ACC already updated by FSM)
                        tx_sr     <= tx_data;
                    end else begin
                        bit_cnt <= bit_cnt + 1'b1;
                    end
                end

                // ---- TX: shift out MISO on SCK falling edge ----
                if (sck_fall) begin
                    tx_sr <= {1'b0, tx_sr[15:1]};
                end
            end
        end
    end

    // MISO drives LSB of TX shift register while selected
    assign miso = ss_active ? tx_sr[0] : 1'b0;

endmodule
