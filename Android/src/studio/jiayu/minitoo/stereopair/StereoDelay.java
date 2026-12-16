package studio.jiayu.minitoo.stereopair;

import java.util.Arrays;

/** Split media into two mono pairs. A one-sample drift trim is spread across a full 20 ms block. */
final class StereoDelay {
    private static final int MASK=8191;
    private final short[][] history=new short[2][MASK+1];
    private int pos, delay, target;
    void reset(int frames){
        if(Math.abs((long)frames)>6615)throw new IllegalArgumentException();
        delay=target=frames;pos=0;
        for(short[] lane:history)Arrays.fill(lane,(short)0);
    }
    void trim(int frames){target=Math.max(-6615,Math.min(6615,frames));}
    void process(byte[] data,byte[][] channels){
        int next=delay+Integer.compare(target,delay);
        for(int i=0;i<882;i++){
            int start=4*i;
            for(int s=0;s<2;s++){
                int at=start+2*s;
                short[] lane=history[s];
                lane[pos]=(short)((data[at]&255)|(data[at+1]<<8));
                int before=Math.max(0,s==0?delay:-delay);
                int after=Math.max(0,s==0?next:-next);
                int a=lane[(pos-before)&MASK], b=lane[(pos-after)&MASK];
                int sample=a+(b-a)*(i+1)/882;
                byte[] dest=channels[s];
                dest[start]=dest[start+2]=(byte)sample;
                dest[start+1]=dest[start+3]=(byte)(sample>>8);
            }
            pos=(pos+1)&MASK;
        }
        delay=next;
    }
}
