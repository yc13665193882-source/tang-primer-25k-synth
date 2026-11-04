`timescale 1ns/1ps
module tb_key_hold;
    reg clk=0;always #5 clk=~clk;
    reg rst=0,tick=0,mode=0;
    reg [7:0] keys=0;
    wire [7:0] audio_keys;
    key_hold_u1 dut(clk,rst,tick,mode,keys,audio_keys);
    integer checks=0;
    task check(input bit ok,input string label);
        begin checks++;if(!ok)$fatal(1,"HOLD01: %s",label);end
    endtask
    task frame;
        begin @(negedge clk);tick=1;@(negedge clk);tick=0;#1;end
    endtask
    initial begin
        #2;rst=0;#10;rst=1;
        keys=8'h81;#1;check(audio_keys==8'h81,"default mode retains combinational normal key path");frame;
        keys=0;#1;check(audio_keys==0,"normal release");frame;
        keys=3;frame;mode=1;#1;check(audio_keys==0,"enable immediately releases existing normal notes");frame;
        repeat(3)frame;check(audio_keys==0,"already held physical keys do not auto-latch");
        keys=0;frame;keys=3;frame;check(audio_keys==3,"simultaneous press latches independently");
        keys=0;repeat(3)frame;check(audio_keys==3,"physical release retains held notes");
        keys=1;frame;check(audio_keys==2,"press same key releases only that note");
        repeat(4)frame;check(audio_keys==2,"long physical press toggles only once");
        keys=0;frame;
        for(integer i=2;i<8;i++)begin keys=1<<i;frame;keys=0;frame;end
        check(audio_keys==254,"sequential presses build independent chord");
        keys=1;frame;keys=0;frame;check(audio_keys==255,"all eight held with no physical keys");
        keys=8'h80;frame;mode=0;#1;check(audio_keys==0,"disable releases all held notes");frame;
        repeat(3)frame;check(audio_keys==0,"disable does not retrigger currently pressed physical key");
        keys=0;frame;keys=8'h80;#1;check(audio_keys==8'h80,"fresh press resumes normal mode");frame;
        keys=0;frame;mode=1;frame;keys=4;frame;keys=0;frame;check(audio_keys==4,"re-enable starts empty");
        rst=0;#1;mode=0;check(audio_keys==0,"reset clears latch");rst=1;frame;
        check(audio_keys==0,"no boot notes");
        $display("HOLD01_KEYS_RESULT: PASS checks=%0d",checks);$finish;
    end
    initial begin #100000;$fatal(1,"watchdog");end
endmodule
