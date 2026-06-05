// Serial restoring divider for normalized fractions of the form 1.xxxxxx
// Yesid Alejandro Yela Ruiz
// Workshop IC Design UTP - 2026

module fractional_divider #(parameter N = 11)
    (input  wire          clk,
     input  wire          rst,
     input  wire          start,
     input  wire [N-1:0]  dividend,
     input  wire [N-1:0]  divisor,
     output      [N-1:0]  quotient,
     output               done);

    reg [N:0]          divisor_reg;
    reg [N:0]          remainder_reg;
    reg [N-1:0]        quotient_shift_reg;
    reg [$clog2(N)-1:0] counter;

    wire [N:0] sub_out;
    wire [N:0] input_mux_out;
    wire [N:0] remainder_mux_out;
    wire       carry;
    wire       ovf;

    reg state;
    reg en_shift, clr_shift, en_r, en_y, sel_rx, clr_counter, en_counter;

    localparam start_state   = 0;
    localparam compute_state = 1;

    // Datapath registers
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            divisor_reg        <= 0;
            remainder_reg      <= 0;
            quotient_shift_reg <= 0;
        end else begin
            if (en_y)     divisor_reg        <= {1'b0, divisor};
            if (en_r)     remainder_reg      <= input_mux_out;
            if (en_shift) quotient_shift_reg <= clr_shift ? 0 :
                                               {quotient_shift_reg[N-2:0], ~carry};
        end
    end

    assign input_mux_out    = sel_rx ? {1'b0, dividend} :
                                       {remainder_mux_out[N-1:0], 1'b0};
    assign remainder_mux_out = carry ? remainder_reg : sub_out;
    assign sub_out           = remainder_reg - divisor_reg;
    assign carry             = sub_out[N];

    // FSM state register
    always @(posedge clk or posedge rst) begin
        if (rst) state <= start_state;
        else case (state)
            start_state:   state <= start ? compute_state : start_state;
            compute_state: state <= ovf   ? start_state   : compute_state;
            default:       state <= start_state;
        endcase
    end

    // FSM output logic
    always @(state, start, carry) begin
        case (state)
            start_state: begin
                if (start) begin
                    clr_counter = 1; clr_shift = 1; en_shift = 1;
                    en_counter  = 1; en_y      = 1; en_r     = 1; sel_rx = 1;
                end else begin
                    clr_counter = 0; en_counter = 0; en_y    = 0;
                    en_r        = 0; sel_rx     = 0; clr_shift= 0; en_shift = 0;
                end
            end
            compute_state: begin
                en_y = 0; sel_rx = 0; clr_shift = 0;
                if (!ovf) begin
                    clr_counter = 0; en_counter = 1; en_shift = 1; en_r = 1;
                end else begin
                    clr_counter = 1; en_counter = 1; en_shift = 0; en_r = 0;
                end
            end
            default: begin
                en_shift = 0; clr_shift = 0; en_r = 0; en_y = 0;
                sel_rx   = 0; clr_counter = 0; en_counter = 0;
            end
        endcase
    end

    // Counter
    always @(posedge clk or posedge rst) begin
        if (rst) counter <= 0;
        else if (en_counter) counter <= clr_counter ? 0 : counter + 1;
    end

    assign ovf      = (counter == N);
    assign quotient = quotient_shift_reg;
    assign done     = ovf;

endmodule
