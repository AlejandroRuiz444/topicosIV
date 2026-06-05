// bfloat16 floating-point divider
// Yesid Alejandro Yela Ruiz
// Workshop IC Design UTP - 2026

module fpdiv (
    input  [15:0] x1,
    input  [15:0] x2,
    output [15:0] y,
    input         clk,
    input         rst,
    input         en,
    output        ready
);

    wire [15:0] reg_a_out, reg_b_out, reg_q_out;
    wire        q_s;
    reg  [7:0]  q_exp;
    reg  [10:0] q_mant;
    wire [7:0]  adder_out, sub_out;
    wire [11:0] div_out;
    wire [15:0] result;
    wire        end1, end2, done;
    wire [7:0]  exp_r, mantisa_r;

    // Input registers
    myreg #(.N(16)) x1reg (.d(x1), .q(reg_a_out), .clk(clk), .en(en),   .rst(rst));
    myreg #(.N(16)) x2reg (.d(x2), .q(reg_b_out), .clk(clk), .en(en),   .rst(rst));

    // Sign: x1 XOR x2
    assign q_s = reg_a_out[15] ^ reg_b_out[15];

    // Exponent: A_exp - B_exp + bias
    assign sub_out   = reg_a_out[14:7] - reg_b_out[14:7];
    assign adder_out = sub_out + 8'd127;

    // Mantissa divider (1.mmmmmmm format, 12-bit precision)
    fractional_divider #(.N(12)) div_u (
        .clk      (clk),
        .rst      (rst),
        .start    (end1),
        .dividend ({1'b1, reg_a_out[6:0], 4'b0000}),
        .divisor  ({1'b1, reg_b_out[6:0], 4'b0000}),
        .quotient (div_out),
        .done     (done)
    );

    // Normalize result mantissa
    always @(*) begin
        if (div_out[11]) begin
            q_exp  = adder_out;
            q_mant = div_out[11:1];
        end else begin
            q_exp  = adder_out - 8'd1;
            q_mant = div_out[10:0];
        end
    end

    // Round
    rounder rounder_u (
        .mant_i (q_mant),
        .exp_i  (q_exp),
        .mant_o (mantisa_r),
        .exp_o  (exp_r)
    );

    // Special cases: 0/x=0, x/0=inf, 0/0=NaN
    assign result =
        ((reg_a_out[14:0]==0) && (reg_b_out[14:0]!=0)) ? {q_s, 15'd0}          : // 0/x = 0
        ((reg_a_out[14:0]!=0) && (reg_b_out[14:0]==0)) ? {q_s, 8'd255, 7'd0}   : // x/0 = inf
        ((reg_a_out[14:0]==0) && (reg_b_out[14:0]==0)) ? 16'hFFFF               : // 0/0 = NaN
                                                          {q_s, exp_r, mantisa_r[6:0]};

    // Output register (captures on done)
    myreg #(.N(16)) yreg  (.d(result), .q(reg_q_out), .clk(clk), .en(done), .rst(rst));

    // Pipeline registers for ready signal
    myreg #(.N(1)) reg1en (.d(en),   .q(end1), .clk(clk), .en(1'b1), .rst(rst));
    myreg #(.N(1)) reg2en (.d(done), .q(end2), .clk(clk), .en(1'b1), .rst(rst));

    assign y     = reg_q_out;
    assign ready = end2;

endmodule
