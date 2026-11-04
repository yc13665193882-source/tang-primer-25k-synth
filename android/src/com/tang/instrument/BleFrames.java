package com.tang.instrument;

import java.io.ByteArrayOutputStream;
import java.util.Arrays;

/** C-COMM/1 ATT framing. No Android dependency; tested on the build host. */
public final class BleFrames {
    public static final int MAX_FRAME = 522;
    public static final int TIMEOUT_MS = 1000;
    private BleFrames() { }

    public static int capacity(int mtu) {
        if (mtu < 23 || mtu > 517) throw new IllegalArgumentException("Invalid ATT MTU");
        return mtu - 6;
    }

    public static int crc(byte[] bytes, int begin, int end) {
        int value = 0xffff;
        for (int i = begin; i < end; i++) {
            value ^= (bytes[i] & 255) << 8;
            for (int bit = 0; bit < 8; bit++)
                value = ((value << 1) ^ ((value & 0x8000) != 0 ? 0x1021 : 0)) & 0xffff;
        }
        return value;
    }

    public static void validate(byte[] bytes) {
        if (bytes.length < 10 || bytes.length > MAX_FRAME ||
                (bytes[0] & 255) != 0xa5 || (bytes[1] & 255) != 0x5a || bytes[2] != 1)
            throw new IllegalArgumentException("Invalid C-COMM header");
        int length = (bytes[6] & 255) | ((bytes[7] & 255) << 8);
        if (length > 512 || length + 10 != bytes.length)
            throw new IllegalArgumentException("Invalid C-COMM length");
        int end = bytes.length - 2;
        int expected = (bytes[end] & 255) | ((bytes[end+1] & 255) << 8);
        if (crc(bytes, 2, end) != expected) throw new IllegalArgumentException("C-COMM CRC error");
    }

    public static byte[][] fragment(byte[] frame, int mtu) {
        validate(frame);
        int cap = capacity(mtu), total = (frame.length + cap - 1) / cap;
        byte[][] parts = new byte[total][];
        for (int i = 0; i < total; i++) {
            int count = Math.min(cap, frame.length - i * cap);
            parts[i] = new byte[count + 3];
            parts[i][0] = (byte)0xb7; parts[i][1] = (byte)i; parts[i][2] = (byte)total;
            System.arraycopy(frame, i * cap, parts[i], 3, count);
        }
        return parts;
    }

    public static final class Reassembler {
        private final ByteArrayOutputStream buffer = new ByteArrayOutputStream(MAX_FRAME);
        private int next, total, frameMtu;
        private long last;

        public void reset() { buffer.reset(); next = total = frameMtu = 0; last = 0; }

        public byte[] accept(byte[] part, int mtu, long nowMs) {
            try {
                int cap = capacity(mtu);
                if (total != 0 && nowMs - last >= TIMEOUT_MS) reset();
                if (part.length < 4 || part.length > cap + 3 || (part[0] & 255) != 0xb7)
                    throw new IllegalArgumentException("Invalid BLE fragment");
                int index = part[1] & 255, count = part[2] & 255;
                if (count < 1 || count > (MAX_FRAME + cap - 1) / cap || index >= count)
                    throw new IllegalArgumentException("Invalid BLE fragment count");
                if (index == 0) { reset(); total = count; frameMtu = mtu; }
                if (total == 0 || count != total || index != next || mtu != frameMtu)
                    throw new IllegalArgumentException("BLE fragments out of order");
                if (index < count-1 && part.length != cap + 3)
                    throw new IllegalArgumentException("Short intermediate fragment");
                if (buffer.size() + part.length - 3 > MAX_FRAME)
                    throw new IllegalArgumentException("BLE frame exceeds 522 bytes");
                buffer.write(part, 3, part.length - 3); last = nowMs; next++;
                if (next != total) return null;
                byte[] frame = buffer.toByteArray(); reset(); validate(frame); return frame;
            } catch (IllegalArgumentException error) {
                reset(); throw error;
            }
        }
    }
}
