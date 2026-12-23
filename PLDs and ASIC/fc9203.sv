// Synthesizable FC9203 behavioral replacement recovered from physical probe
// captures. `clk` must sample the asynchronous cartridge bus several times
// per bus phase; write state commits when a sampled /WRITE pulse ends.
module fc9203 (
    input  logic        clk,
    input  logic        cold_reset_n, // implementation-only deterministic init
    input  logic        por_reset_n,  // physical FC9203 POR_RESET behavior

    input  logic [14:0] snes_a,
    input  logic        snes_cart_n,
    input  logic        snes_read_n,
    input  logic        snes_write_n,
    input  logic        db25_strobe_n,
    input  logic        dram_window_select,
    input  logic [6:0]  linear_a, // [0]=A15 ... [6]=A21
    input  logic [7:0]  db25_d,
    inout  wire  [7:0]  game_d,

    output logic [7:0]  game_d_out,
    output logic        game_d_oe,
    output logic [1:0]  game_a,
    output logic [9:0]  dram_a,
    output logic        dram_ras_n,
    output logic        bank1_cas_n,
    output logic        bank2_cas_n,
    output logic [3:0]  dram_oe_n, // [0]=12,[1]=56,[2]=34,[3]=78
    output logic [3:0]  dram_we_n, // [0]=12,[1]=56,[2]=34,[3]=78
    output logic        game_cart_n,
    output logic        bios_ce_n,
    output logic        sram_a13_mode1,
    output logic        fdd_cs_n,
    output logic        fdd_sa0,
    output logic        fdd_sa1,
    output logic        dram_map_mode21,
    output logic        sram_map_mode2,
    output logic        db25_paperout,
    output logic        db25_ack,
    output logic        db25_busy_n,
    output logic        p39_out,
    output logic        p39_oe,
    output logic        p40,
    output logic        p54,
    output logic        p55,
    output logic        p56,
    output logic        p57,
    output logic        p59,
    output logic        p60,

    output logic [1:0]  state_page,
    output logic [1:0]  state_system,
    output logic [3:0]  state_c008,
    output logic [4:0]  state_aux_d6_d2,
    output logic [4:0]  state_aux_mask_d6_d2,
    output logic        state_dram_44256,
    output logic        state_dram_a9_enable,
    output logic        state_map_c,
    output logic        state_dram_a20_enable,
    output logic        state_busy_q,
    output logic        state_p60_armed
);

    logic [3:0] c008_q;
    logic [1:0] page_q;
    logic [1:0] system_q;
    logic       dram_44256_q;
    logic       dram_a9_enable_q;
    logic       map_c_q;
    logic       dram_a20_enable_q;
    logic       busy_q;
    logic [6:2] aux_q;
    logic [6:2] aux_mask_q;
    logic       p60_q;
    logic       p60_armed_q;

    logic       write_pending;
    logic [14:0] write_a_q;
    logic [6:0] write_linear_q;
    logic       write_window_q;
    logic [7:0] write_data_q;
    logic [1:0] write_system_q;
    logic       read_pending;
    logic       read_parallel_q;
    logic       a20_prev_q;
    logic       a21_prev_q;

    wire write_active = ~snes_write_n;
    wire read_active = ~snes_read_n;
    wire cart_active = ~snes_cart_n;

    // Bus-edge state machine. cold_reset_n provides deterministic FPGA power
    // up. Physical POR_RESET intentionally preserves every latch except
    // system_q and busy_q, matching the ASIC.
    always_ff @(posedge clk or negedge cold_reset_n) begin
        if (!cold_reset_n) begin
            c008_q              <= 4'h0;
            page_q              <= 2'h3;
            system_q            <= 2'h0;
            dram_44256_q        <= 1'b0;
            dram_a9_enable_q    <= 1'b0;
            map_c_q             <= 1'b0;
            dram_a20_enable_q   <= 1'b0;
            busy_q              <= 1'b1;
            aux_q               <= 5'h00;
            aux_mask_q          <= 5'h00;
            p60_q               <= 1'b0;
            p60_armed_q         <= 1'b0;
            write_pending       <= 1'b0;
            write_a_q           <= 15'h0;
            write_linear_q      <= 7'h0;
            write_window_q      <= 1'b0;
            write_data_q        <= 8'h0;
            write_system_q      <= 2'h0;
            read_pending        <= 1'b0;
            read_parallel_q     <= 1'b0;
            a20_prev_q          <= 1'b0;
            a21_prev_q          <= 1'b0;
        end else begin
            // Pin 60 is cleared asynchronously by A21 and toggled by each A20
            // rising edge that occurs while A21 was already low. Tracking the
            // prior input levels gives a synthesizable synchronous equivalent
            // and preserves the measured 01->10 clear-priority behavior.
            a20_prev_q <= linear_a[5];
            a21_prev_q <= linear_a[6];
            if (linear_a[6]) begin
                p60_q <= 1'b0;
                p60_armed_q <= 1'b1;
            end else if (p60_armed_q && linear_a[5] &&
                         !a20_prev_q && !a21_prev_q)
                p60_q <= ~p60_q;

            if (!por_reset_n) begin
                system_q        <= 2'h0;
                busy_q          <= 1'b1;
                write_pending   <= 1'b0;
                read_pending    <= 1'b0;
                read_parallel_q <= 1'b0;
            end else begin
                if (write_active && cart_active) begin
                    write_pending  <= 1'b1;
                    write_a_q      <= snes_a;
                    write_linear_q <= linear_a;
                    write_window_q <= dram_window_select;
                    write_data_q   <= game_d;
                    write_system_q <= system_q;
                end else if (write_pending) begin
                    write_pending <= 1'b0;

                    // Hidden D2..D6 latch at A14:A13=01, low nibble 0,
                    // WINDOW=0 and A16=0. Only system 0 accepts it.
                    if (write_system_q == 2'h0 && !write_window_q &&
                        !write_linear_q[1] &&
                        !write_a_q[14] && write_a_q[13] &&
                        write_a_q[3:0] == 4'h0) begin
                        aux_q <= write_data_q[6:2];
                    end

                    // C008 aliases: A14:A13=10, A3=1, A0=0; A1/A2 and
                    // A4..A12 are ignored. Only system 0 accepts C008.
                    if (write_system_q == 2'h0 && write_a_q[14] &&
                        !write_a_q[13] && write_a_q[3] && !write_a_q[0]) begin
                        c008_q <= write_data_q[3:0];
                    end

                    // E block: A14:A13=11; A4..A12 and linear inputs do not
                    // affect the selector. E005's auxiliary-latch side effect
                    // is separately inhibited by A16. Systems 0/2 accept the
                    // block; systems 1/3 lock.
                    if ((write_system_q == 2'h0 || write_system_q == 2'h2) &&
                        write_a_q[14] && write_a_q[13]) begin
                        unique case (write_a_q[3:0])
                            4'h0: page_q <= 2'h0;
                            4'h1: page_q <= 2'h1;
                            4'h2: page_q <= 2'h2;
                            4'h3: page_q <= 2'h3;
                            4'h4: system_q <= 2'h0;
                            4'h5: begin
                                if (write_window_q && !write_linear_q[1])
                                    aux_q <= write_data_q[6:2];
                                system_q <= 2'h1;
                            end
                            4'h6: system_q <= 2'h2;
                            4'h7: system_q <= 2'h3;
                            4'h8: begin
                                dram_44256_q     <= 1'b1;
                                dram_a9_enable_q <= 1'b1;
                            end
                            4'h9: begin
                                dram_44256_q     <= 1'b0;
                                dram_a9_enable_q <= 1'b1;
                            end
                            4'hA: begin
                                dram_44256_q     <= 1'b1;
                                dram_a9_enable_q <= 1'b0;
                            end
                            4'hB: begin
                                dram_44256_q     <= 1'b0;
                                dram_a9_enable_q <= 1'b0;
                            end
                            4'hC: begin
                                map_c_q           <= 1'b1;
                                dram_a20_enable_q <= 1'b1;
                            end
                            4'hD: begin
                                map_c_q           <= 1'b0;
                                dram_a20_enable_q <= 1'b1;
                            end
                            4'hE: begin
                                map_c_q           <= 1'b1;
                                dram_a20_enable_q <= 1'b0;
                            end
                            4'hF: begin
                                map_c_q           <= 1'b0;
                                dram_a20_enable_q <= 1'b0;
                            end
                        endcase
                    end else if (write_system_q == 2'h1 &&
                                 write_a_q[14] && write_a_q[13] &&
                                 write_window_q &&
                                 !write_linear_q[1]) begin
                        // System 1 locks configuration, but odd/even E
                        // selectors load its WINDOW=1/WINDOW=0 latches.
                        if (write_a_q[0])
                            aux_q <= write_data_q[6:2];
                        else
                            aux_mask_q <= write_data_q[6:2];
                    end
                end

                // busy_q toggles on /READ release after a selected parallel
                // read. A1/A2 and every linear input are ignored.
                if (read_active) begin
                    if (!read_pending) begin
                        read_pending <= 1'b1;
                        read_parallel_q <= (
                            cart_active && system_q == 2'h0 &&
                            !snes_a[13] && snes_a[14] && snes_a[3]
                        );
                    end
                end else if (read_pending) begin
                    read_pending <= 1'b0;
                    if (read_parallel_q)
                        busy_q <= ~busy_q;
                end
            end
        end
    end

    logic row_phase;
    logic [1:0] bank_index;
    logic [1:0] bank_index_a20;
    logic dram_region;
    logic parallel_read;

    always_comb begin
        row_phase = read_active || (write_active &&
                                    (system_q == 2'h0 || system_q == 2'h1));
        dram_region = (snes_a[14:13] == 2'b00);

        game_a = (system_q == 2'h0) ? page_q : snes_a[14:13];

        if (row_phase) begin
            dram_a[8:0] = snes_a[8:0];
            dram_a[9] = dram_a9_enable_q ? linear_a[3] : 1'b0;
        end else begin
            dram_a[3:0] = snes_a[12:9];
            dram_a[5:4] = (system_q == 2'h0) ? page_q : snes_a[14:13];
            dram_a[8:6] = linear_a[2:0];
            if (!dram_a9_enable_q)
                dram_a[8] = linear_a[3]; // A18 replaces A17
            // Disabling row A9 does not suppress idle/column A9 (A19).
            dram_a[9] = linear_a[4];
        end

        dram_ras_n = ~row_phase;
        bank1_cas_n = row_phase ? 1'b0 : (snes_a[0] | dram_window_select);
        bank2_cas_n = bank1_cas_n;
        dram_oe_n = 4'hF;
        dram_we_n = 4'hF;

        bank_index_a20 = {linear_a[6], linear_a[5]};
        if (dram_44256_q)
            bank_index = {linear_a[4], linear_a[3]};
        else if (dram_a20_enable_q)
            bank_index = bank_index_a20;
        else
            bank_index = {1'b0, linear_a[6]};

        if (cart_active && read_active) begin
            if (system_q == 2'h0 && dram_region)
                dram_oe_n[bank_index] = 1'b0;
            else if (system_q == 2'h2 || system_q == 2'h3) begin
                if (dram_44256_q) begin
                    if (!linear_a[5] && !linear_a[6])
                        dram_oe_n[bank_index] = 1'b0;
                end else if (!map_c_q) begin
                    if (!linear_a[5] && !linear_a[6])
                        dram_oe_n[0] = 1'b0;
                end else if (bank_index_a20 != 2'b11 || !linear_a[4]) begin
                    dram_oe_n[bank_index_a20] = 1'b0;
                end
            end
        end
        if (cart_active && write_active && system_q == 2'h0 && dram_region)
            dram_we_n[bank_index] = 1'b0;

        game_cart_n = 1'b1;
        bios_ce_n = 1'b1;
        sram_a13_mode1 = 1'b1;
        fdd_cs_n = 1'b1;
        if (system_q == 2'h0) begin
            if (map_c_q)
                game_cart_n = snes_cart_n |
                              ~(snes_a[13] & ~snes_a[14]);
            else
                sram_a13_mode1 = snes_cart_n |
                                 ~(snes_a[13] & ~snes_a[14]);
            bios_ce_n = ~(cart_active && read_active &&
                          snes_a[13] && snes_a[14]);
            fdd_cs_n = snes_cart_n | snes_a[3] |
                       snes_a[13] | ~snes_a[14];
        end else if (system_q == 2'h1) begin
            game_cart_n = snes_cart_n;
        end else begin
            if (map_c_q)
                sram_a13_mode1 = snes_cart_n |
                                    ~(linear_a[4] & linear_a[5] & linear_a[6]);
            else
                game_cart_n = snes_cart_n |
                              (~linear_a[5] & ~linear_a[6]);
        end
        fdd_sa0 = snes_a[0];
        fdd_sa1 = snes_a[1];

        parallel_read = (system_q == 2'h0 && cart_active && read_active &&
                         !snes_a[13] && snes_a[14] && snes_a[3]);
        game_d_oe = parallel_read;
        game_d_out = db25_d;
        if (snes_a[0])
            game_d_out[7] = ~(db25_strobe_n ^ busy_q);

        dram_map_mode21 = c008_q[0];
        sram_map_mode2 = c008_q[1];
        db25_paperout = c008_q[2];
        db25_ack = c008_q[3];
        db25_busy_n = ~(db25_strobe_n ^ busy_q);

        p39_out = 1'b0;
        p39_oe = (system_q == 2'h0 || system_q == 2'h1);
        p40 = (system_q == 2'h2 || system_q == 2'h3);
        if (system_q == 2'h0) begin
            p54 = aux_q[2];
            p55 = aux_q[3];
            p56 = aux_q[4];
            p57 = aux_q[5];
            p59 = aux_q[6];
        end else if (system_q == 2'h1) begin
            p54 = dram_window_select ? aux_q[2] :
                  (snes_a[14] & aux_mask_q[2]);
            p55 = dram_window_select ? aux_q[3] :
                  (snes_a[14] & aux_mask_q[3]);
            p56 = dram_window_select ? aux_q[4] :
                  (snes_a[14] & aux_mask_q[4]);
            p57 = dram_window_select ? aux_q[5] :
                  (snes_a[14] & aux_mask_q[5]);
            p59 = dram_window_select ? aux_q[6] :
                  (snes_a[14] & aux_mask_q[6]);
        end else begin
            p54 = dram_window_select;
            p55 = linear_a[0];
            p56 = linear_a[1];
            p57 = linear_a[2];
            p59 = linear_a[3];
        end
        p60 = p60_q;
    end

    assign game_d = game_d_oe ? game_d_out : 8'hZZ;

    assign state_page = page_q;
    assign state_system = system_q;
    assign state_c008 = c008_q;
    assign state_aux_d6_d2 = aux_q;
    assign state_aux_mask_d6_d2 = aux_mask_q;
    assign state_dram_44256 = dram_44256_q;
    assign state_dram_a9_enable = dram_a9_enable_q;
    assign state_map_c = map_c_q;
    assign state_dram_a20_enable = dram_a20_enable_q;
    assign state_busy_q = busy_q;
    assign state_p60_armed = p60_armed_q;

endmodule
