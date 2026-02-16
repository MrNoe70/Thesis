// Updated testbench with ground truth labels and confusion matrix
// All send_packet() calls now include is_malicious parameter

`timescale 1ns / 1ps

module tb_modbus_fsm;
    reg clk, rst_n, packet_valid;
    reg [15:0] trans_id;
    reg [7:0] unit_id, func_code;
    reg [15:0] address, quantity;
    reg ground_truth_malicious;
    
    wire [1:0] alert_type;
    wire alert_valid;
    wire [3:0] current_state;
    wire [7:0] last_detected_fc;
    wire [15:0] last_detected_addr;
    wire [31:0] counter_tp, counter_tn, counter_fp, counter_fn;
    wire [31:0] packet_counter_total;
    
    reg alert_was_triggered;
    reg [1:0] captured_alert_type;
    
    modbus_fsm dut (
        .clk(clk), .rst_n(rst_n), .packet_valid(packet_valid),
        .trans_id(trans_id), .unit_id(unit_id), .func_code(func_code),
        .address(address), .quantity(quantity),
        .ground_truth_malicious(ground_truth_malicious),
        .alert_type(alert_type), .alert_valid(alert_valid),
        .counter_true_positive(counter_tp), .counter_true_negative(counter_tn),
        .counter_false_positive(counter_fp), .counter_false_negative(counter_fn),
        .packet_counter_total(packet_counter_total),
        .current_state(current_state),
        .last_detected_fc(last_detected_fc),
        .last_detected_addr(last_detected_addr)
    );
    
    initial begin
        clk = 0;
        forever #10 clk = ~clk;
    end
    
    always @(posedge clk) begin
        if (alert_valid) begin
            alert_was_triggered <= 1'b1;
            captured_alert_type <= alert_type;
        end
    end
    
    task send_packet;
        input [15:0] tid; input [7:0] uid, fc;
        input [15:0] addr, qty; input is_malicious;
        begin
            alert_was_triggered = 0;
            trans_id = tid; unit_id = uid; func_code = fc;
            address = addr; quantity = qty;
            ground_truth_malicious = is_malicious;
            @(posedge clk); packet_valid = 1;
            @(posedge clk); packet_valid = 0;
            repeat(10) @(posedge clk);
        end
    endtask
    
    initial begin
        $dumpfile("tb_modbus_fsm.vcd");
        $dumpvars(0, tb_modbus_fsm);
        
        rst_n = 0; packet_valid = 0; ground_truth_malicious = 0;
        repeat(5) @(posedge clk);
        rst_n = 1;
        repeat(2) @(posedge clk);
        
        $display("\n========== STARTING TESTS ==========\n");
        
        // TEST 1: Normal read (Ground truth: 0 = Normal)
        send_packet(16'h0001, 8'h01, 8'h03, 16'h0050, 16'h000A, 1'b0);
        $display("TEST 1: Normal Read FC=03 → Should PASS (TN)");
        
        // TEST 2: Normal write to valid address (Ground truth: 0)
        send_packet(16'h0002, 8'h01, 8'h06, 16'h0080, 16'h1234, 1'b0);
        $display("TEST 2: Normal Write FC=06 addr=0x0080 → Should PASS (TN)");
        
        // TEST 3: Invalid FC (Ground truth: 1 = Attack)
        send_packet(16'h0003, 8'h01, 8'h99, 16'h0000, 16'h0001, 1'b1);
        $display("TEST 3: Invalid FC=0x99 → Should ALERT (TP)");
        
        // TEST 4: Write to unauthorized coil (Ground truth: 1)
        send_packet(16'h0004, 8'h01, 8'h05, 16'h0200, 16'hFF00, 1'b1);
        $display("TEST 4: Write coil addr=0x0200 (out of range) → Should ALERT (TP)");
        
        // TEST 5: Write to unauthorized register (Ground truth: 1)
        send_packet(16'h0005, 8'h01, 8'h06, 16'hFFFF, 16'h5678, 1'b1);
        $display("TEST 5: Write reg addr=0xFFFF (out of range) → Should ALERT (TP)");
        
        // TEST 6: Multiple coils within range (Ground truth: 0)
        send_packet(16'h0006, 8'h01, 8'h0F, 16'h0000, 16'h0010, 1'b0);
        $display("TEST 6: Write coils 0x0000-0x000F → Should PASS (TN)");
        
        // TEST 7: Multiple coils out of range (Ground truth: 1)
        send_packet(16'h0007, 8'h01, 8'h0F, 16'h00F0, 16'h0020, 1'b1);
        $display("TEST 7: Write coils 0x00F0-0x010F (exceeds limit) → Should ALERT (TP)");
        
        // TEST 8: Multiple regs within range (Ground truth: 0)
        send_packet(16'h0008, 8'h01, 8'h10, 16'h0050, 16'h0010, 1'b0);
        $display("TEST 8: Write regs 0x0050-0x005F → Should PASS (TN)");
        
        // TEST 9: Another invalid FC (Ground truth: 1)
        send_packet(16'h0009, 8'hFF, 8'hAB, 16'h0000, 16'h0000, 1'b1);
        $display("TEST 9: Invalid FC=0xAB → Should ALERT (TP)");
        
        // TEST 10: Normal read discrete inputs (Ground truth: 0)
        send_packet(16'h000A, 8'h11, 8'h02, 16'h1000, 16'h0008, 1'b0);
        $display("TEST 10: Normal Read Discrete Inputs FC=02 → Should PASS (TN)");
        
        repeat(10) @(posedge clk);
        
        $display("\n========== CONFUSION MATRIX ==========");
        $display("True Positives:  %0d (Attacks detected)", counter_tp);
        $display("True Negatives:  %0d (Normal allowed)", counter_tn);
        $display("False Positives: %0d (Normal flagged)", counter_fp);
        $display("False Negatives: %0d (Attacks missed)", counter_fn);
        $display("Total Packets:   %0d", packet_counter_total);
        
        if (counter_tp + counter_tn + counter_fp + counter_fn > 0) begin
            $display("\nAccuracy = %0d%%", 
                (100 * (counter_tp + counter_tn)) / (counter_tp + counter_tn + counter_fp + counter_fn));
        end
        
        $display("\n========== TEST COMPLETE ==========\n");
        $finish;
    end
    
    always @(posedge clk) begin
        if (alert_valid) begin
            $display(">>> ALERT: %s at time %0t", 
                (alert_type == 2'b01) ? "FC_INJECTION" : "CMD_INJECTION", $time);
        end
    end
endmodule