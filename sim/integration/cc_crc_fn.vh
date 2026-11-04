// Included inside a module. CCITT-FALSE, byte update, MSB first.
function [15:0] cc_crc_byte;
    input [15:0] old_crc;
    input [7:0] data;
    reg [15:0] next_crc;
    integer bit_no;
    begin
        next_crc = old_crc;
        for (bit_no=7; bit_no>=0; bit_no=bit_no-1)
            next_crc = (next_crc[15] ^ data[bit_no]) ?
                       (next_crc << 1) ^ 16'h1021 : next_crc << 1;
        cc_crc_byte = next_crc;
    end
endfunction
