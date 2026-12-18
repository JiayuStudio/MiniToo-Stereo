import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

/** Read one product version on a dedicated MiniToo SPP stream in Bluetooth mode.
 * The caller owns both streams and must close the socket on a separate timeout.
 * Run on a worker thread, outside screen transfers. */
public final class MiniTooVersion {
    private MiniTooVersion() {}

    public static long query(InputStream incoming, OutputStream outgoing) throws IOException {
        outgoing.write(new byte[]{1, 4, 0, 0x37, 0, 0x3b, 0, 2});
        outgoing.flush();
        DataInputStream input = new DataInputStream(incoming);
        for (int index = 0; index < 16; index++) {
            if (input.readUnsignedByte() != 1) throw new IOException("Unexpected frame start");
            int low = input.readUnsignedByte();
            int high = input.readUnsignedByte();
            int length = low | (high << 8);
            if (length < 3 || length > 8192) throw new IOException("Invalid frame length");
            byte[] body = new byte[length - 2];
            input.readFully(body);
            int sum = low + high;
            for (byte b : body) sum += b & 255;
            int checksum = input.readUnsignedByte() | (input.readUnsignedByte() << 8);
            if (input.readUnsignedByte() != 2 || (sum & 65535) != checksum)
                throw new IOException("Corrupt frame");
            if (body.length < 2 || body[0] != 4 || body[1] != 0x37) continue;
            if (body.length != 8 || body[2] != 0x55 || body[3] != 1)
                throw new IOException("Expected one version");
            return (body[4] & 255L) | ((body[5] & 255L) << 8) |
                    ((body[6] & 255L) << 16) | ((body[7] & 255L) << 24);
        }
        throw new IOException("No matching version reply");
    }

    /** Offline replay of the observed format with a synthetic unrelated notification. */
    public static void main(String[] args) throws IOException {
        byte[] frames = {1, 5, 0, 4, (byte) 0xf7, 0x55, 0x55, 1, 2,
                1, 10, 0, 4, 0x37, 0x55, 1, (byte) 0xe3, 0x3b, 5, 0, (byte) 0xbe, 1, 2};
        InputStream chunks = new ByteArrayInputStream(frames) {
            @Override public int read(byte[] out, int start, int count) {
                return super.read(out, start, Math.min(count, 2));
            }
        };
        ByteArrayOutputStream wire = new ByteArrayOutputStream();
        long version = query(chunks, wire);
        if (version != 343011 || wire.size() != 8) throw new AssertionError("Version replay");
        try {
            query(new ByteArrayInputStream(frames, 0, frames.length - 1), new ByteArrayOutputStream());
            throw new AssertionError("Accepted partial frame");
        } catch (EOFException expected) { /* Truncated before terminator. */ }
        frames[frames.length - 3] ^= 1;
        try {
            query(new ByteArrayInputStream(frames), new ByteArrayOutputStream());
            throw new AssertionError("Accepted corrupt checksum");
        } catch (IOException expected) { /* Invalid checksum. */ }
        System.out.println("PASS MiniToo version replay: " + version);
    }
}
