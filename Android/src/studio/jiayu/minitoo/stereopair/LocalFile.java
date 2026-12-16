package studio.jiayu.minitoo.stereopair;

import android.content.Context;
import android.media.AudioFormat;
import android.media.MediaCodec;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.net.Uri;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/** Decodes only the single document chosen by the user. Never requests library access. */
final class LocalFile {
    private LocalFile() {}

    static void stream(Context context, Uri uri, LocalPcm.Sink sink) throws IOException {
        if (uri == null || !"content".equals(uri.getScheme())) throw new IOException("请选择本地音频文件");
        MediaExtractor extractor = new MediaExtractor();
        try {
            extractor.setDataSource(context, uri, null);
            for (int i = 0; i < extractor.getTrackCount(); i++) {
                MediaFormat f = extractor.getTrackFormat(i);
                String mime = f.getString(MediaFormat.KEY_MIME);
                if (mime == null || !mime.startsWith("audio/")) continue;
                extractor.selectTrack(i);
                MediaCodec decoder = MediaCodec.createDecoderByType(mime);
                try {
                    decoder.configure(f, null, null, 0);
                    decoder.start();
                    decode(extractor, decoder, sink);
                } finally {
                    decoder.release();
                }
                return;
            }
            throw new IOException("文件里没有音轨");
        } finally {
            extractor.release();
        }
    }

    private static void decode(MediaExtractor source, MediaCodec decoder, LocalPcm.Sink sink) throws IOException {
        MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
        boolean eof = false;
        LocalPcm.Converter converter = null;
        int rate = 0, channels = 0, encoding = 0;
        long progress = System.nanoTime();
        while (!Thread.currentThread().isInterrupted()) {
            if (!eof) {
                int index = decoder.dequeueInputBuffer(10000);
                if (index >= 0) {
                    if ((source.getSampleFlags() & MediaExtractor.SAMPLE_FLAG_ENCRYPTED) != 0 && source.getSampleTime() >= 0)
                        throw new IOException("不支持受保护的音频");
                    ByteBuffer input = decoder.getInputBuffer(index);
                    if (input == null) throw new IOException("解码器不可用");
                    int bytes = source.readSampleData(input, 0);
                    eof = bytes < 0;
                    decoder.queueInputBuffer(index, 0, eof ? 0 : bytes, eof ? 0 : source.getSampleTime(),
                            eof ? MediaCodec.BUFFER_FLAG_END_OF_STREAM : 0);
                    if (!eof) source.advance();
                }
            }
            int index = decoder.dequeueOutputBuffer(info, 10000);
            if (index < 0) {
                if (System.nanoTime() - progress > 8_000_000_000L) throw new IOException("解码超时");
                continue;
            }
            try {
                if (info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                    MediaFormat output = decoder.getOutputFormat(index);
                    int nextRate = output.getInteger(MediaFormat.KEY_SAMPLE_RATE);
                    if (converter == null) {
                        rate = nextRate;
                        converter = new LocalPcm.Converter(rate, sink);
                    } else if (nextRate != rate) {
                        throw new IOException("不支持途中改变采样率的文件");
                    }
                    channels = output.getInteger(MediaFormat.KEY_CHANNEL_COUNT);
                    encoding = output.getInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT);
                    if (channels < 1 || channels > 2 || (encoding != AudioFormat.ENCODING_PCM_16BIT &&
                            encoding != AudioFormat.ENCODING_PCM_FLOAT)) throw new IOException("请选择单声道或双声道音频");
                    int frameSize = channels * (encoding == AudioFormat.ENCODING_PCM_FLOAT ? 4 : 2);
                    ByteBuffer pcm = decoder.getOutputBuffer(index);
                    if (pcm == null || info.size % frameSize != 0) throw new IOException("音频数据不完整");
                    pcm.order(ByteOrder.nativeOrder());
                    pcm.position(info.offset);
                    pcm.limit(info.offset + info.size);
                    while (pcm.remaining() >= frameSize) {
                        int l = sample(pcm, encoding);
                        int r = channels == 1 ? l : sample(pcm, encoding);
                        converter.sample(l, r);
                    }
                }
            } finally {
                decoder.releaseOutputBuffer(index, false);
            }
            progress = System.nanoTime();
            if ((info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                if (converter == null) throw new IOException("音轨没有声音数据");
                converter.finish();
                return;
            }
        }
    }

    private static int sample(ByteBuffer pcm, int encoding) {
        if (encoding == AudioFormat.ENCODING_PCM_16BIT) return pcm.getShort();
        return Math.min(32767, Math.max(-32768, Math.round(pcm.getFloat() * 32768f)));
    }
}
